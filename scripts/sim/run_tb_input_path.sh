#!/bin/sh
# run_tb_input_path.sh -- INTEGRATION test: compile and run tb/integration/tb_input_path.v
#                         (the top conv_accel with the input side and the SRAM macros inside it)
#
# usage (from the repository root):   sh scripts/sim/run_tb_input_path.sh [+seed=<n>] [+vcd]
#
# The RTL comes from rtl/files.f (the same file list as the kit and the grader); the SRAM macro models
# come from the PDK.  Outputs, all in tb/results/integration/:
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
    -c rtl/files.f tb/integration/tb_input_path.v \
    "$MACROS/sky130_sram_1kbyte_1rw1r_32x256_8.v" "$MACROS/sky130_sram_2kbyte_1rw1r_32x512_8.v"
vvp -n "$OUT/tb_input_path.vvp" "$@" | tee "$OUT/tb_input_path.log"
grep -q "RESULT: PASS" "$OUT/tb_input_path.log"
