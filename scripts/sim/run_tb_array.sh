#!/bin/sh
# run_tb_array.sh -- UNIT test of ca_array with its 64 ca_pe (tb/unit/tb_ca_array.v).
#   Run from the repository root:  sh scripts/sim/run_tb_array.sh [+vcd]
# Log: tb/results/unit/tb_ca_array.log (ends with "TOTAL: X passed, Y failed").  Exit 0 only if 0 failed.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_ca_array -o "$OUT/sim_ca_array.vvp" rtl/ca_pe.v rtl/ca_array.v tb/unit/tb_ca_array.v \
    || { echo "COMPILE FAILED"; exit 1; }
vvp -n "$OUT/sim_ca_array.vvp" "$@" | tee "$OUT/tb_ca_array.log"
grep -q "TOTAL: [0-9]* passed, 0 failed" "$OUT/tb_ca_array.log" || exit 1
