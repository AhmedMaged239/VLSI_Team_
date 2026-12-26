# conv_accel: an 8 × 8 Systolic-Array Convolution Accelerator on sky130

A 2-D image-convolution chip, taken from Verilog to a clean GDS layout. It slides a K × K kernel over an
N × N 8-bit image with 64 processing elements working in parallel, stores its data in on-chip SRAM, and
sends the filtered image out as a stream. The design is written in Verilog, built with LibreLane on the
open SkyWater 130 nm process, and passes every sign-off check.

*CMPG307 VLSI course project, Fall 2026.*

| 95.4 MHz | 0.139 ms | 1.81 mm² | 25.9 mW | 3.61 µJ |
|:---:|:---:|:---:|:---:|:---:|
| clock | reference workload | cells + SRAM | power | energy per workload |

You can also run the chip in your browser: see the [chip viewer](#chip-viewer).

---

## 📋 Table of Contents

- [Overview](#overview)
- [Project Features](#project-features)
- [Architecture](#architecture)
- [Chip Viewer](#chip-viewer)
- [Project Structure](#project-structure)
- [Getting Started](#getting-started)
- [Verification](#verification)
- [Physical Implementation](#physical-implementation)
- [Design Specifications](#design-specifications)
- [Key Design Decisions](#key-design-decisions)
- [Overlapped Version (Bonus)](#overlapped-version-bonus)
- [Documentation](#documentation)
- [Future Work](#future-work)
- [References](#references)
- [Team](#team)

---

## Overview

Every output pixel is a weighted sum of the K × K image pixels under the kernel, scaled back to 8 bits:

```
acc(r, c) = Σ Σ  kernel(i, j) · image(r + i, c + j)          i, j = 0 .. K−1
out(r, c) = min( round( acc(r, c) · M / 2^s ), 255 )         output size: N − K + 1
```

A K = 16 kernel needs 256 multiplications for each output pixel. The chip does up to 64 per clock cycle.

### Key Innovation

**Two pixel chains in one systolic array.** In a plain 8 × 8 array, each new kernel row waits 7 cycles while
its pixels walk across the 8 columns, and the multipliers sit idle. Here consecutive kernel rows alternate
between two pixel chains, A and B: the next row walks in on one chain while the current row still computes
on the other. For K = 16, a tile takes 256 cycles instead of 368.

```
one chain, K = 16     weights  [ row 0 ][ idle 7 ][ row 1 ][ idle 7 ] ...     23 cycles per kernel row
two chains, K = 16    weights  [ row 0 ][ row 1 ][ row 2 ] ...                16 cycles per kernel row
```

### Use Case

Convolution is the basic step of image filtering (blur, sharpen, edge detection) and of convolutional
neural networks. One job handles an image of up to 64 × 64 pixels. Larger pictures are cut into overlapping
64 × 64 tiles, one job each, which is how the chip viewer filters full photos.

---

## Project Features

### 🔧 Core Components

- **8 × 8 output-stationary systolic array**: 64 identical PEs, one multiply-accumulate each per cycle, neighbour-only links
- **Two pixel chains (A/B)** that hide the walk of the pixels across the array
- **Banked on-chip memory**: five SRAM macros (6 KB), arranged so that 16 pixel lanes can read together
- **Ping-pong output buffer**: one half is filled while the other is sent out
- **Rescaling unit**: four pipelined quantisers with rounding and saturation
- **32-bit valid/ready streams** in and out, which may stall at any time
- **85 clock gates**: registers and memory ports that have nothing to do get no clock

### 📊 Performance Metrics

Measured on the course's reference workload: one N = 64, K = 3 job, then one N = 64, K = 16 job.

| Metric | Value |
|---|---|
| Clock period (period − setup slack) | **10.486 ns** (95.4 MHz) |
| Cycles | **13,296** (1,926 + 11,370) |
| Time | **0.1394 ms** |
| Area | **1.812 mm²** (0.765 cells + 1.047 SRAM) |
| Power | **25.92 mW** |
| Energy | **3.61 µJ** (about 5.6 pJ per multiply-accumulate) |
| Throughput | 4.7 billion multiply-accumulates per second (peak 6.1) |
| Array utilisation | 76 % on the workload, 84 % on the K = 16 job |

Power is the flow's estimate at the typical corner, with default switching activity.

| Capability | Value |
|---|---|
| Processing elements | 64 (8 × 8), one multiply-accumulate each per cycle |
| Image size | any N from 16 to 64 (larger pictures as tiles) |
| Kernel size | any K from 2 to 16 |
| On-chip memory | 6 KB in 5 SRAM macros |
| DRC / LVS / setup / hold violations | **0 / 0 / 0 / 0** |

### 📈 How the design improved

| Design | Period | Cycles | Time | Area | Power | Energy |
|---|---:|---:|---:|---:|---:|---:|
| First design | 19.645 ns | 20,767 | 0.408 ms | 1.662 mm² | 33.24 mW | 13.56 µJ |
| + two chains and tile optimisations | 19.571 ns | 13,291 | 0.260 ms | 1.752 mm² | 28.58 mW | 7.43 µJ |
| **+ pipelining and clock gating (submitted)** | **10.486 ns** | **13,296** | **0.1394 ms** | **1.812 mm²** | **25.92 mW** | **3.61 µJ** |

From the first design to the submitted one: **2.9× faster and 3.8× less energy, for 9 % more area.**

---

## Architecture

### System Overview

![Block diagram: input side, image and AUX memories, loader, 8 × 8 PE array, output stage, output side and controller](docs/images/architecture.svg)

Blue boxes are memories and the yellow box is the PE array. Solid arrows carry data, and dashed red arrows are
control. AUX appears once but has two jobs: it gives the kernel weights to the loader, and
it holds the finished pixels until the output side sends them.

| Block | File | Job |
|---|---|---|
| Controller | [`ca_controller.v`](rtl/ca_controller.v) | accepts jobs, schedules tiles and kernel rows |
| Input side | [`input_side.v`](rtl/input_side.v) | writes the kernel and the image into the SRAMs |
| Loader | [`ca_loader.v`](rtl/ca_loader.v) | reads pixels and weights and skews them for the array |
| PE and array | [`ca_pe.v`](rtl/ca_pe.v), [`ca_array.v`](rtl/ca_array.v) | multiply, accumulate, and shift finished sums down |
| Output stage | [`ca_output_stage.v`](rtl/ca_output_stage.v), [`ca_quant.v`](rtl/ca_quant.v) | rescales the sums to 8 bits and stores them |
| Output side | [`ca_output_side.v`](rtl/ca_output_side.v) | sends the result row by row |
| Clock gate | [`ca_icg.v`](rtl/ca_icg.v) | stops the clock of idle registers and SRAM ports |

### Data Flow Phases

1. **Accept.** `start` and `ready` are both high; N, K, M and s are stored.
2. **Load.** The kernel goes to AUX, then the image to the four banks, 4 pixels per cycle.
3. **Compute.** The output is cut into 8 × 8 tiles, and each PE computes one output pixel of the tile. Weights
   move down and pixels move left, one PE per cycle. Computing starts as soon as the first rows are stored.
4. **Drain and rescale.** Finished sums shift down while the next tile is already computing. Four quantisers
   turn them into 8-bit pixels and write them to one half of the output buffer.
5. **Send.** The other half is sent as a row-by-row stream. `done` pulses after the last word.

These phases overlap within a job. That is where most of the speed comes from.

### One Job, Start to Finish

A 64 × 64 photo goes through a 7 × 7 blur, from the first multiplication to `done`. The values come from a
gate-level simulation of the design. The job takes about 3,860 cycles, or 40 µs on the real chip.

[![Animation of one job: the chip's blocks, the 8 × 8 array, the input image and the output image](docs/images/one_job.png)](https://claude.ai/artifact/Qfoz6tHtDWH8p2y3Zx3Npn)

| | What it shows | What to look for |
|:---:|---|---|
| **1** | the clock cycle and the progress of the job | the bar is full when the last output word has left |
| **2** | the blocks of the chip and what each one is doing | red blocks and dashed lines are active in this cycle, grey ones are idle |
| **3** | the 64 PEs, each building one output pixel | yellow PEs are multiplying. Top: weight × pixel. Middle: running sum. Bottom: last finished sum |
| **4** | the image stored on the chip | it fills from the top. Beige pixels have not arrived yet. The colour strip shows which of the 4 banks holds each row |
| **5** | the filtered image | it grows row by row while the array is still working on the rows below |

The input finishes loading long before the job ends, and the first output rows leave while it is still loading.
Click the picture to step through runs yourself.

### Tile Optimisations

| Name | Idea | Gain |
|---|---|---|
| **C1** early start | a kernel row starts when the image rows *it* needs have arrived, not the whole tile's rows | computing begins while the image is still loading |
| **C2** packed last band | if the last band is a single output row, one tile computes it with all 64 PEs | 1 tile instead of 7 for N = 64, K = 16 |
| **C3** short last column | the last tile of a band skips the positions that have no real output | fewer cycles per band |
| **Two chains** | kernel rows alternate between chains A and B | 256 instead of 368 cycles per K = 16 tile |

---

## Chip Viewer

The chip viewer is one web page that simulates the main design or the overlapped version, gate by gate and
cycle by cycle, from a netlist that Yosys makes from the submitted RTL (before placement and routing).

- **Online:** [open the chip viewer](https://mohamedamir133.github.io/VLSI_2D_Convolution_Accelarator/)
- **Offline:** download [`viewer/conv_accel_viewer.html`](viewer/conv_accel_viewer.html) (3.5 MB) and open it in a
  recent browser

### 🔬 Simulate

Run the 6 public tests, team tests that exercise each optimisation, your own job or any `.in` file. Then play
the run or step through it cycle by cycle. The page shows the five views of the
[animation above](#one-job-start-to-finish), and the four below. These pictures are from the same blur job.

**The whole job at a glance**

![Timeline with three rows: input words, multiplications and output words](docs/images/view_timeline.png)

Time runs from left to right, and a taller bar means more activity. Green is input, yellow is multiplications,
blue is output, and the red line is the current cycle. The small gaps at the start of the yellow row are the array
waiting for image rows. After that it stays busy to the end. Each blue group is one band of 8 output rows (the
last band has 2), sent while the next band is being computed.

**One PE**

<img src="docs/images/view_pe.png" alt="One PE: weight times pixel, running sum and last finished sum" width="640">

Click any square of the array to see its arithmetic. In this cycle the PE multiplies weight 180 by pixel 131 and
adds the result to its running sum. The weight comes from the PE above and the pixels from the PE on the right.
The last finished sum waits at the bottom until it can move down and out of the array.

**The AUX memory**

<img src="docs/images/view_aux_memory.png" alt="The 512 words of the AUX memory: kernel, output band A, output band B and unused words" width="640">

Each square is one 32-bit word. Red is the kernel: 49 weights fill 13 words. Teal and purple are the two halves of
the output buffer: the chip fills one while it sends the other. Pale squares were never written, because this job is
smaller than the largest one. The outlined square is being read or written in this cycle.

**The waveform**

![Waveform of 18 signals over 48 cycles](docs/images/view_waveform.png)

Each row is one signal. Green lines are single bits (high means 1), blue boxes are numbers, and the red column is
the current cycle. Here `kernel_row` counts through the 7 rows of the kernel, and `C0` changes from 40 to 48 when the
next tile starts. The 8 pulses of `result_row_valid` are the finished sums leaving the array, one row of 8 at a time.
`os_we` is high while the rescaled pixels are written to AUX.

### 🖼️ Image Lab

Choose, drop or paste a picture, pick one of 15 filters and run it. The page cuts the picture into 64 × 64 tiles
and runs each one as a job on the simulated chip. It then shows a before/after slider, the time and energy on the
real chip, and a check against the gold model. Pictures stay in your browser.

![The same photo six times: original, edge detection, edge directions, neural network layer, strong blur and pencil sketch](docs/images/filter_gallery.png)

| Picture | What the filter does |
|---|---|
| Original | the photo before filtering |
| Edge detection | brighter where the brightness changes quickly, such as the whiskers and the rims of the eyes |
| Edge directions | the same edges, with a colour for the direction each one runs in |
| Neural network layer | three edge kernels, as in a network's first layer; their results are shown as red, green and blue |
| Strong blur | each pixel becomes a weighted average of its neighbours, so fine fur disappears |
| Pencil sketch | the edges, drawn dark on white |

All the filters on the page:

| Group | Filters |
|---|---|
| Photo | soft, strong, lens and motion blur, sharpen, clarity, glow, pencil sketch, emboss |
| Computer vision and AI | edge detection, edge directions, document scan, spot finder, neural network layer (weights set by hand) |
| Your own | type any kernel weights |

The chip's weights are unsigned, so a filter that subtracts or compares needs a last step after the convolution.
The page does that step, and shows it with the kernels for every filter.

### Rebuild and Check

```bash
python3 viewer/build_viewer.py          # after an RTL change; uses Yosys from PATH or LibreLane's nix store
node viewer/check_sim.js                # public tests on both designs, against the expected outputs
node viewer/check_sim.js --lanes        # also the many-chips engine used by the image lab
```

For both designs, the page's simulator gives the expected output on all 6 public and 114 custom tests. Its
cycle counts were compared with Icarus Verilog on 13 of them and are identical.

---

## Project Structure

```
.
├── rtl/                      Main design (Verilog); files.f lists the files
│   └── overlapped/           Bonus design, two jobs in flight; list in rtl/files_overlapped.f
├── tb/                       Kit testbench, unit and integration tests, gate-level script
├── tests/
│   ├── public/               6 public tests (p1–p6)
│   ├── custom/               114 team tests (c01–c114)
│   └── extra/                6 tests with resets in the middle of jobs (e01–e06)
├── model/                    Gold model (gold.py) and memory-conflict check
├── scripts/                  Result checker, test generators, simulation runners
├── config/                   LibreLane configurations and corrected SRAM .lib files
├── final/                    Signed-off main design: GDS, netlist, metrics
├── final_overlapped/         Signed-off bonus design
├── viewer/                   Chip viewer: built page, sources, builder, checker
└── docs/                     Design documents, sign-off reports, images
```

<details>
<summary><b>More detail: testbenches, scripts and flow files</b></summary>

| Path | Content |
|---|---|
| `tb/tb_conv_accel.v` | kit testbench: runs the jobs of a test back to back, records every output word and the cycles of each job |
| `tb/tb_conv_accel_ext.v` | the kit testbench plus resets in the middle of a job, for `tests/extra/` |
| `tb/sram_quiet.v`, `tb/sram_quiet_overlapped.v` | turn off the SRAM models' messages, for faster runs |
| `tb/run_gls.sh` | gate-level simulation of the submitted netlist on the public tests |
| `tb/unit/`, `tb/integration/` | block-level and integration testbenches |
| `tb/results/` | logs of the team testbenches |
| `model/bank_conflict_sweep.py` | proves that no SRAM bank gets more than 2 reads per cycle |
| `scripts/check.py` | kit checker: compares recorded and expected outputs |
| `scripts/sim/` | one runner per testbench, plus the custom and extra test suites |
| `scripts/flow/fix_sram_lib.sh` | writes `config/lib/` from the PDK's SRAM `.lib` files |
| `config/config.json`, `config/config_overlapped.json` | LibreLane settings of the two designs |
| `config/sram_reg_v4_no_synth.cells` | cells that synthesis may not use |
| `viewer/src/` | page (`app.html`, `app.js`, `lab.js`), simulator (`sim_core.js`), WebAssembly generator (`gate_engine.js`) |

</details>

---

## Getting Started

### Prerequisites

| Tool | Version | Needed for |
|---|---|---|
| Icarus Verilog | 12.0 | simulation. Run it outside the LibreLane nix-shell: Icarus 13 fails on the SRAM models |
| Python | 3 | checking results, creating tests |
| sky130A PDK (ciel) | | SRAM and cell models |
| LibreLane | 3.0.14 | RTL to GDS |
| Node.js | | only for `viewer/check_sim.js` |

Get the repository, then run every command from its root, after setting these paths:

```bash
git clone https://github.com/AhmedMaged239/VLSI_Team_.git
cd VLSI_Team_
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog/*.v"       # SRAM macro models
CELLS="$PDK/libs.ref/sky130_fd_sc_hd/verilog"               # standard-cell models
```

### RTL Simulation

```bash
iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files.f tb/tb_conv_accel.v $MACROS
vvp -n sim.vvp +test=tests/public/p1 | grep -Ev " (Reading|Writing) "         # one test
for t in tests/public/*.in; do vvp -n sim.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public                                          # pass or fail per job
```

`+test=<path>` reads `<path>.in` and writes `<path>.out`. Add `+vcd` for waveforms (GTKWave) or
`+out=<file>` to choose the output file. `grep` hides the messages of the SRAM models. `p1`–`p5` finish
within about a minute; `p6`, the reference workload, takes 6 to 8 minutes in Icarus.

### Gate-Level Simulation

The same tests on the submitted netlist:

```bash
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -s tb_conv_accel -o gls.vvp \
  tb/tb_conv_accel.v final/nl/conv_accel.nl.v \
  $CELLS/primitives.v $CELLS/sky130_fd_sc_hd.v $MACROS
for t in tests/public/*.in; do vvp -n gls.vvp +test=${t%.in}; done | grep -Ev " (Reading|Writing) "
python3 scripts/check.py tests/public
```

### Simulate One Block

```bash
sh scripts/sim/run_tb_output_side.sh          # output side alone: every output size, with and without stalls
```

It prints one line per case and ends with `TOTAL: 178 passed, 0 failed`. The other block testbenches
expect an earlier version of the RTL; see [Verification](#verification).

### Team Test Suites

```bash
# 114 custom tests, 8 at a time (uses sim.vvp from the RTL simulation above)
ls tests/custom/c*.in | sed 's/\.in$//' | xargs -P 8 -I{} sh -c 'vvp -n sim.vvp +test={} > /dev/null'
python3 scripts/check.py tests/custom

# 6 tests with resets in the middle of jobs (about 6 minutes)
sh scripts/sim/run_extra_tests.sh && tail -1 tb/results/extra/check.txt
```

### Create Your Own Test

```bash
python3 model/gold.py make tests/mine/t1 --job N=20,K=5,M=77,s=9 --job N=16,K=2,M=1,s=0
python3 model/gold.py make tests/mine/t2 --job N=24,K=7,M=200,s=14,data=ramp \
  --stall-in 30,4 --stall-out 50,8 --seed 5
```

<details>
<summary><b>Test options and testbench rules</b></summary>

**Options of `gold.py make`**

- Each `--job` adds one job; jobs run back to back in the given order.
- Job fields: `N`, `K`, `M`, `s`, `seed`, and `data` = `random` (0–255), `small` (0–7), `ones`, `max` or `ramp`.
- `--stall-in P,L`: before each input word, with probability P %, `in_valid` is 0 for 1 to L cycles.
- `--stall-out P,L`: on each cycle, with probability P %, `out_ready` is 0 for 1 to L cycles.
- `--start-delay D`: `start` of each job is raised 0 to D cycles late.
- `gold.write_test()` writes any kernel and image from Python.

**What the checker counts as a pass**

- A job passes when every output word matches and its `done` comes after its last word.
- A test passes when every job passes and the testbench reported no interface error.
- The cycles of a job are counted from its acceptance to its `done`.

**What the testbench does**

- One reset at power-up; the jobs of a test then run back to back.
- Inputs change between clock edges. `start` of the next job rises once the current job's input is sent, and
  is held until the job is accepted.
- After a job is accepted, the configuration inputs change to unrelated values. While `in_valid` is 0,
  `in_data` carries unrelated values.
- Interface errors go to `<test>.out`: outputs not 0 during reset, `out_valid` lowered or `out_data` changed
  before the transfer, `done` too early or longer than one cycle, words or `done` with no job running.
- A test stops after 1,000,000 cycles without activity or after 1,000 interface errors.

</details>

---

## Verification

| Check | Result |
|---|---|
| Public tests, RTL | **6 / 6** |
| Custom tests, RTL (limits, stalls, back-to-back jobs, each optimisation) | **114 / 114** |
| Extra tests, RTL (reset in the middle of a job) | **6 / 6** |
| Public tests, gate-level netlist | **6 / 6**, same cycle counts as the RTL |
| SRAM bank conflicts, every N, K and tile shape | never more than 2 reads per bank per cycle |
| Overlapped version, public tests | **6 / 6** RTL and **6 / 6** gate-level |

The first team design also had unit tests for every block, integration tests and a 150-job system suite,
described in the [verification report](docs/VERIFICATION_REPORT.md). Of the block testbenches, only the
output side's still passes on the current RTL (178 cases). The others expect an earlier version of the blocks
and were not updated. The current design is verified by the full-chip tests in the table.

---

## Physical Implementation

### Where Everything Is on the Chip

<p align="center">
  <img src="docs/images/chip_layout.png" alt="The submitted chip layout with its wires, five SRAM macros and block names" width="800">
</p>

The submitted layout, 2000 × 1800 µm, drawn by KLayout from the final GDS file. Only the name labels were added; each
one marks the main area of its block, and neighbouring blocks mix at their edges.

| In the picture | What it is |
|---|---|
| Large green rectangles | the storage cells of the five memories, covered by metal 2. Their own control circuits are around them |
| Textured blue-green areas | the logic. The PE array fills the right side and most of the middle, with 64 % of the flip-flops |
| Red and yellow streaks in the middle | dense wiring around the loader, which connects the image banks to the array |
| Regular yellow and purple lines | the power grid, on metal 5 and metal 4 |
| Plain grey areas | filler cells, with no logic |

Colours by layer: blue is metal 1, green metal 2, red metal 3, purple metal 4 and yellow metal 5.

**Close-up of the PE array, 60 × 45 µm**

<p align="center">
  <img src="docs/images/chip_layout_closeup.png" alt="Close-up of rows of standard cells with metal 1 and metal 2 wires" width="640">
</p>

The cells stand in rows between the thick blue power rails. Inside a cell, red is the transistor gates and brown is
the first wiring layer. The thin blue and green lines connect the cells. The repeated plain brown shapes are filler
cells. Metal 3 to 5 are hidden here, so that the cells can be seen.

### RTL-to-GDS Flow

![Flow: Verilog, synthesis, floorplan, placement, clock tree, routing, GDS, sign-off](docs/images/flow.svg)

- **Synthesis** turns the Verilog into logic cells of the sky130 library.
- **Floorplan** sets the chip size and places the five memories and the power grid.
- **Placement** gives every cell its position, and the **clock tree** brings the clock to all flip-flops.
- **Routing** draws the wires on the metal layers.
- **GDS** is the finished layout file, the one a factory would use.
- **Sign-off** checks the result: the timing is met, the layout follows the factory's rules (DRC) and it matches the
  netlist (LVS).

```bash
# inside the LibreLane environment
librelane --pdk-root ~/.ciel config/config.json                   # main design
librelane --pdk-root ~/.ciel config/config_overlapped.json        # overlapped version
```

Each run gets its own folder, `config/runs/<tag>/`, which is not committed. To follow a run from another terminal:

```bash
tail -f "$(ls -td config/runs/*/ | head -1)flow.log"
```

The run has succeeded when `config/runs/<tag>/final/` appears. The submitted run is in [`final/`](final/):

| Files | Content |
|---|---|
| `final/gds/conv_accel.gds.gz` | the layout, compressed |
| `final/nl/`, `final/pnl/` | the netlist, without and with power pins |
| `final/lef/`, `final/lib/`, `final/def/` | views for using the chip as a block in a larger design |
| `final/sdc/`, `final/sdf/`, `final/spef/` | timing constraints, delays and wire parasitics |
| `final/metrics.csv` | every number the flow measured |

### Sign-off Results

| Check | Result |
|---|---|
| Setup / hold violations (three typical corners) | **0 / 0** |
| Magic DRC / KLayout DRC | **0 / 0** |
| LVS | **0** errors |
| Layout XOR (Magic against KLayout) | **0** |
| Antenna violations | **0** |

Magic checks the PDK's SRAM macros through abstract views, a waiver explained in
[`docs/design.md`](docs/design.md) (section 5). KLayout checks the full layout, macros included. The reports are
in [`docs/signoff/`](docs/signoff/).

| Layout figure | Value |
|---|---|
| Die | 2000 × 1800 µm, 51.3 % utilisation |
| Standard cells | 97,091 |
| Flip-flops | 8,163, of which 64 % are in the PE array |
| Clock gates | 85 |

<details>
<summary><b>Main flow settings and why</b></summary>

| Setting | Value | Why |
|---|---|---|
| `VERILOG_FILES` | `dir::../rtl/*.v` | reads every file in `rtl/`, so keep only design files there |
| `CLOCK_PERIOD` | 12.5 ns | signed off with +2.014 ns of slack; LibreLane's own SDC, no custom one |
| `DIE_AREA` | 2000 × 1800 µm | room for the five macros and the logic |
| `FP_MACRO_HORIZONTAL_HALO` / `VERTICAL_HALO` | 50 / 60 µm | keeps cells and wires away from the macro edges |
| `DESIGN_REPAIR_MAX_WIRE_LENGTH`, `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH` | 600 µm | fewer repair buffers |
| `RUN_POST_GRT_DESIGN_REPAIR`, `RUN_POST_GRT_RESIZER_TIMING` | true | timing repair on the routed estimate |
| `RUN_ANTENNA_REPAIR` | false | the global-routing repair crashed (GRT-0183); detailed routing repairs antennas instead, and the check is 0 |
| `PL_RESIZER_HOLD_SLACK_MARGIN` / `GRT_RESIZER_HOLD_SLACK_MARGIN` | 0.3 / 0.4 ns | hold margin for the skew of the gated clocks |
| `EXTRA_EXCLUDED_CELLS` | `clkdlybuf4s*`, `dlymetal6s*` | leaves the `dlygate4sd*` delay cells available for hold repair |
| `SYNTH_EXCLUDED_CELL_FILE` | `sram_reg_v4_no_synth.cells` | synthesis starts from stronger gates |
| `CTS_SINK_CLUSTERING_SIZE` / `MAX_DIAMETER` | 30 / 80 µm | a cleaner clock tree |
| `GRT_ALLOW_CONGESTION` | true | detailed routing removes the remaining overflow |
| `PL_TARGET_DENSITY_PCT` | 50 | shorter wires |
| `MACROS` | PDK views, `.lib` from `config/lib/` | see the SRAM note under [Memory Architecture](#memory-architecture) |
| `PDN_MACRO_CONNECTIONS` | macro `vccd1`/`vssd1` to `VPWR`/`VGND` | the flow connects macro power, not the RTL |
| `STA_CORNERS` | three `tt_025C_1v80` corners | the macros have typical `.lib` files only |
| `PRIMARY_GDSII_STREAMOUT_TOOL` | `klayout` | the submitted GDS |
| `MAGIC_DRC_USE_GDS`, `MAGIC_DRC_MAGLEFS` | true, SRAM `maglef` views | the Magic DRC waiver |

The overlapped version's settings are in [`docs/design_overlapped.md`](docs/design_overlapped.md), section 5.

</details>

---

## Design Specifications

### Parameters

| Parameter | Range | Meaning |
|---|---|---|
| N | 16–64 | image width and height |
| K | 2–16 | kernel width and height |
| M | 1–255 | output scale |
| s | 0–31 | output shift |
| Pixels, weights | 8 bits, unsigned | |
| Accumulator | 24 bits | fits the largest sum, 256 × 255 × 255 |

### Port Interface

| Port | Direction | Bits | Description |
|---|---|---:|---|
| `clk` | in | 1 | clock, rising edge |
| `rst_n` | in | 1 | asynchronous reset, active low |
| `cfg_image_size` | in | 7 | N |
| `cfg_kernel_size` | in | 5 | K |
| `cfg_scale` | in | 8 | M |
| `cfg_shift` | in | 5 | s |
| `start` | in | 1 | requests a job; held until accepted |
| `ready` | out | 1 | a new job can be accepted |
| `done` | out | 1 | one-cycle pulse after the last output word |
| `in_data` | in | 32 | 4 pixels, the first in bits 7:0; the kernel first, then the image |
| `in_valid` / `in_ready` | in / out | 1 | input handshake |
| `out_data` | out | 32 | 4 pixels, the first in bits 7:0; row by row |
| `out_valid` / `out_ready` | out / in | 1 | output handshake |

### Memory Architecture

6 KB of the 8 KB the project allows:

| Instance | Macro | Holds |
|---|---|---|
| `g_img[0..3].u_img` | 4 × `sky130_sram_1kbyte_1rw1r_32x256_8` | the image, one bank per instance |
| `u_aux` | 1 × `sky130_sram_2kbyte_1rw1r_32x512_8` | kernel (words 0–63), output halves A (64–191) and B (192–319) |

Pixel (y, x) is stored in bank `(y + 2·(y>>2)) & 3`, word `(y>>2)·16 + (x>>2)`. This spreads neighbouring rows
over different banks, so both chains can read in the same cycle.

> **SRAM `.lib` fix.** The PDK's SRAM `.lib` files ask for a 0.04 ns input transition that no sky130 cell can
> drive (error RSZ-0090). `config/lib/` holds copies with that limit set to 0.5 ns, made by
> `sh scripts/flow/fix_sram_lib.sh`. Side effect: slower input edges are extrapolated in the timing tables.

### Timing

| Item | Value |
|---|---|
| Sign-off clock period | 12.5 ns |
| Worst setup slack, typical corner | +2.014 ns, so the effective period is 10.486 ns |
| Worst hold slack, all three corners | +0.048 ns |
| Clock domains | one |

---

## Key Design Decisions

1. **Keep the sums in place.** Each PE holds its output pixel until it is finished, so partial sums never
   travel through memory. A 16 × 16 kernel needs no extra storage or special mode.
2. **Add a second pixel chain, not more PEs.** It costs 9 flip-flops per PE (576 in total) plus the chain A/B
   select, and removes most of the array's idle time.
3. **Spread the image over four banks.** Up to 16 lanes read at once, yet no bank ever gets more than the two
   reads its ports can serve.
4. **Cut the slowest paths with registers.** Extra loader stages, registers next to the SRAM outputs and local
   copies of control bits took the period from 19.6 to 10.5 ns, for only 5 more cycles.
5. **Stop the clock where nothing happens.** With 85 clock gates, the chip uses less power at almost twice the
   speed.
6. **Sign off with margin.** The layout was built for 11.0 ns and signed off at 12.5 ns. The longer period fixed
   the last hold violations at the input pins without changing the layout.

---

## Overlapped Version (Bonus)

The bonus design accepts the next job while the current one is still computing. It keeps the same top module
and ports, so every test runs on it unchanged.

| Reference workload | Main design | Overlapped |
|---|---:|---:|
| Jobs in flight | 1 | **2** |
| Cycles | 13,296 | **11,487** (−13.6 %) |
| Clock period | **10.486 ns** | 25.292 ns |
| Time | **0.1394 ms** | 0.2905 ms |
| Area | **1.812 mm²** | 1.986 mm² |
| Power | **25.92 mW** | 29.08 mW |
| Energy | **3.61 µJ** | 8.45 µJ |
| SRAM | 6 KB | 7 KB |

It saves cycles in two ways: jobs overlap, and one transposed "cm" tile computes a single leftover output
column for all bands. It does not have the main design's pipelining and clock gates, so the main design is
still faster overall.

```bash
iverilog -g2005 -s tb_conv_accel -o sim.vvp -c rtl/files_overlapped.f tb/tb_conv_accel.v $MACROS      # RTL
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -s tb_conv_accel -o gls.vvp \
  tb/tb_conv_accel.v final_overlapped/nl/conv_accel.nl.v \
  $CELLS/primitives.v $CELLS/sky130_fd_sc_hd.v $MACROS                                                # gate level
```

Its files are in `rtl/overlapped/`, `config/config_overlapped.json` and `final_overlapped/`.

---

## Documentation

| If you want to know | Read |
|---|---|
| how the main design works, and its flip-flop count, flow, waivers and results | [Design document](docs/design.md) |
| the same for the bonus version | [Overlapped design document](docs/design_overlapped.md) |
| how the first team design was tested, block by block | [Verification report](docs/VERIFICATION_REPORT.md) |
| the raw timing, power, DRC, LVS and gate-level results | [Sign-off reports](docs/signoff/) |
| what the course asked for | [Project handout](docs/project.pdf) |

---

## Future Work

- Give the overlapped version the main design's pipelining and clock gates, to combine fewer cycles with a
  short clock period
- Support signed weights, so that edge detection and sharpening need no final step outside the chip
- Update the block-level testbenches, and the cycle monitor used by `scripts/sim/run_custom_tests.sh`, to the
  current RTL
- Estimate power from simulated switching activity instead of default activity

---

## References

- H. T. Kung, "Why Systolic Architectures?", *IEEE Computer*, vol. 15, no. 1, 1982
- [SkyWater sky130 PDK](https://github.com/google/skywater-pdk)
- [LibreLane](https://github.com/librelane/librelane), the RTL-to-GDS flow
- [OpenRAM](https://github.com/VLSIDA/OpenRAM) and its [sky130 SRAM macros](https://github.com/VLSIDA/sky130_sram_macros)
- Photo in the pictures: "Chelsea" by Stefan van der Walt (CC0), from
  [scikit-image](https://github.com/scikit-image/scikit-image)

---

## Team

**Team T07**

| <a href="https://github.com/MohamedAmir133"><img src="https://github.com/MohamedAmir133.png?size=160" width="120" alt="Mohamed Amir Ahmed"></a> | <a href="https://github.com/AnneOmer05"><img src="https://github.com/AnneOmer05.png?size=160" width="120" alt="Anne Omer Ali"></a> | <a href="https://github.com/AhmedMaged239"><img src="https://github.com/AhmedMaged239.png?size=160" width="120" alt="Ahmed Maged Mohamed"></a> | <a href="https://github.com/alaatarek319"><img src="https://github.com/alaatarek319.png?size=160" width="120" alt="Alaa Tarek Gaber"></a> |
|:---:|:---:|:---:|:---:|
| **Mohamed Amir Ahmed** | **Anne Omer Ali** | **Ahmed Maged Mohamed** | **Alaa Tarek Gaber** |
| [@MohamedAmir133](https://github.com/MohamedAmir133) | [@AnneOmer05](https://github.com/AnneOmer05) | [@AhmedMaged239](https://github.com/AhmedMaged239) | [@alaatarek319](https://github.com/alaatarek319) |
