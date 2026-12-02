#!/bin/sh
# Unit test of ca_quant.  Run from the repository root:  sh scripts/sim/run_tb_quant.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case.
# Case files and logs go to tb/results/unit/quant/.  Exit code 0 only when every case passes.
# Added: the directed corner tests of tb_ca_quant.v (+corners) run after the cases.
# Summary log: tb/results/unit/tb_ca_quant.log, ending with "TOTAL: X passed, Y failed".
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/quant
LOG=tb/results/unit/tb_ca_quant.log
mkdir -p "$OUT"
: > "$LOG"
iverilog -g2005 -Wall -s tb_ca_quant -o "$OUT/tb.vvp" \
    rtl/ca_quant.v tb/unit/tb_ca_quant.v 2>&1 | tee -a "$LOG"
[ -f "$OUT/tb.vvp" ] || { echo "COMPILE FAILED" | tee -a "$LOG"; exit 1; }
fail=0; n=0
# data seed
while read D S; do
    name="q_${D}_${S}"
    python3 scripts/sim/gen_quant_test.py "$OUT/$name" $D $S || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" "$@" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"; echo "[PASS] CASE: $name ($(grep vectors "$OUT/$name.log"))" >> "$LOG"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
        echo "[FAIL] CASE: $name (see $OUT/$name.log)" >> "$LOG"
    fi
done << 'CASES'
corners 1
random 1
random 2
CASES
echo "$n cases, $fail failed"
# ---- added corner tests
vvp -n "$OUT/tb.vvp" +corners "$@" > "$OUT/corners.log"
grep -v "^TOTAL\|^RESULT" "$OUT/corners.log" | tee -a "$LOG"
cp_pass=$(grep -c "^\[PASS\]" "$OUT/corners.log"); cp_fail=$(grep -c "^\[FAIL\]" "$OUT/corners.log")
grep -q "^TOTAL:" "$OUT/corners.log" || cp_fail=$((cp_fail+1))
pass=$((n - fail + cp_pass)); fail=$((fail + cp_fail))
echo "TOTAL: $pass passed, $fail failed" | tee -a "$LOG"
if [ "$fail" -eq 0 ]; then echo "RESULT: PASS" | tee -a "$LOG"; else echo "RESULT: FAIL" | tee -a "$LOG"; exit 1; fi
