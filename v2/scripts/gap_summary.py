#!/usr/bin/env python3
"""Summarise one gap log written by cpu_melter_bug2 (RYI_GAP=1).
Prints one CSV line: gap_n,mean_ns,p50_ns,p90_ns,p99_ns,max_ns,yield_frac,mean_noyield_ns,mean_yield_ns,tsc_hz
(stdlib only; prints NA fields if the log is missing/empty)."""
import sys
NA = ",".join(["NA"] * 10)
try:
    hz, ticks, ys = None, [], []
    for line in open(sys.argv[1]):
        if line.startswith("#"):
            if "tsc_hz=" in line:
                hz = float(line.split("tsc_hz=")[1].split()[0])
        elif line.startswith("G,"):
            p = line.rstrip().split(",")
            ticks.append(int(p[3])); ys.append(int(p[4]))
    if not ticks or not hz:
        print(NA); sys.exit(0)
    ns = sorted(t / hz * 1e9 for t in ticks)
    n = len(ns)
    q = lambda f: ns[min(n - 1, int(f * (n - 1) + 0.5))]
    ty = [t / hz * 1e9 for t, y in zip(ticks, ys) if y]
    tn = [t / hz * 1e9 for t, y in zip(ticks, ys) if not y]
    m = lambda v: f"{sum(v) / len(v):.1f}" if v else "NA"
    print(",".join([str(n), f"{sum(ns) / n:.1f}", f"{q(.5):.1f}", f"{q(.9):.1f}", f"{q(.99):.1f}", f"{ns[-1]:.1f}",
                    f"{len(ty) / n:.4f}", m(tn), m(ty), f"{hz:.0f}"]))
except Exception:
    print(NA)
