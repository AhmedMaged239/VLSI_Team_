# conv_accel: design document

CMPG307 VLSI course project, Fall 2026. Convolution accelerator built around an 8x8 systolic array, from RTL to GDS in sky130A.

The submitted design is **p5n** (RTL version v5i): the two-chain architecture of sections 2.1–2.7, made faster by pipelining and register copies (2.9) and made low-power by 85 clock gates (2.8). It is the RTL in `rtl/` (`rtl/files.f`), the configuration `config/config.json` and the run in `final/`.

---

## 1. Overview

| Item | Value |
|---|---|
| Function | 2-D convolution of an N x N 8-bit image with a K x K 8-bit kernel, `out = min(round(acc·M / 2^s), 255)` |
| Legal range | N 16–64, K 2–16 (K ≤ N), M 1–255, s 0–31 |
| Compute core | 8 x 8 = 64 identical PEs, output-stationary systolic array, one MAC per PE per cycle, neighbour-only links, **two pixel chains** |
| Interfaces | 32-bit valid/ready input and output streams (4 pixels per word); `start`/`ready`/`done`; configuration sampled on accept |
| Memory | 5 PDK SRAM macros, **6 KB of the 8 KB limit** |
| Clocking | one clock `clk`, **85 integrated clock gates** (`sky130_fd_sc_hd__dlclkp_1`), one clock domain |
| Process / flow | sky130A, `sky130_fd_sc_hd`, LibreLane 3.0.14, typical corner |
| Clock | `CLOCK_PERIOD` 12.5 ns (LibreLane's own SDC); effective **10.486 ns** (setup slack +2.014 ns) |
| Reference workload | **13,296 cycles** (N=64/K=3: 1,926; N=64/K=16: 11,370) |
| PPA (submitted run) | time **0.1394 ms**, area **1.812 mm²**, power **25.92 mW**, energy **3.61 µJ** (section 7) |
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

**Against the first team design (run `team_bb2`: 20,767 cycles, 19.645 ns, 13.56 µJ):** the architecture changes of section 2.7 cut the cycles by 36 % (run `c2chain_e`: 13,291 cycles at 25 ns, 7.43 µJ). p5n keeps that architecture and its cycle count (+5 cycles) but cuts the clock period from 19.571 ns to 10.486 ns (−46 %) and the energy from 7.43 µJ to 3.61 µJ (−51 %).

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
| N=64, K=3 | 62 | 8 x 8 = 64 | 3 x 6 = 18 | 1,152 | 1,926 (input-stream bound: the 4,096 pixels arrive at 4 per cycle) |
| N=64, K=16 | 49 | 6 x 7 = 42 normal + 1 packed (C2) | 16 x 16 = 256 (packed ≈ 368) | ≈ 11,120 | 11,370 |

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
| Clock gate | `rtl/ca_icg.v` (`ca_icg`) | Integrated clock gate: the sky130 cell `sky130_fd_sc_hd__dlclkp_1` for synthesis, the same latch + AND in simulation. 85 instances (section 2.8). |

### 2.7 PPA changes against the first team design

| Change | Idea | Why it is safe | Effect |
|---|---|---|---|
| **C1** per-kernel-row interlock | A stream starts when the image rows **it** needs are stored (`> min(R0+i+7, N−1)`), not when all rows of the tile are (`> min(R0+K+6, N−1)`) | each stream still waits for every row it reads | the first tiles of a job start while the image is still arriving |
| **C2** packed last band | When No mod 8 = 1 (No > 1), the last band is one output row. It is computed by **one** tile: lane r reads columns +8r of the same image row, so array row r produces output columns 8r .. 8r+7 | lanes r and r+4 then read the same bank in the same cycle, so packed streams never overlap other streams' reads (first: `quiet == 7`; later: gap ≥ K+7) | N=64/K=16 (No = 49): the last band takes 1 tile instead of 7 |
| **C3** short last-column tiles | In the last tile of a band only c = ((No−1) mod 8) + 1 columns are real, so a stream needs positions 0 .. max(K−1+(No−1) mod 8, 7) only | a short stream reads in a subset of a full stream's cycles, so I7 still holds | fewer positions for the last-column tiles |
| **Two pixel chains** | Kernel rows alternate chains A/B; a new stream every P cycles instead of every K+7 (section 2.1) | same per-stream timing as one chain; I1/I2/I4/I7 keep the weight lane, the slots, the drain and the banks consistent | K=16: 256 instead of 368 cycles per tile; +9 flip-flops per PE (pixel B 8 + chain 1) |
| **Log-depth port allocation** | The loader's per-bank choice of the lowest and second-lowest of 16 requesting lanes is done with one-hot "no lower lane requests" terms (an OR tree, depth ≈ log₂16), instead of a serial counting loop (depth 16) | exactly the same function: the same lane gets each port in every case (identical cycle counts in RTL and GLS) | the `in_ready` path (via `p0_busy`) went from −0.192 ns to +5.429 ns slack |

Cycles of the reference workload: 20,767 (first design) → 17,588 (C1+C2+C3) → 13,291 (+ two chains) → **13,296** (p5n: + the loader pipeline stages of 2.9). The full run history is in section 7.

### 2.8 Clock gating (power)

**Idea:** a register that does not take a new value in a cycle does not need that clock edge. The base design gave every flip-flop every edge and kept old values with hold muxes. p5n gives each group of registers its own gated copy of `clk`, so a sleeping group, its clock wires and its hold logic do not switch.

**The gate** (`rtl/ca_icg.v`) is the sky130 integrated clock-gating cell `sky130_fd_sc_hd__dlclkp_1`: a latch that is open while `clk` is low, followed by an AND gate, `gclk = clk & en_l`. The latch holds the enable through the high phase, so the output is a whole clock pulse or nothing (no glitch). In simulation the same latch + AND is modelled in Verilog (`ifndef SYNTHESIS`).

**Why it stays one clock domain:** every gated clock is `clk` with some edges removed; no new edge and no new period is made. Each enable is the hold-mux condition of the base design, made by ordinary `clk` registers, so the cycle behaviour is the same as before. The tools treat each enable as a normal timing path (clock-gating setup/hold check), and CTS builds one tree through the gates (skew 2.09 ns).

| Block | Gates | Each group is clocked only when … |
|---|---|---|
| Array (`ca_array.v`) | 32 = 8 rows x 4 | `ctl`: a weight enters the row (weight, first, last, chain, psel); `pix`: the loader's 63-cycle pixel window (`pixels_active`); `acc`: the row does a MAC (`valid`); `res`: a sum finishes or results shift down. The 8 PEs of a row hold the same control bits, so one set of gates serves the row. |
| Loader (`ca_loader.v`) | 27 | the pipeline (1): a step is in it, or in the 63-cycle window; SRAM capture registers (8): that port was read in the cycle before; lane words (16): a new word arrives; weight path (2): a new weight word arrives |
| Output stage + quantisers | 15 = 3 + 4 x 3 | hold register and the two position stages: a value moves; each quantiser: its settings copy (once per job), stage 1, stage 2 |
| SRAM ports (`conv_accel.v`) | 10 = 4 x 2 + 2 | the port reads or writes in that cycle (an SRAM macro uses energy at every clock edge) |
| Controller | 1 | the job settings: only at `job_accept` |
| **Total** | **85** | input side and output side stay on `clk` |

Effect: at 12.5 ns the power estimate is 25.92 mW, below the ungated base design at 25 ns (28.58 mW), so the energy per workload falls with the period. Cost: larger clock skew (0.80 → 2.09 ns) and many hold buffers (0 → 498).

### 2.9 Pipelining and register copies (speed)

| Change | Block | What it does | Cost |
|---|---|---|---|
| Two register stages D1, D2 (+ D3 for the lane bookkeeping) | loader | "choose the lanes" and "make the SRAM requests" get their own cycle; the old slowest path of the chip is cut into three | +2 cycles per job; more flip-flops |
| SRAM capture registers ("idea B") | loader | SRAM data appears after the falling edge, so the old path had half a cycle; the raw word is now registered next to the macro and the byte selection gets a full cycle | +1 cycle per job; 8 ports x 32 bits = 256 flip-flops |
| `psel` register | PE | the chain A/B pixel choice is made one cycle early, in its own 8-bit register; the multiplier reads it directly. A simulation-only check compares it with the old mux every cycle | +8 flip-flops per PE (512) |
| Control-bit copies (`(* keep *)`) | PE | each PE keeps its own `valid`, `first`, `last`, `chain` and `weight` copy; Yosys would merge the 8 equal registers of a row into one that drives the whole row (≈1.3–1.7 ns) | 760 flip-flops instead of 95 |
| Local `M`, `s`, rounding constant (`(* keep *)`) | quantiser | each quantiser loads its own copy once per job; no shared long wire (≈1.7 ns) and no 2^(s−1) decode in the data path | 4 x 45 flip-flops |
| `hold_v` copies | output stage | one select bit per quantiser lane instead of one bit with ≈100 loads | +3 flip-flops |
| Next-stream shape one cycle early (`n_*`, `n_valid`) | controller | the adds and compares that decide the next stream leave the issue path; streams are ≥ 6 cycles apart, so there is time | rarely a 1-cycle wait |
| Four byte positions in parallel | input side | the byte-to-bank position of the 4 pixels of a word is computed side by side from registered values (e.g. N − 1), not as a chain of 4 | more logic, +7 flip-flops |

All copies have the same input, clock and reset as their twins, so they are equal in every cycle. Checked in the netlist: all PE and quantiser copies survive; `hold_vq[2]` is shared with `hold_v` (still one flip-flop per lane); the 8 `row_pix_en` copies were merged into one, which only drives 8 clock-gate enables and is far from critical.

Together these changes cost 5 cycles on the reference workload (13,291 → 13,296, +0.04 %) and allow an 11.0 ns clock.

---

## 3. Flip-flop count per block

Source: the synthesis report of the submitted run (`06-yosys-synthesis/reports/stat.rpt`): **8,163 flip-flops** (1,455 `dfrtp_1` + 22 `dfstp_2` + 6,686 `dfxtp_1`) and **85 clock gates** (`dlclkp_1`). Synthesis flattens the design, so the per-block split below counts the flip-flops of the synthesised netlist by the hierarchical name of their output (472 flip-flops named after a top-level wire are counted in the block that drives that wire). The flow removes constant and unused bits, so the counts are a little lower than the RTL counts.

| Block | Instances | RTL FF per instance | Synthesis FF total | What it stores |
|---|---|---|---|---|
| `ca_pe` + array | 64 | 84 | **5,250** | weight 8 + valid/first/last/chain 4 + psel 8 + pixel A 8 + pixel B 8 + acc 24 + result 24; array: drain active 1 + pulse counter 4, `row_pix_en`. Unused bits removed: column-0 pixel outputs, row-7 chain bit |
| `ca_loader` | 1 | | 1,819 | step delay chain (7 x 44 bits), D1/D2/D3 lane decisions and SRAM requests, 8 SRAM capture registers (8 x 32), 16 lanes (32-bit word + control), weight path, pixel window counter |
| `ca_output_stage` | 1 | | 182 | tile walk, hold register for columns 4–7 and `hold_vq` copies, 2-stage position tags, AUX write register |
| `ca_quant` | 4 | 85 | 309 | local M 8 + s 5 + rounding constant 32 (top bit always 0), product 32, result 8 |
| `ca_controller` | 1 | | 253 | FSM + done, job settings and derived values, scheduler, two stream slots, next-stream shape (`n_*`), registered step, `band_ready` |
| `ca_input_side` | 1 | | 219 | kernel count, image position, N − 1, assembly register, 2-entry write queue, AUX write register, `rows_done`, `kernel_done` |
| `ca_output_side` | 1 | | 131 | read position and flags, `band_free`, 64-bit aligner + count, output register, word count |
| **Total** | | | **8,163** | 64 % of it is the PE array |

Against the base design (run `c2chain_e`, 6,009): +2,154 flip-flops. Array +1,049 (`psel` 512, and the PE control copies that the base netlist had merged), loader +889 (D1–D3 stages and capture registers), quantisers +149 (local copies), other blocks +67. Most of them sit behind clock gates.

---

## 4. Macros and capacity

5 macros, **6 KB in total** (limit 8 KB): 4 x `sky130_sram_1kbyte_1rw1r_32x256_8` + 1 x `sky130_sram_2kbyte_1rw1r_32x512_8`. Macro area 1.047 mm².
- Simulation uses each macro's own Verilog model from the PDK.
- Power pins are connected by the flow (`PDN_MACRO_CONNECTIONS`).
- Each macro port is clocked through its own clock gate (section 2.8).
- Placement (µm): `g_img[0..2]` at (100,220), (680,220), (1260,220); `g_img[3]` at (900,1232); `u_aux` at (100,1213); all orientation N. Halos 50 µm (H) / 60 µm (V). The bottom row sits at y = 220 (base: 70) to leave routing room below it.

### Flow configuration (`config/config.json`)

Every path is relative (`dir::` = `config/`, `pdk_dir::` = the PDK). No custom SDC is used: no `PNR_SDC_FILE` or `SIGNOFF_SDC_FILE`, and none of the SDC-related settings is changed (course FAQ). Settings that differ from the base run `c2chain_e`:

| Setting | Base | p5n | Why |
|---|---|---|---|
| `CLOCK_PERIOD` | 25 ns | 12.5 ns | the layout was built at 11.0 ns (setup +0.50 ns, worst corner) and signed off at 12.5 ns with the same layout: LibreLane's SDC sets the input delay to 20 % of the period, and 12.5 ns (2.5 ns input delay) removes the 24 input-pin hold violations of the 11.0 ns sign-off (worst −0.25 ns). The graded period is 12.5 − 2.014 = 10.486 ns |
| `PL_RESIZER_HOLD_SLACK_MARGIN` / `GRT_RESIZER_HOLD_SLACK_MARGIN` | 0.15 / 0.10 ns | 0.3 / 0.4 ns | hold margin for the larger clock skew of the gated clocks |
| `EXTRA_EXCLUDED_CELLS` | delay cells excluded | `dlygate4sd*` allowed | one delay cell fixes a hold path that would need several buffers |
| `SYNTH_EXCLUDED_CELL_FILE` | default | `sram_reg_v4_no_synth.cells` (default list + size-1 logic cells) | synthesis starts from stronger gates |
| `PL_TARGET_DENSITY_PCT` | 45 | 50 | shorter wires |
| `DESIGN_REPAIR_MAX_WIRE_LENGTH`, `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH` | 400 µm | 600 µm | fewer repair buffers |
| `CTS_SINK_CLUSTERING_SIZE` / `MAX_DIAMETER` | default | 30 / 80 µm | a cleaner clock tree with 85 gated clocks |
| `RUN_ANTENNA_REPAIR` | true | false | the global-routing antenna repair crashed on this design (GRT-0183); the detailed-routing repair (`DRT_ANTENNA_REPAIR_ITERS` 10) still runs and the antenna check is 0 |

Unchanged: die 2000 x 1800 µm, halos, `GRT_ALLOW_CONGESTION`, the three `tt_025C_1v80` corners, all sign-off checks, the SRAM entries and `config/lib/`.

---

## 5. Flow checks and waivers

All checks run: Magic DRC, KLayout DRC, LVS, antenna, XOR.

| Check | Result (submitted run) |
|---|---|
| Magic DRC | 0 (with the SRAM black-box waiver below) |
| KLayout DRC (full GDS, SRAMs included) | 0 |
| LVS | 0 errors, 0 net / device / pin differences |
| XOR (Magic vs KLayout GDS) | 0 |
| Antenna | 0 violating nets, 0 violating pins (4,104 diodes inserted by the flow) |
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

**Open (not a named check):** max slew / cap / fanout reports of 6,453 / 130 / 152 at the max corner (4,704 / 121 / 152 at nom), mostly long nets allowed by the 600 µm repair length, the SRAM `dout` pins (vendor `max_capacitance` 0.0276 pF) and antenna diodes counted as fanout. Timing is computed with these slews and passes.

**Antenna repair setting:** `RUN_ANTENNA_REPAIR` (global-routing diode repair) is off because it crashed on this design (GRT-0183). This is not a waiver: the antenna check runs and reports 0.

---

## 6. `.lib` side effect

The shipped SRAM `.lib` files give `addr0`, `addr1` and `wmask0` a max_transition of **0.04 ns**, which no sky130 cell can drive (flow error RSZ-0090). As the handout requires, copies in `config/lib/` set those three values to **0.5 ns** (the library default, as in OpenRAM PR #306); `scripts/flow/fix_sram_lib.sh` makes them. **Side effect:** the macro timing tables still stop at 0.04 ns input transition (`index_1 = 0.00125, 0.005, 0.04`), so for the slower real edges STA **extrapolates** the macro's setup and delay values beyond the characterised range. Macro timing and power come from the vendor's estimates, the same for every team.

---

---

## 7. PPA of the submitted run

Typical corner `nom_tt_025C_1v80`, read from `final/metrics.json`; cycles from simulation of the reference workload (`tests/public/p6`), identical in RTL and gate-level simulation.

| Quantity | Formula | Value |
|---|---|---|
| `CLOCK_PERIOD` | config | 12.5 ns |
| Worst setup slack | `timing__setup__ws__corner:nom_tt_025C_1v80` | +2.014 ns |
| **Clock period** | 12.5 − 2.014 | **10.486 ns** (95.4 MHz) |
| Cycles | N=64/K=3 + N=64/K=16 | 1,926 + 11,370 = **13,296** |
| **Time** | cycles x period | **0.1394 ms** (139.39 µs) |
| Std-cell area | `design__instance__area__stdcell` | 0.7647 mm² (97,091 cells, 8,163 sequential, 85 clock gates) |
| Macro area | `design__instance__area__macros` | 1.0474 mm² |
| **Area** | sum | **1.812 mm²** |
| Power | `power__total` | **25.92 mW** (internal 16.79, switching 9.08, leakage 0.06) |
| **Energy** | power x time | **3.61 µJ** |
| Setup slack, max corner | | +1.707 ns |
| Hold slack | worst corner | +0.048 ns |
| Clock skew (setup, nom corner) | | 2.09 ns |
| Hold buffers | | 498 |
| Utilisation | `design__instance__utilization` | 51.3 % (die 2000 x 1800 µm) |

**Critical path (nom):** an input-side register → the `in_ready` output port (output delay 2.5 ns = 20 % of the period), slack +2.014 ns. The worst register-to-register path has +2.268 ns.

**Why 12.5 ns:** the layout was placed and routed at 11.0 ns. Signed off at 11.0 ns, setup passed (+0.50 ns, max corner) but 24 paths from input pins (`in_data`, `cfg_image_size`, `cfg_kernel_size`) to their first register failed hold by up to −0.25 ns: after routing, the clock reaches those registers about 2 ns late, and the input delay of LibreLane's SDC (20 % of the period, 2.2 ns) is not enough. At 12.5 ns the input delay is 2.5 ns and every hold check passes, with no change to the layout. The graded period (period − setup slack) stays 10.486 ns.

**Power figure:** `power__total` is OpenSTA's vectorless estimate (default switching activity propagated through the logic), the number the handout grades. It is the same method for every run in the table below.

### PPA history

Runs that passed every check with LibreLane's own SDC (no `PNR_SDC_FILE` / `SIGNOFF_SDC_FILE`); cycles of the reference workload.

| Run | Change | Period (ns) | Cycles | Time (ms) | Area (mm²) | Power (mW) | Energy (µJ) |
|---|---|---|---|---|---|---|---|
| team_bb2 | first team design, 25 ns | 19.645 | 20,767 | 0.408 | 1.662 | 33.24 | 13.56 |
| c2chain_e | C1, C2, C3, two pixel chains, log-depth port allocation (section 2.7), 25 ns | 19.571 | 13,291 | 0.260 | 1.752 | 28.58 | 7.43 |
| **p5n (submitted)** | **v5i RTL (clock gates, register copies, `psel` register), LibreLane's own SDC; layout built at 11.0 ns, signed off at 12.5 ns** | **10.486** | **13,296** | **0.1394** | **1.812** | **25.92** | **3.61** |

---

## 8. Verification

- **RTL, kit testbench:** 126 of 126 tests pass (`scripts/check.py`): the 6 public tests, 114 custom tests (`tests/custom/c01`–`c114`) and 6 extended tests with resets in the middle of jobs (`tests/extra/e01`–`e06`, `tb/tb_conv_accel_ext.v`). No `ERROR` line from the simulation-only checks (loader bank ports, controller, `psel`).
- **Bank-conflict model:** `model/bank_conflict_sweep.py` counts the reads per bank per cycle for every N, K, tile shape and allowed gap: never more than 2.
- **Gate-level simulation** of the submitted netlist (`final/nl/conv_accel.nl.v`) with the grader's command (kit testbench, PDK cell models with `-DFUNCTIONAL -DUNIT_DELAY=#1`, PDK SRAM models): **6 of 6 public tests pass**, with the same cycle counts as the RTL (p6 = 1,926 + 11,370). Run with `sh tb/run_gls.sh`.
- **Sign-off reports** of the submitted run (timing summary, power per corner, Magic DRC, LVS, the gate-level results) are in `docs/signoff/`.
- **Earlier suites (first team design):** unit tests (`tb/unit/`), integration tests (`tb/integration/`), 150 system jobs + 16 top-level corner tests; see `docs/VERIFICATION_REPORT.md`. The unit testbenches of `ca_pe`, `ca_array`, `ca_loader` and `ca_controller` were written for the one-chain ports and are not updated.

---

## 9. Overlapped version (bonus)

The overlapped-jobs version is described in full in its own document, **`docs/design_overlapped.md`**: architecture, code, flip-flops, macros, flow configuration, run history, checks and waivers, PPA and verification. This section holds what the bonus rule asks of this document: the overlapped version's area, power and batch total cycles beside the base design's (9.2). The base design here is the submitted design p5i (sections 1–8).

Same top module `conv_accel`, same ports, same testbench, tests and `config/lib/`. Files with the `_overlapped` suffix:

| Item | Path |
|---|---|
| RTL file list | `rtl/files_overlapped.f`: the 9 files in `rtl/overlapped/` |
| Flow config | `config/config_overlapped.json` |
| Submitted run | `final_overlapped/` (run `ovl_full`, same file rules as `final/`) |

The overlapped RTL lives in `rtl/overlapped/` and not flat in `rtl/`, because the base config reads `dir::../rtl/*.v`. Its quantiser `rtl/overlapped/ca_quant.v` is the first team design's `ca_quant.v`, unchanged: run `ovl_full` was built from that file, and the base (v5i) `rtl/ca_quant.v` has clock gates and other ports. Compile: `iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS`.

### 9.1 What changes against the base design (summary)

| Feature | Base design p5n (sections 1–8) | Overlapped |
|---|---|---|
| Jobs in flight | one; `ready` only in IDLE | **two**: `ready` rises as soon as the input side has taken the previous job's last word; the next job's kernel and image load while the older job computes and sends |
| Pixel chains | two (A/B) | two (A/B) |
| Cycles per tile | K·P, P = even(max(K, ceil((K+7)/2))) | K·P, the same P |
| Tile kinds | normal, packed (C2), short (C3) | normal, packed, short, and **cm** (one transposed tile computes the single leftover column of all bands) |
| Memory | 4 x 1 KB image + 2 KB AUX, **6 KB** | 4 x 1 KB image + **2 KB AUX_OUT + 1 KB AUX_KERNEL**, **7 KB** of 8 KB |
| Clocking | 85 clock gates, pipelined loader, register copies, 11.0 ns | no clock gates, 27 ns |

Flow: one uninterrupted run `ovl_full`, all checks clean (Magic DRC 0, KLayout DRC 0, LVS match, XOR 0, antenna 0, setup/hold 0 at all three tt corners); details in `docs/design_overlapped.md` sections 7–8.

### 9.2 PPA beside the base design

Typical corner `nom_tt_025C_1v80`. Cycles are the **batch total** of the reference workload (N=64/K=3, then N=64/K=16, `tests/public/p6`), from RTL simulation, identical in GLS.

| Quantity | Base p5n (`final/`) | Overlapped (`final_overlapped/`, run `ovl_full`) | Change |
|---|---|---|---|
| `CLOCK_PERIOD` | 12.5 ns | 27 ns | |
| Worst setup slack | +2.014 ns | +1.708 ns | |
| **Clock period** | **10.486 ns** (95.4 MHz) | **25.292 ns** (39.5 MHz) | +141 % |
| **Batch cycles** | **13,296** (1,926 + 11,370, one job at a time) | **11,487** (job 1: 1,776, job 2: 10,314, 603 overlapped) | −13.6 % |
| **Time** | **0.1394 ms** | **0.2905 ms** | +108 % |
| Std-cell area | 0.7647 mm² | 0.7474 mm² | |
| Macro area | 1.0474 mm² (6 KB) | 1.2381 mm² (7 KB) | |
| **Area** | **1.812 mm²** | **1.986 mm²** | +9.6 % |
| **Power** | **25.92 mW** (internal 16.79, switching 9.08, leakage 0.06) | **29.08 mW** (internal 23.58, switching 5.42, leakage 0.07) | +12 % |
| **Energy** | **3.61 µJ** | **8.45 µJ** | +134 % |
| Sequential cells | 8,163 | 6,069 | |

**Comparison:** overlapping two jobs saves 13.6 % of the cycles, but the overlapped version keeps the 25–27 ns timing of the first architecture, while p5n runs at 10.49 ns with clock gating. So the submitted base design is 2.1x faster and uses 43 % of the energy, with 9 % less area.

**Verification (overlapped):** 6 of 6 public tests pass in RTL (kit command, `-c rtl/files_overlapped.f`) and in gate-level simulation of `final_overlapped/nl/conv_accel.nl.v`, with identical cycle counts; see `docs/design_overlapped.md` section 10.

---

## 10. Who did what

Each member built the same blocks in both versions: the base design and the overlapped (bonus) version.

| Member | Work |
|---|---|
| Mohamed Amir Ahmed | The whole input path up to the PEs: input side, image SRAMs and the AUX SRAM; logic optimisation of these blocks |
| Anne Omer Ali | Loader and PE; logic optimisation of these blocks |
| Ahmed Maged Mohamed | Controller and top-level integration; flow configuration and its optimisation; verification (120 custom test cases) |
| Alaa Tarek Gaber | The whole output path: output stage, quantisers and output side |
