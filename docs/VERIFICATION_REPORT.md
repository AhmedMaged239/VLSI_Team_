# Verification Report: conv_accel (full integration + corner tests)

This file explains, in simple words, **what was done**, **why**, and **what the results are**.
You do not need to read the Verilog to understand it. Every test has a short name like `N1`
or `C3`:

- `N` = **normal** test (a usual job).
- `C` = **corner** test (an edge case, a limit, or a strange situation).

---

## 1. Short summary

- The controller (`ca_controller`) was added, and the **whole accelerator is now connected** in
  `rtl/conv_accel.v`.
- The **6 public kit tests pass** (6 of 6), with the real kit testbench and `scripts/check.py`.
- A **new system test suite** (29 tests, 150 jobs) also passes, together with **16 corner tests on
  the whole chip**.
- Every finished block has unit tests. **New corner tests were added** to all of them.
- **No RTL bug was found.** One build bug was found and fixed (`rtl/files.f`, see section 3).
- Nothing was committed or pushed to GitHub.

| Testbench (runner) | What it tests | Result |
|---|---|---|
| `run_tb_input_side.sh` | input side alone (98 jobs + 6 new corner tests) | 104 passed, 0 failed |
| `run_tb_quant.sh` | one rescaling unit (3 cases + 6 new corner tests) | 9 passed, 0 failed |
| `run_tb_pe.sh` (new) | one processing element | 10 passed, 0 failed |
| `run_tb_array.sh` (new) | 8 x 8 array with drain | 9 passed, 0 failed |
| `run_tb_loader_array.sh` | loader + array (14 cases + 6 new corner tests) | 20 passed, 0 failed |
| `run_tb_output_stage.sh` | output stage (72 cases + 6 new corner tests) | 78 passed, 0 failed |
| `run_tb_output_side.sh` | output side (172 cases + 6 new corner tests) | 178 passed, 0 failed |
| `run_tb_controller.sh` (new) | the new controller | 11 passed, 0 failed |
| `run_tb_input_path.sh` | stage-1 integration (91 jobs) | PASS |
| `run_tb_output_path.sh` | output path integration (21 cases) | PASS |
| `run_tb_array_output.sh` | loader -> array -> output integration (20 cases) | PASS |
| `run_tb_conv_accel.sh` (new) | **whole chip**: 150 jobs + 16 corner tests | 166 passed, 0 failed |

---

## 2. What was in the repository at the start

Before changing anything, I read every file in `rtl/` and ran every test script. This is the
status of each block:

| Block | File | Status at the start | Status now |
|---|---|---|---|
| Input side | `rtl/input_side.v` | COMPLETE | COMPLETE, more tests |
| Rescaling unit | `rtl/ca_quant.v` | COMPLETE | COMPLETE, more tests |
| Processing element | `rtl/ca_pe.v` | COMPLETE (no test of its own) | COMPLETE, new unit test |
| 8x8 array | `rtl/ca_array.v` | COMPLETE (no test of its own) | COMPLETE, new unit test |
| Loader (array feeder) | `rtl/ca_loader.v` | COMPLETE | COMPLETE, more tests |
| Output stage | `rtl/ca_output_stage.v` | COMPLETE | COMPLETE, more tests |
| Output side | `rtl/ca_output_side.v` | COMPLETE | COMPLETE, more tests |
| Temporary controller | `rtl/controller_temp.v` | STUB (for testing only) | moved to `tb/integration/stage1/` |
| Real controller | `rtl/ca_controller.v` | MISSING | COMPLETE (your code), new unit test |
| Top module | `rtl/conv_accel.v` | PARTIAL (only input side + SRAMs; back end tied to 0) | COMPLETE (everything connected) |
| Verification plan | `docs/VERIFICATION_AND_TEST_PLAN.md` | MISSING | not written; this report and the test headers replace it |

Tools used: Icarus Verilog 12.0 (`iverilog -g2005`, `vvp`) and python3, inside WSL Ubuntu-24.04
(the PDK SRAM models are in `~/.ciel` there).

---

## 3. Problems found (and what was done)

### 3.1 `rtl/files.f` had no newline at the end (build bug, FIXED)

- **What happened:** the last line of `rtl/files.f` (`rtl/conv_accel.v`) had no end-of-line
  character. Icarus Verilog 12 then stops with `ERROR: File name not terminated`.
- **Effect:** `run_tb_input_path.sh` failed to compile, and so did the kit command in the README
  (`iverilog ... -c rtl/files.f ...`). Note that the old log in git still said "PASS", because
  the script stopped before it could write a new log.
- **Where it came from:** commit `87fef3b`.
- **Fix:** one newline character was added. You approved this fix.

### 3.2 `tb_input_path` only works with the stage-1 top

- `tb/integration/tb_input_path.v` was written for "integration stage 1". It **forces** the
  loader wires, and it expects `done` as soon as the input is stored.
- With the real controller, `done` comes only after the last **output** word. So this test
  cannot run on the new full top.
- **What was done:** the old stage-1 top was frozen as `tb/integration/stage1/conv_accel_stage1.v`,
  and `controller_temp.v` was moved to the same folder. `run_tb_input_path.sh` now compiles
  those files. The test still passes, and `rtl/` now holds only real design files. This matters
  because LibreLane reads every file in `rtl/`.

### 3.3 Simulation of the whole chip is slow

- The full chip simulates at about 150 clock cycles per second in Icarus. A job with N=64 and K=16
  takes about 18,500 cycles, so about 2 minutes.
- On top of that, the SRAM models print one line for **every** read and write.
- **What was done:**
  - `tb/sram_quiet.v` turns off these messages, without changing the kit testbench file.
  - The system tests are split into 29 small tests and run **in parallel** (one per CPU core).
  - The whole system suite takes about 10 minutes.

### 3.4 A design assumption (not a bug): `rd_en` of the output side

- In `ca_output_side`, `rd_en` is built directly (combinationally) from the inputs `run` and
  `band_ready`. It is not gated by `rst_n` inside the block.
- In the full chip this is fine: both inputs come from `ca_controller` registers, which have an
  asynchronous reset. So `rd_en` is 0 during reset (checked by the system corner test C5).
- I found this because the unit corner test C3 first failed. The test was driving `run=1` during
  reset, which the real controller never does. The test was then fixed to behave like the real
  controller.
- **Keep this rule:** whatever drives `run` and `band_ready` must be 0 during reset.

### 3.5 Bugs in my own new tests (fixed, for honesty)

While writing the new tests, a few of them first failed because of mistakes **in the test**, not in
the RTL:

- a check one clock cycle too early (PE test N1/C3, controller C3);
- two pieces of test code driving the same signal (controller C4);
- a check that read a value after the next job had changed it (controller C8).

All were fixed in the test code. **No RTL file was changed to make a test pass.**

---

## 4. How the full chip is connected (`rtl/conv_accel.v`)

```
in_data -> ca_input_side -> image banks IMG0..3 (port 0 write)      kernel -> AUX (port 0 write)
                                   |
ca_controller --window steps--> ca_loader <- IMG0..3 port 1 (+ port 0 second read), AUX port 1 (weights)
                                   |
                               ca_array (64 x ca_pe) --rows of 8 sums--> ca_output_stage (4 x ca_quant)
                                                                              | AUX port 0 (band writes)
                                                                         ca_output_side <- AUX port 1
                                                                              |
                                                               out_data / out_valid / out_ready
```

Rules for the shared SRAM ports (the same rules the block designers wrote in their comments):

| Port | Users | Who wins |
|---|---|---|
| image bank port 0 | input side (write), loader (second read) | the loader; its read enable is the input side's `p0_busy`, so the input side waits |
| image bank port 1 | loader (read) | only one user |
| AUX port 0 | input side (kernel words), output stage (band words) | never at the same time: no tile starts before `kernel_stored` |
| AUX port 1 | loader (weights), output side (band reads) | the loader (the array cannot wait); the output side gets `p1_busy` and waits |

Controller -> blocks:
- `job_accept` clears every block.
- `output_size` (No) and `output_word_count` go to the output blocks.
- `scale_factor` and `shift_amount` go to the output stage.
- `band_ready` goes to the output side.

Blocks -> controller:
- `kernel_stored` and `image_rows_stored` (input side);
- `band_written` (output stage);
- `band_released` and `all_words_sent` (output side).

---

## 5. All tests, block by block

How to read the tables: **"Bug it catches"** says what would go wrong in the chip if this case was
broken. **NEW** marks a test added in this work.

### 5.1 Input side: `tb/unit/tb_ca_input_side.v`

The 91 old jobs are unchanged: every N from 16 to 64, every K, gaps, port 0 busy, all-255 then
all-0. These were added at the end:

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 NEW | N=19: one input word makes **two** SRAM writes into the **same bank 3**, while the loader holds bank 3 for 20 cycles | a write lost or done in the wrong order; `rows_done` counted too early, so a tile would read a row that is not stored yet |
| C2 NEW | reset in the middle of a job (assembly register and queue are full), then a new all-0 job | old bytes from the stopped job written into the new image |
| C3 NEW | N=64/K=16 all-255, then N=17/K=2 all-0, with no reset | values of the old job (N, kernel count, `kernel_done`) not cleared when the size changes |
| C4 NEW | no X/Z on any output or on the address/data/mask of any write | X going into the SRAM, or a control signal that is unknown |
| C5 NEW | N=64: `rows_done` reaches 64; K=16: 64 kernel words, `kernel_done` at address 63 | a 6-bit counter would wrap at 64; a wrong last kernel address |
| C6 NEW | the loader holds port 0 of **all four** banks for 50 cycles | an input word lost when the write queue cannot empty |

### 5.2 Rescaling unit: `tb/unit/tb_ca_quant.v` (`+corners`)

The old Python cases (corners, random) are unchanged. In the new corner tests, the expected value is
computed **inside the testbench** with a different formula: `floor((2*acc*M + 2^s) / 2^(s+1))`.

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 NEW | acc = 16,646,400 (largest sum), M=255, s=31 -> 2 | the sum `acc*M + 2^30` needs **33 bits**; with 32 bits the answer would be wrong |
| C2 NEW | s = 0: 254, 255, and 256 or more -> 255 | a wrong rounding term when s=0; a missing clamp at 255 |
| C3 NEW | exact .5 for every s from 1 to 31 rounds **up**; just below .5 rounds down | wrong rounding direction |
| C4 NEW | every M (1..255) x every s (0..31) at 5 important sums (38,760 sums) | any (M, s) pair with a bad shift or clamp |
| C5 NEW | a new extreme sum every clock cycle | the two pipeline stages mixing values of neighbour sums |
| C6 NEW | the output is never X for a valid sum | X from a non-reset register |

### 5.3 Processing element: `tb/unit/tb_ca_pe.v` (NEW file)

| ID | What it checks | Bug it catches |
|---|---|---|
| N1 | a 3x3 tile: the result is right and appears exactly 2 clock edges after the last MAC | wrong sum or wrong timing |
| N2 | two tiles back to back with no empty cycle between | the new sum not restarting at `first` |
| C1 | 256 x 255 x 255 = 16,646,400 | overflow of the 24-bit sum |
| C2 | empty cycles (valid=0) with X data inside a tile | X or junk added to the sum |
| C3 | "finish" and "shift" in the same cycle | the PE losing its own result |
| C4 | shift takes the value from above; with no shift the value stays | drain broken |
| C5 | reset in the middle of a tile | control bits not cleared at once |
| C6 | after reset the control bits are 0, not X | X in the array control |
| C7 | every output equals the input of the previous cycle | wrong systolic timing (one hop per cycle) |
| C8 | `first` and `last` on the same MAC | the sum not starting from 0 |

### 5.4 8x8 array: `tb/unit/tb_ca_array.v` (NEW file)

The testbench plays the loader exactly as `ca_loader.v` describes its timing. The expected sums are a
simple convolution. The exit cycle is checked exactly: `s_L + 17 + 2k`.

| ID | What it checks | Bug it catches |
|---|---|---|
| N1 | one K=3 tile: 8 exits, row 7 first, 2 cycles apart, right values | wrong drain order or timing |
| N2 | K=16, all 255: every PE = 16,646,400 | overflow |
| C1 | six K=2 tiles back to back (only 18 cycles apart, the closest possible) | the drain of one tile damaged by the next tile |
| C2 | K=2 tiles with gaps of 1 to 6 cycles | the drain restarting at a bad moment |
| C3 | X on all data while valid=0 | X getting into the sums |
| C4 | reset in the middle of a drain | stray exits after reset |
| C5 | all-255, then all-0, then all-1 tiles | old sums left in the PEs |
| C6 | no exit when there is no tile | false `result_row_valid` |
| C7 | tiles of K=5, 2, 7, 3 back to back | problems when tile lengths change |

### 5.5 Loader: `tb/unit/tb_loader_array.v` (`+corners`)

The old 14 cases are unchanged. In the new corner tests the testbench drives window steps by hand and
checks every lane, every cycle. The SRAM model gives X when there is no read, so stale data is caught.
A mutation check (a deliberately wrong expected pixel) made 5 of the 6 tests fail. This shows the
checks really work.

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 NEW | two lanes read the same bank in one cycle: lane 0 gets port 1 (address 0x02), lane 4 gets port 0 (address 0x10) | wrong port given to a lane, or the wrong data taken |
| C2 NEW | N=20: lanes outside the image do not read and send 0 | junk pixels at the image border |
| C3 NEW | 40 cycles of invalid steps with junk fields | reads or weights when nothing should happen |
| C4 NEW | K=16, weights 252..255: one read of AUX address 63, bytes 0..3 | wrong last kernel word |
| C5 NEW | 8 steps on one row: only 2 reads per lane | too many SRAM reads (port conflicts) or wrong reuse of the word |
| C6 NEW | reset in the middle of a stream | reads continuing after reset |

### 5.6 Output stage: `tb/unit/tb_ca_output_stage.v` (`+corners`)

The old 72 cases are unchanged. New corner tests (data and expected pixels made inside the testbench):

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 NEW | No=63, M=255, s=31, extreme sums: 8 bands, mask `0111` on the last column, no gaps | wrong mask or band at the border; band pulse overlapping the next band |
| C2 NEW | No=57: last tile is one column wide, last band one row high | writing words that are completely outside the output |
| C3 NEW | reset with words inside the quantiser pipeline | writes after reset |
| C4 NEW | a new job after a job that stopped half-way | tile position not cleared by `accept`, so words go to the wrong address |
| C5 NEW | no X on any write | X written into AUX |
| C6 NEW | M=1, s=0, sums 250..265; No=16 (one band) | clamp edge, single-band job |

### 5.7 Output side: `tb/unit/tb_ca_output_side.v` (`+corners`)

The old 172 cases are unchanged. New corner tests:

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 NEW | No=63: 993 words, `all_sent` exactly with word 993 | 10-bit word counter problems, wrong `done` time |
| C2 NEW | receiver not ready for 500 cycles | output word changing while waiting; bytes lost |
| C3 NEW | reset while a word waits | `out_valid` staying 1; old bytes left in the aligner |
| C4 NEW | AUX port 1 busy for 200 cycles | reading while the loader owns the port |
| C5 NEW | no X on `out_data` / `rd_addr` | X sent to the outside |
| C6 NEW | No = 1, 2, 3, 5 back to back | wrong packing of very small outputs (rows joined inside one word) |

### 5.8 Controller: `tb/unit/tb_ca_controller.v` (NEW file)

The testbench plays all the other blocks. It knows the exact expected list of window steps.

It checks both interlocks two ways:
- **Safety:** a tile never starts too early.
- **Liveness:** a tile starts the very next cycle when it is allowed.

| ID | What it checks | Bug it catches |
|---|---|---|
| N1 | N, K, M, s and all derived values are latched on accept; later cfg changes do nothing | using cfg values after accept |
| N2 | N=20, K=3: exact window-step sequence, no gap inside a tile | wrong row/column/weight index; broken systolic skew |
| C1 | No=63 (3969 bytes, 993 words), No=1 (64 kernel words), No=49 (601 words) | counter widths too small |
| C2 | rows arrive slowly, kernel late | a tile reading a row that is not stored yet |
| C3 | slow output side: band 2 waits for band 0 to be released | overwriting a band that is not sent yet |
| C4 | `band_ready` set and cleared correctly ("written" wins) | lost band, or a band sent twice |
| C5 | `done` one cycle; `start` held high gives only one job | double accept |
| C6 | reset in the middle of a tile | steps continuing after reset |
| C7 | big job, then small job, no reset | scheduler not starting from tile 0 |
| C8 | K=16: weight index 0..255, `last` at 255 | 8-bit index wrap problems |
| C9 | no X on any output | X in the control |

### 5.9 Whole chip: `scripts/sim/run_tb_conv_accel.sh`

**Part 1: kit testbench** (`tb/tb_conv_accel.v`, not changed) with `scripts/check.py`:

| Test | What it covers |
|---|---|
| public p1..p6 | the course's public tests |
| S1_sweep_n_0..6 | every N from 16 to 64 (every row alignment and tile count) |
| S2_sweep_k_* | every K from 2 to 16, at N = 16, 17 and 63 |
| S3_extreme_* | all-255 with clamp; the 33-bit sum (-> 2); rounding to 0; No=63 (993 words); No=1; exact .5 |
| S4_poison_a/b | all-255 job, then all-0 / all-1 jobs, with no reset (old data must not survive) |
| S5_stall_in | input almost never valid: tiles must wait for rows |
| S6_stall_out | receiver almost never ready: bands wait for a free half (ping-pong) |
| S7_mixed, S8_random_0..2 | stalls on both sides, start delay, random sizes and data |

**Part 2: corner tests on the whole chip** (`tb/integration/tb_conv_accel_corners.v`, NEW). The
expected output is computed inside the testbench (independent of `gold.py`):

| ID | What it checks | Bug it catches |
|---|---|---|
| C1 | all outputs 0 during reset (even if inputs are active) | spec violation |
| C11 | idle: junk on the input is never taken | words taken with no job |
| N1, N2 | normal jobs, also with 30% stalls | basic function |
| C2 | no X on any output, all cycles | X at the chip pins |
| C3 | `start` held high during a job: one accept only | double job |
| C4 | reset in the middle of the input stream, then a new job | state left from the stopped job |
| C5 | reset while an output word waits | `out_valid` stuck |
| C6 | receiver not ready for 3000 cycles | data changing while waiting; deadlock between bands |
| C7 | all-255 -> all-0 -> all-1 jobs | stale data anywhere in the chip |
| C8 | acc = 16,646,400, M=255, s=31 -> every pixel 2 | 33-bit rounding sum |
| C9 | No = 63: 993 words, `done` after the last | word counter |
| C10 | N = K = 16: one output pixel | smallest output |
| C12 | exact .5 rounds up | rounding direction |
| C13 | N=64, K=16, s=0, 50% stalls | biggest job under pressure |
| C14 | one `done` per job, nothing while idle | extra `done` |

---

## 6. How to run

From the repository root, in the environment with iverilog, python3 and the PDK:

```bash
sh scripts/sim/run_all_tb.sh            # everything, one PASS/FAIL line per testbench (~25 minutes)
sh scripts/sim/run_tb_conv_accel.sh     # only the whole chip (~10 minutes, uses all CPU cores)
sh scripts/sim/run_tb_controller.sh     # one unit test (each one takes seconds to a few minutes)
```

The kit commands in the README (`iverilog ... -c rtl/files.f ...`, `scripts/check.py`) work again.

Every log ends with `TOTAL: X passed, Y failed`:

| Log | Testbench |
|---|---|
| `tb/results/unit/tb_ca_input_side.log` | input side |
| `tb/results/unit/tb_ca_quant.log` | rescaling unit |
| `tb/results/unit/tb_ca_pe.log` | processing element |
| `tb/results/unit/tb_ca_array.log` | 8x8 array |
| `tb/results/unit/tb_loader_array.log` | loader + array |
| `tb/results/unit/tb_ca_output_stage.log` | output stage |
| `tb/results/unit/tb_ca_output_side.log` | output side |
| `tb/results/unit/tb_ca_controller.log` | controller |
| `tb/results/system/tb_conv_accel.log` | whole chip |

---

## 7. Results (copied from the logs)

The final lines of every log are shown below.

Full regression, `sh scripts/sim/run_all_tb.sh` (Icarus Verilog 12.0, WSL Ubuntu-24.04):

```
PASS  run_tb_input_side
PASS  run_tb_quant
PASS  run_tb_pe
PASS  run_tb_array
PASS  run_tb_loader_array
PASS  run_tb_output_stage
PASS  run_tb_output_side
PASS  run_tb_controller
PASS  run_tb_input_path
PASS  run_tb_output_path
PASS  run_tb_array_output
PASS  run_tb_conv_accel
exit=0
```

The last `TOTAL` line of each log:

```
tb/results/unit/tb_ca_input_side.log:    TOTAL: 104 passed, 0 failed
tb/results/unit/tb_ca_quant.log:         TOTAL: 9 passed, 0 failed
tb/results/unit/tb_ca_pe.log:            TOTAL: 10 passed, 0 failed
tb/results/unit/tb_ca_array.log:         TOTAL: 9 passed, 0 failed
tb/results/unit/tb_loader_array.log:     TOTAL: 20 passed, 0 failed
tb/results/unit/tb_ca_output_stage.log:  TOTAL: 78 passed, 0 failed
tb/results/unit/tb_ca_output_side.log:   TOTAL: 178 passed, 0 failed
tb/results/unit/tb_ca_controller.log:    TOTAL: 11 passed, 0 failed
tb/results/system/tb_conv_accel.log:     TOTAL: 166 passed, 0 failed
tb/results/integration/tb_input_path.log: RESULT: PASS
```

Public kit tests through the real top (part of `tb_conv_accel.log`):

```
p1 job 0 (N=16 K=3 M=1 s=0): PASS, 229 cycles
p2 job 0 (N=20 K=4 M=139 s=18): PASS, 493 cycles
p3 job 0 (N=32 K=13 M=193 s=22): PASS, 2596 cycles
p4 job 0 (N=16 K=2 M=176 s=16): PASS, 207 cycles
p4 job 1 (N=40 K=7 M=155 s=20): PASS, 2662 cycles
p4 job 2 (N=16 K=3 M=1 s=0): PASS, 229 cycles
p5 job 0 (N=24 K=5 M=172 s=19): PASS, 975 cycles
p6 job 0 (N=64 K=3 M=129 s=17): PASS, 2257 cycles
p6 job 1 (N=64 K=16 M=138 s=22): PASS, 18510 cycles
tests passed: 6 of 6
```

---

## 8. What is still open

- **Gate-level simulation** and the **LibreLane flow** (timing, area, DRC/LVS) were not run in this
  work. The README has the commands for them.
- `docs/VERIFICATION_AND_TEST_PLAN.md` does not exist. This report and the comment block at the top
  of every testbench describe all tests.
- Simulation speed: if the team wants faster runs, the largest cost is the big combinational blocks
  (loader allocation, input-side byte walk) in Icarus. This is a simulation issue only.
