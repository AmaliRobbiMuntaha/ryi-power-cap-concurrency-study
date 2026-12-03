#!/usr/bin/env python3
"""Read->write window analysis from the GAP-PROBE runs (probe=1)   [reviewer point 7]
    python3 analyze_gap_v2.py ../scripts/results_v2/master_run_summary.csv [--allow-dry]

The probe timestamps (rdtsc) the interval between reading the shared counter and writing it, i.e. the
window in which a concurrent update can be lost. TSC ticks are wall time, so core cycles are ESTIMATED as
wall_ns * Bzy_MHz / 1000 (Bzy_MHz from turbostat). Reports, per condition and arm:
  * window length (median / mean / p99), in ns and estimated core cycles
  * share of windows that contained an injected yield, and the length of those windows
  * 'window exposure' = fraction of thread-time spent inside a window (mean_gap * n_windows / (8 * duration))
and then asks whether the RYI contrast measured in the MAIN phase tracks these window measures.
Descriptive: there are only three conditions, so no regression is attempted."""
import argparse, sys
import numpy as np, pandas as pd
from scipy import stats

ap = argparse.ArgumentParser(); ap.add_argument("master"); ap.add_argument("--allow-dry", action="store_true"); a = ap.parse_args()
raw = pd.read_csv(a.master, na_values=["NA"])
if raw.dry_run.max() == 1 and not a.allow_dry: sys.exit("Refusing DRY-RUN data (use --allow-dry only to test the script).")
P = raw[(raw.probe == 1) & (raw.qc_ok == 1)].copy()
M = raw[(raw.phase == "main") & (raw.probe == 0) & (raw.qc_ok == 1) & (raw.delay == 100)].copy()
if P.empty: sys.exit("no probe runs")
P["exposure"] = P.gap_mean_ns * P.gap_n / (8 * P.duration_s * 1e9)
P["p50_cycles"] = P.gap_p50_ns * P.bzy_mhz_mean / 1000
P["mean_cycles"] = P.gap_mean_ns * P.bzy_mhz_mean / 1000
g = P.groupby(["cond", "arm"]).agg(runs=("seq", "size"), bzy_mhz=("bzy_mhz_mean", "mean"), p50_ns=("gap_p50_ns", "median"), mean_ns=("gap_mean_ns", "mean"),
        p99_ns=("gap_p99_ns", "median"), p50_cycles=("p50_cycles", "median"), yield_frac=("gap_yield_frac", "mean"),
        mean_yielded_ns=("gap_mean_yield_ns", "mean"), exposure=("exposure", "mean"))
pd.set_option("display.float_format", lambda x: f"{x:,.4g}")
print("== window (read -> write) by condition and arm ==\n" + g.to_string())

print("\n== baseline window length vs clock (is the window shorter when the clock is faster?) ==")
B = P[P.arm == "baseline"]
for c1, c2 in [("25", "15"), ("25f", "15"), ("25f", "25")]:
    x, y = B[B.cond == c1].gap_p50_ns.dropna(), B[B.cond == c2].gap_p50_ns.dropna()
    if len(x) > 1 and len(y) > 1:
        print(f"  median window {c1} vs {c2}: {x.median():.0f} ns vs {y.median():.0f} ns (ratio {x.median()/y.median():.3f}); Mann-Whitney p = {stats.mannwhitneyu(x, y).pvalue:.3g}")
fb = B.groupby("cond").bzy_mhz_mean.mean()
if {"15", "25"} <= set(fb.index): print(f"  frequency ratio 25/15 = {fb['25']/fb['15']:.3f}  -> a core-clock-bound window would scale by ~{fb['15']/fb['25']:.3f}")

print("\n== does the RYI contrast track the window? (per condition) ==")
rows = []
for cond in sorted(P.cond.unique()):
    for arm in ["ryi_write", "ryi_all"]:
        b, r = P[(P.cond == cond) & (P.arm == "baseline")], P[(P.cond == cond) & (P.arm == arm)]
        mb, mr = M[(M.cond == cond) & (M.arm == "baseline")], M[(M.cond == cond) & (M.arm == arm)]
        if len(b) and len(r) and len(mb) and len(mr) and mb.lost_updates.sum() > 0:
            rr = (mr.lost_updates.sum() / mr.expected_updates.sum()) / (mb.lost_updates.sum() / mb.expected_updates.sum())
            rows.append(dict(cond=cond, arm=arm, window_exposure_ratio=r.exposure.mean() / b.exposure.mean(), mean_window_ratio=r.gap_mean_ns.mean() / b.gap_mean_ns.mean(),
                             baseline_p50_ns=b.gap_p50_ns.median(), yield_in_window=r.gap_yield_frac.mean(), lost_rate_ratio_main=rr))
if rows:
    print(pd.DataFrame(rows).to_string(index=False))
    print("  (lost_rate_ratio_main = crude RR from the MAIN phase; use analyze_v2.py for CIs.)")
print("\nCaveats: the probe adds lfence+rdtsc at both ends of the window (tens of cycles), so probe-run fault rates are not comparable with main-phase rates; "
      "TSC ticks are wall time; core-cycle figures are estimates; with three conditions this analysis is descriptive.")
