# conv_accel: design document

CMPG307 VLSI course project, Fall 2026. Convolution accelerator built around an 8x8 systolic array, from RTL to GDS in sky130A.

---

## 1. Overview

| Item | Value |
|---|---|
| Function | 2-D convolution of an N x N 8-bit image with a K x K 8-bit kernel, `out = min(round(acc·M / 2^s), 255)` |
| Legal range | N 16–64, K 2–16 (K ≤ N), M 1–255, s 0–31 |
| Compute core | 8 x 8 = 64 identical PEs, output-stationary systolic array, one MAC per PE per cycle, neighbour-only links |
| Interfaces | 32-bit valid/ready input and output streams (4 pixels per word); `start`/`ready`/`done`; configuration sampled on accept |
| Memory | 5 PDK SRAM macros, **6 KB of the 8 KB limit** |
| Process / flow | sky130A, `sky130_fd_sc_hd`, LibreLane 3.0.14, typical corner |
| Clock | `CLOCK_PERIOD` 25 ns; effective 19.645 ns **[run: team_bb2]** |
| Reference workload | 20,767 cycles (N=64/K=3: 2,257; N=64/K=16: 18,510) |
| Overlapped version (bonus) | 11,487 batch cycles, 0.2905 ms, 1.986 mm², 29.08 mW: see section 9 |

```
 in_data ──► ca_input_side ──► IMG0..3 (port 0 writes)       kernel ──► AUX (port 0 writes)
                                   │ port 1 (+ port 0 2nd read)            │ port 1
 ca_controller ──window steps──► ca_loader ◄───────────────────────────────┘ (weights)
                                   │ 8 skewed pixel lanes + 1 weight stream
                                ca_array (64 x ca_pe) ──rows of 8 sums──► ca_output_stage (4 x ca_quant)
                                                                              │ AUX port 0 (band halves A/B)
                                                                         ca_output_side ◄── AUX port 1
                                                                              │
                                                                   out_data / out_valid / out_ready
```

---

## 2. Architecture

### 2.1 Dataflow: output-stationary systolic array

Each PE keeps the running sum of **one output pixel** for a whole tile (`ca_pe.v`):
- weights enter row 0 and move **down** one row per cycle (the same weight reaches all 8 columns);
- pixels enter column 7 (lane r → array row r) and move **left** one column per cycle;
- each cycle with `valid`: `acc ← (first ? 0 : acc) + weight × pixel`;
- at `last`, the sum is parked in `result`, so the next tile can start immediately (`first` restarts `acc`, no clear cycle).

Every PE-to-PE link is a register. A value moves exactly one PE per cycle, and there is no broadcast inside the array.

**Why output-stationary:**
- The KxK sum of each output stays in its PE, so partial sums never travel through SRAM. A K=16 kernel (256 MACs per output) needs no extra memory traffic.
- The accumulator width is set once: 256 x 255 x 255 = 16,646,400 < 2^24, so `acc` is **24 bits**.
- Weights reach a whole array row at once, so one weight stream (8 bits per cycle) feeds 64 MACs.

### 2.2 Mapping and tiling

- The output (No x No, No = N−K+1) is cut into **8x8 tiles** at origins (R0, C0): C0 = 0, 8, 16, … then the next R0. PE(r,c) computes output (R0+r, C0+c).
- Inside a tile, for each kernel row i = 0..K−1, the controller issues **K+7 window steps**, one per cycle: K steps carry weights W[i][0..K−1], and 7 more let the skewed lanes finish. PE(r,c) meets W[i][u] with pixel I[R0+r+i][C0+c+u].
- **Cycles per tile = K·(K+7).** Gaps are inserted only between tiles, when an interlock is not met (section 2.5), so the systolic alignment never breaks.
- Edge tiles compute outputs beyond No; those results are discarded by the output stage's write mask.

| Job | No | Tiles | Cycles/tile | Tile cycles | Measured job cycles |
|---|---|---|---|---|---|
| N=64, K=3 | 62 | 8 x 8 = 64 | 30 | 1,920 | 2,257 |
| N=64, K=16 | 49 | 7 x 7 = 49 | 368 | 18,032 | 18,510 |

### 2.3 Large kernels

There is no special mode. Any K from 2 to 16 uses the same schedule: the kernel row loop runs K times, and each PE accumulates all K² products in place (24-bit `acc`). The weight index runs 0..K²−1 per tile, so a new AUX word is fetched every 4 weights. A K=16 kernel (256 weights, 64 words) fits in AUX words 0..63.

### 2.4 Memory

| Macro (instance) | Size | Content | Port use |
|---|---|---|---|
| `sky130_sram_1kbyte_1rw1r_32x256_8` x4 (`g_img[0..3].u_img`) | 4 x 1 KB | image | port 0: input-side writes (or the loader's second read of the same bank); port 1: loader reads |
| `sky130_sram_2kbyte_1rw1r_32x512_8` (`u_aux`) | 2 KB | kernel words 0–63; output band half A 64–191, half B 192–319 | port 0: kernel writes, then output-stage writes (never at the same time); port 1: weight reads (priority) and output-side reads |
| **Total** | **6 KB of 8 KB** | | |

**Image layout (row-aligned, swizzled).** Pixel (y, x) is stored in bank `(y + (y>>2)) & 3`, word `(y>>2)·16 + (x>>2)`, byte `x & 3`.
- Every image row starts on a new 32-bit word, so a lane needs one SRAM read per 4 pixels.
- The swizzle puts rows y and y+4 in different banks. Then at most 2 of the 8 lanes need the same bank in one cycle, served by the bank's 2 ports. This was checked for every N, K and tile gap against the Python model and by a simulation-only assertion.
- An N=64 image fills exactly 4 KB (64 rows x 16 words).

**Output bands (ping-pong).** One band = the 8 output rows of one tile row (R0). Half A holds bands 0, 2, 4, …; half B holds bands 1, 3, 5, …. Word = 64 + 128·half + 16·(row & 7) + word-in-row. The array fills one half while the output side streams the other. A band's first tile waits only if its half has not been read out yet.

**Registers hold only the working set:** operands in flight, PE accumulators/results, pipeline and control registers (section 3). There are no flip-flop buffers for bulk data.

### 2.5 Controller (`ca_controller.v`)

- **Job FSM:** RESET → IDLE → RUN → DONE → IDLE. `ready` = 1 only in IDLE (base design). On `start && ready`, N, K, M and s are latched and No, ceil(K²/4) and ceil(No²/4) are precomputed.
- **Tile scheduler:** issues one registered window step per cycle (row, col, uses_weight, weight_index, first, last) to the loader.
- **Interlocks,** checked before a tile starts:
  - (a) rows: `image_rows_stored > min(R0+K+6, N−1)` and `kernel_stored`;
  - (b) ping-pong: the first tile of a band needs its AUX half free.
- **Job end:** `done` pulses one cycle after the output side reports the last word transferred.

### 2.6 Blocks

| Block | File | Function |
|---|---|---|
| Input side | `rtl/input_side.v` (`ca_input_side`) | Takes the stream (kernel words, then image words). Kernel → AUX unchanged. Image pixels are re-aligned with a 32-bit assembly register into row-aligned masked writes; a 2-entry write queue absorbs the cycles when the loader owns port 0 or a word produces two writes. `in_ready` holds the stream while the queue cannot drain. Counts `rows_done`. N=64 never stalls. |
| Loader | `rtl/ca_loader.v` | A 7-stage delay chain of window steps creates the skew: lane r uses the step r cycles old; the weight path uses stage 7. Per lane: SRAM read every 4 pixels, byte select, 0 outside the image. Bank-port allocation: lowest lane → port 1, next → port 0 (`p0_busy` to the input side). Weight fetcher reads AUX every 4 weights. |
| Array | `rtl/ca_array.v`, `rtl/ca_pe.v` | 64 PEs. **Downward drain:** finished sums hold, then shift down 7 times (every 2 cycles); exit k = array row 7−k on `result_row`. Shifts only reach rows that still hold old sums, so tiles may start ≥ 15 cycles apart (K=2 gives 18). |
| Output stage | `rtl/ca_output_stage.v`, `rtl/ca_quant.v` | Each exit row: columns 0–3 then 4–7 through 4 two-stage quantisers, `min((acc·M + 2^(s−1)) >> s, 255)`. Two masked 32-bit AUX writes per row; tracks the tile walk itself (no tags in the array); `band_done` after the last write of a band. |
| Output side | `rtl/ca_output_side.v` | Reads finished bands row by row (one AUX read per cycle when port 1 is free). An 8-byte aligner joins rows back to back into row-major output words (last word zero-padded). Respects `out_ready` stalls; `band_free` releases a half; `all_sent` ends the job. |

---

## 3. Flip-flop count per block

Source: hierarchical Yosys synthesis of `rtl/` (`synth -top conv_accel`, no flattening, SRAMs as black boxes). Flow synthesis flattens and optimises further: **[run: team_bb2]** has **4,961** sequential cells, after constant and unused bits are removed.

| Block | Instances | FF per instance | FF total | What it stores |
|---|---|---|---|---|
| `ca_pe` | 64 | 67 | **4,288** | weight 8 + valid/first/last 3 + pixel 8 + acc 24 + result 24 |
| `ca_array` (own logic) | 1 | 5 | 5 | drain controller: active 1 + pulse counter 4 |
| `ca_loader` | 1 | 517 | 517 | step delay chain (7 x 26 bits), 8 lanes (32-bit word + control), weight word + control |
| `ca_input_side` | 1 | 212 | 212 | kernel count 7, image position 14 + done 1, assembly register 47, write queue 2 x 47 + 2, AUX write register 39, `rows_done` 7, `kernel_done` 1 |
| `ca_controller` | 1 | 127 | 127 | FSM + done 3, job settings and derived values ≈ 61, scheduler ≈ 38, registered window step 26 |
| `ca_output_stage` (own) | 1 | 147 | 147 | tile walk, hold register for columns 4–7, 2-stage pipeline tags |
| `ca_quant` | 4 | 40 | 160 | product stage 32 + result 8 |
| `ca_output_side` | 1 | 131 | 131 | read position 11 + flags 6, band_free 2, aligner 64 + count 5, output register 33, word count 10 |
| **Total** | | | **5,587** | 77 % of it is the PE array |

---

## 4. Macros and capacity

5 macros, **6 KB in total** (limit 8 KB): 4 x `sky130_sram_1kbyte_1rw1r_32x256_8` + 1 x `sky130_sram_2kbyte_1rw1r_32x512_8`. Macro area 1.047 mm² **[run: team_bb2]**.
- Simulation uses each macro's own Verilog model from the PDK.
- Power pins are connected by the flow (`PDN_MACRO_CONNECTIONS`).
- Placement (µm): `g_img[0..2]` at (100,70), (680,70), (1260,70); `g_img[3]` at (900,1232); `u_aux` at (100,1213); all orientation N. Halos 50 µm (H) / 60 µm (V).

---

## 5. Flow checks and waivers

All checks run: Magic DRC, KLayout DRC, LVS, antenna, XOR.

| Check | Result [run: team_bb2] |
|---|---|
| Magic DRC | 0 (with the SRAM black-box waiver below) |
| KLayout DRC (full GDS, SRAMs included) | 0 |
| LVS | 0 errors, 0 unmatched nets/pins |
| XOR (Magic vs KLayout GDS) | 0 |
| Antenna | 0 violating nets |
| Routing DRC | 0 |
| Setup / hold violations (nom tt) | 0 / 0 |

### Waiver W1: Magic DRC inside the vendor SRAM macros

- **What is waived:** Magic DRC checks of the **internal layout** of the 5 PDK SRAM macros. Magic checks the SRAMs through the PDK's abstract views (`MAGIC_DRC_USE_GDS: true` with `MAGIC_DRC_MAGLEFS` = the `sky130_sram_macros/maglef/*.mag` files). Everything else, all of our logic and routing, is checked on the real GDS.
- **Reason:** the macros are unchanged, pre-characterised vendor (OpenRAM) blocks. Their compact bit-cell layout breaks rules of Magic's standard sky130 deck that the foundry SRAM rules allow. We cannot change these cells.
- **Evidence** (same layout, 80,723 standard cells, run `team_bb` / `team_nobb`):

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

**Open (not a named check):** max slew / cap / fanout reports of 1,893 / 231 / 171 **[run: team_bb2]**, mostly the SRAM `dout` pins (vendor `max_capacitance` 0.0276 pF), long buffered nets and antenna diodes counted as fanout.

---

## 6. `.lib` side effect

The shipped SRAM `.lib` files give `addr0`, `addr1` and `wmask0` a max_transition of **0.04 ns**, which no sky130 cell can drive (flow error RSZ-0090). As the handout requires, copies in `config/lib/` set those three values to **0.5 ns** (the library default, as in OpenRAM PR #306); `scripts/flow/fix_sram_lib.sh` makes them. **Side effect:** the macro timing tables still stop at 0.04 ns input transition (`index_1 = 0.00125, 0.005, 0.04`), so for the slower real edges STA **extrapolates** the macro's setup and delay values beyond the characterised range. Macro timing and power come from the vendor's estimates, the same for every team.

---

## 7. PPA of the current run

**[run: team_bb2]**, typical corner `nom_tt_025C_1v80`; cycles from RTL simulation of the reference workload.

| Quantity | Formula | Value |
|---|---|---|
| `CLOCK_PERIOD` | config | 25 ns |
| Worst setup slack | `timing__setup__ws__corner:nom_tt_025C_1v80` | +5.355 ns |
| **Clock period** | 25 − 5.355 | **19.645 ns** (50.9 MHz) |
| Cycles | N=64/K=3 + N=64/K=16 | 2,257 + 18,510 = **20,767** |
| **Time** | cycles x period | **0.408 ms** |
| Std-cell area | `design__instance__area__stdcell` | 0.6145 mm² (81,392 cells) |
| Macro area | `design__instance__area__macros` | 1.0474 mm² |
| **Area** | sum | **1.662 mm²** |
| Power | `power__total` | **33.24 mW** (internal 23.10, switching 10.08, leakage 0.06) |
| **Energy** | power x time | **13.56 µJ** |
| Hold slack | nom tt | +0.121 ns |

**Critical path:** `latched_image_size_N` register → combinational logic → output port `in_ready` (arrival 14.4 ns + 5 ns output delay from the generic SDC). Next: SRAM `g_img` read (falling-edge launch) → loader registers, slack 6.6 ns.

### PPA history (update after every candidate run)

| Run | Change | Period (ns) | Cycles | Time (ms) | Area (mm²) | Power (mW) | Energy (µJ) | Checks |
|---|---|---|---|---|---|---|---|---|
| team_bb | first team flow; wire length 600 | 19.796 | 20,767 | 0.411 | 1.657 | 33.09 | 13.60 | antenna 2 |
| **team_bb2** | max wire length 400 + antenna repair | **19.645** | **20,767** | **0.408** | **1.662** | **33.24** | **13.56** | **all 0** |

---

## 8. Verification

- **Unit tests** for every block (`tb/unit/`) and **integration tests** (`tb/integration/`), all passing (`sh scripts/sim/run_all_tb.sh`).
- **Kit testbench:** 6 of 6 public tests pass on the RTL (`scripts/check.py`).
- **Generated suite:** 150 system jobs + 16 top-level corner tests (`scripts/sim/run_tb_conv_accel.sh`); see `docs/VERIFICATION_REPORT.md`.
- **Cycle trace:** `scripts/viz/` records one job from the RTL simulation and self-checks every pixel, weight, MAC, array exit, quantised write and output word against the data and the gold model (3,997 checks, 0 failures for N=16, K=3).
- **Gate-level simulation** of the submitted netlist (`final/nl/conv_accel.nl.v`, run `team_bb2`): **6 of 6 public tests pass**, with the kit testbench, the PDK cell models (functional, unit delay) and the PDK SRAM models. Cycle counts are identical to the RTL (p6 = 2,257 + 18,510). Run with `sh tb/run_gls.sh`; results in `tb/results/gls/check.txt`.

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
| Pixel chains | one | **two (A/B)**; consecutive kernel rows alternate chains, so the next row enters while the previous one is still travelling |
| Cycles per tile | K·(K+7) | K·P, P = max(K, ceil((K+7)/2)) rounded up to even (K=3: 18 instead of 30; K=16: 256 instead of 368) |
| Tile kinds | normal | normal, **pk** (last band is one output row: one tile computes the whole row), **short** (last tile of a band stops each stream after max(8, K+c−1) positions), **cm** (one transposed tile computes the single leftover column of all bands) |
| Memory | 4 × 1 KB image + 2 KB AUX, 6 KB | 4 × 1 KB image + **2 KB AUX_OUT + 1 KB AUX_KERNEL**, **7 KB** of 8 KB; every AUX port has one user (no arbitration) |
| Image bank | `(y + (y>>2)) & 3` | `(y + 2·(y>>2)) mod 4` (rows y, y+1, y+4 in different banks) |

Second pixel chain: **+9 flip-flops per PE, 576 in the array** (Yosys total 6,741 against 5,587). The PEs stay identical and neighbour-only. Flow: one uninterrupted run `ovl_full`, all checks clean (Magic DRC 0, KLayout DRC 0, LVS match, XOR 0, antenna 0, setup/hold 0 at all three tt corners); details in `docs/design_overlapped.md` sections 7–8.

### 9.2 PPA beside the base design

Typical corner `nom_tt_025C_1v80`. Cycles are the **batch total** of the reference workload (N=64/K=3, then N=64/K=16, `tests/public/p6`), from RTL simulation, identical in GLS.

| Quantity | Base [team_bb2] | Overlapped [ovl_full] | Change |
|---|---|---|---|
| `CLOCK_PERIOD` | 25 ns | 27 ns | |
| Worst setup slack | +5.355 ns | +1.708 ns | |
| **Clock period** | **19.645 ns** (50.9 MHz) | **25.292 ns** (39.5 MHz) | +28.7 % |
| **Batch cycles** | **20,767** (2,257 + 18,510, one job at a time) | **11,487** (job 1: 1,776, job 2: 10,314, 603 overlapped) | −44.7 % |
| **Time** | **0.408 ms** | **0.2905 ms** | **1.40x faster** |
| Std-cell area | 0.6145 mm² | 0.7474 mm² | |
| Macro area | 1.0474 mm² (6 KB) | 1.2381 mm² (7 KB) | |
| **Area** | **1.662 mm²** | **1.986 mm²** | +19.5 % |
| **Power** | **33.24 mW** | **29.08 mW** (internal 23.58, switching 5.42, leakage 0.07) | −12.5 % |
| **Energy** | **13.56 µJ** | **8.45 µJ** | **−37.7 %** |
| Sequential cells | 4,961 | 6,069 | |

**Critical path (overlapped):** controller register `step_column_tile` → combinational logic → output port `in_ready`. The arrival is 19.64 ns, plus the 5.4 ns output delay of the generic SDC. The next path, register → SRAM `g_img[3]` input, has a slack of 4.71 ns.

**Why the trade pays off:** fewer cycles (two chains + overlapped jobs + pk/short/cm tiles) outweigh the longer period. Power is lower mainly because the clock is slower (39.5 against 50.9 MHz), and the area grows by the AUX_KERNEL macro, the second chain and the larger loader and controller.

**Verification (overlapped):** 6 of 6 public tests pass in RTL (kit command, `-c rtl/files_overlapped.f`, Icarus 12.0) and in gate-level simulation of `final_overlapped/nl/conv_accel.nl.v`, with identical cycle counts; see `docs/design_overlapped.md` section 10.

---
