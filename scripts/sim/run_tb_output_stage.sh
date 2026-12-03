#!/bin/sh
# Unit test of ca_output_stage + ca_quant (every output size 1..63).  Run from the repository root:  sh scripts/sim/run_tb_output_stage.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case.
# Added: the directed corner tests of the testbench (+corners) run after the cases.
# Summary log: tb/results/unit/tb_ca_output_stage.log, ending with "TOTAL: X passed, Y failed".
# Case files and logs go to tb/results/unit/output_stage/.  Exit code 0 only when every case passes.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/output_stage
LOG=tb/results/unit/tb_ca_output_stage.log
mkdir -p "$OUT"
: > "$LOG"
iverilog -g2005 -Wall -s tb_ca_output_stage -o "$OUT/tb.vvp" \
    rtl/ca_quant.v rtl/ca_output_stage.v tb/unit/tb_ca_output_stage.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# N K M s GAP STALL BUSY data seed
while read N K M SH G ST B D SD; do
    name="os_N${N}_K${K}_M${M}_s${SH}_g${G}_st${ST}_b${B}_${D}"
    python3 scripts/sim/gen_output_test.py "$OUT/$name" $N $K $M $SH $G $ST $B $D $SD || exit 1
    vvp -n "$OUT/tb.vvp" +case="$OUT/$name" "$@" > "$OUT/$name.log"
    n=$((n+1))
    if grep -q "RESULT: PASS" "$OUT/$name.log" && ! grep -q "ERROR" "$OUT/$name.log"; then
        echo "PASS  $name"; echo "[PASS] CASE: $name" >> "$LOG"
    else
        echo "FAIL  $name   (see $OUT/$name.log)"; fail=$((fail+1))
        echo "[FAIL] CASE: $name (see $OUT/$name.log)" >> "$LOG"
    fi
done << 'CASES'
16 16 3 17 0 0 0 random 1
16 15 77 21 3 0 0 random 2
16 14 255 23 17 0 0 random 3
16 13 1 15 0 0 0 random 4
16 12 3 16 0 0 0 random 5
16 11 77 20 3 0 0 random 6
16 10 255 22 17 0 0 random 7
16 9 1 14 0 0 0 random 8
16 8 3 15 0 0 0 random 9
16 7 77 19 3 0 0 random 10
16 6 255 20 17 0 0 random 11
16 5 1 12 0 0 0 random 12
16 4 3 13 0 0 0 random 13
16 3 77 17 3 0 0 random 14
16 2 255 17 17 0 0 random 15
17 2 1 9 0 0 0 random 16
18 2 3 11 0 0 0 random 17
19 2 77 16 3 0 0 random 18
20 2 255 17 17 0 0 random 19
21 2 1 9 0 0 0 random 20
22 2 3 11 0 0 0 random 21
23 2 77 16 3 0 0 random 22
24 2 255 17 17 0 0 random 23
25 2 1 9 0 0 0 random 24
26 2 3 11 0 0 0 random 25
27 2 77 16 3 0 0 random 26
28 2 255 17 17 0 0 random 27
29 2 1 9 0 0 0 random 28
30 2 3 11 0 0 0 random 29
31 2 77 16 3 0 0 random 30
32 2 255 17 17 0 0 random 31
33 2 1 9 0 0 0 random 32
34 2 3 11 0 0 0 random 33
35 2 77 16 3 0 0 random 34
36 2 255 17 17 0 0 random 35
37 2 1 9 0 0 0 random 36
38 2 3 11 0 0 0 random 37
39 2 77 16 3 0 0 random 38
40 2 255 17 17 0 0 random 39
41 2 1 9 0 0 0 random 40
42 2 3 11 0 0 0 random 41
43 2 77 16 3 0 0 random 42
44 2 255 17 17 0 0 random 43
45 2 1 9 0 0 0 random 44
46 2 3 11 0 0 0 random 45
47 2 77 16 3 0 0 random 46
48 2 255 17 17 0 0 random 47
49 2 1 9 0 0 0 random 48
50 2 3 11 0 0 0 random 49
51 2 77 16 3 0 0 random 50
52 2 255 17 17 0 0 random 51
53 2 1 9 0 0 0 random 52
54 2 3 11 0 0 0 random 53
55 2 77 16 3 0 0 random 54
56 2 255 17 17 0 0 random 55
57 2 1 9 0 0 0 random 56
58 2 3 11 0 0 0 random 57
59 2 77 16 3 0 0 random 58
60 2 255 17 17 0 0 random 59
61 2 1 9 0 0 0 random 60
62 2 3 11 0 0 0 random 61
63 2 77 16 0 0 0 random 62
64 2 255 17 0 0 0 random 63
64 3 1 10 0 0 0 random 101
64 16 1 15 0 0 0 random 102
64 2 1 8 0 0 0 random 103
64 16 1 16 0 0 0 max 104
64 16 255 31 0 0 0 max 105
19 3 1 0 0 0 0 ones 106
16 2 255 0 0 0 0 small 107
21 6 1 6 0 0 0 ramp 108
40 9 200 18 350 0 0 random 109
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
