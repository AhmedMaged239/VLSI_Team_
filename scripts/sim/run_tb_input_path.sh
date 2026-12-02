#!/bin/sh
# run_tb_input_path.sh -- INTEGRATION test: compile and run tb/integration/tb_input_path.v
#                         (the top conv_accel with the input side and the SRAM macros inside it)
#
# usage (from the repository root):   sh scripts/sim/run_tb_input_path.sh [+seed=<n>] [+vcd]
#
# STAGE-1 regression: the DUT is the FROZEN stage-1 top (tb/integration/stage1/: temporary controller
# + input side + SRAMs), because this testbench forces the loader wires and expects done as soon as the
# input is stored.  The full top (rtl/conv_accel.v) is tested by run_tb_conv_accel.sh.  The SRAM macro
# models come from the PDK.  Outputs, all in tb/results/integration/:
#   tb_input_path.vvp   compiled simulation (ignored by git: *.vvp)
#   tb_input_path.log   one line per job and the final RESULT line
#   tb_input_path.vcd   waveforms, only with +vcd (ignored by git: *.vcd)
# The exit code is 0 only when the result is PASS.
set -e
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
MACROS="$PDK/libs.ref/sky130_sram_macros/verilog"
OUT=tb/results/integration
mkdir -p "$OUT"
iverilog -g2005 -s tb_input_path -o "$OUT/tb_input_path.vvp" \
    tb/integration/stage1/controller_temp.v rtl/input_side.v tb/integration/stage1/conv_accel_stage1.v \
    tb/integration/tb_input_path.v \
    "$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v" "$MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"
vvp -n "$OUT/tb_input_path.vvp" "$@" | tee "$OUT/tb_input_path.log"
grep -q "RESULT: PASS" "$OUT/tb_input_path.log"
