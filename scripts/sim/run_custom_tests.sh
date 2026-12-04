#!/bin/bash
# run_custom_tests.sh -- builds (if needed) and runs the custom system tests tests/custom/c01..c100
#
# usage (from the repository root):   bash scripts/sim/run_custom_tests.sh [--regen]
#   --regen   write the tests again with scripts/gen_custom_tests.py (also done when c01.in is missing)
# Needs: iverilog, vvp, python3, the PDK SRAM models (~/.ciel).
#
# Steps: delete old .out files -> compile rtl/files.f + SRAM models + tb/tb_conv_accel.v (-g2005 -Wall)
#        -> run all the tests in parallel (one per CPU core), each with the plusargs of its cXX.args
#        -> check every .out against .exp with scripts/check.py
#        -> tb/results/custom_tests_summary.csv (pass/fail, cycles, cycle buckets, bottleneck).
# Helpers compiled with the kit testbench (they do not change it): tb/sram_quiet.v (no SRAM messages,
# much faster) and tb/perf_monitor.v (counts compute / wait / tail cycles of every job).
# Exit code 0 only when every test passes.  (c01-c30: first set, c31-c100: hard tutor-style set)
cd "$(dirname "$0")/../.." || exit 1
DIR=tests/custom
RES=tb/results
SIM=$RES/custom/sim_custom.vvp
mkdir -p "$RES/custom"

if [ "$1" = "--regen" ] || [ ! -f "$DIR/c01.in" ]; then
    python3 scripts/gen_custom_tests.py "$DIR" || { echo "TEST GENERATION FAILED"; exit 1; }
fi
rm -f "$DIR"/*.out "$DIR"/*.sim.txt "$SIM"

PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
SRAMS="$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v $MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"
# (-Wno-timescale: the testbench files have a `timescale, the RTL files do not; harmless)
iverilog -g2005 -Wall -Wno-timescale -s tb_conv_accel -s sram_quiet -s perf_monitor -o "$SIM" \
    -c rtl/files.f tb/tb_conv_accel.v tb/sram_quiet.v tb/perf_monitor.v $SRAMS 2>&1 | tee "$RES/custom/compile.txt"
[ -f "$SIM" ] || { echo "COMPILE FAILED"; exit 1; }

# biggest tests first, so the parallel run ends sooner
ls -S "$DIR"/c[0-9]*.in | sed 's/[.]in$//' | \
    xargs -P "$(nproc)" -I{} sh -c 'vvp -n "$0" +test="$1" $(grep -v "^#" "$1.args") > "$1.sim.txt" 2>&1' "$SIM" {}
grep -h '^.TB.' "$DIR"/c*.sim.txt | sort

python3 scripts/check.py $(ls "$DIR"/c[0-9]*.in | sed "s/[.]in$//" | sort -V) > "$RES/custom/check.txt" 2>&1
grep -v ': PASS' "$RES/custom/check.txt" | grep -v '^tests passed' || true
python3 scripts/sim/summarize_custom_tests.py "$DIR" "$RES/custom/check.txt" "$RES/custom_tests_summary.csv"
status=$?
tail -1 "$RES/custom/check.txt"
echo "summary: $RES/custom_tests_summary.csv"
exit $status
