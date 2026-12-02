#!/bin/sh
# run_tb_conv_accel.sh -- SYSTEM test of the whole accelerator (rtl/files.f + PDK SRAM models)
#
# usage (from the repository root):   sh scripts/sim/run_tb_conv_accel.sh
# Needs: iverilog, vvp, python3, the PDK SRAM models (~/.ciel).
#
# Part 1  kit testbench (tb/tb_conv_accel.v) on the public tests (tests/public) and on the generated
#         system suite (scripts/sim/gen_system_tests.py -> tb/results/system/tests), checked by the kit
#         script scripts/check.py against model/gold.py.  One [PASS]/[FAIL] line per job.
#         The tests run in parallel (one per CPU core); tb/sram_quiet.v turns off the per-access
#         messages of the SRAM models (otherwise the runs are much slower).
# Part 2  directed top-level corner tests (tb/integration/tb_conv_accel_corners.v): mid-job reset,
#         X checks, ready/done protocol, long receiver stall, poisoned back-to-back jobs.  It runs in
#         the background at the same time as part 1.
#
# Log: tb/results/system/tb_conv_accel.log, ending with "TOTAL: X passed, Y failed".
# Exit code 0 only when everything compiles and "0 failed" is reached.
cd "$(dirname "$0")/../.." || exit 1
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
SRAMS="$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v $MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"
OUT=tb/results/system
LOG=$OUT/tb_conv_accel.log
mkdir -p "$OUT/tests"
rm -f "$OUT/sim_conv_accel.vvp" "$OUT/sim_conv_accel_corners.vvp" "$OUT"/tests/*
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }

# ------------------------------------------------------------------ compile both testbenches
# (-Wno-timescale: the testbenches have a `timescale, the RTL files do not; that warning is harmless)
iverilog -g2005 -Wall -Wno-timescale -s tb_conv_accel -s sram_quiet -o "$OUT/sim_conv_accel.vvp" \
    -c rtl/files.f tb/tb_conv_accel.v tb/sram_quiet.v $SRAMS 2>&1 | tee -a "$LOG"
[ -f "$OUT/sim_conv_accel.vvp" ] || { say "COMPILE FAILED (kit testbench)"; exit 1; }
iverilog -g2005 -Wall -Wno-timescale -s tb_conv_accel_corners -o "$OUT/sim_conv_accel_corners.vvp" \
    -c rtl/files.f tb/integration/tb_conv_accel_corners.v $SRAMS 2>&1 | tee -a "$LOG"
[ -f "$OUT/sim_conv_accel_corners.vvp" ] || { say "COMPILE FAILED (corner testbench)"; exit 1; }

# ------------------------------------------------------------------ part 2 in the background
vvp -n "$OUT/sim_conv_accel_corners.vvp" > "$OUT/corners.txt" 2>&1 &
CORNERS_PID=$!

# ------------------------------------------------------------------ part 1: kit testbench, in parallel
python3 scripts/sim/gen_system_tests.py "$OUT/tests" > /dev/null || { say "TEST GENERATION FAILED"; exit 1; }
cp tests/public/*.in tests/public/*.exp "$OUT/tests/"
ls "$OUT"/tests/*.in | sed 's/[.]in$//' | \
    xargs -P "$(nproc)" -I{} sh -c 'vvp -n "$0" +test="$1" > "$1.sim.txt" 2>&1' "$OUT/sim_conv_accel.vvp" {}
cat "$OUT"/tests/*.sim.txt | grep '^.TB.' | tee -a "$LOG"
python3 scripts/check.py "$OUT/tests" > "$OUT/check.txt" 2>&1
# one [PASS]/[FAIL] line per job; a test-level FAIL (interface error) also counts
p1_pass=$(grep -c ' job .*: PASS' "$OUT/check.txt")
p1_fail=$(grep -c ' job .*: FAIL' "$OUT/check.txt")
t_fail=$(grep -Ec '^[^ ]+: FAIL' "$OUT/check.txt")
p1_fail=$((p1_fail + t_fail))
sed -e 's/^\(.*\) job \(.*\): PASS\(.*\)/[PASS] SYS: \1 job \2\3/' \
    -e 's/^\(.*\) job \(.*\): FAIL\(.*\)/[FAIL] SYS: \1 job \2\3/' "$OUT/check.txt" | tee -a "$LOG"

# ------------------------------------------------------------------ part 2 results
wait $CORNERS_PID
cat "$OUT/corners.txt" >> "$LOG"
grep -E '^.(PASS|FAIL).|ERROR' "$OUT/corners.txt"
p2_pass=$(grep -c '^.PASS.' "$OUT/corners.txt")
p2_fail=$(grep -c '^.FAIL.' "$OUT/corners.txt")
grep -q '^TOTAL:' "$OUT/corners.txt" || p2_fail=$((p2_fail + 1))     # did not reach its end

pass=$((p1_pass + p2_pass)); fail=$((p1_fail + p2_fail))
say "-----------------------------------------------------------------"
say "system jobs: $p1_pass passed, $p1_fail failed   corner tests: $p2_pass passed, $p2_fail failed"
say "TOTAL: $pass passed, $fail failed"
grep -q "TOTAL: [0-9]* passed, 0 failed" "$LOG" || exit 1
exit 0
