#!/usr/bin/env python3
"""EXPLORATORY (post hoc) analyses of Study 2 quoted in the paper; none of these was pre-specified.
    python3 analyze_exploratory_v2.py ../scripts/results_v2/master_run_summary.csv [--out out_v2]
Sections:  A totals and session halves | B operating conditions | C pooled component model |
           D no-yield loss rate versus clock | E window (probe phase) | F arrival-rate check | G extra contrasts |
           H Study 1 versus Study 2.   Arm names are used everywhere (baseline, wrap0, ryi_read, ryi_write, ryi_all, legacy_ryi)."""
import argparse, os, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np, pandas as pd
from scipy import stats
from analyze_v2 import qp_fit, cell_label, cell_model, contrast, fmt_rr, vec_for, holm

ap = argparse.ArgumentParser(); ap.add_argument("master"); ap.add_argument("--out", default="out_v2"); a = ap.parse_args()
os.makedirs(a.out, exist_ok=True)
raw = pd.read_csv(a.master, na_values=["NA"], dtype={"cond": str})
d = raw[(raw.phase == "main") & (raw.probe == 0) & (raw.qc_ok == 1)].copy()
P = raw[(raw.probe == 1) & (raw.qc_ok == 1)].copy()
d["cell"] = d.apply(cell_label, axis=1)
CONDS = ["15", "25", "25f"]
def rr(f, i, j=None):
    v = np.zeros(len(f["b"])); v[i] = 1
    if j is not None: v[j] = -1
    e, s, p = contrast(f, v); return e, s, p
def pr(label, e, s, p=None): print(f"  {label}: {fmt_rr(e, s)}" + (f"  p = {p:.4g}" if p is not None else ""))
pd.set_option("display.width", 200)

print("== A. totals and session halves ==")
n = len(d); fl = int(d.any_fault.sum()); lost = int(d.lost_updates.sum()); upd = int(d.expected_updates.sum())
print(f"  main runs {n}; probe runs {len(P)}; warm-up runs {int((raw.phase=='warmup').sum())}; all recorded {len(raw)}")
print(f"  faulty main runs {fl} ({100*fl/n:.1f}%), lost updates {lost}, completed updates {upd}, {1000*lost/upd:.3f} per 1,000; fault classes: {d.fault_class.value_counts().to_dict()}; nonzero exit codes: {int((d.exit_code!=0).sum()) if 'exit_code' in d else 'NA'}")
print(f"  updates per run by condition: " + ", ".join(f"{c}: {d[d.cond==c].expected_updates.mean():,.0f}" for c in CONDS))
ts = pd.to_datetime(raw["start_utc"], errors="coerce")
print(f"  session span (first to last timestamp): {(ts.max()-ts.min())}")
h = d.seq <= d.seq.median()
for nm, s in [("first half", d[h]), ("second half", d[~h])]:
    print(f"  {nm}: lost per 1,000 = {1000*s.lost_updates.sum()/s.expected_updates.sum():.3f}; faulty = {100*s.any_fault.mean():.0f}%  (n={len(s)})")

print("\n== B. operating conditions, main phase (range of the cell means within each condition) ==")
g = d.groupby(["cond", "arm"]).agg(bzy=("bzy_mhz_mean", "mean"), pw=("mean_watt", "mean"), pw_act=("pkgwatt_active", "mean"), temp_pre=("pre_run_temp_c", "mean"),
        temp_post=("post_run_temp_c", "mean"), csw=("cswitches", "mean"), upd=("expected_updates", "mean"), dur=("duration_s", "mean"))
print(g.groupby("cond").agg(["min", "max"]).round(2).to_string())
print("  condition means: " + "; ".join(f"{c}: {d[d.cond==c].bzy_mhz_mean.mean():.0f} MHz, {d[d.cond==c].pkgwatt_active.mean():.2f} W active, {d[d.cond==c].post_run_temp_c.mean():.1f} C post-run" for c in CONDS))
print("  readback max |deviation| from request (W):", float(np.nanmax(np.abs(d[["rb_stapm_w","rb_fast_w","rb_slow_w","rb_stapm_post_w","rb_fast_post_w","rb_slow_post_w"]].values - d[["cap_w"]].values))))

print("\n== C. pooled component model (condition effects + wrapper loaded + read-site yield + write-site yield) ==")
y = d.lost_updates.values.astype(float); off = np.log(d.expected_updates.values.astype(float))
Cd = [(d.cond == c).astype(float).values for c in CONDS]
wrap = (d.arm != "baseline").astype(float).values
rd = d.arm.isin(["ryi_read", "ryi_all", "legacy_ryi"]).astype(float).values
wr = d.arm.isin(["ryi_write", "ryi_all", "legacy_ryi"]).astype(float).values
X0 = np.c_[tuple(Cd + [wrap, rd, wr])]; f0 = qp_fit(X0, y, off)
rows = []
for i, nm in [(3, "wrapper loaded (wrap0 vs baseline)"), (4, "read-site yield (ryi_read)"), (5, "write-site yield (ryi_write)")]:
    e, s, p = rr(f0, i); pr(nm, e, s, p); rows.append(dict(term=nm, RR=math.exp(e), lo=math.exp(e-1.96*s), hi=math.exp(e+1.96*s), p=p))
print(f"  dispersion {f0['disp']:.2f}, residual df {int(f0['df'])}")
pd.DataFrame(rows).assign(disp=f0["disp"]).to_csv(f"{a.out}/exploratory_pooled.csv", index=False)
wc = [wr * (d.cond == c).astype(float).values for c in CONDS[1:]]
X1 = np.c_[tuple([X0] + wc)]; f1 = qp_fit(X1, y, off)
F = (f0["dev"] - f1["dev"]) / 2 / f1["disp"]
print(f"  write-site yield x condition heterogeneity: F(2, {int(f1['df'])}) = {F:.2f}, p = {stats.f.sf(F, 2, f1['df']):.3f}")
print("  identification: wrap0 and ryi_read exist only at 15 W and 25 W; 25f has baseline, ryi_write and ryi_all only.")

print("\n== D. no-yield loss rate versus clock (baseline + wrap0 at 15 and 25 W; baseline only at 25f) ==")
def clock_table(sub, label):
    yy = sub.lost_updates.values.astype(float); oo = np.log(sub.expected_updates.values.astype(float))
    Xs = np.c_[tuple([(sub.cond == c).astype(float).values for c in CONDS])]; fs = qp_fit(Xs, yy, oo)
    print(f"  [{label}] dispersion {fs['disp']:.2f}")
    rates = {c: 1000 * sub[sub.cond == c].lost_updates.sum() / sub[sub.cond == c].expected_updates.sum() for c in CONDS}
    print("   rates per 1,000: " + ", ".join(f"{c}: {rates[c]:.3f} ({sub[sub.cond==c].bzy_mhz_mean.mean():.0f} MHz)" for c in CONDS))
    out = []
    for nm, i, j in [("15 W vs 25 W", 0, 1), ("25f vs 25 W", 2, 1), ("25f vs 15 W", 2, 0)]:
        e, s, p = rr(fs, i, j); pr(nm, e, s, p); out.append(dict(set=label, contrast=nm, RR=math.exp(e), lo=math.exp(e-1.96*s), hi=math.exp(e+1.96*s), p=p))
    return out
o1 = clock_table(d[d.arm.isin(["baseline", "wrap0"])], "baseline + wrap0")
o2 = clock_table(d[d.arm == "baseline"], "baseline only")
pd.DataFrame(o1 + o2).to_csv(f"{a.out}/exploratory_clock.csv", index=False)
print("  same-condition RYI effect, ratios of rate ratios are in analyze_v2.py (clock section).")

print("\n== E. read-to-write window, probe phase (means over probe runs) ==")
gp = P.groupby(["cond", "arm"]).agg(bzy=("bzy_mhz_mean", "mean"), p50_ns=("gap_p50_ns", "median"), mean_ns=("gap_mean_ns", "mean"), p50_cyc=("gap_p50_ns", lambda s: np.nan),
        y_frac=("gap_yield_frac", "mean"), y_ns=("gap_mean_yield_ns", "mean")).drop(columns="p50_cyc")
P["p50_cycles"] = P.gap_p50_ns * P.bzy_mhz_mean / 1000
gp["p50_cycles"] = P.groupby(["cond", "arm"]).p50_cycles.median()
print(gp.round(3).to_string())
rows = []
for c in CONDS:
    b = gp.loc[(c, "baseline")]
    row = dict(cond=c, busy_mhz=b.bzy, base_p50_ns=b.p50_ns, base_mean_ns=b.mean_ns, base_p50_cycles=b.p50_cycles)
    for arm in ["wrap0", "ryi_write", "ryi_all"]:
        if (c, arm) in gp.index:
            row[f"mean_window_ratio_{arm}"] = gp.loc[(c, arm)].mean_ns / b.mean_ns
            row[f"added_cycles_p50_{arm}"] = gp.loc[(c, arm)].p50_cycles - b.p50_cycles
    if (c, "ryi_all") in gp.index:
        row["yielded_window_multiple"] = gp.loc[(c, "ryi_all")].y_ns / b.mean_ns; row["yielded_window_ns"] = gp.loc[(c, "ryi_all")].y_ns
        row["added_ns_ryi_all"] = gp.loc[(c, "ryi_all")].mean_ns - b.mean_ns
    rows.append(row)
W = pd.DataFrame(rows); print(W.round(3).T.to_string()); W.to_csv(f"{a.out}/exploratory_window.csv", index=False)

print("\n== F. arrival-rate check (baseline arm): expected overlaps per 1,000 updates = 7 other threads x per-thread update rate x mean window ==")
rows = []
for c in CONDS:
    s = d[(d.cond == c) & (d.arm == "baseline")]
    thread_rate = (s.expected_updates / s.duration_s).mean() / 8
    exp_ov = 1000 * 7 * thread_rate * W[W.cond == c].base_mean_ns.iloc[0] * 1e-9
    obs = 1000 * s.lost_updates.sum() / s.expected_updates.sum()
    rows.append(dict(cond=c, per_thread_updates_per_s=thread_rate, expected_overlaps_per_1000=exp_ov, observed_lost_per_1000=obs, observed_over_expected=obs / exp_ov, explained_pct=100 * exp_ov / obs))
A = pd.DataFrame(rows); print(A.round(3).to_string(index=False)); A.to_csv(f"{a.out}/exploratory_arrival.csv", index=False)
print("  (if everything scaled with the clock this expectation would be the same in every condition; it ignores lock contention and thread synchronization.)")

print("\n== G. extra contrasts from the 14-cell model ==")
D = d[d.delay == 100]; cells, idx, fc = cell_model(D); k = len(cells)
for nm, p_, m_ in [("ryi_write vs ryi_all at 25f", "25f|ryi_write", "25f|ryi_all"), ("legacy_ryi vs baseline at 25 W", "25|legacy_ryi", "25|baseline")]:
    e, s, p = contrast(fc, vec_for(idx, k, [p_], [m_])); pr(nm, e, s, p)
print(f"  full-model dispersion {fc['disp']:.2f}")

print("\n== H. Study 1 versus Study 2 (Study 1 intervals as published in the first submission; Wald z on the log scale) ==")
def se_of(lo, hi): return (math.log(hi) - math.log(lo)) / 3.92
for nm, s1, s2 in [("25 W", (2.00, 1.32, 3.02), (1.40, 0.96, 2.05)), ("15 W", (1.06, 0.70, 1.60), (1.25, 0.86, 1.81))]:
    dl = math.log(s1[0] / s2[0]); se = math.hypot(se_of(*s1[1:]), se_of(*s2[1:]))
    print(f"  RYI/baseline at {nm}: Study 1 {s1[0]:.2f} vs Study 2 {s2[0]:.2f}: ratio {math.exp(dl):.2f}, p = {2*stats.norm.sf(abs(dl/se)):.2f}")
