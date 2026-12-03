#!/bin/sh
# Unit test of ca_output_side (every output size 1..63, with and without stalls).  Run from the repository root:  sh scripts/sim/run_tb_output_side.sh [+seed=<n>] [+vcd]
# Needs: iverilog, vvp, python3, model/gold.py.   One PASS / FAIL line per case.
# Added: the directed corner tests of the testbench (+corners) run after the cases.
# Summary log: tb/results/unit/tb_ca_output_side.log, ending with "TOTAL: X passed, Y failed".
# Case files and logs go to tb/results/unit/output_side/.  Exit code 0 only when every case passes.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit/output_side
LOG=tb/results/unit/tb_ca_output_side.log
mkdir -p "$OUT"
: > "$LOG"
iverilog -g2005 -Wall -s tb_ca_output_side -o "$OUT/tb.vvp" \
    rtl/ca_output_side.v tb/unit/tb_ca_output_side.v || { echo "COMPILE FAILED"; exit 1; }
fail=0; n=0
# N K M s GAP STALL BUSY data seed
while read N K M SH G ST B D SD; do
    name="sd_N${N}_K${K}_M${M}_s${SH}_g${G}_st${ST}_b${B}_${D}"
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
16 16 1 15 0 0 0 random 1
16 16 1 15 40 30 30 random 101
16 15 1 15 0 0 0 random 2
16 15 1 15 40 30 30 random 102
16 14 1 15 0 0 0 random 3
16 14 1 15 40 30 30 random 103
16 13 1 15 0 0 0 random 4
16 13 1 15 40 30 30 random 104
16 12 1 14 0 0 0 random 5
16 12 1 14 40 30 30 random 105
16 11 1 14 0 0 0 random 6
16 11 1 14 40 30 30 random 106
16 10 1 14 0 0 0 random 7
16 10 1 14 40 30 30 random 107
16 9 1 14 0 0 0 random 8
16 9 1 14 40 30 30 random 108
16 8 1 13 0 0 0 random 9
16 8 1 13 40 30 30 random 109
16 7 1 13 0 0 0 random 10
16 7 1 13 40 30 30 random 110
16 6 1 12 0 0 0 random 11
16 6 1 12 40 30 30 random 111
16 5 1 12 0 0 0 random 12
16 5 1 12 40 30 30 random 112
16 4 1 11 0 0 0 random 13
16 4 1 11 40 30 30 random 113
16 3 1 10 0 0 0 random 14
16 3 1 10 40 30 30 random 114
16 2 1 9 0 0 0 random 15
16 2 1 9 40 30 30 random 115
17 2 1 9 0 0 0 random 16
17 2 1 9 40 30 30 random 116
18 2 1 9 0 0 0 random 17
18 2 1 9 40 30 30 random 117
19 2 1 9 0 0 0 random 18
19 2 1 9 40 30 30 random 118
20 2 1 9 0 0 0 random 19
20 2 1 9 40 30 30 random 119
21 2 1 9 0 0 0 random 20
21 2 1 9 40 30 30 random 120
22 2 1 9 0 0 0 random 21
22 2 1 9 40 30 30 random 121
23 2 1 9 0 0 0 random 22
23 2 1 9 40 30 30 random 122
24 2 1 9 0 0 0 random 23
24 2 1 9 40 30 30 random 123
25 2 1 9 0 0 0 random 24
25 2 1 9 40 30 30 random 124
26 2 1 9 0 0 0 random 25
26 2 1 9 40 30 30 random 125
27 2 1 9 0 0 0 random 26
27 2 1 9 40 30 30 random 126
28 2 1 9 0 0 0 random 27
28 2 1 9 40 30 30 random 127
29 2 1 9 0 0 0 random 28
29 2 1 9 40 30 30 random 128
30 2 1 9 0 0 0 random 29
30 2 1 9 40 30 30 random 129
31 2 1 9 0 0 0 random 30
31 2 1 9 40 30 30 random 130
32 2 1 9 0 0 0 random 31
32 2 1 9 40 30 30 random 131
33 2 1 9 0 0 0 random 32
33 2 1 9 40 30 30 random 132
34 2 1 9 0 0 0 random 33
34 2 1 9 40 30 30 random 133
35 2 1 9 0 0 0 random 34
35 2 1 9 40 30 30 random 134
36 2 1 9 0 0 0 random 35
36 2 1 9 40 30 30 random 135
37 2 1 9 0 0 0 random 36
37 2 1 9 40 30 30 random 136
38 2 1 9 0 0 0 random 37
38 2 1 9 40 30 30 random 137
39 2 1 9 0 0 0 random 38
39 2 1 9 40 30 30 random 138
40 2 1 9 0 0 0 random 39
40 2 1 9 40 30 30 random 139
41 2 1 9 0 0 0 random 40
41 2 1 9 40 30 30 random 140
42 2 1 9 0 0 0 random 41
42 2 1 9 40 30 30 random 141
43 2 1 9 0 0 0 random 42
43 2 1 9 40 30 30 random 142
44 2 1 9 0 0 0 random 43
44 2 1 9 40 30 30 random 143
45 2 1 9 0 0 0 random 44
45 2 1 9 40 30 30 random 144
46 2 1 9 0 0 0 random 45
46 2 1 9 40 30 30 random 145
47 2 1 9 0 0 0 random 46
47 2 1 9 40 30 30 random 146
48 2 1 9 0 0 0 random 47
48 2 1 9 40 30 30 random 147
49 2 1 9 0 0 0 random 48
49 2 1 9 40 30 30 random 148
50 2 1 9 0 0 0 random 49
50 2 1 9 40 30 30 random 149
51 2 1 9 0 0 0 random 50
51 2 1 9 40 30 30 random 150
52 2 1 9 0 0 0 random 51
52 2 1 9 40 30 30 random 151
53 2 1 9 0 0 0 random 52
53 2 1 9 40 30 30 random 152
54 2 1 9 0 0 0 random 53
54 2 1 9 40 30 30 random 153
55 2 1 9 0 0 0 random 54
55 2 1 9 40 30 30 random 154
56 2 1 9 0 0 0 random 55
56 2 1 9 40 30 30 random 155
57 2 1 9 0 0 0 random 56
57 2 1 9 40 30 30 random 156
58 2 1 9 0 0 0 random 57
58 2 1 9 40 30 30 random 157
59 2 1 9 0 0 0 random 58
59 2 1 9 40 30 30 random 158
60 2 1 9 0 0 0 random 59
60 2 1 9 40 30 30 random 159
61 2 1 9 0 0 0 random 60
61 2 1 9 40 30 30 random 160
62 2 1 9 0 0 0 random 61
62 2 1 9 40 30 30 random 161
63 2 1 9 0 0 0 random 62
63 2 1 9 40 30 30 random 162
64 2 1 9 0 0 0 random 63
64 2 1 9 40 30 30 random 163
16 16 1 15 0 90 10 random 201
16 16 1 15 0 10 90 random 301
16 16 1 15 600 0 0 random 401
16 15 1 15 0 90 10 random 202
16 15 1 15 0 10 90 random 302
16 15 1 15 600 0 0 random 402
16 14 1 15 0 90 10 random 203
16 14 1 15 0 10 90 random 303
16 14 1 15 600 0 0 random 403
16 13 1 15 0 90 10 random 204
16 13 1 15 0 10 90 random 304
16 13 1 15 600 0 0 random 404
16 12 1 14 0 90 10 random 205
16 12 1 14 0 10 90 random 305
16 12 1 14 600 0 0 random 405
16 9 1 14 0 90 10 random 208
16 9 1 14 0 10 90 random 308
16 9 1 14 600 0 0 random 408
16 8 1 13 0 90 10 random 209
16 8 1 13 0 10 90 random 309
16 8 1 13 600 0 0 random 409
17 2 1 9 0 90 10 random 216
17 2 1 9 0 10 90 random 316
17 2 1 9 600 0 0 random 416
18 2 1 9 0 90 10 random 217
18 2 1 9 0 10 90 random 317
18 2 1 9 600 0 0 random 417
32 2 1 9 0 90 10 random 231
32 2 1 9 0 10 90 random 331
32 2 1 9 600 0 0 random 431
34 2 1 9 0 90 10 random 233
34 2 1 9 0 10 90 random 333
34 2 1 9 600 0 0 random 433
50 2 1 9 0 90 10 random 249
50 2 1 9 0 10 90 random 349
50 2 1 9 600 0 0 random 449
62 2 1 9 0 90 10 random 261
62 2 1 9 0 10 90 random 361
62 2 1 9 600 0 0 random 461
63 2 1 9 0 90 10 random 262
63 2 1 9 0 10 90 random 362
63 2 1 9 600 0 0 random 462
64 2 1 9 0 90 10 random 263
64 2 1 9 0 10 90 random 363
64 2 1 9 600 0 0 random 463
64 2 255 0 0 0 0 max 500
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
