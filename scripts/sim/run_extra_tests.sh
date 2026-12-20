#!/bin/sh
# run_extra_tests.sh -- RTL simulation of one design on the extended tests tests/extra/e01 .. e06
# (mid-test resets, junk input words), with the EXTENDED testbench tb/tb_conv_accel_ext.v.
#
# usage (from anywhere in the repository):
#   sh scripts/sim/run_extra_tests.sh <file list> <results dir>
#   e.g. sh scripts/sim/run_extra_tests.sh rtl/files_sram_reg_v5g.f tb/results/v5g_extra
#
# Results: <dir>/extra/eNN.out, eNN.log, <dir>/check.txt.  Exit code 0 only when every test passes and no
# simulation-only ERROR line was printed.  (c101 .. c114 are kit tests: run them like c01 .. c100.)
cd "$(dirname "$0")/../.." || exit 1
FL=${1:-rtl/files.f}
OUT=${2:-tb/results/extra}
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
SRAMS="$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v $MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"

mkdir -p "$OUT/extra"
iverilog -g2005 -Wall -Wno-timescale -s tb_conv_accel -s sram_quiet -o "$OUT/sim.vvp" \
    -c "$FL" tb/tb_conv_accel_ext.v tb/sram_quiet.v $SRAMS > "$OUT/compile.log" 2>&1
[ -f "$OUT/sim.vvp" ] || { cat "$OUT/compile.log"; echo "COMPILE FAILED"; exit 1; }

cp tests/extra/*.in tests/extra/*.exp "$OUT/extra/"
ls "$OUT"/extra/*.in | sed 's/[.]in$//' | \
    xargs -P "$(nproc)" -I{} sh -c 'vvp -n "$0" +test="$1" > "$1.log" 2>&1' "$OUT/sim.vvp" {}

python3 scripts/check.py "$OUT/extra" > "$OUT/check.txt" 2>&1
RC=$?
ERR=$(cat "$OUT"/extra/*.log | grep -c "ERROR")
grep -v ': PASS' "$OUT/check.txt" | head -20
tail -1 "$OUT/check.txt"
echo "simulation-only ERROR lines: $ERR"
grep -h "reset .* at cycle" "$OUT"/extra/*.log | head -10
[ $RC -eq 0 ] && [ "$ERR" -eq 0 ]
