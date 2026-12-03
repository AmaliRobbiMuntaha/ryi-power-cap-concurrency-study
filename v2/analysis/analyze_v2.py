#!/usr/bin/env python3
"""Pre-specified analysis of the v2 experiment (see ../ANALYSIS_PLAN_v2.md).
    python3 analyze_v2.py ../scripts/results_v2/master_run_summary.csv [--out out_v2] [--include-flagged] [--allow-dry]
Dependencies: numpy, scipy, pandas only (own IRLS quasi-Poisson / logistic fits).

PRIMARY (confirmatory)  conditions 15 and 25, arms baseline vs ryi_all, lost updates per run,
                        quasi-Poisson with log(expected_updates) offset: ratio of rate ratios (1-df F test).
SECONDARY (decomposition, Holm over all contrasts listed) wrap0 vs baseline (interposition), ryi_write vs wrap0, ryi_read vs wrap0
                        (negative control), ryi_all vs wrap0 and vs baseline, legacy_ryi vs ryi_all (rand() lock), in each condition.
SECONDARY (frequency)   does the RYI effect at 25 W follow the clock (25f) rather than the power limit?
SECONDARY (fault status) Fisher/Newcombe/logistic LRT on any_fault.
Everything not listed here is exploratory and labelled as such in the output."""
import argparse, os, sys, math, itertools
import numpy as np, pandas as pd
from scipy import stats, optimize

# ---------------------------------------------------------------- model fitting ---------------------------
def qp_fit(X, y, off):
    n, p = X.shape
    mu0 = (y.sum() + 0.5) / np.exp(off).sum()
    b = np.linalg.lstsq(X, np.full(n, math.log(mu0)), rcond=None)[0]
    for _ in range(200):
        eta = np.clip(X @ b + off, -30, 30); mu = np.exp(eta)
        z = eta - off + (y - mu) / mu
        XtW = X.T * mu
        bn = np.linalg.solve(XtW @ X, XtW @ z)
        if np.max(np.abs(bn - b)) < 1e-10: b = bn; break
        b = bn
    mu = np.exp(np.clip(X @ b + off, -30, 30))
    dev = 2 * np.sum(np.where(y > 0, y * np.log(np.where(y > 0, y, 1) / mu), 0) - (y - mu))
    df = n - p; disp = np.sum((y - mu) ** 2 / mu) / df
    cov = np.linalg.inv((X.T * mu) @ X) * disp
    return dict(b=b, cov=cov, dev=dev, disp=disp, df=df)

def logit_ll(X, y):
    def nll(b):
        e = np.clip(X @ b, -30, 30); return np.sum(np.logaddexp(0, e) - y * e)
    r = optimize.minimize(nll, np.zeros(X.shape[1]), method="BFGS", options={"gtol": 1e-9})
    return -r.fun

def holm(p):
    p = np.asarray(p, float); o = np.argsort(p); m = len(p); adj = np.empty(m); run = 0
    for rank, i in enumerate(o):
        run = max(run, (m - rank) * p[i]); adj[i] = min(1, run)
    return adj

def wilson(x, n, z=1.96):
    p = x / n; c = (p + z * z / (2 * n)) / (1 + z * z / n)
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n); return c - h, c + h

def newcombe(x1, n1, x2, n2):  # risk difference p1 - p2
    l1, u1 = wilson(x1, n1); l2, u2 = wilson(x2, n2); p1, p2 = x1 / n1, x2 / n2
    return p1 - p2 - math.sqrt((p1 - l1) ** 2 + (u2 - p2) ** 2), p1 - p2 + math.sqrt((u1 - p1) ** 2 + (p2 - l2) ** 2)

# ---------------------------------------------------------------- helpers -------------------------------------
def cell_label(r):
    return f"{r.cond}|{r.arm}" + ("" if int(r.delay) == 100 else f"|d{int(r.delay)}")

def cell_model(d, extra=None):
    cells = sorted(d["cell"].unique()); idx = {c: i for i, c in enumerate(cells)}
    X = np.zeros((len(d), len(cells)))
    X[np.arange(len(d)), d["cell"].map(idx).values] = 1
    if extra is not None: X = np.c_[X, extra]
    f = qp_fit(X, d["lost_updates"].values.astype(float), np.log(d["expected_updates"].values.astype(float)))
    return cells, idx, f

def contrast(f, vec):
    est = float(vec @ f["b"]); se = math.sqrt(float(vec @ f["cov"] @ vec))
    return est, se, 2 * stats.norm.sf(abs(est / se)) if se > 0 else float("nan")

def fmt_rr(est, se): return f"{math.exp(est):.2f} [{math.exp(est-1.96*se):.2f}, {math.exp(est+1.96*se):.2f}]"

def vec_for(idx, n, plus=(), minus=()):
    v = np.zeros(n)
    for c in plus: v[idx[c]] += 1
    for c in minus: v[idx[c]] -= 1
    return v

def fisher_row(d, a, b):  # a vs b : any_fault
    A, B = d[d.cell == a], d[d.cell == b]
    xa, na, xb, nb = int(A.any_fault.sum()), len(A), int(B.any_fault.sum()), len(B)
    p = stats.fisher_exact([[xa, na - xa], [xb, nb - xb]])[1]
    lo, hi = newcombe(xa, na, xb, nb)
    return dict(a=a, b=b, a_faults=f"{xa}/{na}", b_faults=f"{xb}/{nb}", RD_pp=f"{100*(xa/na-xb/nb):+.0f} [{100*lo:.0f}, {100*hi:.0f}]", fisher_p=p)

# ---------------------------------------------------------------- main ------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("master"); ap.add_argument("--out", default="out_v2")
    ap.add_argument("--include-flagged", action="store_true"); ap.add_argument("--allow-dry", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    raw = pd.read_csv(a.master, na_values=["NA"])
    if raw["dry_run"].max() == 1 and not a.allow_dry:
        sys.exit("Refusing to analyse DRY-RUN data (dry_run=1). Use --allow-dry only to test the script.")
    d = raw[(raw.phase == "main") & (raw.probe == 0)].copy()
    n_flag = int((d.qc_ok == 0).sum())
    if not a.include_flagged: d = d[d.qc_ok == 1]
    d = d.dropna(subset=["lost_updates", "expected_updates"]).copy()
    d["cell"] = d.apply(cell_label, axis=1)
    d["seq_z"] = (d.seq - d.seq.mean()) / d.seq.std()
    print(f"main-phase runs analysed: {len(d)} (QC-flagged {'kept' if a.include_flagged else 'excluded'}: {n_flag}); sessions: {d.session.nunique()}")
    out = {}

    cnt = d.groupby("cell").agg(n=("seq", "size"), faults=("any_fault", "sum"), lost=("lost_updates", "sum"), updates=("expected_updates", "sum"))
    cnt["fault_rate"] = (cnt.faults / cnt.n).round(2); cnt["lost_per_1000_updates"] = (1000 * cnt.lost / cnt.updates).round(3)
    print("\n== cell summary ==\n" + cnt.to_string()); cnt.to_csv(f"{a.out}/cells.csv")
    zero = cnt.index[cnt.lost == 0].tolist()
    if zero: print(f"  NOTE: zero lost updates in {zero}: rate ratios involving these cells are not estimable (Wald on the log scale).")

    # ===== PRIMARY ============================================================================================
    print("\n== PRIMARY (pre-specified): 15 W vs 25 W, baseline vs ryi_all, lost updates, quasi-Poisson ==")
    P = d[d.cond.isin(["15", "25"]) & d.arm.isin(["baseline", "ryi_all"]) & (d.delay == 100)].copy()
    if P.cell.nunique() == 4:
        cap = (P.cond == "25").astype(float).values; ryi = (P.arm == "ryi_all").astype(float).values
        y = P.lost_updates.values.astype(float); off = np.log(P.expected_updates.values.astype(float)); one = np.ones(len(P))
        Xf = np.c_[one, cap, ryi, cap * ryi]; Xa = np.c_[one, cap, ryi]
        ff, fa = qp_fit(Xf, y, off), qp_fit(Xa, y, off)
        F = (fa["dev"] - ff["dev"]) / ff["disp"]; pF = stats.f.sf(F, 1, ff["df"])
        est, se, _ = contrast(ff, np.array([0, 0, 0, 1.0]))
        r15 = contrast(ff, np.array([0, 0, 1, 0.0])); r25 = contrast(ff, np.array([0, 0, 1, 1.0]))
        ph = holm([r15[2], r25[2]])
        print(f"  RR ryi_all/baseline @15 W : {fmt_rr(*r15[:2])}   Holm p={ph[0]:.4f}")
        print(f"  RR ryi_all/baseline @25 W : {fmt_rr(*r25[:2])}   Holm p={ph[1]:.4f}")
        print(f"  ratio of rate ratios (25 vs 15): {fmt_rr(est, se)};  F(1,{int(ff['df'])}) = {F:.2f}, p = {pF:.4f}; dispersion {ff['disp']:.2f}")
        out["primary"] = dict(RR15=math.exp(r15[0]), RR25=math.exp(r25[0]), ratio=math.exp(est), F=F, p=pF, disp=ff["disp"])
        # sensitivity: run order (and session)
        ex = [P.seq_z.values] + ([pd.get_dummies(P.session, drop_first=True).values.astype(float)] if P.session.nunique() > 1 else [])
        Xs = np.c_[Xf] ; Xs0 = np.c_[Xa]
        for e in ex:
            e = e.reshape(len(P), -1); Xs = np.c_[Xs, e]; Xs0 = np.c_[Xs0, e]
        fs, fs0 = qp_fit(Xs, y, off), qp_fit(Xs0, y, off)
        Fs = (fs0["dev"] - fs["dev"]) / fs["disp"]
        print(f"  [sensitivity] adjusted for run order{' and session' if P.session.nunique()>1 else ''}: ratio {math.exp(fs['b'][3]):.2f}, F = {Fs:.2f}, p = {stats.f.sf(Fs,1,fs['df']):.4f}")
        yb = P.any_fault.values.astype(float)
        lr = 2 * (logit_ll(Xf, yb) - logit_ll(Xa, yb)); print(f"  [secondary outcome] fault status: logistic LRT for the interaction chi2(1) = {lr:.2f}, p = {stats.chi2.sf(lr,1):.4f}")
        out["primary_fault_lrt_p"] = stats.chi2.sf(lr, 1)
    else:
        print("  primary cells incomplete (need 15|baseline, 15|ryi_all, 25|baseline, 25|ryi_all)")

    # ===== DECOMPOSITION ====================================================================================
    D = d[d.delay == 100].copy()
    cells, idx, f = cell_model(D)
    n = len(cells)
    spec = [("wrap0 vs baseline", "wrap0", "baseline"),
            ("ryi_write vs wrap0", "ryi_write", "wrap0"),
            ("ryi_read vs wrap0 [negative control]", "ryi_read", "wrap0"),
            ("ryi_all vs wrap0", "ryi_all", "wrap0"),
            ("ryi_all vs baseline", "ryi_all", "baseline"),
            ("ryi_write vs baseline", "ryi_write", "baseline"),
            ("legacy_ryi vs ryi_all [rand() lock]", "legacy_ryi", "ryi_all")]
    rows = []
    for cond in ["15", "25", "25f"]:
        for name, A, B in spec:
            ca, cb = f"{cond}|{A}", f"{cond}|{B}"
            if ca in idx and cb in idx and cnt.loc[ca, "lost"] > 0 and cnt.loc[cb, "lost"] > 0:
                est, se, p = contrast(f, vec_for(idx, n, [ca], [cb]))
                rows.append(dict(cond=cond, contrast=name, RR=fmt_rr(est, se), p=p))
    if rows:
        t = pd.DataFrame(rows); t["holm_p"] = holm(t.p.values); t["p"] = t.p.map(lambda x: f"{x:.2g}"); t["holm_p"] = t.holm_p.map(lambda x: f"{x:.2g}")
        print(f"\n== SECONDARY: arm contrasts (rate ratios; Holm over {len(t)} contrasts; dispersion {f['disp']:.2f}) ==")
        print(t.to_string(index=False)); t.to_csv(f"{a.out}/decomposition.csv", index=False)

    # ===== FREQUENCY ==========================================================================================
    print("\n== SECONDARY: does the RYI effect follow the clock? (ratios of rate ratios) ==")
    frows = []
    for arm in ["ryi_all", "ryi_write"]:
        need = [f"{c}|{x}" for c in ["15", "25", "25f"] for x in (arm, "baseline")]
        if all(c in idx and cnt.loc[c, "lost"] > 0 for c in need):
            def lrr(c): return vec_for(idx, n, [f"{c}|{arm}"], [f"{c}|baseline"])
            for nm, v in [(f"{arm}: RR(25 W) / RR(25f)", lrr("25") - lrr("25f")),
                          (f"{arm}: RR(25f) / RR(15 W)", lrr("25f") - lrr("15")),
                          (f"{arm}: RR(25 W) / RR(15 W)", lrr("25") - lrr("15"))]:
                est, se, p = contrast(f, v); frows.append(dict(contrast=nm, ratio=fmt_rr(est, se), p=round(p, 4)))
    if frows:
        print(pd.DataFrame(frows).to_string(index=False))
        print("  Reading guide: if the RYI effect follows the clock, RR(25f) is close to RR(15) and differs from RR(25 free).")
    else: print("  frequency-lock cells incomplete or empty")

    # ===== DELAY SWEEP ========================================================================================
    ds = d[(d.cond.str.endswith("f"))]
    if ds.delay.nunique() > 1:
        print("\n== EXPLORATORY: delay sweep at the locked frequency ==")
        c2, i2, f2 = cell_model(ds); n2 = len(c2); rr = []
        for dl in sorted(ds.delay.unique()):
            suf = "" if dl == 100 else f"|d{int(dl)}"
            ca, cb = f"25f|ryi_all{suf}", f"25f|baseline{suf}"
            if ca in i2 and cb in i2:
                est, se, p = contrast(f2, vec_for(i2, n2, [ca], [cb])); rr.append(dict(delay_iters=int(dl), RR_ryi_all_vs_baseline=fmt_rr(est, se), p=round(p, 4),
                    baseline_lost_per_1000=round(1000 * ds[ds.cell == cb].lost_updates.sum() / ds[ds.cell == cb].expected_updates.sum(), 3)))
        print(pd.DataFrame(rr).to_string(index=False))

    # ===== FAULT STATUS ========================================================================================
    frows = []
    for cond in ["15", "25", "25f"]:
        for name, A, B in spec:
            ca, cb = f"{cond}|{A}", f"{cond}|{B}"
            if ca in idx and cb in idx:
                r = fisher_row(D, ca, cb); r["contrast"] = name; frows.append(r)
    if frows:
        t = pd.DataFrame(frows); t["holm_p"] = holm(t.fisher_p.values); t["holm_p"] = t.holm_p.map(lambda x: f"{x:.2g}"); t["fisher_p"] = t.fisher_p.map(lambda x: f"{x:.2g}")
        print(f"\n== SECONDARY: fault status (any_fault), Fisher exact, Holm over {len(t)} ==")
        print(t[["contrast", "a", "b", "a_faults", "b_faults", "RD_pp", "fisher_p", "holm_p"]].to_string(index=False)); t.to_csv(f"{a.out}/fault_status.csv", index=False)

    # ===== INCLUDING FLAGGED RUNS (always shown when some were excluded) ===========================================
    if n_flag and not a.include_flagged:
        print(f"\nNOTE: {n_flag} QC-flagged runs were excluded; rerun with --include-flagged for the sensitivity analysis.")
    pd.Series(out).to_json(f"{a.out}/primary.json")
    print(f"\nTables written to {a.out}/")

if __name__ == "__main__":
    main()
