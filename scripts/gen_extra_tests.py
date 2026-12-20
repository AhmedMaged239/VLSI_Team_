#!/usr/bin/env python3
"""gen_extra_tests.py - 20 more system tests: c101 .. c114 (kit testbench) and e01 .. e06 (extended testbench).

usage (from the repository root):   python3 scripts/gen_extra_tests.py

c101 .. c114 are normal kit tests in tests/custom/ (read by tb/tb_conv_accel.v, checked by scripts/check.py).
They aim at the clock-gated versions (v5g, v11): the loader / pixel clocks stop 63 cycles after the last
step, the quantiser, output-stage and settings registers load only on their enables.

  c101  input freezes of 55..75 cycles (around the 63-cycle gating window) in the middle of jobs
  c102  output freezes of 55..75 cycles (bands fill, the array pauses around the window)
  c103  both sides: rare freezes of up to 130 cycles
  c104  12 mixed jobs with start delays of up to 70 cycles (every gated block idles, then restarts)
  c105  slow (K=16) and fast (K=2) jobs alternating, no delay (gate enables switch every job)
  c106  O = 8k+1 (packed last row) for k = 1..7 with 20 %/64-cycle stalls on both sides
  c107  N=64 K=3 with out_ready low 99 % in 1-cycle pieces (output stage holds every value)
  c108  20 jobs: same image, new M / s each time, start delay up to 80 (settings after long idle)
  c109 .. c114  random grader-style tests (new seeds)

e01 .. e06 are in tests/extra/ and need tb/tb_conv_accel_ext.v (a copy of the kit testbench with two more
header lines; run them with scripts/sim/run_extra_tests.sh):
  reset_at C L   rst_n is pulled low at cycle C for L cycles (between clock edges).  The testbench then
                 restarts the WHOLE job list from job 0 and forgets the outputs recorded before the reset,
                 so the expected output (.exp) is the normal one.  The design must come back clean: no
                 stale pixels, kernel words, settings or output words.
  junk_in 1      while no input word is due (waiting for acceptance, after the last word of a job), the
                 testbench drives in_valid = 1 with random data.  in_ready must stay 0 then, so no junk
                 word is taken (a valid/ready transfer needs both).

  e01  reset during the image load of job 0, then 2 jobs
  e02  reset during the compute of a 64x64 K=16 all-255 job, then the same job list (stale SRAM / acc)
  e03  reset while output words are draining under 70 % output stalls
  e04  two resets in one test (load and compute), stalls on both sides
  e05  junk input words offered whenever no word is due, 6 jobs, stalls
  e06  junk input words + a reset in the middle of job 2 of 4

Deterministic: random.Random(3000 + number).  model/gold.py and the kit files are only read.
"""
import os
import random
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_custom_tests as G   # noqa: E402  (job, data, calib, gold, PUBLIC)
import gen_hard_tests as H     # noqa: E402  (build_hard for the random tests, est_cycles)

gold = G.gold
S0 = (0, 1)
KINDS = ["random", "ramp", "sparse", "high", "small"]


def kit_test(n, rng):
    """returns (jobs, stall_in, stall_out, start_delay, description, seed) of c<n>."""
    J = lambda *a, **k: G.job(*a, rng=rng, **k)   # noqa: E731
    if n == 101:
        return ([J(40, 5), J(33, 9), J(48, 3)], (3, 75), S0, 0,
                "input freezes of up to 75 cycles (around the 63-cycle gating window) mid-job", 501)
    if n == 102:
        return ([J(40, 5), J(29, 7), J(64, 2)], S0, (3, 75), 0,
                "output freezes of up to 75 cycles: bands fill and the array pauses around the gating window", 502)
    if n == 103:
        return ([J(36, 6), J(52, 4), J(21, 11)], (1, 130), (1, 130), 0,
                "rare freezes of up to 130 cycles on both sides", 503)
    if n == 104:
        jobs = [J(rng.randrange(16, 49), k, kind=KINDS[i % 5]) for i, k in
                enumerate([2, 3, 5, 7, 9, 11, 13, 16, 4, 6, 8, 10])]
        return (jobs, (10, 3), (10, 3), 70,
                "12 mixed jobs, start delay up to 70 cycles: every gated block idles, then restarts", 504)
    if n == 105:
        jobs = []
        for i in range(5):
            jobs.append(J(20 + i, 16, kind=KINDS[i]))
            jobs.append(J(60 - i, 2, kind=KINDS[(i + 2) % 5]))
        return (jobs, S0, S0, 0, "slow K=16 and fast K=2 jobs alternating, no delay", 505)
    if n == 106:
        jobs = [J(9 + K - 1 + 8 * (k - 1), K) for k, K in zip(range(1, 8), [9, 5, 7, 3, 4, 6, 2])]   # N >= 16
        return (jobs, (20, 64), (20, 64), 0,
                "O = 9, 17, .., 57 (packed last row) with 20 %/64-cycle stalls on both sides", 506)
    if n == 107:
        return ([J(64, 3)], S0, (99, 1), 0,
                "N=64 K=3 with out_ready low 99 % in 1-cycle pieces (output stage holds every value)", 507)
    if n == 108:
        N, K = 30, 7
        kernel = G.data("random", K * K, rng)
        image = G.data("random", N * N, rng)
        jobs = []
        for i in range(20):
            M, s = rng.randrange(1, 256), rng.randrange(0, 32)
            jobs.append(J(N, K, M, s, kernel=kernel, image=image))
        return (jobs, S0, S0, 80, "20 jobs, same data, new M / s each time, start delay up to 80", 508)
    # c109 .. c114: random grader-style tests, the same recipe as c91 .. c100 with new seeds
    r = H.build_hard(91, rng)
    return (r[0], r[1], r[2], r[3], "random grader-style test, new seed (" + r[4].split("(")[1], r[5])


def ext_test(n, rng):
    """returns (jobs, stall_in, stall_out, start_delay, resets [(C, L)], junk, description, seed) of e<n>."""
    J = lambda *a, **k: G.job(*a, rng=rng, **k)   # noqa: E731
    if n == 1:
        return ([J(40, 5), J(24, 3)], S0, S0, 0, [(300, 3)], 0,
                "reset during the image load of job 0, then the 2 jobs again", 601)
    if n == 2:
        big = J(64, 16, 255, 0, kernel=[255] * 256, image=[255] * 4096)
        return ([big, J(33, 4, kind="small"), J(20, 9, kind="sparse")], S0, S0, 0, [(9000, 5)], 0,
                "reset during the compute of an all-255 64x64 K=16 job, then the 3 jobs (stale SRAM / acc)", 602)
    if n == 3:
        return ([J(40, 2), J(18, 5)], S0, (70, 3), 0, [(1500, 2)], 0,
                "reset while output words drain under 70 % output stalls", 603)
    if n == 4:
        return ([J(48, 6), J(16, 16), J(37, 3)], (20, 4), (20, 4), 0, [(400, 4), (2500, 2)], 0,
                "two resets (load, compute) in one test, stalls on both sides", 604)
    if n == 5:
        jobs = [J(rng.randrange(16, 41), rng.randrange(2, 12), kind=KINDS[i % 5]) for i in range(6)]
        return (jobs, (15, 3), (15, 3), 20, [], 1,
                "junk input words offered whenever no word is due (must not be taken), 6 jobs", 605)
    jobs = [J(25, 5), J(30, 8), J(44, 3), J(18, 12)]
    return (jobs, (10, 2), (10, 2), 10, [(1800, 3)], 1, "junk input words + a reset in the middle of job 2", 606)


def write_args(name, label, desc, sin, sout, delay, seed, jobs, extra=""):
    with open(name + ".args", "w", newline="\n") as f:
        f.write(f"# {label}: {desc}\n")
        f.write(f"# stall_in {sin[0]}/{sin[1]}  stall_out {sout[0]}/{sout[1]}  start_delay {delay}  seed {seed}{extra}\n")
        f.write("# jobs: " + " ".join(f"({j['N']},{j['K']},{j['M']},{j['s']})" for j in jobs) + "\n")
        f.write("\n")


def main():
    custom = os.path.join(ROOT, "tests", "custom")
    extra = os.path.join(ROOT, "tests", "extra")
    os.makedirs(extra, exist_ok=True)
    for n in range(101, 115):
        rng = random.Random(3000 + n)
        jobs, sin, sout, delay, desc, seed = kit_test(n, rng)
        for p, _ in (sin, sout):
            assert p <= 99
        for j in jobs:
            assert (j["N"], j["K"], j["M"], j["s"]) not in G.PUBLIC
        name = os.path.join(custom, f"c{n}")
        gold.write_test(name, jobs, stall_in=sin, stall_out=sout, start_delay=delay, seed=seed)
        write_args(name, f"c{n}", desc, sin, sout, delay, seed, jobs)
        print(f"c{n}: {len(jobs):2d} job(s)  {desc}")
    for n in range(1, 7):
        rng = random.Random(3200 + n)
        jobs, sin, sout, delay, resets, junk, desc, seed = ext_test(n, rng)
        name = os.path.join(extra, f"e{n:02d}")
        gold.write_test(name, jobs, stall_in=sin, stall_out=sout, start_delay=delay, seed=seed)
        with open(name + ".in") as f:
            body = f.read()
        head = "".join(f"reset_at {c} {l}\n" for c, l in resets) + (f"junk_in {junk}\n" if junk else "")
        with open(name + ".in", "w", newline="\n") as f:
            f.write(head + body)
        extra_txt = "".join(f"  reset_at {c}/{l}" for c, l in resets) + ("  junk_in" if junk else "")
        write_args(name, f"e{n:02d}", desc, sin, sout, delay, seed, jobs, extra_txt)
        print(f"e{n:02d}: {len(jobs):2d} job(s)  {desc}")


if __name__ == "__main__":
    main()
