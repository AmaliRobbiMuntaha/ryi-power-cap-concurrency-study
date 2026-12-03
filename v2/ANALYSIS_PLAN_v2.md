# Analysis plan v2 (fixed BEFORE data collection; frozen with `scripts/freeze_plan.sh`)

Study: effect of process-wide randomized yield injection (RYI) on a seeded lost-update race, at two requested power
limits (15 W, 25 W) on one Ryzen 5 3500U. v2 is a **confirmatory replication with a randomized run order**; the v1
study (fixed block order, 3 requested caps) is exploratory and its regime grouping was post hoc.

## Design
Randomized complete blocks (`make_schedule.py`): each block contains one run of every cell in random order. Conditions:
`15` (15 W), `25` (25 W), `25f` (25 W with boost disabled and the frequency locked at 2100 MHz, the highest P-state of acpi-cpufreq; busy frequency is then ~2100 MHz, below the ~2450 MHz seen at 15 W and the ~3100 MHz seen at 25 W, giving three clock levels).
Arms: `baseline` (no wrapper), `wrap0` (wrapper, 0 % yield, same RNG draw + dispatch cost), `ryi_read`, `ryi_write`,
`ryi_all` (process-wide; the v1 treatment with a lock-free per-thread RNG), `legacy_ryi` (v1 behaviour incl. `rand()` lock; 25 W only).
LD_PRELOAD reaches the benchmark process only. 50 blocks (main phase), 10 blocks gap probe (separate phase), 2 warm-up runs (excluded).
Sample size is fixed in advance; there is no interim analysis or optional stopping.

## Outcomes
Primary outcome: lost updates per run (`(expected - final)/10`), quasi-Poisson, offset `log(expected_updates)`, dispersion from the Pearson chi-square.
Secondary outcome: run-level fault status (`any_fault`).

## Primary hypothesis (one test)
In conds 15 and 25, arms baseline vs ryi_all: the RYI rate ratio at 25 W differs from the RYI rate ratio at 15 W.
Test: 1-df F test of the cond x arm interaction (ratio of rate ratios, Wald 95 % CI). Alpha = 0.05, two-sided.
Within-cond rate ratios are reported with Holm adjustment over the two.

## Secondary analyses (Holm-adjusted over the contrasts printed by `analyze_v2.py`; labelled secondary)
1. Decomposition within each condition: wrap0 vs baseline (interposition); ryi_write vs wrap0; ryi_read vs wrap0
   (negative control: a yield *before the read* cannot lengthen the read->write window); ryi_all vs wrap0; ryi_all vs baseline;
   legacy_ryi vs ryi_all (the `rand()` lock).
2. Frequency: ratio of rate ratios RR(25 free)/RR(25f), RR(25f)/RR(15), for ryi_all and ryi_write.
3. Fault status: Fisher exact (Holm), Newcombe risk difference, logistic LRT for the primary interaction.
4. Read->write window (gap probe phase, `analyze_gap_v2.py`): window length (ns; estimated core cycles) per cond/arm, share of windows with a
   yield, window exposure; descriptive comparison with the main-phase contrast. Probe runs are never pooled with main runs.

## Exclusions
Warm-up runs. Runs with `qc_ok = 0` (flags in `qc_flags`: unreadable oracle output, incomplete yield log, acquisition-count mismatch,
power-limit readback off by > 0.5 W before or after the run, locked-frequency violation, < 10 active turbostat samples, duration outside
[DURATION-1, DURATION+4] s, missing perf/temperature). The analysis is repeated with all runs (`--include-flagged`) as a sensitivity analysis.

## Sensitivity (reported, not decisive)
Adjustment for run order (standardised `seq`) and session; analysis including flagged runs.

## Interpretation rules (fixed in advance)
* Randomization removes order/temperature drift as a systematic confounder of the contrasts, but the study remains single-device, single-benchmark.
* The wrapper/RNG difference between v1 and v2 means v1 and v2 data are not pooled.
* A significant primary interaction is described as "the RYI contrast differs between the 15 W and 25 W requests", not as a power-management mechanism;
  mechanism statements require the secondary frequency and window analyses.
* Deviations from this plan are listed in `DEVIATIONS_v2.md` (create it only if there are any) and reported in the paper.
