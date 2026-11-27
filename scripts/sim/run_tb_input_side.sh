#!/bin/sh
# run_tb_input_side.sh -- UNIT test: compile and run tb/unit/tb_ca_input_side.v (input side alone,
#                         with the PDK SRAM macro models inside the testbench)
#
# usage (from the repository root):   sh scripts/sim/run_tb_input_side.sh [+seed=<n>] [+vcd]
#
# Outputs, all in tb/results/unit/:
#   tb_ca_input_side.vvp   compiled simulation (ignored by git: *.vvp)
#   tb_ca_input_side.log   one line per job and the final RESULT line
#   tb_ca_input_side.vcd   waveforms, only with +vcd (ignored by git: *.vcd)
# The exit code is 0 only when the result is PASS.
set -e
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
OUT=tb/results/unit
mkdir -p "$OUT"
iverilog -g2005 -s tb_ca_input_side -o "$OUT/tb_ca_input_side.vvp" \
    tb/unit/tb_ca_input_side.v rtl/input_side.v \
    "$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v" "$MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"
vvp -n "$OUT/tb_ca_input_side.vvp" "$@" | tee "$OUT/tb_ca_input_side.log"
grep -q "RESULT: PASS" "$OUT/tb_ca_input_side.log"
