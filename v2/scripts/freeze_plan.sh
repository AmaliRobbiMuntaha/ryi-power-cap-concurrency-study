#!/bin/bash
# freeze_plan.sh -- run ONCE, after make_schedule.py + build, BEFORE the first real run.
# Writes PREREGISTRATION_v2.txt: UTC time, git commit (if any), SHA-256 of the analysis plan,
# schedule, scripts and analysis code. Commit/tag it (or upload it somewhere time-stamped) so the
# confirmatory analysis can be shown to be fixed before any data existed.
HERE="$(cd "$(dirname "$0")" && pwd)"
F="$HERE/PREREGISTRATION_v2.txt"
[ -f "$F" ] && { echo "$F already exists (delete it deliberately if you really want to re-freeze)"; exit 1; }
{
echo "PREREGISTRATION (frozen) $(date -u +%Y-%m-%dT%H:%M:%SZ)"
( cd "$HERE" && echo "git commit: $(git rev-parse HEAD 2>/dev/null || echo none)" )
cd "$HERE" && sha256sum ../ANALYSIS_PLAN_v2.md schedule_v2.csv schedule_v2.meta.json cpu_melter_bug2.c ryi_wrapper2.c make_schedule.py run_experiment_v2.sh gap_summary.py qc_v2.py ../analysis/analyze_v2.py ../analysis/analyze_gap_v2.py
} >"$F"
cat "$F"
