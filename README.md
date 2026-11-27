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

Team files added so far (handout, Submission, Table 2). Kit files keep their paths; team
testbenches and scripts are grouped by category:

| Path | Content |
|---|---|
| **RTL** | |
| `rtl/conv_accel.v` | Top module, integration stage 1: temporary controller + input side + the five SRAM macros (back end not built yet) |
| `rtl/controller_temp.v` | **Temporary, for testing only**: job FSM (ready / accept / done), latches N and ceil(K*K/4); ends a job when the input is stored. Replaced by the real controller later |
| `rtl/input_side.v` | Input side (`ca_input_side`): input stream to the image banks (row-aligned) and the kernel to AUX |
| **Testbenches** (`tb/`) | |
| `tb/tb_conv_accel.v` | Kit testbench (full accelerator; needs the back end) |
| `tb/unit/tb_ca_input_side.v` | Unit test: the input side alone, SRAM macro models inside the testbench |
| `tb/integration/tb_input_path.v` | Integration test: `conv_accel` + input side + SRAM macros, read back through the SRAM ports |
| `tb/results/unit/`, `tb/results/integration/` | Logs (and compiled simulations, waveforms) of the team testbenches |
| **Scripts** (`scripts/`) | |
| `scripts/check.py` | Kit checking script |
| `scripts/sim/run_tb_input_side.sh` | Runs the unit test |
| `scripts/sim/run_tb_input_path.sh` | Runs the integration test |
| `scripts/sim/run_all_tb.sh` | Runs every team testbench, one PASS / FAIL line each |
| `scripts/flow/fix_sram_lib.sh` | Writes `config/lib/` from the PDK `.lib` files, changing only the three `max_transition` lines |
| **Flow** (`config/`) | |
| `config/config.json` | LibreLane configuration of the run: top, clock, floorplan, SRAM macros, power hookup, corners |
| `config/lib/` | Fixed copies of the SRAM `.lib` files (`max_transition` fix, see SRAM Macros below) |

The kit files are copied into the team repository with the same paths. Every command below
is run from the repository root, on the course machine (Course Guide: Tool Setup).

## Paths

```bash
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog/*.v"       # SRAM macro models
CELLS="$PDK/libs.ref/sky130_fd_sc_hd/verilog"                # standard-cell models
```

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
sh scripts/sim/run_tb_input_side.sh             # unit test        (options: +seed=<n>  +vcd)
sh scripts/sim/run_tb_input_path.sh             # integration test (options: +seed=<n>  +vcd)
```

Both run the same 91 jobs back to back: every N from 16 to 64, every K from 2 to 16, input gaps,
port 0 taken by the loader up to 90 % of the time, all-255 then all-0 data. Each log ends with
`RESULT: PASS` or `RESULT: FAIL`.

| Testbench | Device under test | What it checks |
|---|---|---|
| `tb/unit/tb_ca_input_side.v` | `ca_input_side` alone; the testbench plays the controller (accept, run, N, K) and the loader (`p0_busy`) | every SRAM write when the macro samples it (bank, address, byte, value, mask, never while the loader uses port 0), `rows_done`, `kernel_done`, then every pixel and kernel word read back |
| `tb/integration/tb_input_path.v` | `conv_accel` with the temporary controller, the input side and the SRAM macros inside; jobs requested through the top-level ports like the kit | reset outputs, job control (ready only while idle, one `done` per job after everything is stored), and the stored values read **through the SRAM ports**: random second reads on port 0 (which also make the input side wait), a port-1 sweep of every completed row, every kernel word on AUX port 1 |

The integration test reads through the ports of the blocks not built yet: in `rtl/conv_accel.v`
their signals are named wires tied to 0 (`loader_port0_read_*`, `loader_port1_read_*`,
`aux_port1_read_*`), and the testbench drives them with `force`.

The kit testbench (`tb/tb_conv_accel.v`) and the public tests need the whole accelerator: at
integration stage 1 there are no output words yet, so they fail until the back end is added.

## SRAM Macros

Five PDK macros, 6 KB of the 8 KB limit (handout, Memory). The instance names are those of the
top module and must match `config/config.json`.

| Instance | Macro | Words x bits | Size (µm) | Holds |
|---|---|---|---|---|
| `g_img[0..3].u_img` | `sky130_sram_1kbyte_1rw1r_32x256_8` | 256 x 32 | 479.78 x 397.5 | image banks IMG0..IMG3: row y in bank (y + (y>>2)) & 3, word (y>>2)*16 + (x>>2) |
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
| `CLOCK_PORT`, `CLOCK_PERIOD` | `clk`, 25 ns | first value; swept later for PPA |
| `FP_SIZING`, `DIE_AREA` | absolute, 1800 x 1500 µm | room for the 5 macros (1.05 mm²) and the logic; die area is not part of the PPA area |
| `PL_TARGET_DENSITY_PCT` | 50 | the default (about 71 % here) packed the cells so tightly that global routing overflowed on met1/met2; the cells need only 41 % of the free area |
| `MACROS` | LEF, GDS, Verilog header (`vh`, black box for synthesis) and SPICE from the PDK; `.lib` from `config/lib/` | handout, Paths and Versions |
| macro placement | IMG0..2 along the bottom (y = 60), AUX and IMG3 along the top (y = 1020), logic in the band between | every macro has free space on both pin sides |
| `PDN_MACRO_CONNECTIONS` | `vccd1`/`vssd1` of every macro to `VPWR`/`VGND` | macro power pins are connected by the flow, not in the RTL |
| `STA_CORNERS` | the three `tt_025C_1v80` corners | timing is judged at the typical corner; the macros have typical `.lib` files only |
| `RUN_MAGIC_DRC`, `RUN_KLAYOUT_DRC`, `RUN_LVS`, `RUN_KLAYOUT_XOR` | true | every check runs |

```bash
# inside the LibreLane environment (Course Guide: Tool Setup), from the repository root
librelane --pdk-root ~/.ciel config/config.json
cp -r config/runs/<tag>/final final          # the submitted run's final/ folder
```

The run tree `config/runs/` is not committed (only `final/`).

## Testbench Behaviour

- One reset at power-up; the jobs of a test then run back to back without reset.
- Every input changes between clock edges. `start` of the next job is raised once the input
  words of the current job are sent, and is held until the job is accepted.
- After a job is accepted, the configuration inputs change to unrelated values. While
  `in_valid` is 0, `in_data` carries unrelated values.
- Interface errors written to `<test>.out`: outputs not 0 during reset, `out_valid` lowered or
  `out_data` changed before the transfer, `done` before the last word or longer than one
  cycle, words or `done` with no job running.
- A test stops after 1,000,000 cycles without any activity; its unfinished jobs fail.
