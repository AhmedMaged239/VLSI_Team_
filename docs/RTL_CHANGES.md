# RTL changes: from the first version to v3

What we changed in the RTL, why, and what each change gained.
Status: 19 Dec 2026. The detailed numbers of every flow run are in `docs/RUN_LOG.md`.

---

## 1. The design in one minute

- The chip computes a **convolution**: it slides a K x K kernel (the weights) over an N x N image.
- The work is done by an **8 x 8 grid of small calculators (PEs)**. In every clock tick each PE does one multiply-and-add: `sum = sum + weight x pixel`.
- The output image is cut into **8 x 8 squares called tiles**. The grid computes one tile: each PE computes one output pixel of it.
- A tile is computed **one kernel row at a time**. We call one kernel row of one tile a **stream**. A tile with K = 16 has 16 streams.
- **Weights** enter at the top of the grid and move down one PE per tick. **Pixels** enter at the right and move left one PE per tick.
- The image is stored in **4 SRAM memories (banks)**. Each bank has **2 doors (ports)**, so at most 2 reads from the same bank per tick.
- The **loader** reads the SRAMs and feeds pixels and weights into the grid. The **controller** decides when each stream may start.

**How speed is scored:** time = **cycles** (ticks needed for the test workload) x **effective period** (how long one tick really has to be).
So there are only two ways to be faster:

1. **fewer cycles**: changes C1, C2, C3 and the two pixel chains;
2. **shorter ticks**: the door-assignment fix and v3.

---

## 2. Scoreboard

PPA workload p6 (two jobs: N = 64 with K = 3, and N = 64 with K = 16).

| Version (run) | RTL change | Cycles | Effective tick | Time | Area | Energy |
|---|---|---|---|---|---|---|
| First version (team_bb2) | (start) | 20,767 | 19.6 ns | 0.408 ms | 1.662 mm² | 13.56 µJ |
| C1 + C2 + C3 (c123_antfix2) | fewer wasted cycles | 17,588 | 18.8 ns | 0.330 ms | 1.664 mm² | 8.25 µJ |
| Two chains (c2chain_d) | two pixel lanes per PE | 13,291 | failed timing by 0.19 ns | | | |
| Door-assignment fix (c2chain_e) | faster bank-door decision | 13,291 | 19.6 ns | 0.260 ms | 1.752 mm² | 7.43 µJ |
| Flow settings only (cgtd_22b) | none (clock gating, smarter placement, clock 22) | 13,291 | 17.8 ns | 0.236 ms | 1.728 mm² | 6.95 µJ |
| Flow settings only (cgtd_18) | none (clock 18) | 13,291 | 16.0 ns | 0.213 ms | 1.753 mm² | 7.74 µJ |
| **v3 (v3_18)** | **catch the SRAM data in registers** | **13,288** | **11.7 ns** | **0.155 ms** | **1.769 mm²** | **4.19 µJ** |

From the first version to v3: **2.6x faster and 3.2x less energy**, for 6 % more area.
(v3_18: checked up to step 57; the full run and the gate-level simulation are still to come.)

---

## 3. The changes, one by one

### C1: wait only for the image rows you need (fewer cycles)

**Before.** A tile could only start when *all* image rows it would ever use were already stored. For K = 16 that is 23 rows. At the start of a job the grid sat idle while 23 rows (368 cycles) were loaded.

**After.** Each stream checks only the rows *it* needs. Stream i reads rows R0 + i ... R0 + i + 7, so the first stream can start after only 8 rows. The next streams follow as their rows arrive.

*Like starting to cook when the first ingredients arrive, instead of waiting for the whole delivery.*

- **File:** `ca_controller.v`
- **Gain:** about 240 cycles at the start of a K = 16 job, and a few cycles earlier on every band of small kernels.

### C2: pack the thin last band into one tile (fewer cycles)

**Before.** Output size = N - K + 1. For N = 64, K = 16 that is 49 x 49. The bands of 8 rows go 0-7, 8-15 ... 40-47, and the last band (row 48) has only **one** real row. It still used 7 full tiles, and 7 of every 8 grid rows computed garbage that was thrown away.

**After.** One single tile computes that whole row: grid row 0 computes columns 0-7, grid row 1 columns 8-15, and so on. **7 tiles become 1.**

- **Files:**
  - `ca_controller.v`: when to do it;
  - `ca_loader.v`: lane r reads 8r columns further;
  - `ca_output_stage.v`: where to write the results.
- **Extra rule:** in this packed tile all lanes read the same image row, so it waits until the other streams have finished reading. Otherwise one bank could get 3 reads in one tick (it only has 2 doors).
- **Gain:** about 2,200 cycles on the K = 16 job. It works whenever (N - K + 1) leaves exactly one row in the last band.

### C3: shorter last-column tiles (fewer cycles)

**Before.** A stream always took K + 7 ticks. The 7 extra ticks let the pixels slide across all 8 columns of the grid. But the last tile of a band often has only a few real columns (for an output width of 49, only **1** column).

**After.** If only c columns are real, the stream stops after K + c - 1 ticks (never fewer than 8). For K = 16 and 1 real column: 16 ticks instead of 23.

- **File:** `ca_controller.v`
- **Gain:** about 670 cycles on the K = 16 job.

**C1 + C2 + C3 together: 20,767 → 17,588 cycles (-15 %), energy 13.56 → 8.25 µJ.**

### Two pixel chains (the big cycle saving)

**Before.** A stream had to finish completely (K + 7 ticks) before the next one could start. In the last 7 ticks the weights are already done; the pixels are only sliding to the far columns. So part of the grid was idle in those ticks.

**After.** Every PE has **two pixel lanes, A and B**.
- Streams take turns: stream 0 on lane A, stream 1 on lane B, stream 2 on lane A again, and so on.
- A new stream starts **P ticks** after the previous one, while the previous one is still finishing on the other lane.
- Each weight carries **one extra bit** that says "my pixel is on lane A" or "on lane B", and the PE multiplies the right one.
- It is still one multiplication per PE per tick, so the handout's rules are kept.

| K | 2-5 | 6-8 | 9-10 | 11-12 | 13-14 | 15-16 |
|---|---|---|---|---|---|---|
| P (ticks between streams) | 6 | 8 | 10 | 12 | 14 | 16 |

For K = 16 a tile now takes 16 x 16 = 256 ticks instead of 16 x 23 = 368.

- **Files:**
  - `ca_pe.v`: second pixel register and a selector;
  - `ca_array.v`, `conv_accel.v`: the extra wires;
  - `ca_loader.v`: 16 lanes instead of 8;
  - `ca_controller.v`: two stream slots and the new start rules.
- **Cost:** 9 more flip-flops in every PE, twice the loader lanes; area about +5 %.

**A needed side fix: the new bank map.** With two streams at once, up to 16 lanes read the image in the same tick. With the old map (which row goes in which bank), 3 lanes could hit the same bank, and a bank only has 2 doors.
- The new map is `bank = (row + 2 x (row / 4)) mod 4`.
- With one more rule on the gap between streams (rule I7), **no bank ever gets more than 2 reads**.
- We checked this with a Python program that tries every N, K, tile shape and gap.
- The writer (`input_side.v`) and the reader (`ca_loader.v`) must use the same map, so both files changed.

**Result: 17,588 → 13,291 cycles (-24 %).** But this version (c2chain_d) **failed timing by 0.19 ns**, which led to the next fix.

### Door-assignment fix, "log-depth allocation" (shorter ticks)

**The problem.** Every tick the loader decides which lane gets which door of each bank: the first lane that asks gets door 1, the second gets door 0.
- The old code checked the 16 lanes **one after the other, like a queue**: lane 0? lane 1? lane 2? ... 16 steps in a row.
- That decision also controls `in_ready`, the chip's "I can take input" signal to the outside, which must be ready early in the tick.
- With 16 lanes the queue was too slow.

**The fix.** All lanes check at the same time. "Am I the first one?" is the same as "nobody before me is asking", and the chip can answer that for every lane in parallel. *Like a tournament bracket instead of a queue: about 4 rounds instead of 16 steps.* The answer is exactly the same as before; only the logic is faster.

- **File:** `ca_loader.v`
- **Result (c2chain_e):** timing clean, 0.260 ms, 7.43 µJ.

### Flow settings, no RTL change (shorter ticks)

These are settings in the config file; the RTL stayed the same:

- **Clock gating.** Flip-flops that keep their value get their clock switched off. That means less power and fewer selector cells.
- **Timing-driven placement.** The tool places the cells on slow paths closer together.
- **Faster clock:** 25 → 22 → 18 ns.
- **Larger hold margins (0.45 / 0.40 ns).** These were needed because clock gating made some paths "too fast" (hold problems).

Results: cgtd_22b 0.236 ms / 6.95 µJ, and cgtd_18 0.213 ms / 7.74 µJ.
**Why energy went *up* at clock 18:** see "Why v3 also saves energy" below.

### v3: catch the SRAM data in a register right away (shorter ticks and less energy)

**The problem (found in the timing report of cgtd_18).** Two paths set the tick length.

1. **SRAM data path.** The SRAM hands out its data in the **middle** of the tick (after the falling clock edge). From there the data still had to:
   - travel a long wire across the chip, and
   - pass 4 selectors: which bank, which door, which lane, which byte,

   all before the next tick. That is only **half a tick** for all of that work, so the whole tick had to be long: effective tick ≈ clock/2 + 7 ns.
2. **`in_ready` path.** The door assignment went straight to the `in_ready` output pin, which only gets 80 % of the tick.

**The fix** (only `ca_loader.v`; folder `rtl_v3/`):

1. **Capture registers.** The raw SRAM data is stored in a register at the very next tick, with no selector in between.
   - The selecting happens in the following tick, which is a full tick.
   - A capture register only loads when its bank was actually read, so clock gating can switch it off the rest of the time.
2. **Registered requests.** The door assignment is stored in a register first. The SRAM doors and `in_ready` are driven from that register, so the slow decision no longer reaches the output pin in the same tick.

*Like a relay race: instead of one runner who must sprint the whole way in half the time, a second runner takes over at the next tick.*

- **Cost:**
  - the data arrives 2 ticks later. That is only a delay at the start; the total for p6 even went down by 3 cycles;
  - **613 more flip-flops** (6,009 → 6,622): area +0.9 %.
- **Result (v3_18, clock 18):**
  - effective tick **16.0 → 11.7 ns**;
  - time **0.213 → 0.155 ms (-27 %)**;
  - energy **7.74 → 4.19 µJ (-46 %)**.
- **Tested so far:** the 6 public tests pass in RTL simulation. The full run and the gate-level simulation are still to be done.

**Why v3 also saves energy.**
- The tool reports power for the clock period we set (18 ns), but time is counted with the effective tick. That works out to:

  `energy ≈ cycles x energy per tick x (effective tick ÷ clock period)`

  - Before v3: 16.0 ÷ 18 = **0.89** (the tick was almost fully used up by the slow SRAM path).
  - With v3: 11.7 ÷ 18 = **0.65**.
- That is also why going from clock 22 to 18 *raised* the energy before v3: the slow SRAM path kept the effective tick close to the clock period.
- **On top of that, the estimated power dropped** from 36.3 to 27.0 mW.
  - The tool estimates power **without simulating**, from assumed switching rates.
  - The SRAM data now stops at capture registers that only load after a read, so the tool assumes the logic behind them (the lanes and the grid) switches less.
  - Part of this saving is how the tool estimates. But it is the same `power__total` number the grading reads.

**What we did *not* take from the teammate's bigger version.** Their version also had:
- an extra register stage (D1),
- copies of the control flip-flops in every PE,
- changes in the controller and the input side.

At clock 18 those paths already fit in the tick (about 11-12 ns). They would only add about 900 flip-flops, and so more power.

---

## 4. Which files changed in which step

| File | C1 | C2 | C3 | Two chains | Bank map | Door fix | v3 |
|---|---|---|---|---|---|---|---|
| `ca_controller.v` | ✔ | ✔ | ✔ | ✔ | | | |
| `ca_loader.v` | | ✔ | | ✔ | ✔ | ✔ | ✔ |
| `ca_pe.v` | | | | ✔ | | | |
| `ca_array.v` | | | | ✔ | | | |
| `conv_accel.v` | | | | ✔ | | | |
| `input_side.v` | | | | | ✔ | | |
| `ca_output_stage.v` | | ✔ | | | | | |
| `ca_output_side.v`, `ca_quant.v` | | | | | | | |

`ca_output_side.v` and `ca_quant.v` never changed.

## 5. What stayed the same (the handout's hard rules)

- Top module `conv_accel` with exactly the given ports; Verilog-2005.
- Exactly 8 x 8 identical PEs, neighbour-only links, one hop per tick. Every multiply-and-add is done in the grid.
- The image and buffers are only in the SRAM macros, 6 KB of the 8 KB limit. No flip-flop buffers for bulk data: the capture registers hold just one word per bank door.
- Every check runs (Magic and KLayout DRC, LVS, antenna, XOR).
