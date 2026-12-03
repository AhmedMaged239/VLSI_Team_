#!/bin/sh
# run_tb_controller.sh -- UNIT test of ca_controller (tb/unit/tb_ca_controller.v).
#   Run from the repository root:  sh scripts/sim/run_tb_controller.sh [+vcd]
# Log: tb/results/unit/tb_ca_controller.log (ends with "TOTAL: X passed, Y failed").  Exit 0 only if 0 failed.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit
mkdir -p "$OUT"
iverilog -g2005 -Wall -Wno-timescale -s tb_ca_controller -o "$OUT/sim_ca_controller.vvp" rtl/ca_controller.v tb/unit/tb_ca_controller.v \
    || { echo "COMPILE FAILED"; exit 1; }
vvp -n "$OUT/sim_ca_controller.vvp" "$@" | tee "$OUT/tb_ca_controller.log"
grep -q "TOTAL: [0-9]* passed, 0 failed" "$OUT/tb_ca_controller.log" || exit 1
