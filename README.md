# Course Project: Starter Kit

Convolution accelerator, CMPG307 VLSI, Fall 2026. The specification is the project handout.

## Contents

| Path | Content |
|---|---|
| `rtl/conv_accel.v` | Interface stub: the top module with its exact ports |
| `rtl/files.f` | File list: one RTL file per line, relative to the repository root, in compile order |
| `tb/tb_conv_accel.v` | Icarus testbench: runs the jobs of one test back to back, records every output word and the cycles of each job |
| `model/gold.py` | Gold model: the exact output of any job; writes new tests |
| `tests/public/` | Public tests: `<name>.in` (jobs and stalls, read by the testbench) and `<name>.exp` (expected outputs) |
| `scripts/check.py` | Compares the recorded outputs with the expected ones; pass or fail per job and per test |

Team files (handout, Submission, Table 2). Kit files keep their paths; team
testbenches and scripts are grouped by category:

| Path | Content |
|---|---|
| **RTL** | |
| `rtl/conv_accel.v` | Top module, FULL integration: controller + input side + loader + 8x8 array + output stage + output side + the five SRAM macros |
| `rtl/ca_controller.v` | Controller (`ca_controller`): job FSM (ready / accept / done), job settings, tile scheduler (one window step per cycle), rows and ping-pong interlocks |
| `rtl/input_side.v` | Input side (`ca_input_side`): input stream to the image banks (row-aligned) and the kernel to AUX |
| `rtl/ca_loader.v` | Array feeder (`ca_loader`): window steps -> 8 skewed pixel lanes + weight stream, bank port allocation |
| `rtl/ca_pe.v`, `rtl/ca_array.v` | Processing element and the 8x8 output-stationary systolic array with the downward drain |
| `rtl/ca_quant.v`, `rtl/ca_output_stage.v` | Rescaling unit (2-stage) and the output stage (4 quantisers, packed AUX band writes) |
| `rtl/ca_output_side.v` | Output side: AUX bands -> row-major output stream (valid/ready) |
| `rtl/ca_icg.v` | Integrated clock gate (`sky130_fd_sc_hd__dlclkp_1`); 85 instances gate the clocks of idle register groups and SRAM ports |
| `rtl/files.f` | File list of the base design (kit RTL command) |
| **RTL, overlapped version (bonus)** | |
| `rtl/files_overlapped.f` | File list of the overlapped version: the 9 files in `rtl/overlapped/` |
| `rtl/overlapped/` | The overlapped-version blocks (same names as the base blocks): two job slots, two pixel chains, AUX_OUT + AUX_KERNEL; `ca_quant.v` is the first team design's quantiser, which run `ovl_full` was built from |
| **Testbenches** (`tb/`) | |
| `tb/tb_conv_accel.v` | Kit testbench (full accelerator) |
| `tb/sram_quiet.v` | Simulation helper: turns off the SRAM models' per-access messages in the kit testbench (faster runs) |
| `tb/sram_quiet_overlapped.v` | The same helper for the 6 macro instances of the overlapped version |
| `tb/tb_conv_accel_ext.v` | Kit testbench + mid-job resets, for the extended tests in `tests/extra/` |
| `tb/run_gls.sh` | Gate-level simulation of `final/nl/conv_accel.nl.v` on the public tests, grader command |
| `tb/unit/tb_ca_input_side.v` | Unit test: the input side alone, SRAM macro models inside the testbench (+ corner tests C1..C6) |
| `tb/unit/tb_ca_quant.v` | Unit test of ca_quant (+ corner tests C1..C6, `+corners`) |
| `tb/unit/tb_ca_pe.v`, `tb/unit/tb_ca_array.v` | Unit tests of ca_pe and ca_array (directed, golden model inside) |
| `tb/unit/tb_loader_array.v` | Unit test of ca_loader + ca_array (+ loader corner tests C1..C6, `+corners`) |
| `tb/unit/tb_ca_output_stage.v`, `tb/unit/tb_ca_output_side.v` | Unit tests of the output stage and output side (+ corner tests, `+corners`) |
| `tb/unit/tb_ca_controller.v` | Unit test of ca_controller (golden window-step sequence, interlock safety and liveness) |
| `tb/integration/tb_input_path.v` | Stage-1 integration test, run on the frozen stage-1 top in `tb/integration/stage1/` |
| `tb/integration/tb_output_path.v`, `tb/integration/tb_array_output.v` | Integration tests of the output path and of loader -> array -> output |
| `tb/integration/tb_conv_accel_corners.v` | Whole-accelerator corner tests (mid-job reset, X checks, long stalls, limits) |
| `tb/results/unit/`, `tb/results/integration/`, `tb/results/system/` | Logs (and compiled simulations, waveforms) of the team testbenches |
| **Scripts** (`scripts/`) | |
| `scripts/check.py` | Kit checking script |
| `scripts/sim/run_tb_*.sh` | One runner per testbench; each log ends with `TOTAL: X passed, Y failed` |
| `scripts/sim/run_tb_conv_accel.sh` | System test: kit testbench on the public tests + the generated suite (`gen_system_tests.py`), and the top-level corner tests |
| `scripts/sim/run_all_tb.sh` | Runs every team testbench, one PASS / FAIL line each |
| `scripts/flow/fix_sram_lib.sh` | Writes `config/lib/` from the PDK `.lib` files, changing only the three `max_transition` lines |
| **Flow** (`config/`) | |
| `config/config.json` | LibreLane configuration of the submitted run: top, clock, floorplan, SRAM macros, power hookup, corners |
| `config/sram_reg_v2_pnr_oc.sdc` | SDC for placement, CTS and routing (`PNR_SDC_FILE`): clock 1.5 ns shorter than `CLOCK_PERIOD`, input hold margin 1.2 ns |
| `config/sram_reg_v2_signoff.sdc` | SDC for sign-off (`SIGNOFF_SDC_FILE`): unchanged copy of the LibreLane generic SDC |
| `config/sram_reg_v4_no_synth.cells` | Cells synthesis may not use (`SYNTH_EXCLUDED_CELL_FILE`): the default list + size-1 logic cells |
| `config/config_overlapped.json` | LibreLane configuration of the overlapped version |
| `config/lib/` | Fixed copies of the SRAM `.lib` files (`max_transition` fix, see SRAM Macros below); shared by both versions |
| **Results and documents** | |
| `final/` | Submitted run of the base design p5i (`CLOCK_PERIOD` 11.0 ns), FAQ file rules |
| `final_overlapped/` | Submitted run of the overlapped version (`ovl_full`), same rules |
| `docs/design.md` | Design document of the base design (p5i); section 9 puts the overlapped PPA beside it |
| `docs/signoff/` | Sign-off reports of the submitted run: timing summary, power per corner, Magic DRC, LVS, gate-level results, resolved configuration |
| `docs/design_overlapped.md` | Design document of the overlapped version |
| `docs/VERIFICATION_REPORT.md` | Team test plan and results |

The kit files are copied into the team repository with the same paths. Your own tests go in
`tests/` (for example `tests/mine/`) or in `tb/`; both are accepted. Every command below is run
from the repository root, on the course machine (Course Guide: Tool Setup).

## Paths

```bash
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog/*.v"       # SRAM macro models
CELLS="$PDK/libs.ref/sky130_fd_sc_hd/verilog"                # standard-cell models
```

Simulator: Icarus Verilog 12.0 (`/usr/bin/iverilog`), the version used for grading. Run it outside
the LibreLane nix-shell: Icarus 13 inside the nix-shell fails on the SRAM models. `iverilog -V`
prints the version.

## RTL Simulation

```bash
iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files.f tb/tb_conv_accel.v $MACROS
vvp -n sim.vvp +test=tests/public/p1 | grep -Ev " (Reading|Writing) "         # one test
for t in tests/public/*.in; do vvp -n sim.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public
```

- `+test=<path>` reads `<path>.in` and writes `<path>.out`.
- The SRAM macro models print a line for every read and write; `grep -Ev` hides those lines.
- `+vcd` also writes `tb_conv_accel.vcd` (waveforms, for GTKWave).
- `+out=<file>` writes the recorded outputs to another file.

## Gate-Level Simulation

The netlist of the submitted run, `final/nl/conv_accel.nl.v`, with the same testbench and tests:

```bash
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -s tb_conv_accel -o gls.vvp \
  tb/tb_conv_accel.v final/nl/conv_accel.nl.v \
  $CELLS/primitives.v $CELLS/sky130_fd_sc_hd.v $MACROS
for t in tests/public/*.in; do vvp -n gls.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public
```

## Checking

```bash
python3 scripts/check.py tests/public                  # every test in a folder
python3 scripts/check.py tests/public/p1 tests/mine/t1   # chosen tests
```

- A job passes when every output word matches and its `done` comes after its last word.
- A test passes when every job passes and the testbench reported no interface error.
- The cycles of a job are counted from its acceptance to its `done`.

## New Tests

```bash
python3 model/gold.py make tests/mine/t1 --job N=20,K=5,M=77,s=9 --job N=16,K=2,M=1,s=0
python3 model/gold.py make tests/mine/t2 --job N=24,K=7,M=200,s=14,data=ramp \
  --stall-in 30,4 --stall-out 50,8 --seed 5
python3 model/gold.py --help
```

- Each `--job` adds one job; the jobs run back to back in the given order.
- Job fields: `N`, `K`, `M`, `s`; `data` = `random` (0 to 255), `small` (0 to 7), `ones`, `max` or `ramp`; `seed` for the data.
- `--stall-in P,L`: before each input word, with probability P %, `in_valid` is 0 for 1 to L cycles.
- `--stall-out P,L`: on each cycle, with probability P %, `out_ready` is 0 for 1 to L cycles.
- `--start-delay D`: `start` of each job is raised 0 to D cycles late.
- Any kernel and image can be written from Python with `gold.write_test()` (see `model/gold.py`).

## Team Testbenches

```bash
sh scripts/sim/run_all_tb.sh                    # every team testbench, one PASS / FAIL line each
sh scripts/sim/run_tb_conv_accel.sh             # whole accelerator: kit tests + generated suite + corners
sh scripts/sim/run_tb_input_side.sh             # unit test        (options: +seed=<n>  +vcd)
sh scripts/sim/run_tb_controller.sh             # unit test of the controller
```

Every runner writes a log in `tb/results/<category>/` that ends with `TOTAL: X passed, Y failed`
(and `RESULT: PASS` / `RESULT: FAIL`); the exit code is 0 only when nothing failed.  The test IDs
(`N1..`, `C1..`) and the reason for every corner test are listed at the top of each testbench and in
`docs/VERIFICATION_REPORT.md`.

`tb/integration/tb_input_path.v` checks integration stage 1 (temporary controller, input side and
SRAMs): it forces the loader wires and expects `done` as soon as the input is stored, so it runs on
the frozen stage-1 top in `tb/integration/stage1/`, not on `rtl/conv_accel.v`.

## SRAM Macros

Base design: five PDK macros, 6 KB of the 8 KB limit (handout, Memory). The instance names are
those of the top module and must match `config/config.json`. The overlapped version uses six
(7 KB): the same four image banks, `u_aux_out` (2 KB) and `u_aux_kernel` (1 KB), see
`docs/design_overlapped.md` section 2.6.

| Instance | Macro | Words x bits | Size (µm) | Holds |
|---|---|---|---|---|
| `g_img[0..3].u_img` | `sky130_sram_1kbyte_1rw1r_32x256_8` | 256 x 32 | 479.78 x 397.5 | image banks IMG0..IMG3: row y in bank (y + 2·(y>>2)) & 3, word (y>>2)*16 + (x>>2) |
| `u_aux` | `sky130_sram_2kbyte_1rw1r_32x512_8` | 512 x 32 | 683.1 x 416.54 | kernel (words 0..63), output bands A (64..191) and B (192..319) |

- Port 0 (read/write, byte `wmask0`) has its pins on the south and west edges of the macro;
  port 1 (read only) on the north and east edges. Both sides need routing room.
- Simulation uses the macros' own Verilog models from the PDK (`$MACROS`, not listed in
  `rtl/files.f`).
- **`.lib` fix (required)**: the shipped `.lib` files give `addr0`, `addr1` and `wmask0`
  `max_transition = 0.04` ns, which no sky130 cell can drive (flow error RSZ-0090;
  VLSIDA/sky130_sram_macros issue #4, OpenRAM PR #306). `config/lib/` holds copies with those three
  values set to 0.5 ns, made by:

  ```bash
  sh scripts/flow/fix_sram_lib.sh
  ```

  Side effect, stated in `docs/design.md`: the timing tables stop at 0.04 ns, so slower input edges
  are extrapolated.

## Flow (LibreLane 3.0.14)

`config/config.json`, every path relative (`dir::` = the `config/` folder, `pdk_dir::` = the PDK):

| Setting | Value | Why |
|---|---|---|
| `VERILOG_FILES` | `dir::../rtl/*.v` | every file in `rtl/`; keep only design RTL there (no models, no testbenches) |
| `CLOCK_PORT`, `CLOCK_PERIOD` | `clk`, 11.0 ns | signed off with +0.517 ns slack: effective period 10.483 ns |
| `PNR_SDC_FILE`, `SIGNOFF_SDC_FILE` | `sram_reg_v2_pnr_oc.sdc`, `sram_reg_v2_signoff.sdc` | the layout is built for 9.5 ns and signed off at 11.0 ns (`docs/design.md` section 4) |
| `FP_SIZING`, `DIE_AREA` | absolute, 2000 x 1800 µm | room for the 5 macros (1.05 mm²) and the logic; die area is not part of the PPA area |
| `FP_MACRO_HORIZONTAL_HALO` / `VERTICAL_HALO` | 50 / 60 µm | keeps cells and routing away from the macro edges |
| `DESIGN_REPAIR_MAX_WIRE_LENGTH`, `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH` | 600 µm | fewer repair buffers |
| `RUN_POST_GRT_DESIGN_REPAIR`, `RUN_POST_GRT_RESIZER_TIMING` | true | timing repair on the routed parasitics |
| `RUN_ANTENNA_REPAIR` | false | the global-routing antenna repair crashed on this design (GRT-0183); detailed-routing antenna repair (`DRT_ANTENNA_REPAIR_ITERS` 10) runs and the antenna check is 0 |
| `PL_RESIZER_HOLD_SLACK_MARGIN` / `GRT_RESIZER_HOLD_SLACK_MARGIN` | 0.3 / 0.4 ns | hold margin for the skew of the gated clocks |
| `EXTRA_EXCLUDED_CELLS` | `clkdlybuf4s*`, `dlymetal6s*` | `dlygate4sd*` delay cells are allowed for hold repair |
| `SYNTH_EXCLUDED_CELL_FILE` | `sram_reg_v4_no_synth.cells` | no size-1 logic cells in synthesis |
| `CTS_SINK_CLUSTERING_SIZE` / `MAX_DIAMETER` | 30 / 80 µm | clock tree with 85 gated clocks |
| `GRT_ALLOW_CONGESTION` | true | global routing continues; detailed routing removes the overflow |
| `PL_TARGET_DENSITY_PCT` | 50 | utilisation 51.4 % |
| `MACROS` | LEF, GDS, Verilog header (`vh`, black box for synthesis) and SPICE from the PDK; `.lib` from `config/lib/` | handout, Paths and Versions |
| macro placement | IMG0..2 along the bottom at (100,220), (680,220), (1260,220); AUX at (100,1213) and IMG3 at (900,1232) along the top; logic in the band between | every macro has free space on both pin sides |
| `PDN_MACRO_CONNECTIONS` | `vccd1`/`vssd1` of every macro to `VPWR`/`VGND` | macro power pins are connected by the flow, not in the RTL |
| `STA_CORNERS` | the three `tt_025C_1v80` corners | timing is judged at the typical corner; the macros have typical `.lib` files only |
| `RUN_MAGIC_DRC`, `RUN_KLAYOUT_DRC`, `RUN_LVS`, `RUN_KLAYOUT_XOR` | true | every check runs |
| `PRIMARY_GDSII_STREAMOUT_TOOL` | `klayout` | the submitted GDS |
| `MAGIC_DRC_USE_GDS`, `MAGIC_DRC_MAGLEFS` | true, the SRAM `maglef` views | Magic checks the vendor SRAMs through abstract views (waiver W1 in `docs/design.md`); KLayout DRC checks the full GDS |

The overlapped version's settings are in `docs/design_overlapped.md` section 5 (generic SDC, no clock gates).

```bash
# inside the LibreLane environment (Course Guide: Tool Setup), from the repository root
librelane --pdk-root ~/.ciel config/config.json                        # base design
librelane --pdk-root ~/.ciel config/config_overlapped.json             # overlapped version
cp -r config/runs/<tag>/final final          # the submitted run's final/ folder (final_overlapped/ for the bonus)
```

The run tree `config/runs/` is not committed. In `final/` and `final_overlapped/`, `odb/`, `mag/`,
`mag_gds/` and `klayout_gds/` are left out (Project FAQ), and the GDS is submitted gzipped as
`gds/conv_accel.gds.gz` (`gzip -n --best`); any other file above 100 MB is gzipped too.

## Testbench Behaviour

- One reset at power-up; the jobs of a test then run back to back without reset.
- Every input changes between clock edges. `start` of the next job is raised once the input
  words of the current job are sent, and is held until the job is accepted.
- After a job is accepted, the configuration inputs change to unrelated values. While
  `in_valid` is 0, `in_data` carries unrelated values.
- Interface errors written to `<test>.out`: outputs not 0 during reset, `out_valid` lowered or
  `out_data` changed before the transfer, `done` before the last word or longer than one
  cycle, words or `done` with no job running.
- A test stops after 1,000,000 cycles without any activity, or after 1,000 interface errors; its
  unfinished jobs fail.

## Overlapped Version (Bonus)

The overlapped-jobs version sits beside the base design, in the same repository and branch, with
the suffix `_overlapped`: `rtl/files_overlapped.f`, `config/config_overlapped.json` and
`final_overlapped/`.

Both versions keep the top module `conv_accel` with the same ports, so the commands above run it
with `-c rtl/files_overlapped.f` and `final_overlapped/nl/conv_accel.nl.v`:

```bash
iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -s tb_conv_accel -o gls.vvp \
  tb/tb_conv_accel.v final_overlapped/nl/conv_accel.nl.v \
  $CELLS/primitives.v $CELLS/sky130_fd_sc_hd.v $MACROS
```

Team notes for this version:

- RTL: `rtl/overlapped/` (9 files, with its own `ca_quant.v`: the base design's quantiser now has clock
  gates and other ports). These files are kept out of the `rtl/` top level because the base flow reads `rtl/*.v`.
- Two jobs in flight (the next job is accepted once the previous job's input is stored), two pixel
  chains A/B in the array (+9 flip-flops per PE, 576 in total), 6 SRAM macros (7 KB): 4 x 1 KB image,
  2 KB `u_aux_out`, 1 KB `u_aux_kernel`.
- Flow: `librelane --pdk-root ~/.ciel --run-tag ovl_full config/config_overlapped.json`
  (`CLOCK_PERIOD` 27 ns, die 2400 x 2200 µm); `final_overlapped/` comes from run `ovl_full`, all
  checks clean.
- Reference workload (`tests/public/p6`): 11,487 batch cycles against 13,296 for the base design;
  1.986 mm², 29.08 mW. Full description: `docs/design_overlapped.md`; side-by-side PPA:
  `docs/design.md` section 9.
