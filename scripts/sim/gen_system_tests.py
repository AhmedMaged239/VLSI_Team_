#!/usr/bin/env python3
"""Writes the SYSTEM (whole conv_accel) test suite for scripts/sim/run_tb_conv_accel.sh.

usage: gen_system_tests.py <folder>

Every test is a kit test (<name>.in / <name>.exp, read by tb/tb_conv_accel.v and checked by
scripts/check.py).  Expected outputs come from model/gold.py.  The jobs of one test run back to back
WITHOUT reset, exactly like the grader.

Test        What it covers (why it exists)
----------  ------------------------------------------------------------------------------------------
S1_sweep_n_* every N from 16 to 64 (every N mod 4 = every row alignment of the input side, every number
            of tiles), K cycling 2..16, random M and s
S2_sweep_k_* every K from 2 to 16 at N = 16 (K = 16 -> one output pixel, 1 output word), N = 17, N = 63
S3_extreme_* arithmetic and counter limits: N=64 K=16 all-255 (acc = 16,646,400, the 24-bit maximum)
            with M=255 s=0 (clamp) and M=255 s=31 (33-bit round sum -> 2); N=64 K=2 (No = 63:
            993 output words, the 10-bit word counter); N=16 K=16 (No = 1); M=1 s=31 (all 0);
            exact .5 rounding (ones data, M=1, s=1 / s=2)
S4_poison_* back-to-back jobs without reset: all-255 job, then all-0 job of the same size, then of
            another size, then all-1 (a register or SRAM word not cleared/written by the new job shows
            up as a wrong pixel)
S5_stall_in input almost never valid (90 %, up to 30 cycles): tiles must wait for rows (interlock a)
S6_stall_out receiver almost never ready (90 %, up to 30 cycles): bands must wait for a free half
            (interlock b, ping-pong) and the output register must hold its word
S7_mixed    50 % stalls on both sides + random start delay, mixed sizes
S8_random_* 3 random tests of 6 random jobs each, random stalls
"""
import os, sys, random
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "model"))
import gold


def job(N, K, M, s, kind, rng):
    return dict(N=N, K=K, M=M, s=s, kernel=gold.make_data(kind, K * K, rng),
                image=gold.make_data(kind, N * N, rng))


def main():
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    rng = random.Random(2026)
    T = lambda name: os.path.join(folder, name)

    # S1: every N (split into 7 tests of 7 jobs so they can run in parallel)
    for part in range(7):
        jobs = []
        for n in range(16 + 7 * part, 16 + 7 * part + 7):
            k = min(2 + (n % 15), n)
            jobs.append(job(n, k, rng.randrange(1, 256), rng.randrange(32), "random", rng))
        gold.write_test(T(f"S1_sweep_n_{part}"), jobs, seed=11 + part)

    # S2: every K at N = 16, 17, 63 (one test per N)
    for n, ks, tag in ((16, range(2, 17), "N16"), (17, range(2, 17), "N17"),
                       (63, range(2, 10), "N63a"), (63, range(10, 17), "N63b")):
        jobs = [job(n, k, rng.randrange(1, 256), rng.randrange(8, 24), "random", rng) for k in ks]
        gold.write_test(T(f"S2_sweep_k_{tag}"), jobs, seed=12)

    # S3: arithmetic / counter extremes (the three N=64 K=16 jobs are ~18,500 cycles each: own tests)
    gold.write_test(T("S3_extreme_clamp"), [job(64, 16, 255, 0, "max", rng)], seed=13)   # all 255
    gold.write_test(T("S3_extreme_33bit"), [job(64, 16, 255, 31, "max", rng)], seed=13)  # 33-bit sum -> 2
    gold.write_test(T("S3_extreme_zero"), [job(64, 16, 1, 31, "max", rng)], seed=13)     # rounds to 0
    jobs = [job(64, 2, 77, 9, "random", rng),      # No = 63: 993 output words
            job(16, 16, 200, 20, "random", rng),   # No = 1: one output word
            job(16, 2, 1, 1, "ones", rng),         # acc = 4  -> 4/2 = 2 exactly
            job(17, 3, 1, 4, "ones", rng),         # acc = 9  -> 9/16 = 0.5625 -> 1
            job(18, 2, 1, 3, "ones", rng),         # acc = 4  -> 4/8 = 0.5 exactly -> rounds UP to 1
            job(64, 3, 255, 0, "small", rng),
            job(19, 5, 3, 0, "ramp", rng)]
    gold.write_test(T("S3_extreme_misc"), jobs, seed=13)

    # S4: poisoned back-to-back jobs (2 tests)
    gold.write_test(T("S4_poison_a"), [job(37, 5, 1, 0, "max", rng), job(37, 5, 1, 0, "ones", rng),
                                       job(16, 2, 255, 0, "max", rng), job(16, 2, 255, 0, "ones", rng),
                                       job(23, 7, 9, 3, "ones", rng)], seed=14)
    gold.write_test(T("S4_poison_b"), [job(64, 16, 1, 0, "max", rng), job(64, 16, 255, 0, "small", rng)],
                    seed=14)

    # S5 / S6: one-sided heavy stalls
    mix = lambda: [job(19, 3, 77, 9, "random", rng), job(40, 9, 200, 18, "random", rng),
                   job(64, 2, 50, 10, "random", rng), job(33, 16, 130, 22, "random", rng)]
    gold.write_test(T("S5_stall_in"), mix(), stall_in=(90, 30), seed=15)
    gold.write_test(T("S6_stall_out"), mix(), stall_out=(90, 30), seed=16)

    # S7: both sides + start delay
    gold.write_test(T("S7_mixed"), mix(), stall_in=(50, 8), stall_out=(50, 8),
                    start_delay=20, seed=17)

    # S8: random
    for r in range(3):
        jobs = []
        for _ in range(6):
            n = rng.randrange(16, 65)
            k = rng.randrange(2, min(16, n) + 1)
            jobs.append(job(n, k, rng.randrange(1, 256), rng.randrange(32),
                            rng.choice(["random", "random", "small", "max", "ramp"]), rng))
        gold.write_test(T(f"S8_random_{r}"), jobs, stall_in=(rng.randrange(60), rng.randrange(1, 10)),
                        stall_out=(rng.randrange(60), rng.randrange(1, 10)),
                        start_delay=rng.randrange(10), seed=18 + r)
    print(f"system tests written to {folder}")


if __name__ == "__main__":
    main()
