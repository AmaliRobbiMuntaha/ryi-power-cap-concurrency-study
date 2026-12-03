#!/bin/bash
# preflight_v2.sh -- run ON THE EXPERIMENT MACHINE before the real run (needs sudo, takes ~6-10 min).
# It executes ONE complete trial block (every main cell once + one probe block, 4 s runs) through the very
# same harness, into results_v2_preflight/, then runs qc_v2.py in strict (real-data) mode.
# PASS means: tools present, ryzenadj set/readback parseable and equal to the request, frequency lock applied and
# restored, turbostat/perf parse, wrapper preloaded for benchmark only, yield rates ~10 %, gap probe produces samples.
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
[ "$EUID" -eq 0 ] || { echo "run with sudo"; exit 1; }
PRESET="${PRESET:-full}"
./build_v2.sh || exit 1
T=$(mktemp -d); rm -rf "$HERE/results_v2_preflight"
python3 make_schedule.py --preset "$PRESET" --reps 1 --probe-reps 1 --warmup 1 --out "$T/sched.csv" | tail -3 || exit 1
echo "--- raw ryzenadj -i (check that the STAPM / PPT LIMIT lines are what you expect) ---"
ryzenadj -i 2>&1 | grep -E 'STAPM LIMIT|PPT LIMIT' 
echo "--- cpufreq before ---"; sort -u /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq | tr '\n' ' '; echo
SCHEDULE="$T/sched.csv" OUT="$HERE/results_v2_preflight" DURATION=4 STRICT=0 ./run_experiment_v2.sh
RC=$?
echo "--- cpufreq after (must equal 'before') ---"; sort -u /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq | tr '\n' ' '; echo
[ $RC -eq 0 ] || { echo "PREFLIGHT FAILED: harness exited $RC"; exit 1; }
python3 qc_v2.py "$HERE/results_v2_preflight/master_run_summary.csv" --schedule "$T/sched.csv"
QC=$?
echo "--- LD_PRELOAD scope check (wrapper must be mapped into the benchmark process only) ---"
"$HERE/scope_check.sh" || QC=1
[ $QC -eq 0 ] && echo "PREFLIGHT PASSED -- now: ./freeze_plan.sh, then sudo ./run_experiment_v2.sh" || echo "PREFLIGHT FAILED: see problems above"
exit $QC
