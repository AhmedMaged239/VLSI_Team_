#!/usr/bin/env python3
"""Writes the files tb_array_output.v reads:  <base>.cfg  .img  .ker  .out  .pix
usage: gen_core_test.py <base> N K M s GAP STALL [random|max|ones|ramp|small] [seed]
.cfg: N K M s GAP STALL No owords    (GAP = idle cycles between tiles, STALL = out_ready low in % of cycles)
.img/.ker: image and kernel bytes (one hex byte per line).  .pix: gold output pixels.  .out: gold output words."""
import os, sys, random
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "model"))
import gold

def main():
    base = sys.argv[1]
    N, K, M, s, gap, stall = (int(v) for v in sys.argv[2:8])
    kind = sys.argv[8] if len(sys.argv) > 8 else "random"
    seed = int(sys.argv[9]) if len(sys.argv) > 9 else 1
    if not (gap >= 0 and 0 <= stall < 100):
        sys.exit("gen_core_test.py: GAP >= 0, STALL in 0..99")
    rng = random.Random(seed)
    kernel = gold.make_data(kind, K * K, rng)
    image = gold.make_data(kind, N * N, rng)
    gold.check_job(N, K, M, s, kernel, image)
    No = N - K + 1
    sums = gold.conv_sums(N, K, kernel, image)
    pix = [gold.rescale(a, M, s) for a in sums]
    words = gold.pack(pix)
    os.makedirs(os.path.dirname(os.path.abspath(base)), exist_ok=True)
    open(base + ".cfg", "w").write(f"{N} {K} {M} {s} {gap} {stall} {No} {len(words)}\n")
    open(base + ".img", "w").write("".join(f"{v:02x}\n" for v in image))
    open(base + ".ker", "w").write("".join(f"{v:02x}\n" for v in kernel))
    open(base + ".pix", "w").write("".join(f"{v:02x}\n" for v in pix))
    open(base + ".out", "w").write("".join(f"{w:08x}\n" for w in words))
if __name__ == "__main__":
    main()
