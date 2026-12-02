#!/bin/sh
# Unit test of ca_loader + ca_array.  Run from the repository root:  sh scripts/sim/run_tb_loader_array.sh
# Needs: iverilog, vvp, python3, model/gold.py.   Options: none.  One PASS / FAIL line per case.
# Added: the directed corner tests of tb_loader_array.v (+corners) run after the cases.
# Summary log: tb/results/unit/tb_loader_array.log, ending with "TOTAL: X passed, Y failed".
# Exit code 0 only when everything passes.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/loader_array
LOG=tb/results/unit/tb_loader_array.log
mkdir -p "$OUT"
: > "$LOG"
rm -f "$OUT/tb.vvp"
iverilog -g2005 -Wall -s tb_loader_array -o "$OUT/tb.vvp" \
    rtl/ca_pe.v rtl/ca_array.v rtl/ca_loader.v tb/unit/tb_loader_array.v 2>&1 | tee -a "$LOG"
[ -f "$OUT/tb.vvp" ] || { echo "COMPILE FAILED" | tee -a "$LOG"; exit 1; }
fail=0; n=0
# N K gap data seed
while read N K G D S; do
    [ -z "$N" ] && continue
    name="la_N${N}_K${K}_g${G}_${D}"
    python3 scripts/sim/gen_loader_test.py "$OUT/$name" $N $K $G $D $S || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"; echo "[PASS] CASE: $name ($(grep tiles "$OUT/$name.log"))" >> "$LOG"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
        echo "[FAIL] CASE: $name (see $OUT/$name.log)" >> "$LOG"
    fi
done << 'CASES'
19 3 0 random 1
16 2 0 random 2
16 16 0 random 3
64 3 0 random 4
64 16 0 random 5
64 2 0 random 6
23 5 1 random 7
30 7 5 random 8
40 9 33 random 9
17 15 0 random 10
31 12 2 random 11
64 16 0 max 12
18 4 3 ones 13
21 6 0 ramp 14
CASES
echo "$n cases, $fail failed"
# ---- added corner tests
vvp -n "$OUT/tb.vvp" +corners > "$OUT/corners.log"
grep -v "^TOTAL\|^RESULT\|finish called" "$OUT/corners.log" | tee -a "$LOG"
cp_pass=$(grep -c "^\[PASS\]" "$OUT/corners.log"); cp_fail=$(grep -c "^\[FAIL\]" "$OUT/corners.log")
grep -q "^TOTAL:" "$OUT/corners.log" || cp_fail=$((cp_fail+1))
pass=$((n - fail + cp_pass)); fail=$((fail + cp_fail))
echo "TOTAL: $pass passed, $fail failed" | tee -a "$LOG"
if [ "$fail" -eq 0 ]; then echo "RESULT: PASS" | tee -a "$LOG"; else echo "RESULT: FAIL" | tee -a "$LOG"; exit 1; fi
