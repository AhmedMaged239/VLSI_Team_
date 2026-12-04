#!/usr/bin/env python3
"""summarize_custom_tests.py - builds the result table of the custom tests (used by run_custom_tests.sh).

usage: summarize_custom_tests.py <tests folder> <check.py output file> <csv file>

Inputs per test cXX: cXX.in (stall settings), cXX.args (description), cXX.sim.txt (testbench output with
the PERF lines of tb/perf_monitor.v) and the check.py lines.  Writes the CSV and prints a Markdown table.

Bottleneck = the biggest of the four cycle buckets of tb/perf_monitor.v (summed over the jobs of the test):
  compute   the array is the limit (every cycle issues a window step)
  wait_in   tiles wait for image rows / kernel (input side)
  wait_out  tiles wait for a free Shared-Buffer half (output side, ping-pong)
  tail      after the last tile: array drain + sending the last band
"""
import csv
import glob
import os
import re
import sys


def main():
    folder, check_file, csv_file = sys.argv[1:4]
    check = open(check_file).read().splitlines()
    rows, n_fail = [], 0
    names = sorted((os.path.basename(p)[:-3] for p in glob.glob(os.path.join(folder, "c[0-9]*.in"))),
                   key=lambda x: int(x[1:]))
    for t in names:
        base = os.path.join(folder, t)
        hdr = dict()
        with open(base + ".in") as f:
            for _ in range(4):
                p = f.readline().split()
                hdr[p[0]] = [int(v) for v in p[1:]]
        desc = open(base + ".args").readline().lstrip("# ").split(": ", 1)[-1].strip()
        jobs_line = [l for l in open(base + ".args") if l.startswith("# jobs:")][0][8:].strip()
        sim = open(base + ".sim.txt").read() if os.path.exists(base + ".sim.txt") else ""
        perf = [dict(zip(m.split()[3::2], map(int, m.split()[4::2])))
                for m in re.findall(r"^PERF job \d+ .*$", sim, re.M)]
        jl = [l for l in check if re.match(rf"(.*/)?{t} job \d+ ", l)]
        tl = [l for l in check if re.match(rf"(\S*/)?{t}: (PASS|FAIL)", l)]
        ok = bool(tl) and "PASS" in tl[0] and all(": PASS" in l for l in jl) and len(jl) > 0
        n_fail += 0 if ok else 1
        cyc = [int(m) for l in jl for m in re.findall(r"(\d+) cycles", l)]
        tot = {k: sum(p.get(k, 0) for p in perf) for k in
               ("cycles", "compute", "wait_in", "wait_out", "tail", "out_block", "tiles")}
        c_all = max(1, tot["cycles"])
        pct = {k: 100.0 * tot[k] / c_all for k in ("compute", "wait_in", "wait_out", "tail")}
        sin, sout = hdr["stall_in"], hdr["stall_out"]
        bn = max(("compute", "wait_in", "wait_out", "tail"), key=lambda k: tot[k])
        if bn == "compute":
            why = "array-bound: every tile needs K*(K+7) step cycles and nothing else makes it wait"
        elif bn == "wait_in":
            why = (f"input starvation: stall_in {sin[0]}%/{sin[1]} makes the image rows arrive late"
                   if sin[0] else
                   "input loading: a tile needs rows up to R0+K+6 (and the whole kernel) in SRAM at "
                   "1 word/cycle; with few tiles the load time is bigger than the compute time")
        elif bn == "wait_out":
            why = (f"receiver back-pressure: stall_out {sout[0]}%/{sout[1]} ({tot['out_block']} blocked "
                   "cycles); both ping-pong halves stay full" if sout[0] else
                   "output side: it shares AUX port 1 with the weight reads (weights win), so it only "
                   "reads in the 7 non-weight cycles of every K+7; small K bands compute faster than "
                   "they are sent")
        else:
            why = (f"receiver stalls after the last tile ({tot['out_block']} blocked cycles)"
                   if tot["out_block"] > tot["tail"] // 2 else
                   "array drain + sending the last band (1 word/cycle) after the last tile")
        rows.append(dict(test=t, result="PASS" if ok else "FAIL", jobs=len(jl) or len(perf),
                         configs=jobs_line, cycles_total=sum(cyc), cycles_per_job=" ".join(map(str, cyc)),
                         tiles=tot["tiles"], compute_pct=f"{pct['compute']:.1f}",
                         wait_in_pct=f"{pct['wait_in']:.1f}", wait_out_pct=f"{pct['wait_out']:.1f}",
                         tail_pct=f"{pct['tail']:.1f}", out_block=tot["out_block"],
                         stall_in=f"{sin[0]}/{sin[1]}", stall_out=f"{sout[0]}/{sout[1]}",
                         bottleneck=bn, why=why, description=desc))
    with open(csv_file, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
    print("| test | result | jobs | cycles | compute % | wait_in % | wait_out % | tail % | bottleneck |")
    print("|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        print(f"| {r['test']} | {r['result']} | {r['jobs']} | {r['cycles_total']} | {r['compute_pct']} | "
              f"{r['wait_in_pct']} | {r['wait_out_pct']} | {r['tail_pct']} | {r['bottleneck']} |")
    print(f"\ncustom tests: {len(rows) - n_fail} passed, {n_fail} failed")
    return 1 if n_fail else 0


if __name__ == "__main__":
    sys.exit(main())
