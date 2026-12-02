#!/bin/sh
# Unit test of ca_loader + ca_array.  Run from the repository root:  sh scripts/sim/run_tb_loader_array.sh
# Needs: iverilog, vvp, python3, model/gold.py.   Options: none.  One PASS / FAIL line per case.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/loader_array
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_loader_array -o "$OUT/tb.vvp" \
    rtl/ca_pe.v rtl/ca_array.v rtl/ca_loader.v tb/unit/tb_loader_array.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# N K gap data seed
while read N K G D S; do
    [ -z "$N" ] && continue
    name="la_N${N}_K${K}_g${G}_${D}"
    python3 scripts/sim/gen_loader_test.py "$OUT/$name" $N $K $G $D $S || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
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
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
