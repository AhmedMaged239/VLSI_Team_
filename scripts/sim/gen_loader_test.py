#!/usr/bin/env python3
"""Writes the files tb_loader_array.v reads:  <base>.cfg  .img  .ker  .exp
usage: gen_loader_test.py <base> N K GAP [random|max|ones|ramp|small] [seed]
.exp: for every tile (band by band, left to right), for every array row 7..0 (downward drain: row 7 leaves first), 8 values (one per
column) = the gold sum acc, or ffffffff where the output pixel lies outside the (N-K+1)^2 output."""
import os, sys, random
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "model"))
import gold

def main():
    base, N, K, gap = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
    kind = sys.argv[5] if len(sys.argv) > 5 else "random"
    seed = int(sys.argv[6]) if len(sys.argv) > 6 else 1
    rng = random.Random(seed)
    kernel = gold.make_data(kind, K * K, rng)
    image = gold.make_data(kind, N * N, rng)
    gold.check_job(N, K, 1, 0, kernel, image)
    No = N - K + 1
    sums = gold.conv_sums(N, K, kernel, image)
    os.makedirs(os.path.dirname(os.path.abspath(base)), exist_ok=True)
    open(base + ".cfg", "w").write(f"{N} {K} {gap}\n")
    open(base + ".img", "w").write("".join(f"{v:02x}\n" for v in image))
    open(base + ".ker", "w").write("".join(f"{v:02x}\n" for v in kernel))
    with open(base + ".exp", "w") as f:
        for R0 in range(0, No, 8):
            for C0 in range(0, No, 8):
                for r in range(7, -1, -1):
                    for c in range(8):
                        if R0 + r < No and C0 + c < No:
                            f.write(f"{sums[(R0 + r) * No + C0 + c]:08x}\n")
                        else:
                            f.write("ffffffff\n")
if __name__ == "__main__":
    main()
