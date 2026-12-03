#!/bin/sh
# run_tb_pe.sh -- UNIT test of ca_pe (tb/unit/tb_ca_pe.v).   Run from the repository root:
#   sh scripts/sim/run_tb_pe.sh [+vcd]
# Log: tb/results/unit/tb_ca_pe.log (ends with "TOTAL: X passed, Y failed").  Exit 0 only if 0 failed.
cd "$(dirname "$0")/../.." || exit 1
OUT=tb/results/unit
mkdir -p "$OUT"
iverilog -g2005 -Wall -s tb_ca_pe -o "$OUT/sim_ca_pe.vvp" rtl/ca_pe.v tb/unit/tb_ca_pe.v \
    || { echo "COMPILE FAILED"; exit 1; }
vvp -n "$OUT/sim_ca_pe.vvp" "$@" | tee "$OUT/tb_ca_pe.log"
grep -q "TOTAL: [0-9]* passed, 0 failed" "$OUT/tb_ca_pe.log" || exit 1
