# Flow run log (from c2chain_e on)

Last updated: 19 Dec 2026.

The flow experiments after the submitted run `c2chain_e`, in simple terms. Every run uses the same RTL, the one committed on branch `rtlOptimizations` (two chains, C1/C2/C3 and the log-depth port allocation). Only the flow settings change.

> The `config/exp_*.json` files of these experiments were moved to `~/vlsi_backups/experiments/` (with `rtl_v3/`) before submission; only `config/config.json` is submitted.

## How to read this

- **Time** = 13,291 cycles (public test p6) x (CLOCK_PERIOD − setup slack at `nom_tt`).
- **Area** = standard cells + SRAM macros. The die size is not counted.
- **Energy** = power x time.
- **"Step 57"** means the run was stopped after the final timing analysis (`--to OpenROAD.STAPostPNR`). Timing, power and area are final at that point. The sign-off checks (DRC, LVS, XOR) have not run, so such a run can't be submitted until it is finished with `--from OpenROAD.IRDropReport`.
- **"Full"** means the run went to the end (step 78), with every check.
- A run can only be submitted after a full run with all checks clean **and** a gate-level simulation (GLS) pass. Then its `final/` is copied into `final/` and its settings into `config/config.json`.

## Score targets

Each axis is compared with the best team (≤ 1.25x = full point). The best numbers we know of come from another team:

| Their run | Time | Area | Energy |
|---|---|---|---|
| p16 (clock 16) | 0.1957 ms | 1.269 mm² | 6.29 µJ |
| baseline (clock 25) | 0.2672 ms | 1.267 mm² | 5.50 µJ |
| p14_5 (clock 14.5, new, their fallback) | 0.1813 ms | 1.275 mm² | 6.43 µJ |
| p13 (clock 13, new) | 0.1717 ms | 1.279 mm² | 6.79 µJ |

Full point against p16: time ≤ 0.2446 ms, area ≤ 1.586 mm², energy ≤ 7.86 µJ.
Full point against their baseline: area ≤ 1.584 mm², energy ≤ 6.87 µJ (we already beat their time).
Full point against p13: time ≤ 0.2146 ms (effective period ≤ 16.1 ns at 13,297 cycles), area ≤ 1.599 mm², energy ≤ 8.49 µJ.
Full point against p14_5: time ≤ 0.2266 ms, area ≤ 1.594 mm², energy ≤ 8.04 µJ.
cgtd_22b against p13 / p14_5: time 1.38x / 1.30x (0.75), area 1.35x (0.75), energy 1.02x / 1.08x (1) → 3.5 / 4. Clock 18 is the next step for the time point.
Area: our macros alone are 1.047 mm² and stdcells 0.681 mm²; reaching 1.59 mm² needs about 20 % fewer stdcells.

## Summary table

| Run | What changed (vs c2chain_e) | Went to | Setup nom (ns) | Hold worst (ns) | Time (ms) | Area (mm²) | Power (mW) | Energy (µJ) | Checks | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|
| **c2chain_e** | (reference, the submitted run) | Full | +5.429 | +0.076 | **0.2601** | **1.7518** | 28.58 | **7.43** | all 0, **GLS 6/6 pass** | **submitted** (in `final/`) |
| c2chain_clk20 | clock 25 → 20 | Full | +1.064 | +0.048 | 0.2517 | 1.7518 | 35.72 | 8.99 | all 0 | worse: −3 % time, +21 % energy |
| cg8 | + clock gating | Step 57 | +5.591 | **−0.124** | 0.2580 | 1.7246 | 26.60 | 6.86 | 21 hold violations | not usable (hold) |
| cg8b | + clock gating + larger hold margins | Step 57 | +5.604 | +0.051 | 0.2578 | 1.7456 | 26.80 | 6.91 | **1 antenna net** | good, but antenna must be fixed |
| tdriven | + timing-driven placement | Step 57 | +5.636 | +0.058 | 0.2574 | 1.7416 | 28.64 | 7.37 | clean so far | good: shortens the `in_ready` path |
| cgtd_20 | cg8b + timing-driven + GRT antenna 10 / 30 %, clock 20 | **crashed at step 43** | | | | | | | GRT-0183 crash | settings fixed, rerun as cgtd_20b |
| cgtd_22 | the same, clock 22 | **crashed at step 43** | | | | | | | GRT-0183 crash | settings fixed, rerun as cgtd_22b |
| cgtd_20b | cg8b + timing-driven + `DRT_ANTENNA_REPAIR_ITERS` 20, clock 20 | Step 57 | +3.729 | **−0.115** | **0.2163** | 1.7234 | 32.13 | **6.95** | 6 hold violations; antenna 0 | best numbers, but hold fails: rerun as cgtd_20c |
| **cgtd_22b** | the same, clock 22 | **Full** | +4.229 | +0.058 | **0.2362** | **1.7284** | 29.40 | **6.95** | **all 0** (DRC, LVS, XOR, antenna, setup, hold), **GLS 6/6 pass** | **new best clean run**: ready to replace c2chain_e |
| cgtd_20c | cgtd_20b + hold margins 0.45 / 0.40, clock 20 | Step 57 | +3.772 | +0.096 | 0.2157 | 1.7539 | 32.47 | 7.00 | hold fixed; **1 antenna net** | not usable as is; same score band as cgtd_22b |
| **cgtd_18** | cgtd_20c settings, clock 18 | **Full** | +1.962 | +0.078 | **0.2132** | 1.7527 | 36.30 | 7.74 | **all 0** (Magic/KLayout DRC, LVS, XOR, antenna, setup, hold) | clean fallback: wins the time point vs p13 (1.24x); GLS not run yet |
| cgtd_18w | cgtd_18 + max wire length 300 | Step 57 | +1.433 | +0.111 | 0.2202 | 1.7581 | 36.37 | 8.01 | clean so far | worse than cgtd_18 on every axis; stop here |
| **v3_18** | **new RTL `rtl_v3/`** (registered SRAM requests + SRAM output capture), cgtd_18 settings, clock 18 | **Full, all checks clean** | **+6.338** | +0.130 | **0.1550** | 1.7688 | **27.03** | **4.19** | Magic DRC 0, KLayout DRC 0, LVS 0, XOR 0, antenna 0, routing DRC 0, setup/hold 0 violations | **best run by far**: −27 % time, −46 % energy vs cgtd_18; **GLS 6 / 6 PASS** |
| v3_17 | v3 RTL, clock 17 (else = v3_18) | Step 57 | +5.290 | +0.035 | 0.1556 | 1.7676 | 28.81 | 4.48 | setup/hold 0 violations, antenna 0, routing DRC 0 | worse than v3_18 on time and energy; not resumed |
| v3_18x | v3 RTL, clock 18, setup margin 7.0, slew/cap repair margins 40/30 | Step 57 | +6.218 | +0.151 | 0.1566 | 1.7698 | 27.02 | 4.23 | setup/hold 0 violations, antenna 0, routing DRC 0; slew/cap/fanout warnings 381/124/157 (v3_18: 550/146/178) | timing not better; fewer warnings; not resumed yet |
| **final_v3** | **submitted**: v3 RTL in `rtl/`, `config/config.json` = v3_18 settings | **Full, all checks clean** | **+6.337** | +0.130 | **0.1550** | 1.7688 | **27.03** | **4.19** | Magic DRC 0, KLayout DRC 0, LVS 0, XOR 0, antenna 0, routing DRC 0, setup/hold 0 violations; slew/cap/fanout 557/146/177 | matches v3_18 within 0.001 ns; GLS 6 / 6 PASS (`tb/results/gls`), copied to `final/` |

## Each run

### c2chain_e (reference)
- **What it is:** the final RTL at clock 25, die 2000 x 1800, density 45.
- **Result:** every check clean (DRC, LVS, XOR, antenna 0), and gate-level simulation passes 6/6 public tests (same cycle counts as RTL).
- **Notes:** the slowest path is the `in_ready` output (arrival 14.32 ns). Its run folder was copied into `final/`, and the branch is committed.

### c2chain_clk20: faster clock
- **Config:** `CLOCK_PERIOD` 20 (no other change). Full run, all checks clean.
- **Result:** time only −3 %, energy +21 %. Not used.
- **Why:**
  - The layout came out almost identical (the same cells and buffers).
  - The reported power grows exactly with the clock speed (x 25/20).
  - The `in_ready` path does not get shorter: its output delay is 20 % of the period, so the effective period ≈ 0.2 x CLOCK_PERIOD + 14.7 ns.
- **Lesson:** a faster clock only pays off once the slowest path is fixed (see tdriven).

### cg8: clock gating
- **Config file:** `config/exp_cg8.json`. Clock 25, plus `SYNTH_CLOCKGATE_MIN_WIDTH` 8 and `SYNTH_CLOCKGATE_POSEDGE_ICG` `sky130_fd_sc_hd__dlclkp_1/GATE/CLK/GCLK`.
- **What it does:**
  - A group of 8 or more flip-flops that share an enable gets one gate cell, which stops their clock while they are not updating.
  - Synthesis put in 27 gates covering 3,551 of the 6,009 flip-flops, mostly the PE `acc` and `result` registers.
- **Result:** less power (−6.9 %) and less area (−1.6 %), but **21 hold violations** (worst −0.124 ns).
- **Why the hold violations:** the gate cell delays the clock of the flip-flops behind it, so data from an ungated flip-flop can arrive too early.

### cg8b: clock gating, hold fixed
- **Config file:** `config/exp_cg8b.json` = cg8 + `PL_RESIZER_HOLD_SLACK_MARGIN` 0.3 and `GRT_RESIZER_HOLD_SLACK_MARGIN` 0.25 (were 0.15 and 0.10).
- **Result:**
  - Hold clean at all corners (+0.051 ns).
  - About 5,900 extra hold buffers, so area rose a little (still 0.4 % below c2chain_e).
  - Energy −7 %.
- **Problem:** one antenna violation, on SRAM output net `image_bank_port0_read_data[26]`. That is not a clean flow, so cg8b is not finished. The fix (the antenna settings of the earlier clean run c123_antfix2) is part of cgtd_20 and cgtd_22.

### tdriven: timing-driven placement
- **Config file:** `config/exp_tdriven.json`. Clock 25, plus `PL_TIMING_DRIVEN` true.
- **What it does:** placement looks at timing and keeps the cells of slow paths close together.
- **Result:**
  - The `in_ready` path dropped from 14.32 to **11.77 ns**.
  - The slowest path is now the SRAM read → loader register path (slack 5.64 ns).
  - Slew warnings fell from 2,901 to 704.
  - Small gains at clock 25 (time −1 %).
- **Why it matters:** the new slowest path shortens by half of any clock reduction, so a faster clock now pays off: effective period ≈ CLOCK_PERIOD/2 + 6.9 ns.

### cgtd_20 and cgtd_22: everything combined, crashed
- **Config:** cg8b + `PL_TIMING_DRIVEN` true + `GRT_ANTENNA_REPAIR_ITERS` 10 + `GRT_ANTENNA_REPAIR_MARGIN` 30 %, at clock 20 and 22.
- **Result:** both stopped at step 43 (antenna repair after global routing) with the OpenROAD error `GRT-0183 heap underflow during 3D maze routing`. No results.
- **Cause:** the 30 % margin makes the router repair every net within 30 % of the antenna limit, not only the real violations.
  - It inserted about 1,500 diodes and 1,600 jumpers.
  - Normal runs insert about 500–650 diodes.
  - Re-routing that much in a crowded layout hits a known global-router crash (the very first `c2chain` run died the same way).
  - Clock gating and timing-driven placement were not the cause.

### cgtd_20b and cgtd_22b: everything combined
- **Config files:** `config/exp_cgtd_20.json`, `config/exp_cgtd_22.json`. Each is cg8b (clock gating + hold margins 0.3 / 0.25) + `PL_TIMING_DRIVEN` true + `DRT_ANTENNA_REPAIR_ITERS` 20 (was 10), at clock 20 and 22.
- **Antenna:** the global-routing antenna repair is back to the default, which every successful run used. The detailed-routing repair gets more tries instead. Both runs end with antenna 0.
- **Result:** better than estimated, on both time and energy.

| Run | Time | Area | Energy | vs their p16 (time / area / energy) | vs their baseline (time / area / energy) |
|---|---|---|---|---|---|
| c2chain_e | 0.2601 ms | 1.7518 | 7.43 µJ | 1.33x / 1.38x / 1.18x | best / 1.38x / 1.35x |
| cgtd_22b | 0.2362 ms | 1.7284 | 6.95 µJ | **1.21x** / 1.36x / **1.10x** | best / 1.36x / 1.26x |
| cgtd_20b | 0.2163 ms | 1.7234 | 6.95 µJ | **1.11x** / 1.36x / **1.11x** | best / 1.36x / 1.26x |

  - Bold = within 1.25x (full point).
  - Against their baseline, energy misses the full point by about 1 % (6.95 vs the limit 6.87).
- **Paths:**
  - The `in_ready` arrival stays at about 11.6 ns (timing-driven placement).
  - The slowest path is the SRAM read → loader register (half-cycle) path.
- **cgtd_20b hold problem:**
  - 6 hold violations (worst −0.115 ns at the max corner, 3 paths there).
  - Again from a normal flip-flop to a flip-flop behind a clock gate: at clock 20 the clock tree changed, and the 0.3 / 0.25 margins were not quite enough.
  - Not usable as it is.
- **cgtd_22b:** clean so far (setup, hold, antenna, routing DRC 0). The best candidate to finish now (`--from OpenROAD.IRDropReport`), then GLS.

### cgtd_22b: finished, all clean
- **Finished with:** `--from OpenROAD.IRDropReport` (same config `config/exp_cgtd_22.json`, same tag).
- **Checks:** every one clear. Magic DRC 0, KLayout DRC 0, LVS 0, XOR 0, antenna 0, routing DRC 0, illegal overlap 0, setup and hold 0 at all three corners.
- **Result:** time 0.2362 ms (−9 %), area 1.7284 mm² (−1 %), energy 6.95 µJ (−7 %) against c2chain_e. Slew warnings 803 (c2chain_e 2,901).
- **GLS (19 Dec):** **6 of 6 public tests pass** on `config/runs/cgtd_22b/final/nl/conv_accel.nl.v` (27 clock-gate cells in the netlist).
  - 0 interface errors, no ERROR lines.
  - The same cycle counts as RTL (p6 = 1,924 + 11,367 = 13,291).
- **Next, to make it the submission:**
  1. copy its settings into `config/config.json`;
  2. copy its `final/` into `final/`;
  3. update `docs/design.md`.

### cgtd_20c: clock 20 with larger hold margins
- **Config file:** `config/exp_cgtd_20c.json` = cgtd_20b + `PL_RESIZER_HOLD_SLACK_MARGIN` 0.45 and `GRT_RESIZER_HOLD_SLACK_MARGIN` 0.40.
- **Result:**
  - Hold fixed (+0.096 ns, 0 violations).
  - About 7,000 more hold buffers than cgtd_20b, so area 1.7539 mm² (now slightly above c2chain_e) and energy 7.00 µJ.
  - Time 0.2157 ms.
- **Problem:** one antenna violation on SRAM output net `image_bank_port0_read_data[67]` (met1, ratio 3.08). The detailed-routing repair found it again in every iteration and could not fix it. Not finished.
- **Compared with cgtd_22b:** −9 % time, but +1.5 % area and +0.8 % energy.
  - Against the other team's numbers both land in the same bands: time and energy full point against p16, area 0.75, and against their baseline energy just misses.
  - So cgtd_20c would only help if a team is faster than p16. Low priority.

### cgtd_18: clock 18
- **Config file:** `config/exp_cgtd_18.json` = cgtd_20c with `CLOCK_PERIOD` 18 (hold margins 0.45 / 0.40, timing-driven, clock gating, DRT antenna 20).
- **Why:** to win the time point against the new p13 run (needs ≤ 0.2146 ms). Estimate: about 0.206 ms, about 7.4 µJ.
- **Run:** `--run-tag cgtd_18 --to OpenROAD.STAPostPNR`.
- **Checked against earlier failures:** no GRT antenna settings (the cgtd_20/22 crash); hold margins 0.45 / 0.40 (fixed hold in cgtd_20c); setup estimate about +2.5 ns nom, +2.2 ns max.
- **Result (step 57):** setup +1.962 nom / +1.709 max, hold +0.078 (0 violations), antenna 0, routing DRC 0, max slew 653. Effective period 16.04 ns, time 0.2132 ms, area 1.7527 mm², power 36.30 mW, energy 7.74 µJ.
  - Against p13: time 1.24x (full point, just), area 1.37x (0.75), energy 1.14x (full point). Against p14_5: 1.18x / 1.38x / 1.20x. Against p16 energy 1.23x (just inside).
  - **Full run (resumed, 19 Dec):** Magic DRC 0, KLayout DRC 0, illegal overlap 0, LVS 0 errors, XOR 0, antenna 0, routing DRC 0, setup and hold 0 violations, IR drop 0.7 mV. `error.log` has only the 72 known lines about unknown layers inside the SRAM GDS (the same in cgtd_22b; waiver W1).
  - GLS not run yet: only needed if cgtd_18 is submitted instead of v3.
- **Remaining risk: antenna.** cg8b and cgtd_20c each failed on one SRAM port-0 read-data net: a long met1 wire from the macro pin to the first buffer (`wireNNNN`, inserted by the wire-length repair). The repair added a diode every iteration but did not fix it. It came in 2 of the last 5 runs.

### cgtd_18w (parallel backup): clock 18, max wire length 300
- **Config file:** `config/exp_cgtd_18w.json` = cgtd_18 with `DESIGN_REPAIR_MAX_WIRE_LENGTH` and `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH` 400 → 300.
- **Why:** buffers closer to the SRAM pins give shorter met1 wires (the antenna failure), and a different layout gives a second chance.
- **Run:** `--run-tag cgtd_18w --to OpenROAD.STAPostPNR`.
- **Result (step 57):** setup +1.433 nom / +1.158 max, hold +0.111, antenna 0, routing DRC 0. Effective period 16.57 ns, time 0.2202 ms, area 1.7581 mm², power 36.37 mW, energy 8.01 µJ.
- **Verdict:** clean, but slower and more energy than cgtd_18 (the extra buffers lengthen the paths). Time 1.28x of p13 misses the full point. Not resumed.

### v3_18: new RTL `rtl_v3/`, clock 18
- **Why:** energy ≈ cycles × 650 pJ × (effective period ÷ CLOCK_PERIOD). In cgtd_18 the effective period is 89 % of the clock, because two paths eat the slack:
  - image SRAM output → loader multiplexers: a half-cycle path (SRAM data comes after the falling edge), effective period ≈ CP/2 + 7 ns;
  - loader port allocation → `in_ready` output, effective period ≈ 0.2 CP + 12 ns.
  - Every other path already fits in about 11.8 ns (input side 11.8, array 11.5, loader decisions 11.2, AUX → output side 11.0).
- **RTL change (only `ca_loader.v`, a trimmed version of a teammate's idea):**
  - D2: the bank-port allocation result is registered, so the SRAM pins and `p0_busy` (→ `in_ready`) come from flip-flops;
  - the raw SRAM words are captured in registers (enabled only after a read, so they can be clock-gated); the multiplexers run in the next full cycle;
  - the AUX weight word is captured straight into the weight word register.
  - +2 cycles per job; about +586 flip-flops (loader 971 → 1,557).
- **Config file:** `config/exp_v3_18.json` = exp_cgtd_18 with `VERILOG_FILES` = `rtl_v3/*.v`.
- **Estimate:** effective period ≈ 12 ns → time ≈ 0.160–0.166 ms, energy ≈ 6.1–6.3 µJ (both better than the other team's p13).
- **RTL simulation (19 Dec):** public tests **6 / 6 PASS**, 0 interface errors, no `ERROR` lines. p6 = 1,919 + 11,369 = **13,288 cycles** (old RTL 13,291). Other jobs +1 to +3 cycles.
- **Run:** `--run-tag v3_18 --to OpenROAD.STAPostPNR` (to step 57 first).
- **Result (step 57):**
  - Setup +6.338 nom / +6.256 max, hold +0.130, 0 violations; antenna 0; routing DRC 0; max slew 550.
  - Effective period **11.66 ns** (was 16.04), time **0.1550 ms**, area 1.7688 mm², power **27.03 mW**, energy **4.19 µJ**.
  - Flip-flops 6,009 → 6,622, clock gates 27 → 36, combinational cell count unchanged (nothing optimized away).
  - Power by group (nom), cgtd_18 → v3_18: combinational 5.98 → 0.89 mW, clock 9.75 → 7.78, sequential 8.41 → 6.49, macros 11.65 (same).
    The tool estimates power without simulation (assumed switching rates). The SRAM words used to feed the lane logic and the array directly; now they stop at clock-gated capture registers, so the estimated switching in the array drops. Part of this saving is how the estimate works, but it is the same `power__total` the grading reads.
  - Worst paths: SRAM port 0 → capture register (half cycle, CP/2 + 2.7 ns), then AUX → weight word 11.2, input side 11.1, array 11.0.
  - Against p13 / p14_5: time 0.90x / 0.85x (we are faster), area 1.38x / 1.39x (0.75), energy 0.62x / 0.65x (we are lower).
- **Finished (resumed to the end, 19 Dec):** all checks clean.
  - Magic DRC 0, KLayout DRC 0, illegal overlaps 0, LVS 0 (all LVS counts 0), XOR 0, antenna 0 nets / 0 pins, routing DRC 0, disconnected pins 0, inferred latches 0.
  - Setup 0 violations (+6.338 nom / +6.256 max / +6.509 min), hold 0 violations (+0.130 max / +0.261 nom / +0.274 min). IR drop 0.7 mV.
  - Max slew 550 / cap 146 / fanout 178 (max corner; nom 350 / 138 / 178). Same kind of warnings as earlier runs; list them in design.md.
  - `error.log`: only the 72 SRAM-GDS unknown-layer lines, identical to cgtd_18 (waiver W1).
  - PPA unchanged from step 57 (the last steps do not change the layout).
- **GLS (19 Dec, `config/runs/v3_18/final/nl`, kit testbench, PDK cell models FUNCTIONAL/UNIT_DELAY):** public tests **6 / 6 PASS**, 0 interface errors, no `ERROR` lines.
  Cycles identical to the RTL simulation: p6 = 1,919 + 11,369 = **13,288**. Run one test at a time with `nice -n 19`: 35 min in total (p6 alone 21 min).
- **Next:** adopt v3 as the submitted design (`rtl_v3/` → `rtl/`, exp_v3_18 settings → `config/config.json`), official run, GLS, copy to `final/`.

### v3_17: v3 RTL, clock 17
- **Config file:** `config/exp_v3_17.json` = exp_v3_18 with `CLOCK_PERIOD` 17.
- **Why:** in v3_18 the worst path is half-cycle (SRAM → capture register, CP/2 + 2.7 ns); the full-cycle paths were at about 11.0–11.2 ns, so clock 17 was expected to give an effective period of about 11.2 ns.
- **Run:** `--run-tag v3_17 --to OpenROAD.STAPostPNR`.
- **Result (step 57):** setup +5.290 nom / +5.024 max, hold +0.035 (thin), 0 violations; antenna 0; routing DRC 0; max slew 456.
  - Effective period **11.71 ns** (v3_18: 11.66), time 0.1556 ms, area 1.7676 mm², power 28.81 mW, energy **4.48 µJ** (v3_18: 4.19).
  - Worst path is now the PE multiply-add (`first_out` → `result_out`, 11.71 ns; 11.0 in v3_18): the new layout came out slower. The SRAM half-cycle path is 11.51 (CP/2 + 3.0).
- **Verdict:** no gain: time +0.4 %, energy +7 % against v3_18, and a thinner hold margin. Clock 18 stays. Not resumed.

### v3_18x: v3 RTL, clock 18, the tool repairs harder
- **Config file:** `config/exp_v3_18x.json` = exp_v3_18 plus six settings:
  - `PL_RESIZER_SETUP_SLACK_MARGIN` and `GRT_RESIZER_SETUP_SLACK_MARGIN` 7.0 (default 0.05 / 0.025);
  - `DESIGN_REPAIR_MAX_SLEW_PCT` / `_CAP_PCT` 40 (default 20), `GRT_DESIGN_REPAIR_MAX_SLEW_PCT` / `_CAP_PCT` 30 (default 10).
- **Why:** in v3_18 every path meets the 18 ns clock with 6.3 ns to spare, so the tool never tries to make paths faster. With a setup margin of 7.0 ns it treats every path slower than 11.0 ns as failing and repairs it (126 paths at the max corner, mostly SRAM output → capture register, where the signal crosses the chip through 7 small buffers, about 2 ns). The clock stays 18, so power per cycle stays the same, and a shorter effective period lowers both time and energy. The larger slew/cap margins aim at the 550 slew / 146 cap warnings (FAQ 8: reduce where possible); 133 of the cap warnings are SRAM output pins.
- **Hoped for:** effective period about 11.0 ns (v3_18: 11.66) → time about 0.146 ms, energy about 4.0 µJ, fewer slew/cap warnings, a little more area.
- **Risks:** more cells and a longer run; hold repair must still finish clean (check hold at step 57).
- **Run:** `--run-tag v3_18x --to OpenROAD.STAPostPNR`.
- **Result (step 57):** setup +6.218 nom / +6.125 max, hold +0.151, 0 violations; antenna 0; routing DRC 0.
  - Effective period 11.78 ns (v3_18: 11.66), time 0.1566 ms, area 1.7698 mm², power 27.02 mW, energy 4.23 µJ: about 1 % worse than v3_18.
  - The setup margin did almost nothing: after CTS the resizer found only 30 endpoints below the margin, upsized 17 cells and reported it could not repair them. The worst path is still SRAM bank 0 port 0 → capture register: the detour around the macro cannot be fixed by resizing.
  - The slew/cap margins worked: warnings slew 550 → 381, cap 146 → 124, fanout 178 → 157 (max corner).
- **Verdict:** no timing gain. Only useful for fewer slew/cap warnings (FAQ 8).

### v3_18s (planned): v3_18 settings + stronger slew/cap repair only
- **Config file:** `config/exp_v3_18s.json` = exp_v3_18 plus `DESIGN_REPAIR_MAX_SLEW_PCT` / `_CAP_PCT` 40 and `GRT_DESIGN_REPAIR_MAX_SLEW_PCT` / `_CAP_PCT` 30 (the part of v3_18x that worked; no setup margin).
- **Goal:** the warning reduction of v3_18x (550/146/178 → about 380/125/160) with v3_18 timing. Layout noise can move the effective period by ±0.1–0.5 ns.
- **Run:** `--run-tag v3_18s --to OpenROAD.STAPostPNR`.

### final_v3: the submitted run
- **Setup:** `rtl/ca_loader.v` = `rtl_v3/ca_loader.v` (old `rtl/` backed up in `~/vlsi_backups/rtl_c2chain_e/`), `config/config.json` = exp_v3_18 with `VERILOG_FILES` = `rtl/*.v`.
- **Run:** `librelane --pdk-root ~/.ciel config/config.json --run-tag final_v3` (one full run).
- **Result:** all checks clean (Magic DRC 0, KLayout DRC 0, illegal overlap 0, LVS 0, XOR 0, antenna 0, routing DRC 0, disconnected pins 0); setup +6.337 nom / +6.258 max, hold +0.130, 0 violations; IR drop 0.7 mV; `error.log` = the 72 SRAM-GDS lines (W1), identical to v3_18.
- **Verification:** GLS of the netlist 6 / 6 public tests PASS (`tb/results/gls/check.txt`); RTL custom tests 100 / 100 PASS (833 jobs, no `ERROR` lines).
- **PPA:** effective period 11.663 ns, time 0.1550 ms, area 1.7688 mm², power 27.03 mW, energy 4.19 µJ (same as v3_18; the netlist differs only in small layout details).

## Commands

```bash
# inside nix-shell, from the repository root
librelane --pdk-root ~/.ciel config/<file>.json --run-tag <tag> --to OpenROAD.STAPostPNR   # up to step 57
librelane --pdk-root ~/.ciel config/<file>.json --run-tag <tag> --from OpenROAD.IRDropReport # finish the same run
```

- Do not edit the config file between the two commands.
- At most 2 runs at the same time: each needs up to 5 GB of RAM in detailed routing.
