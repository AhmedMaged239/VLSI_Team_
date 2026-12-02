#!/bin/sh
# Integration test loader -> array -> output stage -> AUX -> output side.  Run from the repository root:
#   sh scripts/sim/run_tb_array_output.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case; exit code 0 only if all pass.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/integration/array_output
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_array_output -o "$OUT/tb.vvp" \
    rtl/ca_pe.v rtl/ca_array.v rtl/ca_loader.v rtl/ca_quant.v rtl/ca_output_stage.v rtl/ca_output_side.v \
    tb/integration/tb_array_output.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# N K M s GAP STALL data seed
while read N K M SH G ST D SD; do
    [ -z "$N" ] && continue
    name="ao_N${N}_K${K}_M${M}_s${SH}_g${G}_st${ST}_${D}"
    python3 scripts/sim/gen_core_test.py "$OUT/$name" $N $K $M $SH $G $ST $D $SD || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" "$@" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
    fi
done << 'CASES'
19 3 1 10 0 0 random 1
16 16 3 17 0 0 random 2
16 2 1 8 0 0 random 3
64 3 1 10 0 0 random 4
64 16 1 15 0 0 random 5
64 2 1 8 0 0 random 6
64 2 1 8 0 95 random 7
64 2 1 8 0 50 random 8
23 5 77 17 1 30 random 9
30 7 5 14 5 30 random 10
17 15 1 15 0 0 random 11
31 12 2 14 2 60 random 12
40 9 33 18 33 20 random 13
33 2 1 8 360 0 random 14
64 16 255 31 0 40 max 15
64 16 1 16 0 0 max 16
18 4 3 0 3 30 ones 17
21 6 1 6 0 50 ramp 18
16 2 255 0 0 90 small 19
25 2 255 16 0 70 random 20
CASES
echo "$n cases, $fail failed"
if [ "$fail" -eq 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL"; exit 1; fi
