#!/usr/bin/env python3
"""Writes the files tb_ca_quant.v reads:  <base>.cfg  .vec
usage: gen_quant_test.py <base> corners|random [seed]
.cfg: the number of vectors.   .vec: one vector per line:  M s acc(hex) expected(hex)
Expected values come from gold.rescale (exact arithmetic).  Vectors with the same (M, s) are kept
together: M and s are job constants, so the testbench only changes them with the pipeline empty."""
import os, sys, random
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "model"))
import gold

ACC_MAX = 16 * 16 * 255 * 255                    # largest sum of a legal job

def corner_accs(M, s, rng):
    accs = [0, 1, 2, 3, 254, 255, 256, ACC_MAX - 1, ACC_MAX, 0xFFFFFF]
    half = (1 << s) >> 1
    # around the points where the output steps to 1, 2, 128, 254, 255 and would pass 255
    for out in (1, 2, 128, 254, 255, 256):
        a = (out * (1 << s) - half + M - 1) // M     # smallest acc that rounds to >= out
        accs += [a - 1, a, a + 1]
    # exact halves (x.5 must round up): exist when s - 1 >= v, where M = 2^v * odd
    v = (M & -M).bit_length() - 1
    if s >= 1 and s - 1 >= v:
        for odd in (1, 3, 5, 255, 507, 509, 511):
            accs.append(odd << (s - 1 - v))
    # walking one and all ones: every bit of the 24-bit input
    accs += [1 << b for b in range(24)] + [(1 << b) - 1 for b in range(2, 24)]
    accs += [rng.randrange(1 << 24) for _ in range(8)]
    return [a for a in accs if 0 <= a <= 0xFFFFFF]

def main():
    base, kind = sys.argv[1], sys.argv[2]
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    groups = []
    if kind == "corners":
        for s in range(32):
            for M in (1, 2, 3, 6, 77, 127, 128, 254, 255):
                groups.append((M, s, corner_accs(M, s, rng)))
    elif kind == "random":
        for _ in range(600):
            M, s = rng.randrange(1, 256), rng.randrange(32)
            accs = []
            for _ in range(64):
                if rng.random() < 0.5:                      # anywhere in the 24-bit range
                    accs.append(rng.randrange(1 << 24))
                else:                                       # output near the 0..255 range
                    top = min((300 << s) // M + 2, 1 << 24)
                    accs.append(rng.randrange(top))
            groups.append((M, s, accs))
    else:
        sys.exit("gen_quant_test.py: kind is corners or random")
    lines = [f"{M} {s} {a:06x} {gold.rescale(a, M, s):02x}\n" for M, s, accs in groups for a in accs]
    os.makedirs(os.path.dirname(os.path.abspath(base)), exist_ok=True)
    open(base + ".cfg", "w").write(f"{len(lines)}\n")
    open(base + ".vec", "w").write("".join(lines))
if __name__ == "__main__":
    main()
