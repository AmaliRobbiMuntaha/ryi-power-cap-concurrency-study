#!/bin/bash
# record_env.sh -- environment snapshot. Called AUTOMATICALLY by run_experiment_v2.sh at the start
# of a run and when the last scheduled run finishes. Manual use:
#   sudo ./record_env.sh [start|end]      -> $OUT/ENVIRONMENT_v2_<start|end>.txt  (OUT defaults to results_v2)
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$HERE/results_v2}"; mkdir -p "$OUT"
F="$OUT/ENVIRONMENT_v2_${1:-start}.txt"
sec() { echo; echo "## $1"; }
have() { command -v "$1" >/dev/null 2>&1; }
{
echo "# environment snapshot ($(basename "$F")), $(date -u +%Y-%m-%dT%H:%M:%SZ) UTC / $(date +%Y-%m-%dT%H:%M:%S%z) local; DRY_RUN=${DRY_RUN:-0}"
sec "Host / kernel"; uname -a; grep -E '^(PRETTY_NAME|BUILD_ID|VERSION_ID)=' /etc/os-release 2>/dev/null
echo "cmdline: $(cat /proc/cmdline 2>/dev/null)"; echo "hostname: $(hostname)"; echo "uptime: $(uptime -p 2>/dev/null)"
sec "CPU / firmware"; lscpu 2>/dev/null | grep -E 'Model name|Thread|Core|Socket|CPU max MHz|CPU min MHz|Vendor|Model:|Stepping'
grep -m1 microcode /proc/cpuinfo
for k in bios_vendor bios_version bios_date product_name; do echo "$k: $(cat /sys/class/dmi/id/$k 2>/dev/null)"; done
sec "cpufreq (per-CPU values are listed; they must agree)"
for k in scaling_driver scaling_governor scaling_min_freq scaling_max_freq cpuinfo_min_freq cpuinfo_max_freq; do echo "$k: $(sort -u /sys/devices/system/cpu/cpu[0-9]*/cpufreq/$k 2>/dev/null | tr '\n' ' ')"; done
echo "boost: $(cat /sys/devices/system/cpu/cpufreq/boost 2>/dev/null)"
echo "amd_pstate status: $(cat /sys/devices/system/cpu/amd_pstate/status 2>/dev/null)"
echo "perf_event_paranoid: $(cat /proc/sys/kernel/perf_event_paranoid 2>/dev/null)"
echo "ASLR (randomize_va_space): $(cat /proc/sys/kernel/randomize_va_space 2>/dev/null)"
echo "SMT: $(cat /sys/devices/system/cpu/smt/control 2>/dev/null)"
echo "clocksource: $(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)"
echo "tsc flags: $(grep -m1 -o -E 'constant_tsc|nonstop_tsc|tsc_reliable' /proc/cpuinfo | sort -u | tr '\n' ' ')"
echo "THP: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
sec "Power supply"; for f in /sys/class/power_supply/*/{type,status,online}; do [ -r "$f" ] && echo "$f: $(cat "$f")"; done
sec "Toolchain / tools"
gcc --version 2>&1 | head -1; ldd --version 2>&1 | head -1; bash --version | head -1; python3 --version
python3 -c "import numpy,scipy,pandas;print('numpy',numpy.__version__,'scipy',scipy.__version__,'pandas',pandas.__version__)" 2>&1
for t in perf turbostat ryzenadj sensors cpupower timeout env bc killall; do printf '%s: ' "$t"; command -v "$t" || echo "NOT FOUND"; done
turbostat --version 2>&1 | head -1; perf --version 2>&1 | head -1; ryzenadj --help 2>&1 | head -1
if have pacman; then
  sec "pacman package versions"
  for p in linux linux-headers gcc gcc-libs glibc perf turbostat cpupower lm_sensors ryzenadj-git ryzenadj python python-numpy python-scipy python-pandas bc util-linux coreutils psmisc; do pacman -Q "$p" 2>/dev/null; done
  echo "last full upgrades:"; grep -E 'starting full system upgrade' /var/log/pacman.log 2>/dev/null | tail -3
  echo "last 5 package transactions:"; grep -E '\[ALPM\] (installed|upgraded)' /var/log/pacman.log 2>/dev/null | tail -5
fi
sec "Python / venv"; echo "python: $(command -v python3)"; echo "VIRTUAL_ENV=${VIRTUAL_ENV:-<none>}"; python3 -m pip freeze 2>/dev/null | head -50
sec "Services (should be stopped by preparation.sh)"
for s in NetworkManager wpa_supplicant sshd bluetooth cups cronie systemd-timesyncd power-profiles-daemon udisks2 ananicy-cpp; do printf '%s: %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null)"; done
echo; echo "running units:"; systemctl list-units --type=service --state=running --no-legend 2>/dev/null | awk '{print $1}'
sec "Top CPU consumers right now"; ps -eo pid,pcpu,comm --sort=-pcpu 2>/dev/null | head -8
sec "Load / thermal at snapshot"; cat /proc/loadavg; sensors 2>/dev/null | grep -E 'Tctl|Package id 0'
if have ryzenadj && [ "${DRY_RUN:-0}" != "1" ]; then sec "ryzenadj -i"; ryzenadj -i 2>&1; fi
sec "Git state of the experiment code"
( cd "$HERE" && git rev-parse HEAD 2>/dev/null && git status --short 2>/dev/null | head -20 ) || echo "(not a git repository)"
sec "File checksums (SHA-256)"
( cd "$HERE" && sha256sum cpu_melter_bug2.c ryi_wrapper2.c build_v2.sh make_schedule.py gap_summary.py run_experiment_v2.sh record_env.sh preflight_v2.sh qc_v2.py freeze_plan.sh preparation.sh restore.sh libryi2.so cpu_melter_bug2 \
    "${SCHEDULE:-schedule_v2.csv}" ../analysis/analyze_v2.py ../analysis/analyze_gap_v2.py ../ANALYSIS_PLAN_v2.md 2>/dev/null )
sec "Experiment settings"; echo "DURATION=${DURATION:-10} PROB=${PROB:-10} SCHEDULE=${SCHEDULE:-$HERE/schedule_v2.csv} OUT=$OUT"
} >"$F" 2>&1
echo "wrote $F"
