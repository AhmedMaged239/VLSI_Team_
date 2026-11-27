#!/bin/sh
# fix_sram_lib.sh -- make the fixed copies of the SRAM .lib files in config/lib/
#
# usage (from the repository root):   sh scripts/flow/fix_sram_lib.sh
#
# Course Project handout, Memory, "Known issue in the .lib files": in the shipped .lib files the input
# pins addr0, addr1 and wmask0 carry max_transition = 0.04 ns.  No sky130 cell can drive that fast and
# the flow stops with RSZ-0090 (VLSIDA/sky130_sram_macros issue #4; fixed upstream in OpenRAM PR #306,
# not yet in the shipped files).  Required fix: keep a copy of each .lib used with those values set to
# 0.5 ns (the library default) and point config/config.json at the copies.
#
# This script copies the typical-corner .lib of each macro used from the PDK and changes ONLY those
# three max_transition lines; it stops with an error if any other number of lines would change.
# Side effect (stated in docs/design.md): the timing tables stop at 0.04 ns, so slower input edges are
# extrapolated by the timing tools.
set -e
PDK=$(ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1)
SRC="$PDK/libs.ref/sky130_sram_macros/lib"
mkdir -p config/lib
for m in sky130_sram_1kbyte_1rw1r_32x256_8 sky130_sram_2kbyte_1rw1r_32x512_8; do
    in="$SRC/${m}_TT_1p8V_25C.lib"
    out="config/lib/${m}_TT_1p8V_25C.lib"
    # the three pin-level lines are exactly "        max_transition       : 0.04;"
    sed 's/^\(        max_transition       : \)0\.04;$/\10.5;/' "$in" > "$out"
    n=$(diff "$in" "$out" | grep -c '^>' || true)
    if [ "$n" -ne 3 ]; then
        echo "fix_sram_lib.sh: expected 3 changed lines in $out, got $n" >&2
        exit 1
    fi
    echo "$out: max_transition of addr0, wmask0, addr1 changed from 0.04 to 0.5 (3 lines)"
done
