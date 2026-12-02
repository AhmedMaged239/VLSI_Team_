#!/bin/sh
# Unit test of ca_quant.  Run from the repository root:  sh scripts/sim/run_tb_quant.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case.
# Case files and logs go to tb/results/unit/quant/.  Exit code 0 only when every case passes.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/quant
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_ca_quant -o "$OUT/tb.vvp" \
    rtl/ca_quant.v tb/unit/tb_ca_quant.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# data seed
while read D S; do
    name="q_${D}_${S}"
    python3 scripts/sim/gen_quant_test.py "$OUT/$name" $D $S || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" "$@" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
    fi
done << 'CASES'
corners 1
random 1
random 2
CASES
echo "$n cases, $fail failed"
if [ "$fail" -eq 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL"; exit 1; fi
