# CMPG307 Design Document — Team `<TEAM_ID>`

## 1. Team Contributions

* **Member 1 (Name & ID):** `pe.v`, `systolic_array.v`, `output_stage.v`, arithmetic unit tests.
* **Member 2 (Name & ID):** `input_side.v`, `output_side.v`, stall and packing tests.
* **Member 3 (Name & ID):** `mem_subsystem.v`, SRAM `.lib` patch, macro integration.
* **Member 4 (Name & ID):** `controller.v`, `conv_accel.v`, LibreLane `config.json`, gate-level sim, this document assembly.

## 2. Architecture and Design Decisions

Fill this after locking choices in [`DESIGN_CHOICES.md`](DESIGN_CHOICES.md). Each decision needs **numbers** (bytes, cycles, area).

### 2.1 Compute core and dataflow

* Dataflow chosen: (weight-stationary / output-stationary / input-stationary)
* Mapping: which PE holds which weight, how pixels are skewed
* Tiling and `K > 8`

### 2.2 Memory hierarchy

* Macros used and total capacity (must be ≤ 8 KB)
* Why registers are only the working set

### 2.3 Controller

* One central FSM vs distributed controllers
* Phase overlap (base: no job overlap)

## 3. Synthesis Flip-Flop Breakdown

From LibreLane synthesis report:

| Block | Flip-flop count | What is stored |
| :--- | :---: | :--- |
| `u_systolic_array` | TODO | |
| `u_output_stage` | TODO | |
| `u_input_side` | TODO | |
| `u_output_side` | TODO | |
| `u_mem_subsystem` | TODO | |
| `u_controller` | TODO | |
| **Total** | **TODO** | Working set only; no bulk FF buffers |

## 4. Flow Checks, Waivers, `.lib` Side Effect

* **SRAM `.lib` patch:** `max_transition` on `addr0`, `addr1`, `wmask0` set from `0.04` ns to `0.5` ns (OpenRAM PR #306 / RSZ-0090).
* **Side effect:** vendor timing tables still end at `0.04` ns, so slower slews up to `0.5` ns are **extrapolated** by OpenSTA at the typical corner.
* **Waived checks:** none yet. List every waiver with log evidence, or write: *Zero checks waived; all signoff checks clean.*

## 5. PPA Results (from `final/metrics.json`)

* Target `CLOCK_PERIOD`: TODO ns
* Worst setup slack (`nom_tt_025C_1v80`): TODO ns → effective period TODO ns
* Reference workload cycles (`N=64,K=3` + `N=64,K=16`): TODO → time TODO ms
* Stdcell area / macro area / total: TODO mm²
* Power / energy: TODO mW / TODO µJ

## 6. Bonus: Overlapped Jobs (if implemented)

| Metric | Base | Overlapped | Delta |
| :--- | :---: | :---: | :--- |
| Batch total cycles | | | |
| Area (mm²) | | | |
| Power (mW) | | | |
