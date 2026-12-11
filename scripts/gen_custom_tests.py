#!/usr/bin/env python3
"""gen_custom_tests.py - writes the CUSTOM system tests tests/custom/c01 .. c100 (c31..c100: gen_hard_tests.py).

usage (from the repository root):   python3 scripts/gen_custom_tests.py [folder]   (default tests/custom)

Every test is a normal kit test:
  cXX.in   - read by tb/tb_conv_accel.v (stalls, start delay, seed, jobs, input words)
  cXX.exp  - expected output words, computed by model/gold.py (the reference model)
  cXX.args - extra plusargs for vvp.  NOTE: the kit testbench reads the stall amounts, the start
             delay and the seed from the .in header (it has no +stall_in / +stall_out / +start_delay
             plusargs), so these settings are written into the .in file by gold.write_test().  The
             .args file only keeps a comment with those settings plus the (empty) plusarg line.

The generator is deterministic: one fixed RNG seed per test (random.Random(1000 + test number)), so
running it again gives byte-identical files.  model/gold.py, tb/tb_conv_accel.v, scripts/check.py and
tests/public/ are only read, never changed.

Legal ranges (checked here and again by gold.check_job): N 16..64, K 2..16, K <= N, M 1..255,
s 0..31, pixels/weights 0..255, stall probability <= 99, 1..64 jobs per test.
No job uses the same (N, K, M, s) as a job of tests/public/p1..p6.

Tiers: 1 c01-c06 dimensions / tile edges / byte packing
       2 c07-c12 arithmetic, rounding, 33-bit overflow
       3 c13-c18 spatial mapping, halo, orientation
       4 c19-c24 stalls, back-pressure, port contention
       5 c25-c30 back-to-back poison, state leak, multi-job soaks
"""
import os
import random  # noqa: F401  (also used by gen_hard_tests as G.random)
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(ROOT, "model"))
import gold  # noqa: E402

# (N, K, M, s) of every job in tests/public/p1..p6 - never reused
PUBLIC = {(16, 3, 1, 0), (20, 4, 139, 18), (32, 13, 193, 22), (16, 2, 176, 16),
          (40, 7, 155, 20), (24, 5, 172, 19), (64, 3, 129, 17), (64, 16, 138, 22)}


# ------------------------------------------------------------------------------------------ helpers
def calib(N, K, kernel, image, target=128):
    """(M, s) so that the MEAN output pixel is about `target` (outputs stay mid-range and do not hide
    mapping errors behind 0 or 255).  M is kept in 128..255 when possible (best precision)."""
    sums = gold.conv_sums(N, K, kernel, image)
    flat = [v for row in sums for v in row] if sums and isinstance(sums[0], list) else list(sums)
    mean = sum(flat) / len(flat)
    if mean <= 0:
        return 1, 0
    for s in range(32):
        M = round(target * (1 << s) / mean)
        if 128 <= M <= 255:
            return M, s
    return max(1, min(255, round(target / mean))), 0


def data(kind, count, rng):
    """gold.make_data kinds plus a few extra patterns."""
    if kind == "sparse":                       # 85 % zeros, the rest random
        return [rng.randrange(256) if rng.random() < 0.15 else 0 for _ in range(count)]
    if kind == "high":                         # high-intensity 200..255
        return [rng.randrange(200, 256) for _ in range(count)]
    if kind == "zero":
        return [0] * count
    return gold.make_data(kind, count, rng)


def job(N, K, M=None, s=None, kernel=None, image=None, kind="random", rng=None):
    """One job dict. kernel/image default to `kind` data; M/s default to calibrated values."""
    if kernel is None:
        kernel = data(kind, K * K, rng)
    if image is None:
        image = data(kind, N * N, rng)
    if M is None or s is None:
        M, s = calib(N, K, kernel, image)
    if (N, K, M, s) in PUBLIC:                 # keep away from the public configurations
        M = M + 1 if M < 255 else M - 1
    gold.check_job(N, K, M, s, kernel, image)
    return dict(N=N, K=K, M=M, s=s, kernel=kernel, image=image)


def one_hot(K, r, c, w=1):
    k = [0] * (K * K)
    k[r * K + c] = w
    return k


# ------------------------------------------------------------------------------------------ the tests
def build(n, rng):
    """returns (jobs, stall_in, stall_out, start_delay, description) of test number n."""
    J = lambda *a, **k: job(*a, rng=rng, **k)   # noqa: E731
    S0 = (0, 1)
    # ---------------- tier 1: dimensions, tile edges, byte packing
    if n == 1:
        return [J(16, 16)], S0, S0, 0, "N=16 K=16 -> O=1: one output word (1 valid byte), all 64 kernel words"
    if n == 2:
        return [J(17, 16)], S0, S0, 0, "N=17 K=16 -> O=2: odd N (multi-flush rows), 1 output word"
    if n == 3:
        return [J(64, 2)], S0, S0, 0, "N=64 K=2 -> O=63: 993 output words, 64 tiles, 18-cycle tile spacing"
    if n == 4:
        return [J(63, 16)], S0, S0, 0, "N=63 K=16 -> O=48: odd max N with max K, full tiles"
    if n == 5:
        kinds = ["random", "ramp", "high", "sparse"]
        return ([J(16 + i, 9, kind=kinds[i % 4]) for i in range(8)], S0, S0, 0,
                "8 jobs (16..23, K=9) -> O mod 8 = 0..7: every partial-tile / byte alignment")
    if n == 6:
        return [J(33, 8), J(33, 9)], S0, S0, 0, "N=33: K=8 (16 kernel words) then K=9 (21 words, 3 pad bytes)"
    # ---------------- tier 2: arithmetic
    if n == 7:
        return ([J(16, 16, 255, 31, [255] * 256, [255] * 256)], S0, S0, 0,
                "all-255, M=255 s=31: acc*M + 2^30 > 2^32 -> must give 2 (33-bit sum)")
    if n == 8:
        return [J(25, 11, 255, 0, kind="high")], S0, S0, 0, "high data, M=255 s=0: no rounding constant, clamp to 255"
    if n == 9:
        jobs = [
            # one-hot w=1 -> acc = pixel; s=1: 1 -> 0.5 -> 1, 255 -> 127.5 -> 128, 254 -> 127, 2 -> 1
            J(16, 2, 1, 1, [1, 0, 0, 0], [rng.choice([0, 1, 2, 254, 255]) for _ in range(256)]),
            # acc = 255 + 254 = 509, s=1: 254.5 -> 255
            J(18, 2, 1, 1, [255, 254, 0, 0], [1] * 324),
            # acc = 255 + 255 + 1 = 511, s=1: 255.5 -> 256 -> clamp 255
            J(20, 2, 1, 1, [255, 255, 1, 0], [1] * 400),
            # one-hot w=255, pixels 1/2, s=9: 255/512 (1 LSB below .5) -> 0, 510/512 -> 1
            J(21, 3, 1, 9, one_hot(3, 1, 1, 255), [rng.choice([1, 2]) for _ in range(441)]),
        ]
        return jobs, S0, S0, 0, "exact .5 rounding: 0.5->1, 127.5->128, 254.5->255, 255.5->255 (clamp), just below .5 -> 0"
    if n == 10:
        return [J(31, 15, 1, 31)], S0, S0, 0, "random data, M=1 s=31: everything shifts down to 0"
    if n == 11:
        pick = lambda c: [rng.choice([128, 200, 255]) for _ in range(c)]   # noqa: E731
        return ([J(22, 16, 1, 16, pick(256), pick(484))], S0, S0, 0,
                "data in {128,200,255}, K=16: acc >= 2^23 (bit 23 set) must stay unsigned")
    if n == 12:
        return ([J(27, 7, 200, 3, kernel=[0] * 49), J(29, 10, 77, 1, image=[0] * 841)], S0, S0, 0,
                "zero kernel, then zero image: every output 0x00, no X")
    # ---------------- tier 3: spatial mapping
    if n == 13:
        ramp = [(r * 37 + c * 13 + 1) % 256 for r in range(25) for c in range(25)]
        return ([J(25, 9, 1, 0, one_hot(9, 0, 0), ramp), J(25, 9, 1, 0, one_hot(9, 8, 8), ramp)], S0, S0, 0,
                "one-hot W[0][0] then W[8][8] on a unique ramp: flipped / transposed / off-by-one")
    if n == 14:
        return [J(32, 16, 1, 0, one_hot(16, 15, 15))], S0, S0, 0, "one-hot W[15][15], K=16: max kernel reach over tiles"
    if n == 15:
        seam = {7, 8, 9, 15, 16, 17, 31}
        img = [255 if (r in seam and c in seam) else 0 for r in range(32) for c in range(32)]
        # s=8 (not 0): output ~= weight value, so each impulse is visible and nothing clamps
        return ([J(32, 5, 1, 8, list(range(1, 26)), img)], S0, S0, 0,
                "255 impulses on tile seams (rows/cols 7,8,9,15,16,17,31), weights 1..25: halo between tiles")
    if n == 16:
        return [J(64, 14)], S0, S0, 0, "N=64 K=14 -> O=51, 7x7 tiles: all 4 image banks at full depth"
    if n == 17:
        chk = lambda w: [255 if (i // w + i % w) % 2 else 0 for i in range(w * w)]   # noqa: E731
        return [J(37, 12, kernel=chk(12), image=chk(37))], S0, S0, 0, "checkerboard 0/255 pixels and weights"
    if n == 18:
        return [J(47, 13)], S0, S0, 0, "prime N=47 K=13 -> O=35: partial right and bottom bands"
    # ---------------- tier 4: stalls
    if n == 19:
        return [J(41, 6)], (10, 2), (90, 32), 0, "severe output back-pressure: ping-pong halves fill up"
    if n == 20:
        return [J(24, 8)], S0, (99, 4), 0, "out_ready almost always 0 (99 %), array at full speed"
    if n == 21:
        return [J(35, 11)], (90, 16), (10, 2), 0, "input starvation: tiles wait for image rows"
    if n == 22:
        return [J(28, 7)], (1, 2500), (1, 2500), 0, "rare but very long (up to 2500 cycles) freezes on both sides"
    if n == 23:
        return [J(64, 16)], (50, 8), (60, 16), 0, "max workload with heavy stalls: port-0 and port-1 arbitration"
    if n == 24:
        return [J(19, 4), J(32, 10), J(21, 15)], (30, 4), (30, 4), 40, "start delayed up to 40 cycles between 3 jobs"
    # ---------------- tier 5: back-to-back
    if n == 25:
        return ([J(64, 16, 255, 0, [255] * 256, [255] * 4096),
                 J(17, 3, 1, 0, [1] * 9, [1] * 289),
                 J(19, 5, 1, 0, [0] * 25, [0] * 361)], S0, S0, 0,
                "poison: max all-255 job, then all-1 (O=15), then all-0 - no leftover bytes")
    if n == 26:
        k, img = data("random", 36, rng), data("random", 529, rng)
        return ([J(23, 6, M, s, k, img) for M, s in ((1, 0), (255, 16), (128, 12), (1, 31))], S0, S0, 0,
                "same N,K and data, only (M,s) changes: stale config registers")
    if n == 27:
        return [J(64, 16), J(16, 2), J(63, 15), J(16, 16)], S0, S0, 0, "size oscillation max -> min -> max -> min"
    if n == 28:
        return ([J(rng.randrange(max(20, K + 8), 49), K) for K in (6, 8, 10, 12, 14, 15)], S0, S0, 0,
                "K = 6, 8, 10, 12, 14, 15 (not in the public tests), calibrated M/s")
    if n == 29:
        kinds = ["random", "ramp", "sparse", "high"]
        jobs = []
        for i in range(16):
            N = rng.randrange(16, 56)
            jobs.append(J(N, rng.randrange(2, min(16, N) + 1), kind=kinds[i % 4]))
        return jobs, (35, 6), (40, 8), 0, "16 mixed jobs with stalls on both sides"
    if n == 30:
        kinds = ["random", "ramp", "sparse", "high", "small"]
        jobs = []
        for i in range(32):
            N = rng.randrange(16, 41)
            jobs.append(J(N, rng.randrange(2, min(16, N) + 1), kind=kinds[i % 5]))
        return jobs, (25, 4), (25, 4), 0, "32 jobs back to back: no state drift"
    raise ValueError(n)


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "tests", "custom")
    os.makedirs(folder, exist_ok=True)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import gen_hard_tests as H                 # the 70 hard tests c31..c100
    total = 0
    for n in range(1, 101):
        rng = random.Random(1000 + n)
        r = build(n, rng) if n <= 30 else H.build_hard(n, rng)
        jobs, sin, sout, delay, desc = r[:5]
        seed = r[5] if len(r) > 5 else 100 + n
        est = sum(H.est_cycles(j["N"], j["K"]) for j in jobs)
        total += est
        for p, _ in (sin, sout):
            assert p <= 99, f"c{n:02d}: stall probability {p} > 99"
        for j in jobs:
            assert (j["N"], j["K"], j["M"], j["s"]) not in PUBLIC, f"c{n:02d}: public config reused"
        name = os.path.join(folder, f"c{n:02d}")
        gold.write_test(name, jobs, stall_in=sin, stall_out=sout, start_delay=delay, seed=seed)
        with open(name + ".args", "w", newline="\n") as f:
            f.write(f"# c{n:02d}: {desc}\n")
            f.write(f"# stall_in {sin[0]}/{sin[1]}  stall_out {sout[0]}/{sout[1]}  start_delay {delay}"
                    f"  seed {seed}  (in the .in header: the kit TB has no stall plusargs)\n")
            f.write("# jobs: " + " ".join(f"({j['N']},{j['K']},{j['M']},{j['s']})" for j in jobs) + "\n")
            f.write("\n")                      # plusarg line (none needed)
        print(f"c{n:02d}: {len(jobs):2d} job(s)  ~{est:6d} cycles (no stalls)  {desc}")
    print(f"estimated total: {total} cycles without stalls")


if __name__ == "__main__":
    main()
