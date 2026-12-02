#!/bin/sh
# Integration test of the output path (stage -> AUX -> side).  Run from the repository root:  sh scripts/sim/run_tb_output_path.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case.
# Case files and logs go to tb/results/integration/output_path/.  Exit code 0 only when every case passes.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/integration/output_path
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_output_path -o "$OUT/tb.vvp" \
    rtl/ca_quant.v rtl/ca_output_stage.v rtl/ca_output_side.v tb/integration/tb_output_path.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# N K M s GAP STALL BUSY data seed
while read N K M SH G ST B D SD; do
    name="op_N${N}_K${K}_M${M}_s${SH}_g${G}_st${ST}_b${B}_${D}"
    python3 scripts/sim/gen_output_test.py "$OUT/$name" $N $K $M $SH $G $ST $B $D $SD || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" "$@" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
    fi
done << 'CASES'
16 16 1 15 2 0 0 random 1
19 3 1 10 2 0 0 random 2
16 2 1 8 2 0 0 random 3
64 3 1 10 2 0 0 random 4
64 16 1 15 2 0 0 random 5
64 2 1 8 0 0 0 random 6
64 2 1 8 0 95 0 random 7
64 2 1 8 0 0 95 random 8
64 2 1 8 0 80 80 random 9
23 5 77 17 0 30 30 random 10
24 7 3 13 5 50 20 random 11
25 2 255 16 0 70 10 random 12
30 7 5 14 20 30 30 random 13
40 9 33 18 100 20 20 random 14
31 12 2 14 0 90 50 random 15
33 2 1 8 360 0 0 random 16
64 16 255 31 0 40 40 max 17
64 16 1 16 0 60 30 max 18
18 4 3 0 0 30 30 ones 19
21 6 1 6 7 50 50 ramp 20
16 2 255 0 0 95 90 small 21
CASES
echo "$n cases, $fail failed"
if [ "$fail" -eq 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL"; exit 1; fi
