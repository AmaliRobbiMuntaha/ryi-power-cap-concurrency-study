# Study 2: randomized order, isolated treatment, read-to-write window probe

Second experiment for the paper, run on the same AMD Ryzen 5 3500U as Study 1 (see the [root README](../README.md)). All paths below are relative to this `v2/` folder.

## What Study 2 changes relative to Study 1

| Design issue in Study 1 | What Study 2 does |
|---|---|
| 3 (fixed run order; reviewer 2: randomize) | `make_schedule.py` builds randomized **complete blocks** (every cell once per block, shuffled); the schedule seed and SHA-256 are recorded; `--check` validates balance; 2 warm-up runs; per-run `seq`, `session`, `pre_run_temp_c` are recorded |
| 5 (power limits not validated) | Caps of 15 and 25 W only (inside the 12-35 W cTDP); STAPM/FAST/SLOW limits are **read back before and after every run**; runs with a readback off by more than 0.5 W are flagged and excluded; limits are restored at the end |
| 6 (treatment not isolated) | Arms `baseline`, `wrap0` (wrapper at 0%: separates interposition and RNG cost), `ryi_read`, `ryi_write`, `ryi_all`, `legacy_ryi` (Study 1 behavior, including the glibc `rand()` lock); per-thread lock-free RNG with logged yield decisions; `LD_PRELOAD` is applied to the benchmark process only (`env LD_PRELOAD=...` after `timeout`/`perf`) |
| 7 (frequency explanation untested) | (a) a **gap probe** phase: rdtsc stamps right after the read and right before the write, with a flag for a yield taken inside this window; (b) condition `25f` = 25 W with boost disabled and `scaling_max_freq` locked at 2100 MHz (highest acpi-cpufreq step; measured 2,091 MHz); (c) an optional delay sweep (`--delay-sweep 50,100,200`) at the locked frequency |
| 4 (post hoc grouping of power caps) | The primary test is the 2-level 15 W versus 25 W interaction, pre-specified in `ANALYSIS_PLAN_v2.md` (no post hoc grouping) |

Why `ryi_read` and `ryi_write` and not `ryi_race`: in the benchmark, all loop acquisitions are site 1 (read) or site 2 (write), and `ryi_race` differs from `ryi_all` only in the 8 bookkeeping acquisitions per run (about 0.08%), so it would be a near-duplicate. A yield *before the read lock* cannot lengthen the read-to-write window, so `ryi_read` is a negative control and `ryi_write` is the direct test of the window hypothesis.

## Data at a glance

| Item | Value |
|---|---|
| Recorded runs | 822 (700 main in 50 randomized blocks of 14 cells, 120 probe, 2 warm-up) |
| Conditions | `15` (15 W), `25` (25 W), `25f` (25 W, boost off, clock locked at 2,100 MHz) |
| Measured package power / clock | 6.3, 10.5, 5.1 W / 2.42, 3.07, 2.09 GHz (15 W, 25 W, 25f) |
| Faulty main runs | 500 of 700 (71.4%); 1,051 lost updates over about 3.2 million updates |
| Primary result | Ratio of rate ratios (15 W vs 25 W) 1.12 (95% CI 0.66-1.92), p = 0.67 |
| Window test | `ryi_write` vs baseline at 25f: 1.69 (1.26-2.27), Holm p = 0.0065 |
| Seed / schedule | 20261113; `scripts/schedule_v2.csv` and `scripts/schedule_v2.meta.json` |

`wrap0` is absent from the main phase at `25f`; the probe phase includes it in all conditions. Statistics use a quasi-Poisson count model with an offset of log(expected updates), dispersion estimated as Pearson chi-square over degrees of freedom, Wald confidence intervals, and Holm adjustment over the 15 secondary contrasts.

## Repository layout

```
v2/
├── README.md                     # this file
├── ANALYSIS_PLAN_v2.md           # pre-specified analysis (frozen, see below)
├── analysis/
│   ├── analyze_v2.py             # primary and secondary analysis
│   ├── analyze_exploratory_v2.py # exploratory contrasts (labelled as such in the paper)
│   ├── analyze_gap_v2.py         # read-to-write window probe analysis
│   ├── make_figures.R            # figures (PNG) from the analysis output
    ├── make_figures_slides.R
│   ├── figures/
│   ├── out_v2/                   # analysis output tables (regenerable)
│   ├── python_versions.txt
│   ├── sessionInfo.txt
├── docs/
│   └── build_log.txt
└── scripts/
    ├── PREREGISTRATION_v2.txt    # freeze record (see "Pre-specification" below)
    ├── build_v2.sh               # compiles cpu_melter_bug2 and libryi2.so
    ├── cpu_melter_bug2.c         # benchmark (8-thread seeded read-modify-write race)
    ├── cpu_melter_bug2
    ├── ryi_wrapper2.c            # LD_PRELOAD wrapper, per-thread RNG, logged decisions
    ├── libryi2.so
    ├── make_schedule.py          # randomized complete-block schedule
    ├── schedule_v2.csv
    ├── schedule_v2.meta.json
    ├── freeze_plan.sh            # writes PREREGISTRATION_v2.txt
    ├── preflight_v2.sh           # one full trial block through the real harness + strict QC
    ├── run_experiment_v2.sh      # main harness (resumable)
    ├── qc_v2.py                  # QC and NA audit
    ├── gap_summary.py
    ├── record_env.sh
    ├── scope_check.sh
    ├── preparation.sh
    ├── restore.sh
    └── results_v2/               # raw output: master_run_summary.csv + one directory per run
```

`results_v2/` contains `master_run_summary.csv` (822 rows, 60 columns),
`schedule_used.csv` and `.meta.json`, `done_seq.txt`, `ryzenadj_info_at_start.txt`,
`ENVIRONMENT_v2_start.txt` and `ENVIRONMENT_v2_end.txt`, and
`block_NN/<run_id>/` directories (each with `manifest.json`, `faults.csv`,
`checksums.sha256`, and `artifacts/`).

## Reproducing the analysis (no special hardware)

```bash
cd analysis
python3 analyze_v2.py     ../scripts/results_v2/master_run_summary.csv
python3 analyze_gap_v2.py ../scripts/results_v2/master_run_summary.csv
Rscript make_figures.R
```

Expected first check: the primary ratio of rate ratios is 1.12 (0.66-1.92), p = 0.67. Tables are written to `analysis/out_v2/`. Package versions: `analysis/python_versions.txt` and `analysis/sessionInfo.txt`.

## Re-running the experiment (on a Ryzen machine)

```bash
cd scripts
sudo ./preparation.sh                      # stop services, governor = performance
./build_v2.sh
python3 make_schedule.py                   # preset "full": 822 runs; --preset lean: 574 runs; prints a time estimate
sudo ./preflight_v2.sh                     # about 10 min; must say PASSED
./freeze_plan.sh                           # writes PREREGISTRATION_v2.txt (run once, before the first real run)
sudo ./run_experiment_v2.sh                # resumable (done_seq.txt); stops after 3 consecutive QC-flagged runs
python3 qc_v2.py results_v2/master_run_summary.csv --schedule schedule_v2.csv
cd ../analysis && python3 analyze_v2.py ../scripts/results_v2/master_run_summary.csv
sudo ../scripts/restore.sh                 # restore services, governor, frequency limit
```

Run the experiment into an empty `results_v2/`; the included one is the published dataset. The environment is recorded automatically in `ENVIRONMENT_v2_start.txt` and `_end.txt`, plus `ryzenadj_info_at_start.txt` and a per-run `manifest.json` (kernel, cap, frequency lock, arm, seed, script SHA-256), per-run ryzenadj pre/post readbacks, and raw turbostat/perf files.

## Pre-specification

`scripts/PREREGISTRATION_v2.txt` records the freeze time (2026-11-12T11:30:05Z) and the SHA-256 of `ANALYSIS_PLAN_v2.md` (`8d02d9ef...`). The first recorded run started at 2026-11-12T11:34:29Z and the last finished at 15:57:34Z. The freeze file lists `git commit: none`: the plan was frozen by timestamp and hash, not by a repository commit, because this study was committed to the repository after data collection. Anyone can verify the plan was not edited after the freeze by hashing `ANALYSIS_PLAN_v2.md` and comparing it with the recorded value.

ANALYSIS_PLAN_v2.md, schedule_v2.csv, and schedule_v2.meta.json match the recorded hashes. analysis/analyze_v2.py has a different hash from the one recorded at the freeze. After the freeze, we edited only the module docstring and the printed contrast labels, so that they use the same terms as the manuscript. We did not change any statistical code, and running the frozen and released scripts on the included data gives identical numeric output. Running the released script also regenerates the tables in analysis/out_v2/ exactly.

## Integrity

Per-run checksums are relative to each run directory:

```bash
cd scripts/results_v2/block_NN/<run_id> && sha256sum -c checksums.sha256
```

Repository-wide checksums are in the root `SHA256SUMS`.

## NA values

Expected and harmless **in a dry run**: `DRY_RUN=1` has no ryzenadj, turbostat, perf, or sensors, so every hardware column (power, frequency, temperature, context switches, cycles, cap readbacks, frequency readback) is `NA`. Also expected in *any* run, by design: yield and acquisition columns are `NA` for `baseline` (no wrapper, so no yield log), and the `gap_*` columns are `NA` unless `probe=1`. `qc_v2.py` prints the NA audit and separates "expected by design" from "UNEXPECTED". In a **real** run, a hardware NA is a failure: it is flagged in `qc_flags` (`no_perf`, `no_bzy`, `low_active_samples`, `cap_mismatch_*`, ...) and `qc_ok` becomes 0. Dry-run output goes to `results_v2_dry/` and carries `dry_run=1`; `analysis/` refuses it.

## Master CSV columns (60)

- identifiers: `run_id, session, phase, block_id, seq, replicate, seed`
- condition: `cond, cap_w, freq_mhz, arm, delay, probe`
- outcome: `exit_code, any_fault, fault_class, final, expected, expected_updates, lost_updates`
- telemetry: `mean_watt, pkgwatt_active, bzy_mhz_mean, n_active, pre_run_temp_c, post_run_temp_c, cswitches, cycles`
- readbacks: `rb_*_w` (before), `rb_*_post_w` (after), `fmax_rb_khz`
- wrapper counters: `acq_*`, `yld_*`, `yld_dropped`
- gap probe: `gap_*`, `tsc_hz`
- QC: `cool_wait_s, dry_run, qc_ok, qc_flags, start_utc`

## Known limitations

- `time(NULL)` has 1 s resolution, so actual run length is 9-10 s; the offset `log(expected_updates)` absorbs this (as in Study 1).
- The yield log records decisions per thread slot (slot = order of a thread's first lock call), so a seed does not reproduce an interleaving: decisions are logged, not replayable.
- rdtsc is the constant TSC (wall time); core cycles are estimated from turbostat `Bzy_MHz`. The probe's own stamps lengthen the window slightly, hence the separate probe phase.
- Locking `scaling_max_freq` removes boost, but the SMU may still throttle below the lock; `freq_over_lock` flags the opposite case, and the realized `Bzy_MHz` per run is in the data.
- One machine, one unit: results do not transfer to other processors without replication.
- The harness cannot be tested end-to-end away from the Ryzen machine; `preflight_v2.sh` exists for that.
