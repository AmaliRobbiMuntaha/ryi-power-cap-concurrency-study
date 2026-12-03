#!/usr/bin/env python3
"""QC for master_run_summary.csv.   python3 qc_v2.py results_v2/master_run_summary.csv --schedule schedule_v2.csv
Explains which NA values are EXPECTED BY DESIGN and which indicate a problem, checks completeness,
cap/frequency readbacks, yield-rate sanity, durations, thermal gate and session breaks.
Exit code 1 if a real (non-dry) dataset has problems."""
import argparse, sys
import numpy as np, pandas as pd

ap = argparse.ArgumentParser()
ap.add_argument("master"); ap.add_argument("--schedule"); ap.add_argument("--strict", action="store_true")
a = ap.parse_args()
d = pd.read_csv(a.master, na_values=["NA"])
dry = bool(d["dry_run"].max()) if len(d) else False
problems = []
print(f"{len(d)} rows in {a.master}   dry_run={dry}   sessions={d['session'].nunique()}")
if dry:
    print("\n*** DRY-RUN DATA: telemetry, readbacks and perf are NA by design (no hardware access). Never analyse or publish these rows as results. ***")

# ---- NA audit ------------------------------------------------------------------------------------
hw = ["mean_watt","pkgwatt_active","bzy_mhz_mean","n_active","pre_run_temp_c","post_run_temp_c","cswitches","cycles",
      "rb_stapm_w","rb_fast_w","rb_slow_w","rb_stapm_post_w","rb_fast_post_w","rb_slow_post_w","fmax_rb_khz"]
yl = ["acq_read","acq_write","acq_other","yld_read","yld_write","yld_other","yld_dropped"]
gp = ["gap_n","gap_mean_ns","gap_p50_ns","gap_p90_ns","gap_p99_ns","gap_max_ns","gap_yield_frac","gap_mean_noyield_ns","gap_mean_yield_ns","tsc_hz"]
print("\nNA audit (count of NA / rows where NA is expected by design):")
rows = []
for c in hw + yl + gp:
    na = d[c].isna()
    if c in hw: exp = pd.Series(dry, index=d.index) if dry else pd.Series(False, index=d.index)
    elif c in yl: exp = d["arm"].eq("baseline")             # baseline has no wrapper -> no yield log
    else: exp = d["probe"].eq(0)                            # gap columns only exist for probe runs
    if c == "gap_mean_noyield_ns": exp = exp | d["arm"].isin(["baseline","wrap0"]) | (d["gap_yield_frac"] == 0) | (d["gap_yield_frac"] == 1)
    if c == "gap_mean_yield_ns":   exp = exp | d["arm"].isin(["baseline","wrap0"]) | (d["gap_yield_frac"] == 0)
    unexpected = int((na & ~exp).sum())
    rows.append((c, int(na.sum()), int((na & exp).sum()), unexpected))
    if unexpected: problems.append(f"{unexpected} unexpected NA in {c}")
print(pd.DataFrame(rows, columns=["column","NA","expected_by_design","UNEXPECTED"]).to_string(index=False))

# ---- completeness ----------------------------------------------------------------------------------
if a.schedule:
    s = pd.read_csv(a.schedule)
    done = set(d["seq"]); miss = s[~s["seq"].isin(done)]
    print(f"\nschedule: {len(s)} runs, completed {len(done & set(s['seq']))}, pending {len(miss)}")
    if len(miss) and not dry: print("  (pending runs are fine while the experiment is still in progress)")

# ---- QC flags ------------------------------------------------------------------------------------------
fl = d[d["qc_ok"] == 0]
print(f"\nQC-flagged runs: {len(fl)} / {len(d)}")
if len(fl):
    from collections import Counter
    cnt = Counter(f for x in fl["qc_flags"] for f in str(x).split(";"))
    print("  " + ", ".join(f"{k}={v}" for k, v in cnt.most_common()))
    if not dry: problems.append(f"{len(fl)} QC-flagged runs (see qc_flags)")

# ---- cell table ------------------------------------------------------------------------------------------
g = d[d["phase"] != "warmup"].groupby(["phase","cond","arm","delay"]).agg(n=("seq","size"), fault=("any_fault","mean"),
        lost=("lost_updates","sum"), upd=("expected_updates","sum"), flagged=("qc_ok", lambda x: int((x == 0).sum())))
g["lost_per_1000"] = (1000 * g["lost"] / g["upd"]).round(3); g["fault"] = g["fault"].round(2)
print("\ncells:"); print(g.to_string())

if not dry:
    # cap and frequency readbacks
    for c in ["rb_stapm_w","rb_fast_w","rb_slow_w"]:
        bad = (d[c] - d["cap_w"]).abs() > 0.5
        print(f"{c}: max |readback - request| = {(d[c]-d['cap_w']).abs().max():.3f} W; mismatches {int(bad.sum())}")
        if bad.any(): problems.append(f"{c} deviates from the request in {int(bad.sum())} runs")
    print("\nmean busy frequency (MHz) by cond [validates the frequency lock and the 15 W vs 25 W regimes]:")
    print(d[d.phase != "warmup"].groupby("cond")["bzy_mhz_mean"].agg(["mean","std","min","max","count"]).round(1).to_string())
    lock = d[d["freq_mhz"] > 0]
    if len(lock) and (lock["bzy_mhz_mean"] > lock["freq_mhz"] + 60).any(): problems.append("some locked-frequency runs exceed the lock")
    print("\npower / temperature by cond:"); print(d[d.phase != "warmup"].groupby("cond")[["mean_watt","pkgwatt_active","pre_run_temp_c","post_run_temp_c"]].mean().round(2).to_string())
    if (d["pre_run_temp_c"] > 55.5).any(): print(f"  note: {(d['pre_run_temp_c']>55.5).sum()} runs started above the 55 C gate (cooldown timeout)")

# ---- yield-rate sanity (should be ~PROB %) ---------------------------------------------------------------------
w = d[(d["arm"] != "baseline")].copy()
if len(w):
    w["rate_read"] = w["yld_read"] / w["acq_read"]; w["rate_write"] = w["yld_write"] / w["acq_write"]
    w["rate_all"] = (w["yld_read"] + w["yld_write"] + w["yld_other"]) / (w["acq_read"] + w["acq_write"] + w["acq_other"])
    print("\nyield rate per acquisition site, by arm (expect: wrap0=0; ryi_read -> read ~0.10, write 0; ryi_write -> write ~0.10, read 0; ryi_all/legacy ~0.10 both):")
    print(w.groupby("arm")[["rate_read","rate_write","rate_all"]].mean().round(4).to_string())
    ok = True
    for arm, col, exp in [("wrap0","rate_all",0),("ryi_read","rate_read",.10),("ryi_read","rate_write",0),("ryi_write","rate_write",.10),("ryi_write","rate_read",0),("ryi_all","rate_all",.10),("legacy_ryi","rate_all",.10)]:
        x = w[w.arm == arm][col]
        if len(x) and abs(x.mean() - exp) > 0.02: ok = False; problems.append(f"yield rate for {arm}/{col} = {x.mean():.3f}, expected {exp}")
    print("  yield-rate check:", "OK" if ok else "FAILED")

print("\nduration_s:", d["duration_s"].describe()[["min","mean","max"]].round(2).to_dict())
print("exit codes:", d["exit_code"].value_counts().to_dict(), "| fault classes:", d["fault_class"].value_counts().to_dict())
if d["session"].nunique() > 1: print("NOTE: more than one session; the analysis models include a session term if sessions > 1.")

print("\n" + ("PROBLEMS:\n  - " + "\n  - ".join(problems) if problems else "QC: no problems found") )
sys.exit(1 if (problems and not dry) else 0)
