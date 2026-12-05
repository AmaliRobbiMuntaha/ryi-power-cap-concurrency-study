# Scheduling Perturbation, Concurrency Faults, and Processor Operating Conditions

Code, scripts, and data accompanying:

> R. M. Amali, S. Nabilah, A. J. Afafa, S. Praptodiyono, N. Arjuman, and Susanto, "An Empirical Study of Scheduling Perturbation, Concurrency Faults, and Processor Operating Conditions on a 15 W-Class Client Device," *ICIMCIS*, 2026.

This repository holds two studies on one machine (AMD Ryzen 5 3500U):

| Study | Location | Runs | Design |
|---|---|---|---|
| Study 1 | repository root (`scripts/`, `analysis/`, `data/`) | 300 | 3 power caps (15, 25, 45 W) x 2 arms (baseline, randomized yield injection), 50 replicates per cell, fixed block order |
| Study 2 | [`v2/`](v2/README.md) | 822 recorded (700 main, 120 probe, 2 warm-up) | 15 W, 25 W, and 25 W with boost off and the clock locked (`25f`); six arms; randomized complete blocks; pre-specified analysis plan |

Study 2 adds randomized block order, an isolated treatment, validated power limits, and a direct test of the frequency explanation. Everything needed to reproduce each study is included: the seeded
concurrency benchmark, the randomized-yield interposition library, the
automated harness, the raw and processed data, and the analysis scripts.

## Repository structure

```
.
├── CHANGELOG.md                  # Data dictionary: raw -> processed changes (Study 1), v2 redaction note
├── CITATION.cff                  # Machine-readable citation metadata
├── DATA_LICENSE.md
├── LICENSE                       # MIT (code); see DATA_LICENSE.md for data terms
├── README.md
├── SHA256SUMS                    # Checksums for every tracked file (Study 1 and Study 2)
├── analysis/                     # Study 1 analysis
│   ├── build_dataset.R
│   ├── extract_telemetry.py
│   ├── generate_fig_plots.R      # Reproduces Fig. 2, 3, 4 from data/processed/
│   ├── sensitivity.R
│   ├── sessionInfo.txt
│   ├── stats_logistic.R
│   ├── table_cap_effects.csv
│   ├── table_ryi_effects.csv
│   └── telemetry_per_run.csv
├── data/
│   ├── processed/                # Study 1: relabeled, publication-ready datasets
│   │   ├── publication_ready_dataset_v2.csv   # relabeled; used in the paper
│   │   └── publication_ready_dataset.csv      # intermediate: master_run_summary.csv + manifests
│   └── raw/results/conc15w_v1/block_01/       # Study 1: unmodified harness output
│       ├── <run_id>/             # 300 per-run directories
│       └── master_run_summary.csv
├── docs/
│   ├── ENVIRONMENT.txt
│   ├── ORIGINAL_SHA256.txt
│   └── translation.diff
├── scripts/                      # Study 1 benchmark, interposition library, harness
│   ├── build.sh                  # Compiles cpu_melter_bug and libpct.so
│   ├── cpu_melter_bug
│   ├── cpu_melter_bug.c          # 8-thread seeded non-atomic read-modify-write race
│   ├── libpct.so
│   ├── pct_wrapper.c             # LD_PRELOAD wrapper: randomized yield injection (10% probability)
│   ├── preparation.sh            # One-time system prep (stop services, set governor, verify AC)
│   ├── restore.sh                # Restore services/governor (originally `done.sh`)
│   └── run_schema_experiment.sh  # Main harness: 3x2 factorial design, 50 replicates per cell
└── v2/                           # Study 2, self-contained; see v2/README.md
```

Study 2 is deliberately self-contained: it has its own scripts, analysis, and
data, and it does not modify anything in Study 1.

## Requirements

Tested on an AMD Ryzen 5 3500U laptop running Arch Linux (rolling) with the
following tools installed and on `PATH` (exact versions: `docs/ENVIRONMENT.txt`
for Study 1, `v2/scripts/results_v2/ENVIRONMENT_v2_start.txt` for Study 2):

- `gcc`
- `ryzenadj` (requires the `ryzen_smu` kernel module)
- `turbostat`, `perf` (Linux kernel tools)
- `lm-sensors` (`sensors` command)
- `uuidgen`, `bc`
- `cpupower`, `killall (psmisc)`, `lscpu`

Root privileges (`sudo`) are required: the harness reads and writes power-limit
registers via `ryzenadj` and reads CPU performance counters via `perf`.
Analysis needs only Python 3 (standard library) and R with `emmeans` and
`DescTools`; Study 2 figures also use the packages listed in
`v2/analysis/sessionInfo.txt`.

## Reproducing Study 1

```bash
cd scripts
sudo ./preparation.sh             # one-time: stop background services, set performance governor
./build.sh                        # compiles cpu_melter_bug and libpct.so
sudo ./run_schema_experiment.sh   # full 3x2 x 50-replicate design (~1-2 hours)
sudo ./restore.sh                 # restore services/governor
cd ..
```

Output is written to `scripts/results/<study_id>/<block_id>/`, mirroring `data/raw/`.

**Hardware note:** `run_schema_experiment.sh` uses `ryzenadj` to set STAPM/PPT
power limits directly via the SMU. This is specific to AMD Ryzen mobile
processors and will not work on other platforms without modification. The 45 W
condition in Study 1 exceeds the Ryzen 5 3500U's documented cTDP range
(12-35 W); Study 2 therefore uses only 15 W and 25 W. See the paper's
Methodology and Threats to Validity sections.

### Study 1 figures and statistics

Run from the repository root.

```bash
python3 analysis/extract_telemetry.py   # raw turbostat logs -> analysis/telemetry_per_run.csv
Rscript analysis/build_dataset.R        # consistency checks raw -> processed
Rscript analysis/stats_logistic.R       # Table I, RQ1, interaction test -> analysis/table_*.csv, sessionInfo.txt
Rscript analysis/sensitivity.R          # drift, quasi-Poisson, ratio of ORs, Holm
(cd analysis && Rscript generate_fig_plots.R ../data/processed/publication_ready_dataset_v2.csv)   # Fig. 2-4
```

## Reproducing Study 2

See [`v2/README.md`](v2/README.md) for the workflow, the pre-specified analysis
plan, and the column dictionary. Re-running the analysis on the included data
takes under a minute and needs no special hardware:

```bash
cd v2/analysis
python3 analyze_v2.py ../scripts/results_v2/master_run_summary.csv
python3 analyze_gap_v2.py ../scripts/results_v2/master_run_summary.csv
```

The primary result is the ratio of rate ratios (15 W versus 25 W) for the
yield-injection effect: 1.12 (95% CI 0.66-1.92), p = 0.67.

## Data

Study 1 provides two dataset versions; `CHANGELOG.md` lists the exact,
auditable difference. Three changes only: two categorical relabelings and one
column rename. No numeric value was altered.

- `data/raw/` holds output exactly as produced by `run_schema_experiment.sh`.
- `data/processed/publication_ready_dataset_v2.csv` is the version used in the
  paper's Results and Discussion sections.

Study 2 data live in `v2/scripts/results_v2/` (`master_run_summary.csv` with 822
rows and 60 columns, plus one directory per run).

## Integrity checks

```bash
sha256sum -c SHA256SUMS     # every tracked file, from the repository root
# Study 1 per-run checksums embed paths relative to data/raw/:
cd data/raw && sha256sum -c results/<study_id>/<block_id>/<run_id>/checksums.sha256
# Study 2 per-run checksums embed paths relative to each run directory:
cd v2/scripts/results_v2/block_NN/<run_id> && sha256sum -c checksums.sha256
```

**Redaction note.** Absolute local paths in the Study 2 environment logs
(`ENVIRONMENT_v2_*.txt`) were replaced with repo-relative paths before release.
No data or measurement was changed (see `CHANGELOG.md`).

## Naming note

The harness, wrapper, and raw data use the legacy identifier `pct`
(`pct_wrapper.c`, `libpct.so`, `PCT_SEED`, `scheduler_policy="pct"`). This name
predates the study design and does not denote formal Probabilistic Concurrency
Testing: the wrapper only injects `sched_yield()` with 10% probability before
each `pthread_mutex_lock` call. The paper calls this technique randomized yield
injection (RYI); `data/processed/` uses the label `randomized_yield`. Study 2
uses the `ryi` prefix throughout (`libryi2.so`, `ryi_wrapper2.c`).

## License

Code in `scripts/`, `analysis/`, and `v2/` (scripts and analysis) is released
under the MIT License (see `LICENSE`). Data is released under CC BY 4.0 (see
`DATA_LICENSE.md`).

## Citation

Paper DOI: to be assigned.
Repository archive (code and data): https://doi.org/10.5281/zenodo.23234431

```bibtex
@inproceedings{amali2026scheduling,
  title     = {An Empirical Study of Scheduling Perturbation, Concurrency Faults, and Processor Operating Conditions on a 15 W-Class Client Device},
  author    = {Amali, Robbi Muntaha and Nabilah, Sarah and Afafa, Aura Jannati and Praptodiyono, Supriyanto and Arjuman, Navaneethan and Susanto},
  booktitle = {ICIMCIS},
  year      = {2026}
}
```
