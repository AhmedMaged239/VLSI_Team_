#!/usr/bin/env python3
"""gen_hard_tests.py - the 70 HARD "tutor-style" tests c31 .. c100 (used by scripts/gen_custom_tests.py).

Do not run this file alone; run   python3 scripts/gen_custom_tests.py   (it writes c01 .. c100).

The kit testbench can only change what is in the .in file: the job list (N, K, M, s, kernel, image),
the stall amounts, the start delay and the random seed.  A hidden test can only attack the design
through these, so every test below is one way a tutor could break a design that "passes the public
tests":

Tier  6  c31-c42  geometry:     every N 16..64, every K at odd N, every O = 1..8 at K=16, O = 56..63, every
                                N mod 4 x K mod 4, O = 8k / 8k+1 tile edges, max N with odd K, 64 jobs (MAXJOBS)
Tier  7  c43-c54  data maps:    unique-pixel images + one-hot kernels (every position for K=5), stripes
                                (row/col swap), bank/byte-lane coded images, diagonal vs anti-diagonal
                                (flip), last-weight-only kernels (pad bytes), first/last pixel impulses
Tier  8  c55-c66  arithmetic:   every s 0..31, M sweep, EXACT .5 for every s 1..31, one LSB below .5,
                                clamp edges 254.49/254.5/255.49/255.5/256, 33-bit sum for s 26..31,
                                32-bit product sign trap (acc*M around 2^31), identity (M=1 s=0)
Tier  9  c67-c80  handshakes:   50/1 toggling, 95/1, 99/2, 99/50, 90/64, start delay 500 / 5000, same jobs
                                with other seeds, max output rate (K=2) under stalls, 200-cycle bursts
Tier 10  c81-c90  state leak:   same N,K x10, max<->min alternation, K 16->2 and 2->16, N 64->16,
                                STALE-SRAM HALO (all-255 64x64 job, then smaller all-0 jobs), kernel poison,
                                odd last output word poison, 64-job and 48-job soaks with stalls
Tier 11  c91-c100 random:       fully random tests like a grader generator would make (random sizes,
                                data kinds, calibrated or random M/s, random stalls / delay / seed)
"""
import gen_custom_tests as G   # helpers: job, data, calib, one_hot, gold, PUBLIC

gold = G.gold
ACC_MAX = 255 * 255 * 256      # 16,646,400 (all-255 K=16)
ACC_BUILD = 255 * 255 * 255 + 254   # largest sum acc_job() can build exactly


# ------------------------------------------------------------------------------------------ helpers
def est_cycles(N, K):
    """rough cycle count of one job without stalls (tiles x K(K+7) + load/tail)."""
    O = N - K + 1
    t = (O + 7) // 8
    return t * t * K * (K + 7) + 150


def acc_job(J, T, M, s):
    """N=K=16 job (one output pixel) whose sum is exactly T: kernel 255 x255 then 1, so
    acc = 255 * (sum of the first 255 pixels) + last pixel."""
    assert 0 <= T <= ACC_BUILD
    A, B = divmod(T, 255)
    img, rem = [], A
    for _ in range(255):
        v = min(255, rem)
        img.append(v)
        rem -= v
    assert rem == 0
    img.append(B)
    kern = [255] * 255 + [1]
    assert gold.conv_sums(16, 16, kern, img)[0] == T
    return J(16, 16, M, s, kern, img)


def hash_img(N, a=31, b=17):
    return [(r * a + c * b + (r * c) % 7) % 256 for r in range(N) for c in range(N)]


def calib_max(N, K, kernel, image, target=250):
    """(M, s) so the LARGEST output is about `target`: the full output range is used, no clamp."""
    mx = max(gold.conv_sums(N, K, kernel, image))
    if mx == 0:
        return 1, 0
    best = (1, 0)
    for s in range(32):
        M = (target << s) // mx
        if 1 <= M <= 255:
            best = (M, s)
    return best


def half_cases(rng, s, below=False):
    """(T, M) with T*M = (2q+1) * 2^(s-1) exactly (an exact .5 after the shift), or 1..M-1 below it."""
    opts = []
    for q in range(0, 255):
        num = (2 * q + 1) << (s - 1)
        for M in range(1, 256):
            if below:
                if M > max(1, 1 << (s - 1)):
                    continue
                T = (num - 1) // M
                if 0 <= T <= ACC_BUILD and T * M < num:
                    opts.append((T, M))
            elif num % M == 0 and num // M <= ACC_BUILD:
                opts.append((num // M, M))
    return rng.choice(opts)


# ------------------------------------------------------------------------------------------ the tests
def build_hard(n, rng):
    """returns (jobs, stall_in, stall_out, start_delay, description[, seed]) of test number n (31..100)."""
    J = lambda *a, **k: G.job(*a, rng=rng, **k)   # noqa: E731
    S0 = (0, 1)
    rk = lambda N, hi=16: rng.randrange(2, min(hi, N) + 1)   # noqa: E731
    kinds = ["random", "ramp", "sparse", "high", "small"]

    # ================= tier 6: geometry
    if n == 31:
        return ([J(N, rk(N), kind=kinds[N % 5]) for N in range(16, 40)], S0, S0, 0,
                "every N 16..39 (24 jobs, every row alignment), random K")
    if n == 32:
        return ([J(N, rng.choice([2, 3]), kind=kinds[N % 5]) for N in range(40, 65)], S0, S0, 0,
                "every N 40..64 (25 jobs) with K 2/3: 25..64 tiles each, deep SRAM rows")
    if n == 33:
        return ([J(31, K, kind=kinds[K % 5]) for K in range(2, 17)], S0, S0, 0,
                "every K 2..16 at odd N=31 (O = 30..16)")
    if n == 34:
        return ([J(15 + o, 16, kind=kinds[o % 5]) for o in range(1, 9)], S0, S0, 0,
                "K=16 with O = 1..8 (N 16..23): every partial size of a single tile")
    if n == 35:
        return ([J(64, K) for K in range(2, 10)], S0, S0, 0,
                "N=64 with K 2..9: O = 63..56, the biggest outputs, 64 tiles each")
    if n == 36:
        jobs = []
        for O in (8, 9, 16, 17, 24, 25, 32, 33, 40, 41):
            K = rng.randrange(max(2, 17 - O), min(16, 65 - O) + 1)
            if O >= 32:
                K = rng.randrange(2, 6)
            jobs.append(J(O + K - 1, K))
        return jobs, S0, S0, 0, "O = 8k and 8k+1 (a full tile edge, then one extra column/row)"
    if n == 37:
        jobs = []
        for nm in range(4):
            for km in range(4):
                K = [4, 5, 2, 3][km] + (4 if nm % 2 else 0)
                N = 20 + nm + 4 * rng.randrange(0, 2)
                jobs.append(J(N, K, kind=kinds[(nm + km) % 5]))
        return jobs, S0, S0, 0, "all 16 combinations of N mod 4 and K mod 4"
    if n == 38:
        return [J(24, 16), J(33, 16), J(40, 16)], S0, S0, 0, "K=16 with O = 9, 18, 25 (partial tiles at max K)"
    if n == 39:
        return [J(64, 15), J(64, 13)], S0, S0, 0, "max N=64 with odd big K = 15 and 13"
    if n == 40:
        return [J(N, 7) for N in (56, 57, 63, 64)], S0, S0, 0, "K=7 with O = 50, 51, 57, 58"
    if n == 41:
        return ([J(17, K, kind=kinds[K % 5]) for K in range(2, 18) if K <= 16] +
                [J(N, N - 1 if N <= 17 else 16) for N in (16, 17)], S0, S0, 0,
                "N=17 with every K, plus O=1..2 at K=N-1 / K=16")
    if n == 42:
        jobs = []
        for i in range(64):
            N = rng.randrange(16, 20)
            jobs.append(J(N, rk(N), kind=kinds[i % 5]))
        return jobs, S0, S0, 0, "64 jobs in one test (MAXJOBS): job counters, done/ready protocol"

    # ================= tier 7: data patterns that expose mapping bugs
    if n == 43:
        img = hash_img(40)
        return ([J(40, 11, 1, 0, G.one_hot(11, r, c), img) for r, c in ((0, 10), (10, 0), (5, 5), (3, 8))],
                S0, S0, 0, "unique-pixel image + one-hot kernels at 4 places: output = shifted image")
    if n == 44:
        k = G.data("random", 36, rng)
        rows = [(r * 7) % 256 for r in range(37) for c in range(37)]
        cols = [(c * 7) % 256 for r in range(37) for c in range(37)]
        return [J(37, 6, kernel=k, image=rows), J(37, 6, kernel=k, image=cols)], S0, S0, 0, \
            "row stripes then column stripes, same kernel: catches a row/column swap"
    if n == 45:
        img = [64 * ((r + (r >> 2)) & 3) + 16 * (c & 3) + ((r >> 2) & 15) for r in range(64) for c in range(64)]
        return [J(64, 3, image=img), J(64, 4, image=img)], S0, S0, 0, \
            "image coded by bank (row+row/4)%4 and byte lane x%4: a wrong bank/lane changes the value"
    if n == 46:
        l3 = [rng.randrange(1, 256) if c % 4 == 3 else 0 for r in range(29) for c in range(29)]
        l0 = [rng.randrange(1, 256) if c % 4 == 0 else 0 for r in range(30) for c in range(30)]
        return [J(29, 4, image=l3), J(30, 5, image=l0)], S0, S0, 0, \
            "only byte lane 3 (then only lane 0) of each word is non-zero"
    if n == 47:
        img = [255 if r == c else 0 for r in range(48) for c in range(48)]
        anti = [1 if j == 8 - i else 0 for i in range(9) for j in range(9)]
        diag = [1 if j == i else 0 for i in range(9) for j in range(9)]
        return [J(48, 9, 1, 0, anti, img), J(48, 9, 1, 0, diag, img)], S0, S0, 0, \
            "diagonal image with anti-diagonal then diagonal kernel: a flipped kernel gives other outputs"
    if n == 48:
        img = hash_img(20, 13, 29)
        return ([J(20, 5, 1, 0, G.one_hot(5, p // 5, p % 5), img) for p in range(25)], S0, S0, 0,
                "one-hot kernel at EVERY position of a 5x5 kernel (25 jobs): exact weight-index mapping")
    if n == 49:
        img = hash_img(24, 11, 23)
        return ([J(24, 16, 1, 0, G.one_hot(16, r, c), img) for r, c in ((0, 15), (15, 0), (7, 8), (8, 7))],
                S0, S0, 0, "K=16 one-hot at (0,15) (15,0) (7,8) (8,7)")
    if n == 50:
        jobs = []
        for K in (3, 5, 7, 9, 11, 13, 15):
            k = [0] * (K * K)
            k[-1] = 255
            jobs.append(J(max(16, K + 10), K, 1, 8, kernel=k))
        return jobs, S0, S0, 0, "only the LAST weight is set (in the last, partly padded kernel word)"
    if n == 51:
        jobs = []
        for N in (33, 35, 37, 39):
            img = [0] * (N * N)
            for p in (0, N - 1, N * (N - 1), N * N - 1):
                img[p] = 255
            jobs.append(J(N, rk(N), 1, 8, image=img))
        return jobs, S0, S0, 0, "impulses only at the 4 corner pixels (first and LAST input word) of odd N"
    if n == 52:
        jobs = []
        for N, K in ((50, 7), (43, 12)):
            img = [rng.randrange(1, 256) if rng.random() < 0.01 else 0 for _ in range(N * N)]
            k = G.data("random", K * K, rng)
            M, s = calib_max(N, K, k, img)
            jobs.append(J(N, K, M, s, k, img))
        return jobs, S0, S0, 0, "1 % sparse impulses (most outputs 0), scaled so the max is ~250"
    if n == 53:
        k = [(i * 16 + j) & 255 for i in range(16) for j in range(16)]
        img = [(r * 4 + c) % 256 for r in range(45) for c in range(45)]
        return [J(45, 16, kernel=k, image=img)], S0, S0, 0, "gradient kernel + gradient image (asymmetric both ways)"
    if n == 54:
        jobs = []
        for N, K in ((36, 7), (42, 3), (27, 13)):
            k, img = G.data("random", K * K, rng), G.data("random", N * N, rng)
            M, s = calib_max(N, K, k, img)
            jobs.append(J(N, K, M, s, k, img))
        return jobs, S0, S0, 0, "M/s set so the largest output is ~250: every output bit 0..7 is used"

    # ================= tier 8: arithmetic
    if n == 55:
        return ([J(16, 2, rng.randrange(1, 256), s) for s in range(32)], S0, S0, 0,
                "every shift s = 0..31 with random M (random data)")
    if n == 56:
        k, img = G.data("random", 9, rng), G.data("random", 324, rng)
        _, s = G.calib(18, 3, k, img)
        return ([J(18, 3, M, s, k, img) for M in (1, 2, 3, 64, 127, 128, 129, 254, 255)], S0, S0, 0,
                "M = 1, 2, 3, 64, 127, 128, 129, 254, 255 at one s, same data")
    if n == 57:
        jobs = []
        for s in range(1, 32):
            T, M = half_cases(rng, s)
            jobs.append(acc_job(J, T, M, s))
        return jobs, S0, S0, 0, "EXACT .5 after the shift for every s = 1..31 (must round up)"
    if n == 58:
        jobs = []
        for s in range(1, 32):
            T, M = half_cases(rng, s, below=True)
            jobs.append(acc_job(J, T, M, s))
        return jobs, S0, S0, 0, "just BELOW .5 for every s = 1..31 (must round down)"
    if n == 59:
        jobs = []
        for o in range(1, 9):
            jobs.append(J(15 + o, 16, rng.randrange(200, 256), rng.randrange(25, 32),
                          [255] * 256, [255] * ((15 + o) ** 2)))
        return jobs, S0, S0, 0, "max acc (all 255, K=16), M 200..255, s 25..31: 33-bit sums"
    if n == 60:
        jobs = []
        for s in (9, 12, 15):
            u = 1 << s
            for X in (u * 254 + u // 2 - 1, u * 254 + u // 2, u * 255 + u // 2 - 1, u * 255 + u // 2, u * 256,
                      u * 255):
                if X <= ACC_BUILD:
                    jobs.append(acc_job(J, X, 1, s))
        return jobs, S0, S0, 0, "clamp edges: 254.49 254.5 255.49 255.5 256 255 for s = 9, 12, 15"
    if n == 61:
        return ([J(50, 2, 1, 0, kind="small"), J(45, 3, 2, 0, kind="small")], S0, S0, 0,
                "s = 0, small data, no clamp: output = exact sum (no rounding constant at all)")
    if n == 62:
        img = G.data("random", 4096, rng)
        return ([J(64, 2, 1, 0, [1, 0, 0, 0], img), J(64, 2, 1, 0, [0, 0, 0, 1], img)], S0, S0, 0,
                "identity: one-hot w=1, M=1, s=0 -> output = the 64x64 image, every pixel checked")
    if n == 63:
        T0 = (1 << 31) // 255
        jobs = [acc_job(J, T, 255, 24) for T in (T0 - 1, T0, T0 + 1, T0 + 2, ACC_BUILD)]
        jobs.append(J(16, 16, 255, 24, [255] * 256, [255] * 256))     # acc = 16,646,400
        jobs.append(J(20, 16, 255, 24, kind="high"))
        return jobs, S0, S0, 0, "acc*M around 2^31 (signed-product trap) and up to 4.24e9, s = 24"
    if n == 64:
        return ([J(16, 16, M, s, [255] * 256, [255] * 256) for s, M in
                 ((26, 255), (27, 254), (28, 253), (29, 255), (30, 254), (31, 253))], S0, S0, 0,
                "acc*M + 2^(s-1) > 2^32 for s = 27..31 (and just under for s = 26)")
    if n == 65:
        jobs = []
        for _ in range(16):
            N = rng.randrange(16, 41)
            jobs.append(J(N, rk(N), rng.randrange(1, 256), rng.randrange(32), kind=rng.choice(kinds)))
        return jobs, S0, S0, 0, "16 jobs with fully random M and s (many outputs 0 or 255)"
    if n == 66:
        k = [0] * 64
        k[rng.randrange(64)] = 255
        return [J(30, 8, 255, 16, kernel=k)], S0, S0, 0, "one weight 255, M=255, s=16: big product, mid outputs"

    # ================= tier 9: handshakes, stalls, delays, seeds
    mix6 = lambda: [J(N, rk(N), kind=kinds[i % 5]) for i, N in enumerate(  # noqa: E731
        [rng.randrange(16, 34) for _ in range(6)])]
    if n == 67:
        return mix6(), (50, 1), (50, 1), 0, "50 %/1-cycle stalls on both sides (valid/ready toggling)"
    if n == 68:
        return mix6(), S0, (95, 1), 0, "out_ready low 95 % of the time in 1-cycle pieces"
    if n == 69:
        return [J(40, 3), J(23, 9)], (99, 2), S0, 0, "in_valid low before 99 % of the words"
    if n == 70:
        return [J(24, 5)], (99, 50), (20, 3), 0, "extreme input starvation: 99 %, up to 50 cycles per word"
    if n == 71:
        return [J(20, 4), J(16, 16)], (10, 2), (99, 50), 0, "extreme receiver stall: 99 %, up to 50 cycles"
    if n == 72:
        return [J(18, 3), J(21, 6)], (90, 64), (90, 64), 0, "90 %, up to 64 cycles, on both sides"
    if n == 73:
        return mix6(), (20, 2), (20, 2), 500, "start delayed up to 500 cycles (garbage cfg while idle)"
    if n == 74:
        return [J(19, 4), J(26, 9), J(16, 16)], (10, 3), (10, 3), 5000, "start delayed up to 5000 cycles"
    if n in (75, 76):
        r2 = G.random.Random(7575)                  # same jobs in c75 and c76
        jobs = [G.job(N, r2.randrange(2, min(16, N) + 1), rng=r2, kind=kinds[N % 5])
                for N in [r2.randrange(16, 33) for _ in range(8)]]
        if n == 75:
            return jobs, (60, 6), (40, 10), 0, "8 jobs, stalls 60/6 and 40/10, seed A", 7501
        return jobs, (40, 10), (60, 6), 3, "the SAME 8 jobs as c75 with swapped stalls and seed B", 9902
    if n == 77:
        return [J(64, 2)], S0, (70, 3), 0, "K=2 (max output rate, 993 words) with out_ready low 70 %"
    if n == 78:
        return [J(64, 2)], (80, 8), S0, 0, "K=2 max image with in_valid low 80 %: input-bound tiles"
    if n == 79:
        return ([J(16, 2), J(64, 9), J(16, 16), J(48, 2)], (40, 10), (40, 10), 0,
                "tiny / big / tiny / wide jobs under 40 %/10 stalls")
    if n == 80:
        return [J(40, 2)], S0, (30, 200), 0, "out_ready low in bursts of up to 200 cycles (longer than a band)"

    # ================= tier 10: back-to-back state leak
    if n == 81:
        return ([J(21, 6, kind=kinds[i % 5]) for i in range(10)], S0, S0, 0,
                "same N=21 K=6 ten times with new data and new M/s each time")
    if n == 82:
        return ([J(64, 2) if i % 2 == 0 else J(16, 16) for i in range(6)], S0, S0, 0,
                "max output (64,2) <-> min output (16,16) alternating 3 times")
    if n == 83:
        return [J(20, K, kind=kinds[K % 5]) for K in range(16, 1, -1)], S0, S0, 0, \
            "K 16 -> 2 at N=20 (old kernel words must not be used)"
    if n == 84:
        return [J(20, K, kind=kinds[K % 5]) for K in range(2, 17)], S0, S0, 0, "K 2 -> 16 at N=20"
    if n == 85:
        return ([J(N, rng.randrange(2, 5), kind=kinds[N % 5]) for N in range(64, 15, -6)], S0, S0, 0,
                "N 64 -> 16 in steps of 6 (row counters / bank addresses restart)")
    if n == 86:
        jobs = []
        for N2 in (63, 17, 33, 50):
            jobs.append(J(64, 2, 1, 0, [255] * 4, [255] * 4096))
            jobs.append(J(N2, 2, 1, 0, G.data("random", 4, rng), [0] * (N2 * N2)))
        return jobs, S0, S0, 0, \
            "STALE SRAM: all-255 64x64 job, then a smaller ALL-ZERO image (63, 17, 33, 50): output must be 0"
    if n == 87:
        return ([J(16, 16, 1, 0, [255] * 256, [255] * 256),
                 J(20, 3, 1, 0, [0] * 9, G.data("random", 400, rng)),
                 J(16, 16, 1, 0, [255] * 256, [255] * 256),
                 J(20, 15, 1, 0, [0] * 225, G.data("random", 400, rng))], S0, S0, 0,
                "STALE KERNEL: all-255 K=16 kernel, then smaller all-ZERO kernels: output must be 0")
    if n == 88:
        jobs = []
        for N, K in ((19, 5), (22, 8), (17, 3), (30, 16), (25, 3), (20, 6)):
            jobs.append(J(N, K, 255, 0, [255] * (K * K), [255] * (N * N)))
            jobs.append(J(N + 1, K, 1, 0, [0] * (K * K), G.data("random", (N + 1) ** 2, rng)))
        return jobs, S0, S0, 0, "odd O (last word has 1 or 3 bytes) all-255, then all-0: pad bytes and aligner"
    if n == 89:
        jobs = []
        for i in range(64):
            N = rng.randrange(16, 25)
            K = rk(N)
            if rng.random() < 0.3:
                jobs.append(J(N, K, rng.randrange(1, 256), rng.randrange(32), kind=kinds[i % 5]))
            else:
                jobs.append(J(N, K, kind=kinds[i % 5]))
        return jobs, (20, 3), (20, 3), 0, "64-job soak (MAXJOBS) with stalls on both sides"
    if n == 90:
        jobs = []
        for i in range(48):
            N = rng.randrange(16, 27)
            jobs.append(J(N, rk(N), kind=kinds[i % 5]))
        return jobs, (15, 2), (15, 2), 10, "48-job soak with start delay and stalls"

    # ================= tier 11: random grader-style tests
    if 91 <= n <= 100:
        budget, jobs = 30000, []
        nj = rng.randrange(3, 11)
        while len(jobs) < nj:
            N = rng.randrange(16, 65)
            K = rk(N)
            if est_cycles(N, K) > budget:
                continue
            budget -= est_cycles(N, K)
            kind = rng.choice(kinds)
            if rng.random() < 0.3:
                jobs.append(J(N, K, rng.randrange(1, 256), rng.randrange(32), kind=kind))
            else:
                jobs.append(J(N, K, kind=kind))
        sin = (rng.randrange(0, 81), rng.randrange(1, 21))
        sout = (rng.randrange(0, 81), rng.randrange(1, 21))
        return (jobs, sin, sout, rng.randrange(0, 21),
                f"random grader-style test ({len(jobs)} jobs, random stalls/delay/seed)", rng.randrange(1, 100000))
    raise ValueError(n)
