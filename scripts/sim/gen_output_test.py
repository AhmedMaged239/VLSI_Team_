#!/usr/bin/env python3
"""Writes the files tb_ca_output_stage.v, tb_ca_output_side.v and tb_output_path.v read:
<base>.cfg  .acc  .pix  .out
usage: gen_output_test.py <base> N K M S GAP STALL BUSY [random|max|ones|ramp|small] [seed]
.cfg: No M S GAP STALL BUSY      (No = N-K+1; what GAP / STALL / BUSY do is in each testbench header)
.acc: the sums as they leave the array: for every tile (band by band, left to right), for every
      array row 7..0 (exit order of the downward drain, row 7 first), 8 values (one per column).  Positions outside the No x No output get random
      numbers (the real array produces meaningless sums there).
.pix: the No*No gold output pixels, row-major.       .out: the gold output words."""
import os, sys, random
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "model"))
import gold

def main():
    base = sys.argv[1]
    N, K, M, s, gap, stall, busy = (int(v) for v in sys.argv[2:9])
    kind = sys.argv[9] if len(sys.argv) > 9 else "random"
    seed = int(sys.argv[10]) if len(sys.argv) > 10 else 1
    if not (gap >= 0 and 0 <= stall < 100 and 0 <= busy < 100):
        sys.exit("gen_output_test.py: GAP >= 0, STALL and BUSY in 0..99")
    rng = random.Random(seed)
    kernel = gold.make_data(kind, K * K, rng)
    image = gold.make_data(kind, N * N, rng)
    gold.check_job(N, K, M, s, kernel, image)
    No = N - K + 1
    sums = gold.conv_sums(N, K, kernel, image)
    pix = [gold.rescale(a, M, s) for a in sums]
    os.makedirs(os.path.dirname(os.path.abspath(base)), exist_ok=True)
    open(base + ".cfg", "w").write(f"{No} {M} {s} {gap} {stall} {busy}\n")
    with open(base + ".acc", "w") as f:
        for R0 in range(0, No, 8):
            for C0 in range(0, No, 8):
                for r in range(7, -1, -1):
                    for c in range(8):
                        if R0 + r < No and C0 + c < No:
                            f.write(f"{sums[(R0 + r) * No + C0 + c]:06x}\n")
                        else:
                            f.write(f"{rng.randrange(1 << 24):06x}\n")
    open(base + ".pix", "w").write("".join(f"{v:02x}\n" for v in pix))
    open(base + ".out", "w").write("".join(f"{w:08x}\n" for w in gold.pack(pix)))
if __name__ == "__main__":
    main()
