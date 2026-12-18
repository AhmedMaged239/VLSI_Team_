# conv_accel: design document

CMPG307 VLSI course project, Fall 2026. Convolution accelerator built around an 8x8 systolic array, from RTL to GDS in sky130A.

---

## 1. Overview

| Item | Value |
|---|---|
| Function | 2-D convolution of an N x N 8-bit image with a K x K 8-bit kernel, `out = min(round(acc·M / 2^s), 255)` |
| Legal range | N 16–64, K 2–16 (K ≤ N), M 1–255, s 0–31 |
| Compute core | 8 x 8 = 64 identical PEs, output-stationary systolic array, one MAC per PE per cycle, neighbour-only links, **two pixel chains** |
| Interfaces | 32-bit valid/ready input and output streams (4 pixels per word); `start`/`ready`/`done`; configuration sampled on accept |
| Memory | 5 PDK SRAM macros, **6 KB of the 8 KB limit** |
| Process / flow | sky130A, `sky130_fd_sc_hd`, LibreLane 3.0.14, typical corner |
| Clock | `CLOCK_PERIOD` 25 ns; effective 19.571 ns **[run: c2chain_e]** |
| Reference workload | **13,291 cycles** (N=64/K=3: 1,924; N=64/K=16: 11,367) |
| PPA [run: c2chain_e] | time 0.260 ms, area 1.752 mm², power 28.58 mW, energy 7.43 µJ (section 7) |
| Overlapped version (bonus) | 11,487 batch cycles, 0.2905 ms, 1.986 mm², 29.08 mW: see section 9 |

```
 in_data ──► ca_input_side ──► IMG0..3 (port 0 writes)       kernel ──► AUX (port 0 writes)
                                   │ port 1 (+ port 0 2nd read)            │ port 1
 ca_controller ──streams A/B + weight──► ca_loader ◄─────────────────────────┘ (weights)
                                   │ 2 x 8 skewed pixel lanes (chains A/B) + 1 weight stream
                                ca_array (64 x ca_pe) ──rows of 8 sums──► ca_output_stage (4 x ca_quant)
                                                                              │ AUX port 0 (band halves A/B)
                                                                         ca_output_side ◄── AUX port 1
                                                                              │
                                                                   out_data / out_valid / out_ready
```

**Changes against the first team design (run `team_bb2`, 20,767 cycles):** C1 per-kernel-row interlock, C2 packed last band, C3 short last-column tiles, two pixel chains, and a log-depth bank-port allocator. They are described in section 2.7. Together they cut the reference workload by 36 % and the time by 36 % (0.408 → 0.260 ms).

---

## 2. Architecture

### 2.1 Dataflow: output-stationary systolic array

Each PE keeps the running sum of **one output pixel** for a whole tile (`ca_pe.v`):
- weights enter row 0 and move **down** one row per cycle (the same weight reaches all 8 columns);
- pixels enter column 7 (lane r → array row r) and move **left** one column per cycle, on **two chains**, A and B. Each PE has a chain-A and a chain-B pixel register;
- every weight carries a `chain` bit that says which chain its pixel is on;
- each cycle with `valid`: `acc ← (first ? 0 : acc) + weight × (chain ? pixel_b : pixel_a)`;
- at `last`, the sum is parked in `result`, so the next tile can start immediately (`first` restarts `acc`, no clear cycle).

Every PE-to-PE link is a register. A value moves exactly one PE per cycle, and there is no broadcast inside the array. There is still one MAC per PE per cycle and one weight lane.

**Why output-stationary:**
- The KxK sum of each output stays in its PE, so partial sums never travel through SRAM. A K=16 kernel (256 MACs per output) needs no extra memory traffic.
- The accumulator width is set once: 256 x 255 x 255 = 16,646,400 < 2^24, so `acc` is **24 bits**.
- Weights reach a whole array row at once, so one weight stream (8 bits per cycle) feeds 64 MACs.

**Why two pixel chains:** with one chain, kernel row i+1 can enter the array only when kernel row i has left it, so every kernel row costs K + 7 cycles. 7 of those cycles are the pixel walk across the 8 columns, and the weight lane is idle during them. With two chains, consecutive kernel rows alternate between A and B. The next row's pixels walk in on the other chain while the current row's weights are still being used, so the walk is hidden.

```
one chain, K=16:   weights [row0 16][ idle 7 ][row1 16][ idle 7 ] ...   23 cycles per kernel row
two chains, K=16:  weights [row0 16][row1 16][row2 16] ...               16 cycles per kernel row
                   chain A [walk][row0     ]      [walk][row2 ...
                   chain B           [walk][row1      ]
```

### 2.2 Mapping and tiling

- The output (No x No, No = N−K+1) is cut into **8x8 tiles** at origins (R0, C0): C0 = 0, 8, 16, … then the next R0. PE(r,c) computes output (R0+r, C0+c).
- Inside a tile, kernel row i = 0..K−1 is one **stream**: positions v = 0..last_pos (K+7 positions normally), one per cycle. Position v carries weight W[i][v] while v < K. PE(r,c) meets W[i][u] with pixel I[R0+r+i][C0+c+u].
- Streams alternate between chain A (slot 0) and chain B (slot 1). A new stream starts every **P** cycles, P = even(max(K, ceil((K+7)/2))):

| K | 2–5 | 6–8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| P | 6 | 8 | 10 | 10 | 12 | 12 | 14 | 14 | 16 | 16 |

- **Cycles per tile ≈ K·P** (one-chain design: K·(K+7)). For K ≥ 9, P is K rounded up to even, so the weight lane is busy every cycle (K=16: P = K = 16).
- A stream that waits for an interlock (section 2.5) only delays itself and later streams, never one already issued, so the systolic alignment never breaks.
- Edge tiles compute outputs beyond No; those results are discarded by the output stage's write mask.

| Job | No | Tiles | Cycles/tile | Tile cycles | Measured job cycles |
|---|---|---|---|---|---|
| N=64, K=3 | 62 | 8 x 8 = 64 | 3 x 6 = 18 | 1,152 | 1,924 (input-stream bound: the 4,096 pixels arrive at 4 per cycle) |
| N=64, K=16 | 49 | 6 x 7 = 42 normal + 1 packed (C2) | 16 x 16 = 256 (packed ≈ 368) | ≈ 11,120 | 11,367 |

### 2.3 Large kernels

There is no special mode. Any K from 2 to 16 uses the same schedule: the kernel row loop runs K times, and each PE accumulates all K² products in place (24-bit `acc`). The weight index runs 0..K²−1 per tile, so a new AUX word is fetched every 4 weights. A K=16 kernel (256 weights, 64 words) fits in AUX words 0..63.

### 2.4 Memory

| Macro (instance) | Size | Content | Port use |
|---|---|---|---|
| `sky130_sram_1kbyte_1rw1r_32x256_8` x4 (`g_img[0..3].u_img`) | 4 x 1 KB | image | port 0: input-side writes (or the loader's second read of the same bank); port 1: loader reads |
| `sky130_sram_2kbyte_1rw1r_32x512_8` (`u_aux`) | 2 KB | kernel words 0–63; output band half A 64–191, half B 192–319 | port 0: kernel writes, then output-stage writes (never at the same time); port 1: weight reads (priority) and output-side reads |
| **Total** | **6 KB of 8 KB** | | |

**Image layout (row-aligned, swizzled).** Pixel (y, x) is stored in bank `(y + 2·(y>>2)) & 3`, word `(y>>2)·16 + (x>>2)`, byte `x & 3`. The input side and the loader use the same map.
- Every image row starts on a new 32-bit word, so a lane needs one SRAM read per 4 pixels.
- The swizzle puts rows y, y+1 and y+4 in different banks. With two chains, up to 16 lanes can read in one cycle. Together with the controller's gap rule I7 (section 2.5), at most 2 lanes need the same bank in one cycle, and the bank's 2 ports serve them. This was checked by an exhaustive count over every N, K, tile shape and allowed gap (`model/bank_conflict_sweep.py`) and by a simulation-only check in the loader (`ca_loader ERROR` if a third read occurs).
- The earlier map `(y + (y>>2)) & 3` was enough for one chain. With two chains, rows y and y+1 of two overlapping streams can collide, so it was changed.
- An N=64 image fills exactly 4 KB (64 rows x 16 words).

**Output bands (ping-pong).** One band = the 8 output rows of one tile row (R0). Half A holds bands 0, 2, 4, …; half B holds bands 1, 3, 5, …. Word = 64 + 128·half + 16·(row & 7) + word-in-row. The array fills one half while the output side streams the other. A band's first stream waits only if its half has not been read out yet.

**Registers hold only the working set:** operands in flight, PE accumulators/results, pipeline and control registers (section 3). There are no flip-flop buffers for bulk data.

### 2.5 Controller (`ca_controller.v`)

- **Job FSM:** RESET → IDLE → RUN → DONE → IDLE. `ready` = 1 only in IDLE. On `start && ready`, N, K, M and s are latched and No, ceil(K²/4), ceil(No²/4) and P are precomputed.
- **Stream scheduler:** two stream slots (slot 0 = chain A, slot 1 = chain B). Each cycle it builds one registered step from both slots: chain A field (row, column, valid, packed), chain B field, and the weight field (index i·K+v, first, last, chain).
- **Rules for issuing the next stream**, all ANDed (gap = cycles since the previous stream was issued):
  - **I1** gap ≥ P: the previous stream's K weights are done (one weight lane);
  - **I2** the stream's slot (chain) is free: its previous stream has sent its last position (2P ≥ K+7);
  - **I4** the last stream of a tile starts ≥ 16 cycles after the previous tile's last stream, so the last MACs of two tiles are ≥ 16 cycles apart, as the downward drain needs;
  - **I7** gap ≡ P (mod 4), or gap ≥ K+14: keeps every image bank at ≤ 2 reads per cycle;
  - **rows (C1):** `image_rows_stored > min(R0 + i + 7, N−1)` (packed: R0 + i) and `kernel_stored`;
  - **ping-pong:** the first stream of a band needs its AUX half free.
- **Job end:** `done` pulses one cycle after the output side reports the last word transferred.

### 2.6 Blocks

| Block | File | Function |
|---|---|---|
| Input side | `rtl/input_side.v` (`ca_input_side`) | Takes the stream (kernel words, then image words). Kernel → AUX unchanged. Image pixels are re-aligned with a 32-bit assembly register into row-aligned masked writes (bank map of section 2.4); a 2-entry write queue absorbs the cycles when the loader owns port 0 or a word produces two writes. `in_ready` holds the stream while the queue cannot drain. Counts `rows_done`. N=64 never stalls. |
| Loader | `rtl/ca_loader.v` | A 7-stage delay chain of 44-bit steps (chain A field, chain B field, weight field) creates the skew: lane r of each chain uses the step r cycles old; the weight path uses stage 7. **16 pixel lanes** (chain A lanes 0–7, chain B lanes 8–15): SRAM read every 4 pixels, byte select, 0 outside the image; in a packed (C2) stream lane r reads column +8r of the same row. **Bank-port allocation** in log-depth one-hot logic: per bank, lowest requesting lane → port 1, second-lowest → port 0 (`p0_busy` to the input side). Weight fetcher reads AUX every 4 weights. |
| Array | `rtl/ca_array.v`, `rtl/ca_pe.v` | 64 PEs, each with a chain-A and a chain-B pixel register; the weight's `chain` bit travels down with it. **Downward drain:** finished sums hold, then shift down 7 times (every 2 cycles); exit k = array row 7−k on `result_row`. Shifts only reach rows that still hold old sums, so the last MACs of two tiles may be ≥ 16 cycles apart (rule I4). |
| Output stage | `rtl/ca_output_stage.v`, `rtl/ca_quant.v` | Each exit row: columns 0–3 then 4–7 through 4 two-stage quantisers, `min((acc·M + 2^(s−1)) >> s, 255)`. Two masked 32-bit AUX writes per row; tracks the tile walk itself (no tags in the array); for a packed tile (C2), exit k is output row R0, columns 8·(7−k) .. +7. `band_done` after the last write of a band. |
| Output side | `rtl/ca_output_side.v` | Reads finished bands row by row (one AUX read per cycle when port 1 is free). An 8-byte aligner joins rows back to back into row-major output words (last word zero-padded). Respects `out_ready` stalls; `band_free` releases a half; `all_sent` ends the job. |

### 2.7 PPA changes against the first team design

| Change | Idea | Why it is safe | Effect |
|---|---|---|---|
| **C1** per-kernel-row interlock | A stream starts when the image rows **it** needs are stored (`> min(R0+i+7, N−1)`), not when all rows of the tile are (`> min(R0+K+6, N−1)`) | each stream still waits for every row it reads | the first tiles of a job start while the image is still arriving |
| **C2** packed last band | When No mod 8 = 1 (No > 1), the last band is one output row. It is computed by **one** tile: lane r reads columns +8r of the same image row, so array row r produces output columns 8r .. 8r+7 | lanes r and r+4 then read the same bank in the same cycle, so packed streams never overlap other streams' reads (first: `quiet == 7`; later: gap ≥ K+7) | N=64/K=16 (No = 49): the last band takes 1 tile instead of 7 |
| **C3** short last-column tiles | In the last tile of a band only c = ((No−1) mod 8) + 1 columns are real, so a stream needs positions 0 .. max(K−1+(No−1) mod 8, 7) only | a short stream reads in a subset of a full stream's cycles, so I7 still holds | fewer positions for the last-column tiles |
| **Two pixel chains** | Kernel rows alternate chains A/B; a new stream every P cycles instead of every K+7 (section 2.1) | same per-stream timing as one chain; I1/I2/I4/I7 keep the weight lane, the slots, the drain and the banks consistent | K=16: 256 instead of 368 cycles per tile; +9 flip-flops per PE (pixel B 8 + chain 1) |
| **Log-depth port allocation** | The loader's per-bank choice of the lowest and second-lowest of 16 requesting lanes is done with one-hot "no lower lane requests" terms (an OR tree, depth ≈ log₂16), instead of a serial counting loop (depth 16) | exactly the same function: the same lane gets each port in every case (identical cycle counts in RTL and GLS) | the `in_ready` path (via `p0_busy`) went from −0.192 ns to +5.429 ns slack |

Cycles of the reference workload: 20,767 (first design) → 17,588 (C1+C2+C3) → **13,291** (+ two chains). The full run history is in section 7.

---

## 3. Flip-flop count per block

Source: the sequential cells of the submitted netlist (`final/nl`, run **c2chain_e**, **6,009** in total), counted per block from the instance hierarchy names, and the design count of each block's RTL. The flow removes constant and unused bits, so the netlist counts are lower than the RTL counts.

| Block | Instances | RTL FF per instance | Netlist FF total | What it stores |
|---|---|---|---|---|
| `ca_pe` (+ array drain) | 64 | 76 | **4,201** | weight 8 + valid/first/last/chain 4 + pixel A 8 + pixel B 8 + acc 24 + result 24; drain controller: active 1 + pulse counter 4 |
| `ca_loader` | 1 | 971 | 930 | step delay chain (7 x 44 bits), 16 lanes (32-bit word + 7 control), weight word + control (39) |
| `ca_output_stage` + 4 x `ca_quant` | 1 + 4 | 147 + 4 x 40 | 307 | tile walk, hold register for columns 4–7, 2-stage pipeline tags; quantiser product stage 32 + result 8 |
| `ca_controller` | 1 | 241 | 228 | FSM + done 3, job settings and derived values 76, scheduler 44, two stream slots 2 x 36, registered step 44, band_ready 2 |
| `ca_input_side` | 1 | 212 | 212 | kernel count 7, image position 14 + done 1, assembly register 47, write queue 2 x 47 + 2, AUX write register 39, `rows_done` 7, `kernel_done` 1 |
| `ca_output_side` | 1 | 131 | 131 | read position 11 + flags 6, band_free 2, aligner 64 + count 5, output register 33, word count 10 |
| **Total** | | | **6,009** | 70 % of it is the PE array |

The second pixel chain costs 9 flip-flops per PE (576 in the array). The loader roughly doubled (8 → 16 lanes, 26 → 44-bit steps).

---

## 4. Macros and capacity

5 macros, **6 KB in total** (limit 8 KB): 4 x `sky130_sram_1kbyte_1rw1r_32x256_8` + 1 x `sky130_sram_2kbyte_1rw1r_32x512_8`. Macro area 1.047 mm² **[run: c2chain_e]**.
- Simulation uses each macro's own Verilog model from the PDK.
- Power pins are connected by the flow (`PDN_MACRO_CONNECTIONS`).
- Placement (µm): `g_img[0..2]` at (100,70), (680,70), (1260,70); `g_img[3]` at (900,1232); `u_aux` at (100,1213); all orientation N. Halos 50 µm (H) / 60 µm (V).

**Flow configuration** (`config/config.json`, run c2chain_e): die 2000 x 1800 µm, `PL_TARGET_DENSITY_PCT` 45, `CLOCK_PERIOD` 25 ns, max wire length 400 µm (placement and post-GRT repair), antenna repair on with `DRT_ANTENNA_REPAIR_ITERS` 10, `GRT_ALLOW_CONGESTION` true, delay cells excluded, generic LibreLane SDC (nothing changed). The die and density were raised from 1900 x 1700 / 50 when the two-chain design no longer routed (section 7).

---

## 5. Flow checks and waivers

All checks run: Magic DRC, KLayout DRC, LVS, antenna, XOR.

| Check | Result [run: c2chain_e] |
|---|---|
| Magic DRC | 0 (with the SRAM black-box waiver below) |
| KLayout DRC (full GDS, SRAMs included) | 0 |
| LVS | 0 errors |
| XOR (Magic vs KLayout GDS) | 0 |
| Antenna | 0 violating nets, 0 violating pins |
| Routing DRC | 0 |
| Setup / hold violations (all three tt corners) | 0 / 0 |

### Waiver W1: Magic DRC inside the vendor SRAM macros

- **What is waived:** Magic DRC checks of the **internal layout** of the 5 PDK SRAM macros. Magic checks the SRAMs through the PDK's abstract views (`MAGIC_DRC_USE_GDS: true` with `MAGIC_DRC_MAGLEFS` = the `sky130_sram_macros/maglef/*.mag` files). Everything else, all of our logic and routing, is checked on the real GDS.
- **Reason:** the macros are unchanged, pre-characterised vendor (OpenRAM) blocks. Their compact bit-cell layout breaks rules of Magic's standard sky130 deck that the foundry SRAM rules allow. We cannot change these cells.
- **Evidence** (same macro layout, 80,723 standard cells, run `team_bb` / `team_nobb`):

| Magic DRC on | Violations |
|---|---|
| real GDS, SRAMs checked in full | **16,769,620** (all inside the 5 SRAM macros) |
| real GDS, SRAMs as abstract views | **0** |
| KLayout DRC on the full GDS, SRAMs included | **0** |

- **Scope:** the abstract view is used only inside the Magic DRC step. Synthesis treats the SRAMs as black boxes, placement and routing use their LEF (fixed hard macros), the submitted GDS contains the real, unchanged SRAM layout, and LVS compares SRAM pins.
- **Not used:** `MAGIC_DRC_USE_GDS: false` (the abstract DEF view of the whole design), which gives 1,412 false `nwell.4` errors.

**Harmless log messages** (no waiver needed):
- Magic "Unknown layer/datatype" while reading the SRAM GDS (vendor marker layers);
- "cell … placed on top of itself" (duplicate contacts in the vendor GDS);
- `[EST] Missing route to pin` from the post-global-route resizer steps (detailed routing completes every route; disconnected pins = 0).

**Open (not a named check):** max slew / cap / fanout reports of 2,901 / 182 / 220 **[run: c2chain_e]**, mostly the SRAM `dout` pins (vendor `max_capacitance` 0.0276 pF), long buffered nets and antenna diodes counted as fanout.

---

## 6. `.lib` side effect

The shipped SRAM `.lib` files give `addr0`, `addr1` and `wmask0` a max_transition of **0.04 ns**, which no sky130 cell can drive (flow error RSZ-0090). As the handout requires, copies in `config/lib/` set those three values to **0.5 ns** (the library default, as in OpenRAM PR #306); `scripts/flow/fix_sram_lib.sh` makes them. **Side effect:** the macro timing tables still stop at 0.04 ns input transition (`index_1 = 0.00125, 0.005, 0.04`), so for the slower real edges STA **extrapolates** the macro's setup and delay values beyond the characterised range. Macro timing and power come from the vendor's estimates, the same for every team.

---

## 7. PPA of the current run

**[run: c2chain_e]**, typical corner `nom_tt_025C_1v80`; cycles from simulation of the reference workload (`tests/public/p6`), identical in RTL and gate-level simulation.

| Quantity | Formula | Value |
|---|---|---|
| `CLOCK_PERIOD` | config | 25 ns |
| Worst setup slack | `timing__setup__ws__corner:nom_tt_025C_1v80` | +5.429 ns |
| **Clock period** | 25 − 5.429 | **19.571 ns** (51.1 MHz) |
| Cycles | N=64/K=3 + N=64/K=16 | 1,924 + 11,367 = **13,291** |
| **Time** | cycles x period | **0.260 ms** |
| Std-cell area | `design__instance__area__stdcell` | 0.7044 mm² (94,958 cells, 6,009 sequential) |
| Macro area | `design__instance__area__macros` | 1.0474 mm² |
| **Area** | sum | **1.752 mm²** |
| Power | `power__total` | **28.58 mW** (internal 23.11, switching 5.41, leakage 0.06) |
| **Energy** | power x time | **7.43 µJ** |
| Hold slack | nom tt | +0.101 ns |
| Utilisation | `design__instance__utilization` | 49.6 % (die 2000 x 1800 µm) |

**Critical path:** `latched_image_size_N` register → loader bank-port allocation → `p0_busy` → input-side queue → output port `in_ready`: arrival 14.32 ns + 5 ns output delay (20 % of the period, generic SDC), slack 5.43 ns. Next: SRAM `g_img[0]` read (falling-edge launch) → loader register, slack 5.95 ns.

### PPA history

| Run | Change | Period (ns) | Cycles | Time (ms) | Area (mm²) | Power (mW) | Energy (µJ) | Checks |
|---|---|---|---|---|---|---|---|---|
| team_bb | first team flow; wire length 600 | 19.796 | 20,767 | 0.411 | 1.657 | 33.09 | 13.60 | antenna 2 |
| team_bb2 | max wire length 400 + antenna repair | 19.645 | 20,767 | 0.408 | 1.662 | 33.24 | 13.56 | all 0 |
| c123_antfix2 | + C1, C2, C3; antenna repair iterations 10 | 18.770 | 17,588 | 0.330 | 1.664 | 24.99 | 8.25 | all 0 |
| c2chain_d | + two pixel chains; die 2000 x 1800, density 45 | 25.192 | 13,291 | 0.335 | 1.749 | 33.48 | 11.21 | setup −0.192 ns (`in_ready`) |
| **c2chain_e** | + log-depth bank-port allocation | **19.571** | **13,291** | **0.260** | **1.752** | **28.58** | **7.43** | **all 0** |

Runs not listed: `c123_full` and `c123_antfix` (C1+C2+C3 with 2 and 3 antenna violations, fixed by more antenna repair iterations in c123_antfix2), and `c2chain`, `c2chain_b`, `c2chain_c` (two chains at die 1900 x 1700, density 50: global-routing failure, congestion, then detailed routing stuck at 9–10 shorts; fixed by `GRT_ALLOW_CONGESTION` and the larger die / lower density of c2chain_d).

---

## 8. Verification

- **Kit testbench:** 6 of 6 public tests pass on the RTL (`scripts/check.py`), with no `ERROR` lines from the simulation-only checks (loader bank ports, controller).
- **Custom tests:** the smallest 30 of the 100 tests in `tests/custom` pass on the two-chain RTL (`sh scripts/sim/run_custom_low.sh 30`).
- **Bank-conflict model:** `model/bank_conflict_sweep.py` counts the reads per bank per cycle for every N, K, tile shape and allowed gap: never more than 2.
- **Gate-level simulation** of the submitted netlist (`final/nl/conv_accel.nl.v`, run `c2chain_e`): **6 of 6 public tests pass**, with the kit testbench, the PDK cell models (functional, unit delay) and the PDK SRAM models. Cycle counts are identical to the RTL (p6 = 1,924 + 11,367). Run with `sh tb/run_gls.sh`; results in `tb/results/gls/check.txt`.
- **Earlier suites (first team design):** unit tests (`tb/unit/`), integration tests (`tb/integration/`), 150 system jobs + 16 top-level corner tests, and the cycle trace in `scripts/viz/`; see `docs/VERIFICATION_REPORT.md`. The unit testbenches of `ca_pe`, `ca_array`, `ca_loader` and `ca_controller` were written for the one-chain ports and are not updated for the two-chain ports.

---

## 9. Overlapped version (bonus)

The overlapped-jobs version is described in full in its own document, **`docs/design_overlapped.md`**: architecture, code, flip-flops, macros, flow configuration, run history, checks and waivers, slew/cap list, PPA and verification. This section holds what the bonus rule asks of this shared document: the overlapped version's area, power and batch total cycles beside the base design's (9.2).

Same top module `conv_accel`, same ports, same testbench, tests, `config/lib/` and this document. Files with the `_overlapped` suffix:

| Item | Path |
|---|---|
| RTL file list | `rtl/files_overlapped.f`: `rtl/overlapped/*.v` (8 files) + the shared `rtl/ca_quant.v` |
| Flow config | `config/config_overlapped.json` |
| Submitted run | `final_overlapped/` (run `ovl_full`, same file rules as `final/`) |

The overlapped RTL lives in `rtl/overlapped/` and not flat in `rtl/`, because the base config reads `dir::../rtl/*.v`. Compile: `iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS`.

### 9.1 What changes against the base design (summary)

| Feature | Base (sections 1–8) | Overlapped |
|---|---|---|
| Jobs in flight | one; `ready` only in IDLE | **two**: `ready` rises as soon as the input side has taken the previous job's last word; the next job's kernel and image load while the older job computes and sends |
| Pixel chains | two (A/B) | two (A/B) |
| Cycles per tile | K·P, P = even(max(K, ceil((K+7)/2))) | K·P, the same P |
| Tile kinds | normal, **packed** (C2: last band is one output row), **short** (C3: last tile of a band stops each stream after max(8, K+c−1) positions) | normal, pk, short (as in the base), and **cm** (one transposed tile computes the single leftover column of all bands) |
| Memory | 4 × 1 KB image + 2 KB AUX, **6 KB** | 4 × 1 KB image + **2 KB AUX_OUT + 1 KB AUX_KERNEL**, **7 KB** of 8 KB; every AUX port has one user (no arbitration) |
| Image bank | `(y + 2·(y>>2)) & 3` | `(y + 2·(y>>2)) mod 4` (the same map) |

Both versions keep the PEs identical and neighbour-only, with the second pixel chain (+9 flip-flops per PE). Flow: one uninterrupted run `ovl_full`, all checks clean (Magic DRC 0, KLayout DRC 0, LVS match, XOR 0, antenna 0, setup/hold 0 at all three tt corners); details in `docs/design_overlapped.md` sections 7–8.

### 9.2 PPA beside the base design

Typical corner `nom_tt_025C_1v80`. Cycles are the **batch total** of the reference workload (N=64/K=3, then N=64/K=16, `tests/public/p6`), from RTL simulation, identical in GLS.

| Quantity | Base [c2chain_e] | Overlapped [ovl_full] | Change |
|---|---|---|---|
| `CLOCK_PERIOD` | 25 ns | 27 ns | |
| Worst setup slack | +5.429 ns | +1.708 ns | |
| **Clock period** | **19.571 ns** (51.1 MHz) | **25.292 ns** (39.5 MHz) | +29.2 % |
| **Batch cycles** | **13,291** (1,924 + 11,367, one job at a time) | **11,487** (job 1: 1,776, job 2: 10,314, 603 overlapped) | −13.6 % |
| **Time** | **0.260 ms** | **0.2905 ms** | +11.7 % |
| Std-cell area | 0.7044 mm² | 0.7474 mm² | |
| Macro area | 1.0474 mm² (6 KB) | 1.2381 mm² (7 KB) | |
| **Area** | **1.752 mm²** | **1.986 mm²** | +13.4 % |
| **Power** | **28.58 mW** (internal 23.11, switching 5.41, leakage 0.06) | **29.08 mW** (internal 23.58, switching 5.42, leakage 0.07) | +1.7 % |
| **Energy** | **7.43 µJ** | **8.45 µJ** | +13.7 % |
| Sequential cells | 6,009 | 6,069 | |

**Critical path (overlapped):** controller register `step_column_tile` → combinational logic → output port `in_ready`. The arrival is 19.64 ns, plus the 5.4 ns output delay of the generic SDC. The next path, register → SRAM `g_img[3]` input, has a slack of 4.71 ns.

**Comparison:** the overlapped version needs 13.6 % fewer cycles (overlapped jobs and the cm tile on top of the two chains), but its clock period is 29 % longer and it uses a 7th KB of SRAM. Against the current base run it is 12 % slower and uses 13 % more area and 14 % more energy. Against the first team design (`team_bb2`: 0.408 ms, 1.662 mm², 13.56 µJ) it was 1.40x faster with 38 % less energy.

**Verification (overlapped):** 6 of 6 public tests pass in RTL (kit command, `-c rtl/files_overlapped.f`, Icarus 12.0) and in gate-level simulation of `final_overlapped/nl/conv_accel.nl.v`, with identical cycle counts; see `docs/design_overlapped.md` section 10.

---
