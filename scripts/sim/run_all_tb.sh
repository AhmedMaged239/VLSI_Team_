#!/bin/sh
# run_all_tb.sh -- run every team testbench (unit, then integration, then the whole system) and print one
#                  summary line each
#
# usage (from the repository root):   sh scripts/sim/run_all_tb.sh [+seed=<n>]
#
# Logs are in tb/results/<category>/.  The exit code is 0 only when every testbench passes.
#   unit        : input_side, quant, pe, array, loader_array, output_stage, output_side, controller
#   integration : input_path (frozen stage-1 top), output_path, array_output
#   system      : conv_accel (kit testbench on public + generated tests, and top-level corner tests)
status=0
for t in run_tb_input_side run_tb_quant run_tb_pe run_tb_array run_tb_loader_array \
         run_tb_output_stage run_tb_output_side run_tb_controller \
         run_tb_input_path run_tb_output_path run_tb_array_output \
         run_tb_conv_accel; do
    if sh "scripts/sim/$t.sh" "$@" > /dev/null 2>&1; then
        echo "PASS  $t"
    else
        echo "FAIL  $t   (see the log in tb/results/)"
        status=1
    fi
done
exit $status
