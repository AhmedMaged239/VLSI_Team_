# conv_accel, overlapped version (bonus): design document

CMPG307 VLSI course project, Fall 2026. The overlapped-jobs version of the convolution accelerator, from RTL to
GDS in sky130A. It sits beside the base design in the same repository and branch (Project FAQ, bonus rule):

| Item | Path |
|---|---|
| RTL | `rtl/overlapped/*.v` (9 files, with `rtl/overlapped/ca_quant.v`) |
| File list | `rtl/files_overlapped.f` |
| Flow configuration | `config/config_overlapped.json` (shared `config/lib/`) |
| Submitted run | `final_overlapped/` (run `ovl_full`) |
| Shared with the base design | `tb/tb_conv_accel.v`, `tests/`, `scripts/check.py`, `config/lib/`, `docs/design.md` (which holds the PPA of both versions side by side, section 9) |

This document describes the overlapped version on its own; the base design is described in `docs/design.md`.

> **Note (submission):** `rtl/overlapped/ca_quant.v` is byte-for-byte the `rtl/ca_quant.v` that run `ovl_full` was built from. It moved into `rtl/overlapped/` when the submitted base design (p5n, RTL v5i, with a clock-gated quantiser) took over `rtl/`. The PPA comparison with the submitted base design is in `docs/design.md` section 9.2; the table in section 9 below compares with the earlier base run `team_bb2`.

---

## 1. Overview

| Item | Value |
|---|---|
| Function | 2-D convolution of an N × N 8-bit image with a K × K 8-bit kernel, `out = min(round(acc·M / 2^s), 255)` |
| Legal range | N 16–64, K 2–16 (K ≤ N), M 1–255, s 0–31 |
| Top module | `conv_accel`, the same ports as the base design |
| Compute core | 8 × 8 = 64 identical PEs, output-stationary, one MAC per PE per cycle, neighbour-only links, **two pixel chains (A/B)** |
| Jobs | **two jobs in flight**: `ready` rises as soon as the input side has taken the previous job's last word |
| Interfaces | 32-bit valid/ready input and output streams (4 pixels per word); `start` / `ready` / `done`; N, K, M, s sampled on accept |
| Memory | 6 PDK SRAM macros, **7 KB of the 8 KB limit** (4 × 1 KB image, 2 KB AUX_OUT, 1 KB AUX_KERNEL) |
| Process / flow | sky130A, `sky130_fd_sc_hd`, LibreLane 3.0.14, judged at the typical corner `nom_tt_025C_1v80` |
| Clock | `CLOCK_PERIOD` **27 ns**; worst setup slack +1.708 ns → effective period **25.292 ns** (39.5 MHz) **[run: ovl_full]** |
| Reference workload (N=64/K=3, then N=64/K=16) | **11,487 cycles** batch (job 1: 1,776, job 2: 10,314, overlap 603) |
| Flow result | **all checks clean**: Magic DRC 0, KLayout DRC 0, LVS match, XOR 0, antenna 0, setup/hold 0 at every tt corner |
| Area / power | 1.986 mm² (std cells 0.747 + macros 1.238); 29.08 mW |

```
 in_data ──► ca_input_side ──► IMG0..3 (4 × 1 KB, port 0 writes)
                    └─ kernel words ──► AUX_KERNEL (1 KB) port 0
                                              │ port 1 (weights)
 ca_controller ──window steps──► ca_loader ◄──┘
   2 job slots                     │ 16 pixel lanes (chains A and B) + 1 weight stream
   tags in/sched/out               ▼
                         ca_array (64 × ca_pe) ──rows of 8 sums──► ca_output_stage (4 × ca_quant)
                                                                        │ port 0
                                                                   AUX_OUT (2 KB)
                                                                        │ port 1
                                          out_data / out_valid ◄── ca_output_side
```

**Notation.** N = image size, K = kernel size, No = N − K + 1 = output size. I[y][x] = image pixel, W[i][j] =
weight, O[y][x] = output pixel. PE(r, c) = array row r (0 = top), column c (0 = left). A *lane* is one array
row seen from the loader; lane r feeds PE(r, 7). c = No mod 8 = valid columns in the last tile of a band.

---

## 2. Architecture

### 2.1 Dataflow: output-stationary systolic array with two pixel chains

Each PE keeps the running sum of **one output pixel** for a whole tile (`ca_pe.v`):

- weights enter row 0 and move **down** one row per cycle (the same weight reaches all 8 columns);
- pixels enter column 7 (lane r → array row r) and move **left** one column per cycle, on **two chains**,
  A and B; a **chain bit** travels down with the weight and selects which pixel the PE multiplies;
- each cycle with `valid`: `acc ← (first ? 0 : acc) + weight × (chain ? pixel_B : pixel_A)`;
- at `last`, the sum is parked in `result`, so the next tile starts immediately; finished results then
  **drain downward** and leave the array through row 7.

Every PE-to-PE link is a register; a value moves exactly one PE per cycle and nothing is broadcast inside the
array. The accumulator is **24 bits**: 256 × 255 × 255 = 16,646,400 < 2^24.

**PE port rule (FAQ, updated 16 Dec).** Data enters only at edge PEs (pixels at column 7, weights at row 0),
every PE exchanges data only with its direct neighbours, one PE per cycle, and results leave only through
the edge row 7. No inner PE sends a result straight out of the array.

**Why two chains.** One kernel row of one tile is a *stream* of K + 7 pixel positions: column 0 is 7 hops from
the pixel entrance, so 7 extra positions are needed for every column to get its K pixels. With one chain the
next kernel row must wait for those 7 positions. With two chains, consecutive kernel rows alternate A, B, A, B,
so the next row enters while the previous one is still travelling. The next stream may start after **P**
cycles, where P ≥ K (one weight per cycle) and 2P ≥ K + 7 (the same chain is free two rows later):

P = max(K, ceil((K + 7)/2)), rounded up to an even number.

| K | 2–5 | 6–8 | 9–10 | 11–12 | 13–14 | 15–16 |
|---|---|---|---|---|---|---|
| P | 6 | 8 | 10 | 12 | 14 | 16 |

Tile time = K · P (at least 16 cycles; see the drain rule). A K = 16 tile takes 256 cycles: every cycle
carries a weight (base design: K·(K+7) = 368).

**Two chains and the course rules (FAQ / TA ruling).** The second chain is operand double buffering: the PEs
stay identical and neighbour-only. It costs **9 extra flip-flops per PE** (8-bit pixel B + 1 chain bit), **576
in the array**. The A/B choice is a 2:1 multiplexer in each PE, driven by the chain bit that travels with the
weight, so every weight meets the pixel of its own stream.

### 2.2 Tiling and tile kinds

The output (No × No) is cut into 8 × 8 tiles at origins (R0, C0), band by band (a band = 8 output rows).
Edge tiles compute outputs beyond No; the output stage's write mask drops them. Four tile kinds:

| Kind | When | PE(r, q) computes | Stream i (or j), lane r reads |
|---|---|---|---|
| **normal** | every tile not listed below | O[R0 + r][C0 + q] | row R0 + i + r, columns C0 + v |
| **pk** (packed row) | No mod 8 = 1: the last band is one output row | O[No − 1][8r + q] | row R0 + i, columns 8r + v |
| **short** | last tile of a band with c = 1…7, K ≥ 4, not pk, job without cm | as normal (only q < c is kept) | as normal, only v < L = max(8, K + c − 1) |
| **cm** (transposed column) | c = 1, at least 2 bands, and the plan finds it faster (2.4) | O[8r + q][No − 1] | column No − 1 + j, rows 8r + v; weights W[0…K−1][j] |

- **pk:** a normal tile would use 1 of its 8 PE rows. Instead PE row r takes columns 8r … 8r + 7 of the single
  last row, so one tile computes the whole row (N=64, K=16: 1 tile instead of 7).
- **short:** in the last tile of a band only columns 0 … c−1 are real outputs. Column q needs pixels q … q+K−1,
  so the stream stops after L = max(8, K + c − 1) positions instead of K + 7; the chain is free sooner and the
  streams follow each other at **P′** instead of P. For K ≤ 3 the tiles are already limited by the drain rule,
  so they stay normal.
- **cm:** when exactly one column is left over (c = 1), one transposed tile computes that column for **all
  bands at once** (64 rows) and replaces the last tile of every band. It runs at the end of band 0; the later
  bands skip their last tile. Only one leftover column is supported (one column store per job).

### 2.3 Streams and when a stream may start

A stream = one kernel row of one tile: K + 7 window positions v = 0 … K + 6 (short tile: L positions);
positions v < K carry weight W[i][v]. Two **stream slots** (chain A, chain B) hold the active streams; each
cycle the controller turns them into one registered **window step** for the loader (row and column per chain,
plus the weight bits valid / first / last / chain and the kernel index).

A stream starts (**issue**) only when all of these hold:

| Rule | Condition | Why |
|---|---|---|
| chain | its chain's slot is free (or in its last position) | a chain carries one stream at a time |
| gap | gap table below | one weight per cycle; at most 2 reads per image bank per cycle |
| rows | kernel stored, and the highest row it reads is stored: R0 + i + 7 (clipped to N − 1); a cm stream needs row N − 1 | data must be in SRAM before it is read; a stream starts on **its own** rows, not the whole tile's |
| half | the last stream of a band's first tile waits until that band's AUX_OUT half is free | that stream is the first to produce results |
| drain | the last stream of a tile starts ≥ 16 cycles after the previous tile's last stream | the downward drain takes 15 cycles |

**Gap table** (gap = cycles since the previous stream start, saturating at 31):

| Next stream | Allowed gap |
|---|---|
| first of a job, or first of a tile of another kind | ≥ K_previous + 14 (all reads of the previous stream finished) |
| cm tile | exactly S, or ≥ K + 14 (S = 14 for K ≤ 5, 15 for K 6–9, 21 for K 10–13, 22 for K 14–16) |
| short tile | ≥ P′, and (≡ P′ mod 4, or ≥ K + 14) |
| K = 3 | exactly 6 before kernel row 1, exactly 5 before rows 0 and 2, or ≥ 11 |
| any other K (normal, pk) | ≥ P, and (≡ P mod 4, or ≥ K + 14) |

P′ = K, except K = 4: 4 (c ≤ 5) else 6; K = 5: 5 (c ≤ 4) else 6; K = 6: 6; K + 1 for (K = 7, c = 7),
(K = 9, c ≥ 5), (K = 11, c = 7). These gaps keep every image bank at ≤ 2 reads per cycle. They were checked
exhaustively by script against the bank map (all N, K, tile kinds and kind switches), and the loader reports
any third read in simulation.

Streams of two jobs or of two tile kinds never overlap (gap ≥ K + 14), so K, the job tag and the tile kind are
single registers and do not travel with every step.

### 2.4 Column plan for c = 1 (cm or short tiles)

1. **Two cycles after accept:** with B = ceil(No/8) bands, short tiles cost B · Ts cycles (Ts = 16 for K ≤ 3,
   else K · P′); one cm tile costs K · S. `uses_column_tile` = 1 when c = 1, B ≥ 2 and cm is shorter.
2. **When band 0 reaches its last tile column:** cm needs the **whole image**. If it is not completely stored
   yet, the bit is cleared and the job continues with short tiles, so cm never makes the array wait for input.
   The output stage and output side read the bit only after this point, so all three blocks agree.

Reference workload: N=64, K=16 gives No = 49, c = 1, B = 7: cm 16 × 22 = 352 cycles against 7 × 16 × 16 =
1,792 cycles of short tiles, so it uses cm.

### 2.5 Overlapped jobs

- **Two settings slots** (N, K, M, s, No, ceil(No²/4), `uses_column_tile`) and three 1-bit **tags**:

| Tag | Job | Moves on |
|---|---|---|
| `in_tag` | whose words the input side takes | accept |
| `sched_tag` | whose streams the controller issues | issue of that job's last stream |
| `out_tag` | whose results the output side sends | `done` |

- `ready = boot && the other slot is free && the input side is idle`. The next job is accepted as soon as the
  previous job's last input word is taken and written; its kernel and image load while the older job still
  computes and sends results.
- `done` pulses one cycle after the output side reports the last word of the job at `out_tag`; that slot is freed.

**What keeps two jobs apart:**

| Hazard | Prevented by |
|---|---|
| the new image overwrites rows the old job still reads | `row_floor`: the lowest row the old job can still read, taken as the minimum over the last 16–32 cycles; the input side writes rows y, y+1 only when y + 1 < `row_floor` |
| the new kernel overwrites the old one | two kernel slots in AUX_KERNEL, chosen by tag |
| new column results overwrite the old job's | one column store per tag in AUX_OUT |
| the loader mixes two jobs' settings | streams of two jobs are ≥ K + 14 cycles apart, so the loader is empty when the tag changes |
| results land in a half not yet sent | ping-pong halves claimed per band, toggled across job boundaries |
| the output side mixes jobs | it serves jobs in order (`out_tag`) and restarts its counters per job |
| cm starts before the image is complete | step 2 of the column plan |

### 2.6 Memory

| Instance | Macro | Size | Content | Port 0 (RW) | Port 1 (R) |
|---|---|---|---|---|---|
| `g_img[0..3].u_img` | `sky130_sram_1kbyte_1rw1r_32x256_8` | 4 × 1 KB | image | input-side writes, or the loader's 2nd read of the bank (loader first; input side waits on `p0_busy`) | loader reads |
| `u_aux_kernel` | `sky130_sram_1kbyte_1rw1r_32x256_8` | 1 KB | kernels: tag 0 words 0–63, tag 1 words 64–127 (row-major, 4 weights per word); 128–255 unused | input-side kernel writes | loader weight reads |
| `u_aux_out` | `sky130_sram_2kbyte_1rw1r_32x512_8` | 2 KB | band half 0 words 0–127, half 1 words 128–255 (row r, word w at 128·half + 16r + w); column store tag 0 words 256–271, tag 1 272–287 (O[y][No−1] at word y/4, byte y mod 4); 288–511 unused | output-stage writes | output-side reads |
| **Total** | | **7 KB of 8 KB** | | | |

**Every AUX port has exactly one user**, so no AUX access ever waits for another block (no arbitration on
AUX). Two kernel slots and two column stores exist because two jobs can be in the chip at once.

**Image layout (row-aligned).** Pixel (y, x) is in bank `(y + 2·(y >> 2)) mod 4`, word `(y >> 2)·16 + (x >> 2)`,
byte `x mod 4`. Every image row starts on a new word, so a lane reads once per 4 pixels; rows y, y + 1 and
y + 4 are in different banks. An N = 64 image fills exactly the 4 KB.

**Registers hold only the working set** (operands in flight, PE sums, pipeline and control state, section 3);
there are no flip-flop buffers for bulk data.

### 2.7 Blocks (code)

| Block | File | Function |
|---|---|---|
| Top | `rtl/overlapped/conv_accel.v` | wires the blocks and the 6 SRAM macros; image port 0: loader read if enabled, else input-side write |
| Controller | `rtl/overlapped/ca_controller.v` | job slots and tags, column plan, tile walk and tile kinds, stream issue (2.3), band halves, `row_floor` |
| Input side | `rtl/overlapped/input_side.v` (`ca_input_side`) | first ceil(K²/4) words = kernel → AUX_KERNEL slot of the tag; then image bytes are re-packed by a 32-bit assembly register into row-aligned masked writes, through a 2-entry write queue (2 banks per cycle); counts `rows_done`; `in_ready` holds the stream while the queue cannot drain or the row is above `row_floor` |
| Loader | `rtl/overlapped/ca_loader.v` | 7-stage step delay chain (lane r uses the step r cycles old = the systolic skew); 16 requesters (8 lanes × 2 chains); per lane an SRAM read every 4 pixels (cm: every pixel), byte select, 0 outside the image; per bank the first requester gets port 1, the second port 0; weight read from AUX_KERNEL port 1 at stage 7, index from the controller (in order; cm: column by column) |
| PE | `rtl/overlapped/ca_pe.v` | one MAC per cycle, pixel A/B registers, chain mux, 24-bit acc and result |
| Array | `rtl/overlapped/ca_array.v` | 64 PEs; inputs only at the edges; drain: when PE(7,0) finishes, a shift pulse every 2 cycles moves every sum down one row, 8 exits in 15 cycles |
| Output stage | `rtl/overlapped/ca_output_stage.v`, `rtl/overlapped/ca_quant.v` (the first team design's quantiser, unchanged) | each exit row: columns 0–3 then 4–7 through 4 two-stage quantisers `min((acc·M + 2^(s−1)) >> s, 255)`; masked 32-bit writes to the band half or the column store; walks the tiles itself in the scheduler's order (with its own tag); `band_done` after a band's last write |
| Output side | `rtl/overlapped/ca_output_side.v` | reads finished band halves row by row (cm job: the last pixel of each row from the column store); an 8-byte aligner joins rows into one row-major stream; respects `out_ready`; `band_free` releases a half; a word counter ends the job |

All files are Verilog-2005 and compile with the kit RTL command (`-g2005`, section 10).

### 2.8 Life of one job

| # | What happens | Block |
|---|---|---|
| 1 | `start && ready`: N, K, M, s go to the free slot, the job gets a tag | controller |
| 2 | 2 cycles later: column plan step 1 | controller |
| 3 | the first ceil(K²/4) words are written to the job's kernel slot | input side |
| 4 | image words are re-packed into row-aligned words in the 4 banks | input side |
| 5 | each stream starts as soon as the kernel and its own rows are stored | controller |
| 6 | each step becomes 8 lanes on chain A or B plus the weight | loader |
| 7 | every PE does one MAC per cycle; after a tile's last weight each PE holds one output | array |
| 8 | sums drain down, one row of 8 every 2 cycles | array |
| 9 | 4 quantisers rescale; 4 pixels per word go to the band half or column store | output stage |
| 10 | a finished band is read out row by row as one continuous stream | output side |
| 11 | after the last word: `done` for one cycle, slot freed | controller |

The next job can be accepted once step 4 of the current job has taken its last word.

---

## 3. Flip-flop count per block

Source: hierarchical Yosys synthesis of `rtl/files_overlapped.f` (`synth -top conv_accel`, no flattening, SRAMs
as black boxes). The flow synthesis flattens and optimises further: the final layout has **6,069** sequential
cells **[run: ovl_full]**.

| Block | Instances | FF per instance | FF total | What it stores |
|---|---|---|---|---|
| `ca_pe` | 64 | 76 | **4,864** | weight 8, valid/first/last/chain 4, pixel A 8, **pixel B 8**, acc 24, result 24 |
| `ca_array` (own) | 1 | 5 | 5 | drain: active 1 + pulse counter 4 |
| `ca_loader` | 1 | 920 | 920 | step delay chain (7 × 42 bits), 16 lanes (32-bit word, byte select, bank, port, flags), weight word and bits |
| `ca_controller` | 1 | 298 | 298 | 2 job slots (N, K, M, s, No, word count, cm bit), tags and slot flags, column plan, tile walk, gap/drain counters, 2 stream slots, registered window step, weight index, `row_floor` |
| `ca_input_side` | 1 | 214 | 214 | kernel count 7, pixel position 14 + flags, assembly register 47, write queue 2 × 47 + 2, kernel write register 41, `rows_done` 7, `kernel_done` |
| `ca_output_stage` (own) | 1 | 146 | 146 | tile walk + tag, hold register for columns 4–7, 2-stage position pipeline |
| `ca_quant` | 4 | 40 | 160 | product stage 32 + result 8 |
| `ca_output_side` | 1 | 134 | 134 | read position 13, read pipeline 7, aligner 64 + count 5, output register 33, word count 10, `band_free` 2 |
| **Total** | | | **6,741** | 72 % in the PE array |

**Extra flip-flops for the second pixel chain: 64 × 9 = 576** (pixel B 8 + chain bit 1 per PE).

---

## 4. Macros and capacity

6 macros, **7 KB** (limit 8 KB): 5 × `sky130_sram_1kbyte_1rw1r_32x256_8` (479.78 × 397.5 µm) +
1 × `sky130_sram_2kbyte_1rw1r_32x512_8` (683.1 × 416.54 µm). Macro area **1.238 mm²**.

- Simulation uses each macro's own Verilog model from the PDK (`$MACROS`, not listed in `rtl/files_overlapped.f`).
- Power pins are connected by the flow (`PDN_MACRO_CONNECTIONS`), not in the RTL.
- Placement (µm, all orientation N), halos 60 µm (H and V):

| Macro | Location | Row |
|---|---|---|
| `g_img[0].u_img` | (100, 80) | bottom |
| `g_img[1].u_img` | (900, 80) | bottom |
| `g_img[2].u_img` | (1700, 80) | bottom |
| `u_aux_out` | (100, 1700) | top |
| `g_img[3].u_img` | (1000, 1700) | top |
| `u_aux_kernel` | (1700, 1700) | top |

The two macro rows leave a channel of about 1.2 mm between y ≈ 478 and y = 1700 for the logic; every macro has
free space on both pin sides (port 0 south/west, port 1 north/east).

---

## 5. Flow configuration (`config/config_overlapped.json`)

All paths are relative (`dir::` = `config/`, `pdk_dir::` = the PDK). No SDC file and no SDC key is set: the
flow's generic SDC is used (input/output delay 20 % of the period = 5.4 ns, clock uncertainty 0.25 ns).

| Setting | Value | Why |
|---|---|---|
| `VERILOG_FILES` | explicit list of the `dir::../rtl/overlapped/*.v` files | the base RTL in `rtl/` (read by the base config as `rtl/*.v`) must not be mixed in; same files as `rtl/files_overlapped.f` |
| `CLOCK_PORT`, `CLOCK_PERIOD` | `clk`, **27 ns** | 25 ns failed by 0.52 ns at `max_tt` on the register → `in_ready` output path (section 7, run `dual_full`); 27 ns leaves +1.05 ns there |
| `FP_SIZING`, `DIE_AREA` | absolute, **2400 × 2200 µm** | 6 macros (1.24 mm²) plus wide routing channels; on a smaller die the antenna repair stalled in congestion. Die area is not part of the PPA area |
| `PL_TARGET_DENSITY_PCT` | 35 | spreads the cells; std-cell utilisation is 18.9 % |
| `FP_MACRO_HORIZONTAL_HALO` / `VERTICAL_HALO` | 60 / 60 | keeps cells and routing away from the macro edges |
| `EXTRA_EXCLUDED_CELLS` | `clkdlybuf4s*`, `dlygate4sd*`, `dlymetal6s*` | no delay cells for hold repair |
| `DESIGN_REPAIR_MAX_WIRE_LENGTH`, `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH` | 300 µm | long wires are buffered, which shortens the metal per net (fewer antenna violations, better slew) |
| `DESIGN_REPAIR_MAX_SLEW_PCT` / `CAP_PCT`, `GRT_…` | 35 / 35 | repair margin on slew and capacitance |
| `RUN_POST_GRT_DESIGN_REPAIR`, `RUN_POST_GRT_RESIZER_TIMING` | true | repair again on the global-routing parasitics |
| `CTS_MAX_SLEW` | 0.5 ns | |
| `PL_RESIZER_HOLD_SLACK_MARGIN` / `GRT_RESIZER_HOLD_SLACK_MARGIN` | 0.15 / 0.10 ns | hold margin |
| `GRT_ADJUSTMENT` | 0.3 | default routing-resource reduction |
| `RUN_ANTENNA_REPAIR` | true | diode insertion after global routing and inside detailed routing |
| `GRT_ANTENNA_REPAIR_ITERS` / `MARGIN` | 10 / 10 % | |
| `DRT_ANTENNA_REPAIR_ITERS` / `MARGIN` | 10 / 10 % | |
| `DIODE_ON_PORTS` | `in` | a diode on every input pin |
| `RUN_HEURISTIC_DIODE_INSERTION` | **false** | when on, it inserted 39,738 diodes and global routing overflowed (section 7) |
| `MACROS` | 2 macro types, 6 instances | LEF, GDS, Verilog header, SPICE from the PDK; `.lib` = the fixed copies in `config/lib/` (section 6) |
| `PDN_MACRO_CONNECTIONS` | `g_img.*u_img`, `u_aux_out`, `u_aux_kernel` → `vccd1` / `vssd1` | |
| `STA_CORNERS` | `nom_tt`, `min_tt`, `max_tt` (025C, 1v80) | typical process; nominal / min / max parasitics |
| `RUN_MAGIC_DRC`, `RUN_KLAYOUT_DRC`, `RUN_LVS`, `RUN_KLAYOUT_XOR` | true | every check runs |
| `PRIMARY_GDSII_STREAMOUT_TOOL` | `klayout` | |
| `MAGIC_DRC_USE_GDS`, `MAGIC_DRC_MAGLEFS` | true, the two SRAM `maglef` views | waiver W1 (section 8) |

---

## 6. `.lib` side effect

The shipped SRAM `.lib` files give `addr0`, `addr1` and `wmask0` a max_transition of **0.04 ns**, which no
sky130 cell can drive (flow error RSZ-0090). The copies in `config/lib/` (shared with the base design, made by
`scripts/flow/fix_sram_lib.sh`) set those three values to **0.5 ns** (the library default, as in OpenRAM PR
#306). **Side effect:** the macro timing tables still stop at 0.04 ns input transition, so for the slower real
edges STA **extrapolates** the macro's setup and delay values. Macro timing and power are the vendor's estimates.

---

## 7. LibreLane run history

| Run | Config | What happened | Use |
|---|---|---|---|
| `dual_full` | development copy, `CLOCK_PERIOD` 25 → 27 | part 1: heuristic diode insertion added **39,738 diodes** and global routing overflowed (GRT-0116, 50 overflows on met2/met4). Part 2: resumed from `RepairAntennas` with heuristic diodes off; all physical checks clean, but setup failed at `max_tt` by **−0.523 ns** (register → `in_ready`). Part 3: `CLOCK_PERIOD` 27, resumed from `STAPostPNR`: clean | gave the settings above; **not submitted**, because it was stitched from resumes (its synthesis and placement targeted 25 ns while signoff used 27 ns) |
| **`ovl_full`** | `config/config_overlapped.json` | **one fresh run from synthesis to signoff**, 16 Dec 21:41 → 17 Dec 00:41, exit code 0 | **submitted** as `final_overlapped/` |

**Run `ovl_full`, step by step** (`librelane --pdk-root ~/.ciel --run-tag ovl_full config/config_overlapped.json`):

| Stage | Result |
|---|---|
| Lint, synthesis, floorplan, PDN, placement, CTS | passed; 6,069 sequential cells, 117,467 std-cell instances |
| Global routing | 0 overflow, 18.6 % of the routing resources used, wire length 4.70 m |
| GRT antenna repair | 1,168 → 196 → 171 → 3 → 1 → **0** violations |
| Detailed routing | 22,020 → 8,458 → 7,149 → 456 → 12 → **0** violations |
| DRT antenna repair, 4 rounds | 795 → 50 → 7 → 2 → **0** violating nets (each round: diodes, then reroute back to 0 DRC) |
| Final routing | wire length 3.56 m, 505,053 vias, 1,143 antenna diodes (1,446 antenna cells) |
| Post-route antenna check | **0** nets, **0** pins |
| STA post-PnR (3 corners) | setup and hold met everywhere (section 9) |
| IR drop | worst 0.67 mV; power-grid violations 0 |
| XOR → Magic DRC → KLayout DRC → extraction → LVS | 0 → 0 → 0 → match (section 8) |
| Final SDC | `create_clock -period 27`, input/output delays 5.4 ns: matches the signed-off period |

---

## 8. Flow checks and waivers

| Check | Result **[run: ovl_full]** |
|---|---|
| Magic DRC | **0** (with waiver W1) |
| KLayout DRC (full GDS, SRAMs included) | **0** |
| LVS (Netgen) | **Circuits match uniquely**, 0 errors |
| XOR (Magic vs KLayout GDS) | **0** differences |
| Antenna (post-route check) | **0** nets, **0** pins |
| Routing DRC | 0 |
| Disconnected pins / power-grid violations / illegal overlap | 0 / 0 / 0 |
| Setup / hold violations | **0 / 0 at nom, min and max tt** |

### Waiver W1: Magic DRC inside the vendor SRAM macros

- **What is waived:** Magic DRC of the **internal layout** of the 6 PDK SRAM macros. Magic checks them through
  the PDK's abstract views (`MAGIC_DRC_USE_GDS: true` with `MAGIC_DRC_MAGLEFS` = the
  `sky130_sram_macros/maglef/*.mag` files). All of our logic and routing is checked on the real GDS.
- **Reason:** the macros are unchanged, pre-characterised vendor (OpenRAM) blocks. Their compact bit-cell
  layout breaks rules of Magic's standard sky130 deck that the foundry SRAM rules allow; we cannot change them.
- **Evidence:** a team layout with 4 × 1 KB + 1 × 2 KB of these same macros (base design, runs `team_bb` /
  `team_nobb`) gave **16,769,620** Magic violations when the macros were checked in full, all inside the
  macros, against **0** with the abstract views. **KLayout DRC checks the full GDS of this run, SRAMs included,
  and reports 0.**
- **Scope:** the abstract view is used only inside the Magic DRC step. The submitted GDS contains the real,
  unchanged SRAM layout, and LVS compares the SRAM pins.

**Harmless log messages** (no waiver needed):

- Magic "Error while reading cell … placed on top of itself" while reading the SRAM GDS (duplicate contacts in
  the vendor GDS; Magic ignores the copy). LibreLane prints these lines as `ERROR`, but they are not check errors.
- Yosys/ABC "The network is combinational" during synthesis (an optional ABC pass skipped on a part with no
  flip-flops; synthesis completes normally).
- `[EST-0026] Missing route to pin` in the post-global-route resizer steps (detailed routing completes every
  route; disconnected pins = 0).

**Max slew / cap / fanout (not a named check; listed as the FAQ asks)**: 322 / 67 / 44 at `nom_tt`
(152 / 48 / 44 at `min_tt`, 488 / 76 / 44 at `max_tt`). LibreLane reports them as warnings; every timing path
still meets setup and hold.

| Kind | Count (nom) | Where | Worst |
|---|---|---|---|
| Max slew | 322 | all on logic nets, none on SRAM pins: inputs/outputs of high-fanout buffer trees (`fanout*`, 140), the multiplexer inputs behind them, 36 antenna diodes on those nets | 2.09 ns against the 0.75 ns limit, on a 300 µm buffered wire |
| Max cap | 67 | **60 are SRAM `dout1` pins** (vendor `max_capacitance` 0.0276 pF, which a loaded output pin cannot meet); 7 buffers and clock buffers | −0.063 pF on a clock buffer |
| Max fanout | 44 | 39 clock-tree leaf buffers driving 12 flip-flops (limit 10), 5 logic nets | 12 against 10 |

**How they were reduced:** max wire length 300 µm (the base design uses 400), slew/cap repair margins of 35 %,
post-GRT design repair, and heuristic diode insertion turned off (it loaded thousands of nets with diodes).

---

## 9. PPA

Run `ovl_full`, typical corner `nom_tt_025C_1v80`; cycles from RTL simulation with the kit testbench
(identical in gate-level simulation).

| Quantity | Formula / source | Value |
|---|---|---|
| `CLOCK_PERIOD` | config | 27 ns |
| Worst setup slack | `timing__setup__ws__corner:nom_tt_025C_1v80` | +1.708 ns |
| **Clock period** | 27 − 1.708 | **25.292 ns** (39.5 MHz) |
| **Batch cycles** (reference workload, `tests/public/p6`) | first accept → last `done` | **11,487** |
| **Time** | cycles × period | **0.2905 ms** |
| Std-cell area | `design__instance__area__stdcell` | 0.7474 mm² (117,467 cells) |
| Macro area | `design__instance__area__macros` | 1.2381 mm² |
| **Area** | sum | **1.986 mm²** |
| **Power** | `power__total` | **29.08 mW** (internal 23.58, switching 5.42, leakage 0.07) |
| **Energy** | power × time | **8.45 µJ** |

**Critical path:** controller register `step_column_tile` → combinational logic → output port `in_ready`,
arrival 19.64 ns + 5.4 ns output delay (20 % of 27 ns, generic SDC). Next: register → image SRAM `g_img[3]`
(falling-edge capture), slack +4.71 ns.

**Timing at every corner** (27 ns):

| Corner | Setup slack | Hold slack | Violations | Worst clock skew (setup) |
|---|---|---|---|---|
| nom tt | +1.708 ns | +0.120 ns | 0 | 0.83 ns |
| min tt | +2.302 ns | +0.128 ns | 0 | 0.77 ns |
| max tt | +1.045 ns | +0.109 ns | 0 | 0.90 ns |

### Beside the base design (bonus rule: area, power and batch cycles)

| | Base design (`final/`, run `team_bb2`) | This design (`final_overlapped/`, run `ovl_full`) | Change |
|---|---|---|---|
| **Batch cycles**, reference workload | 20,767 | **11,487** | **−44.7 %** |
| Clock period (effective) | 19.645 ns | 25.292 ns | +28.7 % |
| Time | 0.408 ms | 0.2905 ms | −28.8 % (1.40× faster) |
| **Area** | 1.662 mm² | **1.986 mm²** | +19.5 % (one more 1 KB macro, 576 chain FFs, job slots, bigger loader) |
| **Power** | 33.24 mW | **29.08 mW** | −12.5 % (mainly the slower clock) |
| Energy | 13.56 µJ | 8.45 µJ | −37.7 % |
| Flow | all checks clean | all checks clean | |

---

## 10. Verification

**Public tests, RTL**, with the kit README command and Icarus Verilog 12.0 (`/usr/bin/iverilog`):
`iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS`, then
`scripts/check.py`: **6 of 6 pass**, 0 interface errors.

| Test | Job(s) | Cycles per job | Batch (first accept → last `done`) |
|---|---|---|---|
| p1 | N16 K3 | 183 | 183 |
| p2 | N20 K4 | 288 | 288 |
| p3 | N32 K13 | 1,766 | 1,766 |
| p4 | N16 K2 / N40 K7 / N16 K3 | 199 / 1,536 / 1,185 | **1,699** (2,920 one after another) |
| p5 | N24 K5 | 906 | 906 |
| p6 | N64 K3 + N64 K16 | 1,776 + 10,314 | **11,487** (job 2 accepted at cycle 1,173) |

**Gate-level simulation** of `final_overlapped/nl/conv_accel.nl.v` with the kit README GLS command (Icarus 12.0,
PDK cell models functional with unit delay, PDK SRAM models): **6 of 6 public tests pass**, 0 interface errors,
cycle counts identical to the RTL (p6 = 1,776 + 10,314).

**Simulation-only checks inside the RTL:** more than 2 reads of one image bank in a cycle (loader), two
weights in one cycle or overlapping streams of two jobs or kinds (controller).

---

## 11. How to run, and what is submitted

From the repository root (paths as in the kit README):

```bash
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog/*.v"
CELLS="$PDK/libs.ref/sky130_fd_sc_hd/verilog"

# RTL simulation (Icarus 12, outside the nix-shell)
iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS
for t in tests/public/*.in; do vvp -n sim.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public

# Gate-level simulation of the submitted netlist
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -s tb_conv_accel -o gls.vvp \
  tb/tb_conv_accel.v final_overlapped/nl/conv_accel.nl.v \
  $CELLS/primitives.v $CELLS/sky130_fd_sc_hd.v $MACROS
for t in tests/public/*.in; do vvp -n gls.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public

# Flow (inside the LibreLane environment)
librelane --pdk-root ~/.ciel --run-tag ovl_full config/config_overlapped.json
```

**What is in `final_overlapped/` (FAQ rule, same as `final/`).** Every file comes from run `ovl_full`'s
`final/` folder, **except** `odb/`, `mag/`, `mag_gds/` and `klayout_gds/` (tool-internal or duplicate views).
The main GDS is `final_overlapped/gds/conv_accel.gds.gz` (`gzip -n --best`); the DEF (129 MB) is gzipped too,
as `final_overlapped/def/conv_accel.def.gz`, so no file is above GitHub's 100 MB limit.
