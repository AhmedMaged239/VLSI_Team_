#!/bin/sh
# run_all_tb.sh -- run every team testbench (unit, then integration) and print one summary line each
#
# usage (from the repository root):   sh scripts/sim/run_all_tb.sh [+seed=<n>]
#
# Logs are in tb/results/<category>/.  The exit code is 0 only when every testbench passes.
status=0
for t in run_tb_input_side run_tb_input_path run_tb_quant run_tb_output_stage run_tb_output_side \
         run_tb_output_path run_tb_loader_array run_tb_array_output; do
    if sh "scripts/sim/$t.sh" "$@" > /dev/null 2>&1; then
        echo "PASS  $t"
    else
        echo "FAIL  $t   (see the log in tb/results/)"
        status=1
    fi
done
exit $status
