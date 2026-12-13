#!/bin/sh
# run_gls.sh -- gate-level simulation of the submitted netlist on the public tests
#
# usage (from anywhere in the repository):
#   sh tb/run_gls.sh                      # netlist final/nl/conv_accel.nl.v, results in tb/results/gls/
#   sh tb/run_gls.sh <netlist.v> <dir>    # another netlist / results folder
#
# Same as the grader (handout, "How Correctness Is Judged"): the kit testbench tb/tb_conv_accel.v,
# the netlist, the PDK standard-cell models (functional, no delays) and the PDK SRAM models.
# tb/sram_quiet_gls.v only turns off the SRAM models' per-access messages.
# The public tests are copied into <dir>/public/ so that tests/public/ (kit files) is not written to.
# Results: <dir>/public/pN.out (recorded outputs), pN.log (testbench messages), <dir>/check.txt.
cd "$(dirname "$0")/.." || exit 1
NL=${1:-final/nl/conv_accel.nl.v}
OUT=${2:-tb/results/gls}
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
CELLS="$PDK/libs.ref/sky130_fd_sc_hd/verilog"
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
SRAMS="$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v $MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"

mkdir -p "$OUT/public"
echo "compiling $NL ..."
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -Wno-timescale -s tb_conv_accel -s sram_quiet_gls \
    -o "$OUT/gls.vvp" tb/tb_conv_accel.v tb/sram_quiet_gls.v "$NL" \
    "$CELLS/primitives.v" "$CELLS/sky130_fd_sc_hd.v" $SRAMS > "$OUT/compile.log" 2>&1 \
  || { echo "GLS COMPILE FAILED, see $OUT/compile.log"; exit 1; }

cp tests/public/*.in tests/public/*.exp "$OUT/public/"
echo "running the public tests (all at once; p6 is the longest) ..."
for t in "$OUT"/public/*.in; do
  n=${t%.in}
  vvp -n "$OUT/gls.vvp" +test="$n" > "$n.log" 2>&1 &
done
wait

{ echo "gate-level simulation of $NL ($(date '+%Y-%m-%d %H:%M'))"
  echo "kit testbench + PDK cell models (FUNCTIONAL, UNIT_DELAY) + PDK SRAM models"
  echo
  python3 scripts/check.py "$OUT/public"; } > "$OUT/check.txt" 2>&1
RC=$?
rm -f "$OUT/gls.vvp"                       # large compiled simulation, not needed afterwards
cat "$OUT/check.txt"
exit $RC
