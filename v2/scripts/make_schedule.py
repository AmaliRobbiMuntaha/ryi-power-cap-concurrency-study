#!/usr/bin/env python3
"""Randomized complete-block run schedule for the v2 experiment.

Every block contains ONE run of EVERY cell of its phase, in random order, so run
order is decorrelated from condition (reviewer 1 point 3 / reviewer 2).

Phases
  warmup : a few runs before block 1 (block 0), excluded from analysis
  main   : confirmatory/decomposition runs (probe=0), blocks 1..reps
  probe  : GAP-PROBE runs (probe=1; read->write interval is timestamped),
           blocks reps+1..reps+probe_reps. Analysed separately (the stamps sit
           inside the race window, so these runs are not mixed with `main`).

Conditions (cond)
  15    : 15 W requested, frequency free
  25    : 25 W requested, frequency free
  25f   : 25 W requested AND frequency locked at --lock-mhz (default 2100 MHz: the
          highest P-state offered by acpi-cpufreq, boost disabled while locked; a request
          above that cannot be honoured by this driver). With 15 W (~2450 MHz busy) and 25 W
          (~3100 MHz) this gives three clock levels. Tests whether the RYI
          contrast follows the clock (reviewer point 7) rather than the power limit.

Arms: baseline, wrap0, ryi_read, ryi_write, ryi_all, legacy_ryi (see README_v2.md).
Output columns: seq,block,phase,cond,cap_w,freq_mhz,arm,delay,probe,rep,seed
"""
import argparse, csv, hashlib, json, random, sys
from collections import Counter, defaultdict

FIELDS = ["seq", "block", "phase", "cond", "cap_w", "freq_mhz", "arm", "delay", "probe", "rep", "seed"]
ARMS = {"baseline", "wrap0", "ryi_read", "ryi_write", "ryi_all", "ryi_race", "legacy_ryi"}
PRESETS = {
    "full": dict(arms="baseline,wrap0,ryi_read,ryi_write,ryi_all", legacy_caps="25",
                 lock_arms="baseline,ryi_write,ryi_all", reps=50,
                 probe_arms="baseline,wrap0,ryi_write,ryi_all", probe_reps=10),
    "lean": dict(arms="baseline,wrap0,ryi_write,ryi_all", legacy_caps="",
                 lock_arms="baseline,ryi_all", reps=50,
                 probe_arms="baseline,ryi_write,ryi_all", probe_reps=8),
}


def csv_list(s):
    return [x.strip() for x in s.split(",") if x.strip()]


def build_cells(a):
    caps = [int(x) for x in csv_list(a.caps)]
    cells = []  # (cond, cap, freq, arm, delay, probe)
    for cap in caps:
        for arm in csv_list(a.arms):
            cells.append((str(cap), cap, 0, arm, 100, 0))
    for cap in [int(x) for x in csv_list(a.legacy_caps)]:
        cells.append((str(cap), cap, 0, "legacy_ryi", 100, 0))
    lock_cond = f"{a.lock_cap}f"
    for arm in csv_list(a.lock_arms):
        cells.append((lock_cond, a.lock_cap, a.lock_mhz, arm, 100, 0))
    for d in [int(x) for x in csv_list(a.delay_sweep)]:
        if d == 100:
            continue
        for arm in csv_list(a.delay_arms):
            cells.append((lock_cond, a.lock_cap, a.lock_mhz, arm, d, 0))
    probe_cells = []
    conds = [(str(c), c, 0) for c in caps] + [(lock_cond, a.lock_cap, a.lock_mhz)]
    for cond, cap, fr in conds:
        for arm in csv_list(a.probe_arms):
            probe_cells.append((cond, cap, fr, arm, 100, 1))
    return cells, probe_cells


def make(a):
    rng = random.Random(a.seed)
    rows, seq = [], 0

    def add(block, phase, cell, rep):
        nonlocal seq
        seq += 1
        cond, cap, fr, arm, dl, pr = cell
        rows.append(dict(seq=seq, block=block, phase=phase, cond=cond, cap_w=cap, freq_mhz=fr,
                         arm=arm, delay=dl, probe=pr, rep=rep, seed=rng.randint(1, 32767)))

    cells, probe_cells = build_cells(a)
    wcells = [("25", 25, 0, "baseline", 100, 0), ("25", 25, 0, "ryi_all", 100, 0)]
    for i in range(a.warmup):
        add(0, "warmup", wcells[i % len(wcells)], 0)
    for b in range(1, a.reps + 1):
        order = cells[:]
        rng.shuffle(order)
        for c in order:
            add(b, "main", c, b)
    for j in range(1, a.probe_reps + 1):
        order = probe_cells[:]
        rng.shuffle(order)
        for c in order:
            add(a.reps + j, "probe", c, j)
    return rows, len(cells), len(probe_cells)


def check(path):
    rows = list(csv.DictReader(open(path)))
    errs = []
    if [int(r["seq"]) for r in rows] != list(range(1, len(rows) + 1)):
        errs.append("seq is not 1..N")
    for r in rows:
        if r["arm"] not in ARMS:
            errs.append(f"unknown arm {r['arm']} (seq {r['seq']})")
        if not (1 <= int(r["seed"]) <= 32767):
            errs.append(f"seed out of range (seq {r['seq']})")
        if int(r["freq_mhz"]) > 0 and not r["cond"].endswith("f"):
            errs.append(f"freq lock without 'f' cond (seq {r['seq']})")
    byphase = defaultdict(lambda: defaultdict(list))
    for r in rows:
        byphase[r["phase"]][int(r["block"])].append((r["cond"], r["arm"], r["delay"], r["probe"]))
    for ph in ("main", "probe"):
        blocks = byphase.get(ph, {})
        ref = None
        for b, cells in sorted(blocks.items()):
            c = Counter(cells)
            if any(v != 1 for v in c.values()):
                errs.append(f"{ph} block {b}: a cell appears more than once")
            if ref is None:
                ref = set(c)
            elif set(c) != ref:
                errs.append(f"{ph} block {b}: cell set differs from block 1 of the phase")
    # order randomisation sanity: Spearman-like check of condition vs position in block
    main = [r for r in rows if r["phase"] == "main"]
    if main:
        pos = defaultdict(list)
        cnt = Counter()
        for r in main:
            cnt[r["block"]] += 1
            pos[(r["cond"], r["arm"], r["delay"])].append(cnt[r["block"]])
        means = {k: sum(v) / len(v) for k, v in pos.items()}
        spread = max(means.values()) - min(means.values())
        n = max(cnt.values())
        print(f"  mean within-block position per cell ranges {min(means.values()):.1f}..{max(means.values()):.1f} "
              f"of {n} (expected ~{(n + 1) / 2:.1f} for every cell; spread {spread:.1f})")
    print(f"  {len(rows)} rows; phases: " + ", ".join(f"{p}={sum(len(v) for v in bl.values())}" for p, bl in byphase.items()))
    if errs:
        print("SCHEDULE CHECK FAILED:\n  " + "\n  ".join(errs[:20]))
        return 1
    print("SCHEDULE CHECK OK")
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--preset", choices=PRESETS, default="full")
    ap.add_argument("--caps", default="15,25")
    ap.add_argument("--arms", default=None, help="arms at every cap (default from preset)")
    ap.add_argument("--legacy-caps", dest="legacy_caps", default=None, help="caps at which legacy_ryi is also run")
    ap.add_argument("--lock-cap", dest="lock_cap", type=int, default=25)
    ap.add_argument("--lock-mhz", dest="lock_mhz", type=int, default=2100)
    ap.add_argument("--lock-arms", dest="lock_arms", default=None)
    ap.add_argument("--delay-sweep", dest="delay_sweep", default="100", help="e.g. 50,100,200 (extra cells at the lock condition)")
    ap.add_argument("--delay-arms", dest="delay_arms", default="baseline,ryi_all")
    ap.add_argument("--reps", type=int, default=None)
    ap.add_argument("--probe-arms", dest="probe_arms", default=None)
    ap.add_argument("--probe-reps", dest="probe_reps", type=int, default=None)
    ap.add_argument("--warmup", type=int, default=2)
    ap.add_argument("--seed", type=int, default=20261113, help="schedule RNG seed (recorded in the meta file)")
    ap.add_argument("--sec-per-run", dest="sec", type=float, default=22.0, help="only for the time estimate")
    ap.add_argument("--out", default="schedule_v2.csv")
    ap.add_argument("--check", metavar="CSV", help="validate an existing schedule and exit")
    a = ap.parse_args()
    if a.check:
        sys.exit(check(a.check))
    for k, v in PRESETS[a.preset].items():
        if getattr(a, k) is None:
            setattr(a, k, v)
    rows, ncell, npc = make(a)
    with open(a.out, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS, lineterminator="\n")
        w.writeheader()
        w.writerows(rows)
    sha = hashlib.sha256(open(a.out, "rb").read()).hexdigest()
    meta = dict(vars(a), n_runs=len(rows), main_cells=ncell, probe_cells=npc, sha256=sha)
    json.dump(meta, open(a.out.replace(".csv", ".meta.json"), "w"), indent=1)
    print(f"{a.out}: {len(rows)} runs = warmup {a.warmup} + main {a.reps} blocks x {ncell} cells "
          f"+ probe {a.probe_reps} blocks x {npc} cells  (seed {a.seed}, preset {a.preset})")
    print(f"  estimated time at {a.sec:.0f} s/run (10 s run + cap settle + cooldown): {len(rows) * a.sec / 3600:.1f} h")
    sys.exit(check(a.out))


if __name__ == "__main__":
    main()
