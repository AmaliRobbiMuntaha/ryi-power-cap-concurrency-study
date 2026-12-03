#!/bin/bash
# run_experiment_v2.sh -- executes schedule_v2.csv (randomized complete blocks).
#   sudo ./run_experiment_v2.sh                 full run (resumable via done_seq.txt)
#   sudo MAX_RUNS=5 ./run_experiment_v2.sh      first 5 pending runs only (trial)
#   DRY_RUN=1 DURATION=2 ./run_experiment_v2.sh no root/ryzenadj/turbostat/perf/cpufreq; logic test only
# Environment: SCHEDULE, OUT, DURATION (10), PROB (10), MAX_RUNS, DRY_RUN, SKIP_SELFTEST=1,
#              STRICT (1: stop after 3 consecutive QC-flagged runs), MAX_COOL_S (600), FREEZE_REQUIRED=1
# The run directory name is results_v2 (real) or results_v2_dry (DRY_RUN) so dry-run rows can never
# be mixed with real data. Every row carries dry_run, qc_ok and qc_flags.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN="${DRY_RUN:-0}"
SCHEDULE="${SCHEDULE:-$HERE/schedule_v2.csv}"
if [ "$DRY_RUN" = "1" ]; then OUT="${OUT:-$HERE/results_v2_dry}"; else OUT="${OUT:-$HERE/results_v2}"; fi
DURATION="${DURATION:-10}"
PROB="${PROB:-10}"
MAX_RUNS="${MAX_RUNS:-0}"
STRICT="${STRICT:-1}"
MAX_COOL_S="${MAX_COOL_S:-600}"
STUDY_ID="conc15w_v2"
WRAPPER="$HERE/libryi2.so"
TARGET="$HERE/cpu_melter_bug2"
GAPSUM="$HERE/gap_summary.py"
ENVBIN="$(command -v env)"
TARGET_TEMP=55.0
SESSION="$(date -u +%Y%m%dT%H%M%SZ)"
export OUT   # picked up by record_env.sh

fail() { echo "ERROR: $1" >&2; exit 1; }
[ -x "$TARGET" ]  || fail "missing $TARGET (run ./build_v2.sh)"
[ -f "$WRAPPER" ] || fail "missing $WRAPPER (run ./build_v2.sh)"
[ -f "$SCHEDULE" ] || fail "missing $SCHEDULE (python3 make_schedule.py)"
[ -f "$GAPSUM" ]  || fail "missing $GAPSUM"
[ -n "$ENVBIN" ]  || fail "env not found"
python3 "$HERE/make_schedule.py" --check "$SCHEDULE" >/dev/null || fail "schedule failed validation (python3 make_schedule.py --check $SCHEDULE)"

if [ "$DRY_RUN" != "1" ]; then
  [ "$EUID" -eq 0 ] || fail "run with sudo (or DRY_RUN=1)"
  for c in ryzenadj turbostat perf sensors bc python3; do command -v "$c" >/dev/null || fail "missing command: $c"; done
  BAT_STATUS=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -n 1)
  [ "$BAT_STATUS" = "Discharging" ] && fail "AC power needed (battery is Discharging)"
  [ "$BAT_STATUS" = "Charging" ] && fail "battery is Charging; wait until Full/Not charging"
  ls /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq >/dev/null 2>&1 || fail "cpufreq sysfs not available (needed for the frequency-lock condition)"
  for f in $(tail -n +2 "$SCHEDULE" | tr -d '\r' | awk -F, '$6>0{print $6*1000}' | sort -u); do
    grep -qw "$f" /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null \
      || fail "frequency lock $f kHz is not an available step ($(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null)); regenerate the schedule with --lock-mhz <available step>"
  done
  if [ ! -f "$HERE/PREREGISTRATION_v2.txt" ]; then
    echo "WARNING: no PREREGISTRATION_v2.txt (run ./freeze_plan.sh before the first real run)" >&2
    [ "${FREEZE_REQUIRED:-0}" = "1" ] && fail "FREEZE_REQUIRED=1 but plan not frozen"
  fi
fi

# ---- hardware helpers --------------------------------------------------------------
get_temp() { sensors 2>/dev/null | awk '/Package id 0:|Tctl:/{gsub(/\+|°C/,"",$2); printf "%.2f",$2; exit}'; }
rb() { awk -F'|' -v k="$2" '{key=$2; gsub(/^ +| +$/,"",key); if (key==k) {v=$3; gsub(/ /,"",v); print v; exit}}' "$1" 2>/dev/null; }
BOOST_FILE=/sys/devices/system/cpu/cpufreq/boost
ORIG_BOOST=""
set_fmax() {  # kHz (lock: boost OFF + scaling_max_freq), or "free" (boost restored, cpuinfo_max_freq on every CPU)
  local d
  if [ "$1" = "free" ]; then
    [ -n "$ORIG_BOOST" ] && [ -w "$BOOST_FILE" ] && echo "$ORIG_BOOST" >"$BOOST_FILE" 2>/dev/null
  else
    [ -w "$BOOST_FILE" ] && echo 0 >"$BOOST_FILE" 2>/dev/null
  fi
  for d in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
    if [ "$1" = "free" ]; then cat "$d/cpuinfo_max_freq" >"$d/scaling_max_freq" 2>/dev/null
    else echo "$1" >"$d/scaling_max_freq" 2>/dev/null; fi
  done
}
get_boost() { cat "$BOOST_FILE" 2>/dev/null || echo NA; }
get_fmax() { cat /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//'; }

ORIG_S=""; ORIG_F=""; ORIG_L=""
restore_hw() {
  [ "$DRY_RUN" = "1" ] && return 0
  set_fmax free
  if [ -n "$ORIG_S" ] && [ -n "$ORIG_F" ] && [ -n "$ORIG_L" ]; then
    ryzenadj --stapm-limit=$(awk "BEGIN{printf \"%d\",$ORIG_S*1000}") --fast-limit=$(awk "BEGIN{printf \"%d\",$ORIG_F*1000}") \
             --slow-limit=$(awk "BEGIN{printf \"%d\",$ORIG_L*1000}") >/dev/null 2>&1
  fi
}
TURBO_PID=""
cleanup() { echo -e "\n[!] interrupted; stopping background processes and restoring limits"
  killall -9 cpu_melter_bug2 2>/dev/null; [ -n "$TURBO_PID" ] && kill -INT "$TURBO_PID" 2>/dev/null; restore_hw; exit 1; }
trap cleanup INT TERM

# ---- launch line: LD_PRELOAD is applied to the benchmark process ONLY ----------------
build_launch() {  # arm seed yield_log duration delay probe gap_log
  local common=(RYI_DURATION="$4" RYI_DELAY="$5")
  [ "$6" = "1" ] && common+=(RYI_GAP=1 RYI_GAPLOG="$7")
  if [ "$1" = "baseline" ]; then
    LAUNCH=("$ENVBIN" -u LD_PRELOAD "${common[@]}" "$TARGET")
  else
    LAUNCH=("$ENVBIN" LD_PRELOAD="$WRAPPER" RYI_ARM="$1" RYI_PROB="$PROB" RYI_SEED="$2" RYI_LOG="$3" "${common[@]}" "$TARGET")
  fi
}

# ---- self-test: every arm, plus the gap probe, before any real run ---------------------
selftest() {
  echo "[*] self-test (2 s per arm, no telemetry)..."
  local arms; arms=$(tail -n +2 "$SCHEDULE" | tr -d '\r' | cut -d, -f7 | sort -u)
  local tmp; tmp=$(mktemp -d)
  if [ "$DRY_RUN" != "1" ]; then
    perf stat -x, -e context-switches -o "$tmp/perf_test.csv" -- "$ENVBIN" true >/dev/null 2>&1 \
      || fail "perf stat cannot launch '$ENVBIN true' (check perf permissions/kernel.perf_event_paranoid)"
  fi
  for arm in $arms; do
    build_launch "$arm" 1 "$tmp/ylog_$arm.csv" 2 100 1 "$tmp/gap_$arm.csv"
    timeout 15s "${LAUNCH[@]}" >"$tmp/trace_$arm.log" 2>&1
    local ec=$?
    if { [ "$ec" -ne 0 ] && [ "$ec" -ne 134 ]; } || ! grep -q "Final Results" "$tmp/trace_$arm.log"; then
      echo "---- self-test FAILED for arm=$arm exit=$ec; command was:" >&2
      printf '  %q' "${LAUNCH[@]}" >&2; echo >&2
      echo "---- trace:" >&2; cat "$tmp/trace_$arm.log" >&2
      echo "---- ldd:" >&2; ldd "$TARGET" >&2; ldd "$WRAPPER" >&2
      fail "benchmark does not launch for arm=$arm"
    fi
    if [ "$arm" != "baseline" ] && ! grep -q '^T,' "$tmp/ylog_$arm.csv" 2>/dev/null; then
      fail "wrapper arm=$arm produced no yield log (is libryi2.so really preloaded?)"
    fi
    grep -q '^G,' "$tmp/gap_$arm.csv" 2>/dev/null || fail "gap probe produced no samples for arm=$arm"
    echo "    arm=$arm OK (exit $ec; gap probe OK)"
  done
  rm -rf "$tmp"
}
[ "${SKIP_SELFTEST:-0}" = "1" ] || selftest

mkdir -p "$OUT"
MASTER="$OUT/master_run_summary.csv"
DONE="$OUT/done_seq.txt"; touch "$DONE"
HEADER="benchmark,run_id,study_id,session,phase,block_id,seq,replicate,cond,cap_w,freq_mhz,arm,delay,probe,seed,duration_s,exit_code,any_fault,fault_class,final,expected,expected_updates,lost_updates,mean_watt,pkgwatt_active,bzy_mhz_mean,n_active,pre_run_temp_c,post_run_temp_c,cswitches,cycles,rb_stapm_w,rb_fast_w,rb_slow_w,rb_stapm_post_w,rb_fast_post_w,rb_slow_post_w,fmax_rb_khz,acq_read,acq_write,acq_other,yld_read,yld_write,yld_other,yld_dropped,gap_n,gap_mean_ns,gap_p50_ns,gap_p90_ns,gap_p99_ns,gap_max_ns,gap_yield_frac,gap_mean_noyield_ns,gap_mean_yield_ns,tsc_hz,cool_wait_s,dry_run,qc_ok,qc_flags,start_utc"
[ -f "$MASTER" ] || echo "$HEADER" >"$MASTER"

# ---- environment record (start) -----------------------------------------------------------
if [ ! -f "$OUT/ENVIRONMENT_v2_start.txt" ]; then
  echo "[*] recording environment -> $OUT/ENVIRONMENT_v2_start.txt"
  OUT="$OUT" DURATION="$DURATION" PROB="$PROB" SCHEDULE="$SCHEDULE" DRY_RUN="$DRY_RUN" "$HERE/record_env.sh" start >/dev/null 2>&1 || echo "WARNING: record_env.sh failed" >&2
fi
cp -n "$SCHEDULE" "$OUT/schedule_used.csv" 2>/dev/null
[ -f "${SCHEDULE%.csv}.meta.json" ] && cp -n "${SCHEDULE%.csv}.meta.json" "$OUT/schedule_used.meta.json" 2>/dev/null
SHA_TARGET=$(sha256sum "$TARGET" | cut -c1-16); SHA_WRAP=$(sha256sum "$WRAPPER" | cut -c1-16); SHA_SCHED=$(sha256sum "$SCHEDULE" | cut -c1-16)

if [ "$DRY_RUN" != "1" ]; then
  ORIG_BOOST=$(get_boost); [ "$ORIG_BOOST" = "NA" ] && ORIG_BOOST=""
  echo "[*] boost at start: ${ORIG_BOOST:-unavailable}; scaling_available_frequencies: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies 2>/dev/null)"
  ryzenadj -i >"$OUT/ryzenadj_info_at_start.txt" 2>&1
  ORIG_S=$(rb "$OUT/ryzenadj_info_at_start.txt" "STAPM LIMIT"); ORIG_F=$(rb "$OUT/ryzenadj_info_at_start.txt" "PPT LIMIT FAST"); ORIG_L=$(rb "$OUT/ryzenadj_info_at_start.txt" "PPT LIMIT SLOW")
  echo "[*] limits at start (restored at the end): STAPM=$ORIG_S FAST=$ORIG_F SLOW=$ORIG_L"
  [ -n "$ORIG_S" ] || echo "WARNING: could not parse 'ryzenadj -i' (see $OUT/ryzenadj_info_at_start.txt); readbacks will be empty and runs flagged" >&2
fi

exec </dev/null
NFLAGGED_CONSEC=0; N=0; TEMP_PREV=""; COOL_WAIT=0
while IFS=, read -r -u 3 SEQ BLOCK PHASE COND CAP FREQ ARM DELAY PROBE REP SEED; do
  SEQ=${SEQ%$'\r'}; SEED=${SEED%$'\r'}
  [ "$SEQ" = "seq" ] && continue
  # sanity: a malformed row must stop the run, never be executed (stdin-consumption bug seen in the first trial)
  case "$ARM" in baseline|wrap0|ryi_read|ryi_write|ryi_all|ryi_race|legacy_ryi) ;; *) echo "ERROR: bad schedule row (seq='$SEQ' arm='$ARM')" >&2; restore_hw; exit 1;; esac
  [[ "$SEQ" =~ ^[0-9]+$ && "$CAP" =~ ^[0-9]+$ && "$FREQ" =~ ^[0-9]+$ && "$DELAY" =~ ^[0-9]+$ && "$SEED" =~ ^[0-9]+$ ]] || { echo "ERROR: bad schedule row (seq='$SEQ')" >&2; restore_hw; exit 1; }
  grep -qx "$SEQ" "$DONE" && continue
  N=$((N+1)); [ "$MAX_RUNS" -gt 0 ] && [ "$N" -gt "$MAX_RUNS" ] && break

  RUN_ID=$(cat /proc/sys/kernel/random/uuid)
  RUN_DIR="$OUT/block_$(printf %02d "$BLOCK")/$RUN_ID"; mkdir -p "$RUN_DIR/artifacts"
  echo "======================================================"
  echo "[*] seq=$SEQ phase=$PHASE block=$BLOCK cond=$COND cap=${CAP}W freq=${FREQ} arm=$ARM delay=$DELAY probe=$PROBE seed=$SEED"

  # ---- set cap + frequency lock, read both back ------------------------------------------
  RB_S="NA"; RB_F="NA"; RB_L="NA"; RBP_S="NA"; RBP_F="NA"; RBP_L="NA"; FMAX_RB="NA"
  if [ "$DRY_RUN" != "1" ]; then
    ryzenadj --stapm-limit=$((CAP*1000)) --fast-limit=$((CAP*1000)) --slow-limit=$((CAP*1000)) >"$RUN_DIR/artifacts/ryzenadj_set.txt" 2>&1
    if [ "$FREQ" -gt 0 ]; then set_fmax $((FREQ*1000)); else set_fmax free; fi
    sleep 2
    ryzenadj -i >"$RUN_DIR/artifacts/ryzenadj_info_pre.txt" 2>&1
    RB_S=$(rb "$RUN_DIR/artifacts/ryzenadj_info_pre.txt" "STAPM LIMIT"); RB_F=$(rb "$RUN_DIR/artifacts/ryzenadj_info_pre.txt" "PPT LIMIT FAST"); RB_L=$(rb "$RUN_DIR/artifacts/ryzenadj_info_pre.txt" "PPT LIMIT SLOW")
    RB_S=${RB_S:-NA}; RB_F=${RB_F:-NA}; RB_L=${RB_L:-NA}
    FMAX_RB=$(get_fmax)
    echo "    readback: STAPM=$RB_S FAST=$RB_F SLOW=$RB_L (requested $CAP); scaling_max_freq(kHz)=$FMAX_RB"
  fi
  PRE_TEMP=NA; [ "$DRY_RUN" != "1" ] && PRE_TEMP=$(get_temp)
  PRE_TEMP=${PRE_TEMP:-NA}

  START_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cat >"$RUN_DIR/manifest.json" <<JSON
{"schema_name":"conc15w.run_manifest","schema_version":"2.1.0","study_id":"$STUDY_ID","session":"$SESSION","run_id":"$RUN_ID",
 "phase":"$PHASE","block_id":"block_$(printf %02d "$BLOCK")","seq":$SEQ,"replicate_index":$REP,"cond":"$COND",
 "requested_power_limit_w":$CAP,"freq_lock_mhz":$FREQ,"arm":"$ARM","delay_iters":$DELAY,"gap_probe":$PROBE,
 "yield_probability_percent":$PROB,"schedule_seed":$SEED,"duration_s":$DURATION,"ld_preload_scope":"benchmark_process_only",
 "kernel_release":"$(uname -r)","dry_run":$DRY_RUN,"start_utc":"$START_UTC",
 "sha256_16":{"benchmark":"$SHA_TARGET","wrapper":"$SHA_WRAP","schedule":"$SHA_SCHED"},"pre_run_temp_c":"$PRE_TEMP"}
JSON

  # ---- run ------------------------------------------------------------------------------------
  START_NS=$(date +%s%N)
  if [ "$DRY_RUN" != "1" ]; then
    turbostat -i 0.25 -o "$RUN_DIR/artifacts/turbostat_raw.csv" >/dev/null 2>&1 &
    TURBO_PID=$!; sleep 0.5
  fi
  YLOG="$RUN_DIR/artifacts/yield_log.csv"; GLOG="$RUN_DIR/artifacts/gap_log.csv"
  build_launch "$ARM" "$SEED" "$YLOG" "$DURATION" "$DELAY" "$PROBE" "$GLOG"
  if [ "$DRY_RUN" = "1" ]; then
    timeout $((DURATION+5))s "${LAUNCH[@]}" >"$RUN_DIR/artifacts/application_trace.log" 2>&1
  else
    timeout $((DURATION+5))s perf stat -x, -e context-switches,cpu-cycles -o "$RUN_DIR/artifacts/perf_raw.csv" -- \
      "${LAUNCH[@]}" >"$RUN_DIR/artifacts/application_trace.log" 2>&1
  fi
  EXIT_CODE=$?
  END_NS=$(date +%s%N)
  DUR=$(awk "BEGIN{printf \"%.3f\", ($END_NS-$START_NS)/1e9}")
  if [ -n "$TURBO_PID" ]; then kill -INT "$TURBO_PID" 2>/dev/null; wait "$TURBO_PID" 2>/dev/null; TURBO_PID=""; fi
  killall -9 cpu_melter_bug2 2>/dev/null
  POST_TEMP=NA; [ "$DRY_RUN" != "1" ] && POST_TEMP=$(get_temp); POST_TEMP=${POST_TEMP:-NA}
  if [ "$DRY_RUN" != "1" ]; then
    ryzenadj -i >"$RUN_DIR/artifacts/ryzenadj_info_post.txt" 2>&1
    RBP_S=$(rb "$RUN_DIR/artifacts/ryzenadj_info_post.txt" "STAPM LIMIT"); RBP_F=$(rb "$RUN_DIR/artifacts/ryzenadj_info_post.txt" "PPT LIMIT FAST"); RBP_L=$(rb "$RUN_DIR/artifacts/ryzenadj_info_post.txt" "PPT LIMIT SLOW")
    RBP_S=${RBP_S:-NA}; RBP_F=${RBP_F:-NA}; RBP_L=${RBP_L:-NA}
  fi

  # a launch failure is NOT a fault: abort instead of recording it
  if [ "$EXIT_CODE" -eq 126 ] || [ "$EXIT_CODE" -eq 127 ]; then
    echo "ERROR: benchmark failed to launch (exit $EXIT_CODE); see $RUN_DIR/artifacts/application_trace.log" >&2
    restore_hw; exit 1
  fi

  # ---- classify ---------------------------------------------------------------------------------
  FAULT_CLASS="none"; ANY=0
  if   [ "$EXIT_CODE" -eq 124 ]; then ANY=1; FAULT_CLASS="deadlock_or_starvation"
  elif [ "$EXIT_CODE" -eq 134 ]; then ANY=1; FAULT_CLASS="atomicity_violation"
  elif [ "$EXIT_CODE" -ne 0 ];   then ANY=1; FAULT_CLASS="crash_code_${EXIT_CODE}"; fi
  echo "    -> exit=$EXIT_CODE class=$FAULT_CLASS (${DUR}s)"
  echo "run_id,fault_class,status,detector" >"$RUN_DIR/faults.csv"
  [ "$ANY" -eq 1 ] && echo "$RUN_ID,$FAULT_CLASS,confirmed,exit_monitor" >>"$RUN_DIR/faults.csv"

  # ---- oracle values, telemetry, yield log, gap log ------------------------------------------------
  read -r FINAL EXPECTED < <(awk -F'[:|]' '/Final Results/{gsub(/ /,"",$2); gsub(/ /,"",$4); print $2, $4}' "$RUN_DIR/artifacts/application_trace.log")
  FINAL=${FINAL:-NA}; EXPECTED=${EXPECTED:-NA}
  if [ "$FINAL" != "NA" ]; then EXP_UPD=$((EXPECTED/10)); LOST=$(((EXPECTED-FINAL)/10)); else EXP_UPD=NA; LOST=NA; fi
  CS=NA; CYC=NA
  if [ -f "$RUN_DIR/artifacts/perf_raw.csv" ]; then
    CS=$(awk -F, '$3 ~ /context-switches/ && $1 ~ /^[0-9]+$/ {print $1; exit}' "$RUN_DIR/artifacts/perf_raw.csv"); CS=${CS:-NA}
    CYC=$(awk -F, '$3 ~ /cycles/ && $1 ~ /^[0-9]+$/ {print $1; exit}' "$RUN_DIR/artifacts/perf_raw.csv"); CYC=${CYC:-NA}
  fi
  NACT=NA; BZY=NA; PKGW=NA; MEANW=NA
  if [ -f "$RUN_DIR/artifacts/turbostat_raw.csv" ]; then
    # same rule as v1 analysis/extract_telemetry.py: summary rows (Core == '-'), active window Busy% >= 50
    TEL=$(awk -F'\t' '$1=="Core"{for(i=1;i<=NF;i++){if($i=="Busy%")b=i; if($i=="Bzy_MHz")z=i; if($i=="PkgWatt")w=i}; next}
      $1=="-" && b && z && w && $b~/^[0-9.]+$/ && $z~/^[0-9.]+$/ && $w~/^[0-9.]+$/ {n++; sw_all+=$w; if($b+0>=50){na++; sz+=$z; sw+=$w}}
      END{if(n==0){print "NA,NA,NA,NA"} else printf "%d,%.1f,%.3f,%.3f", na, (na?sz/na:0), (na?sw/na:0), (n?sw_all/n:0)}' "$RUN_DIR/artifacts/turbostat_raw.csv")
    IFS=, read -r NACT BZY PKGW MEANW <<<"$TEL"
  fi
  ACQ_R=NA; ACQ_W=NA; ACQ_O=NA; Y_R=NA; Y_W=NA; Y_O=NA; Y_DROP=NA; NTHR=0
  if [ -f "$YLOG" ]; then
    IFS=, read -r ACQ_R ACQ_W ACQ_O Y_R Y_W Y_O Y_DROP NTHR < <(awk -F, '$1=="T"{n++; ao+=$4; ar+=$5; aw+=$6; yo+=$7; yr+=$8; yw+=$9; dr+=$10} END{printf "%d,%d,%d,%d,%d,%d,%d,%d\n", ar,aw,ao,yr,yw,yo,dr,n}' "$YLOG")
  fi
  GAP="NA,NA,NA,NA,NA,NA,NA,NA,NA,NA"
  [ "$PROBE" = "1" ] && GAP=$(python3 "$GAPSUM" "$GLOG")

  # ---- QC flags (real runs; hardware checks are skipped in DRY_RUN) -----------------------------------
  FLAGS=""
  addf() { FLAGS="${FLAGS:+$FLAGS;}$1"; }
  numeq() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN{ if (a ~ /^[0-9.]+$/ && (a-b<=t) && (b-a<=t)) exit 0; exit 1 }'; }
  [ "$FINAL" = "NA" ] && addf "no_oracle_output"
  if [ "$ARM" != "baseline" ]; then
    [ "$NTHR" -ge 8 ] || addf "yield_log_incomplete"
    if [ "$EXP_UPD" != "NA" ] && [ "$ACQ_R" != "NA" ] && { [ "$ACQ_R" != "$EXP_UPD" ] || [ "$ACQ_W" != "$EXP_UPD" ]; }; then addf "acq_count_mismatch"; fi
    [ "${Y_DROP:-0}" != "NA" ] && [ "${Y_DROP:-0}" -gt 0 ] && addf "yield_log_overflow"
  fi
  [ "$PROBE" = "1" ] && { [ "${GAP%%,*}" = "NA" ] && addf "gap_missing"; }
  if [ "$DRY_RUN" != "1" ]; then
    awk -v d="$DUR" -v lo="$((DURATION-1))" -v hi="$((DURATION+4))" 'BEGIN{exit !(d>=lo && d<=hi)}' || addf "bad_duration"
    [ "$NACT" != "NA" ] && [ "$NACT" -ge 10 ] || addf "low_active_samples"
    [ "$NACT" != "NA" ] && [ "$NACT" -gt $(( (DURATION+5)*4 )) ] && addf "n_active_implausible"   # 0.25 s samples: ~4 per second; far more means the parser is counting something else
    awk -v z="$BZY" 'BEGIN{exit !(z+0>0)}' || addf "no_bzy"
    [ "$CS" = "NA" ] && addf "no_perf"
    [ "$POST_TEMP" = "NA" ] && addf "no_temp"
    for v in "$RB_S" "$RB_F" "$RB_L"; do numeq "$v" "$CAP" 0.5 || { addf "cap_mismatch_pre"; break; }; done
    for v in "$RBP_S" "$RBP_F" "$RBP_L"; do numeq "$v" "$CAP" 0.5 || { addf "cap_mismatch_post"; break; }; done
    if [ "$FREQ" -gt 0 ]; then
      [ "$FMAX_RB" = "$((FREQ*1000))" ] || addf "fmax_mismatch"
      [ "$(get_boost)" = "0" ] || addf "boost_on_during_lock"
      awk -v z="$BZY" -v f="$FREQ" 'BEGIN{exit !(z+0<=f+60)}' || addf "freq_over_lock"
    fi
    [ "$COOL_WAIT" -ge "$MAX_COOL_S" ] && addf "cooldown_timeout_prev"
  fi
  QC_OK=1; [ -n "$FLAGS" ] && QC_OK=0
  [ -n "$FLAGS" ] && echo "    !! QC flags: $FLAGS"

  FMAX_CSV=${FMAX_RB// /;}   # CPUs that disagree on scaling_max_freq show up as "a;b" (and are flagged)
  echo "cpu_melter_bug2,$RUN_ID,$STUDY_ID,$SESSION,$PHASE,block_$(printf %02d "$BLOCK"),$SEQ,$REP,$COND,$CAP,$FREQ,$ARM,$DELAY,$PROBE,$SEED,$DUR,$EXIT_CODE,$ANY,$FAULT_CLASS,$FINAL,$EXPECTED,$EXP_UPD,$LOST,$MEANW,$PKGW,$BZY,$NACT,$PRE_TEMP,$POST_TEMP,$CS,$CYC,$RB_S,$RB_F,$RB_L,$RBP_S,$RBP_F,$RBP_L,$FMAX_CSV,$ACQ_R,$ACQ_W,$ACQ_O,$Y_R,$Y_W,$Y_O,$Y_DROP,$GAP,$COOL_WAIT,$DRY_RUN,$QC_OK,${FLAGS:-ok},$START_UTC" >>"$MASTER"
  echo "$SEQ" >>"$DONE"
  ( cd "$RUN_DIR" && find . -type f ! -name checksums.sha256 -exec sha256sum {} + >checksums.sha256 )

  # ---- consecutive-flag guard -------------------------------------------------------------------------
  if [ "$QC_OK" -eq 0 ]; then NFLAGGED_CONSEC=$((NFLAGGED_CONSEC+1)); else NFLAGGED_CONSEC=0; fi
  if [ "$STRICT" = "1" ] && [ "$NFLAGGED_CONSEC" -ge 3 ]; then
    echo "ERROR: 3 consecutive QC-flagged runs ($FLAGS). Stopping so you can investigate (re-run the script to resume; STRICT=0 disables this guard)." >&2
    restore_hw; exit 2
  fi

  # ---- cooldown gate (bounded) --------------------------------------------------------------------------
  COOL_WAIT=0
  if [ "$DRY_RUN" != "1" ]; then
    echo -n "    cooldown to <= ${TARGET_TEMP} C... "
    T0=$(date +%s)
    while true; do
      T=$(get_temp)
      if [ -n "$T" ] && [ "$(echo "$T <= $TARGET_TEMP" | bc -l)" -eq 1 ]; then break; fi
      COOL_WAIT=$(( $(date +%s) - T0 ))
      if [ "$COOL_WAIT" -ge "$MAX_COOL_S" ]; then echo -n "TIMEOUT after ${COOL_WAIT}s (flagged on next row) "; break; fi
      sleep 2
    done
    COOL_WAIT=$(( $(date +%s) - T0 ))
    echo "done (${T:-NA} C, waited ${COOL_WAIT}s)"
  fi
done 3<"$SCHEDULE"

restore_hw
echo "======================================================"
echo "[+] finished (or MAX_RUNS reached). Results: $OUT"
echo "[+] completed runs: $(grep -c . "$DONE") / $(($(wc -l <"$SCHEDULE")-1))"
if [ "$(grep -c . "$DONE")" -ge "$(($(wc -l <"$SCHEDULE")-1))" ]; then
  OUT="$OUT" DURATION="$DURATION" PROB="$PROB" SCHEDULE="$SCHEDULE" DRY_RUN="$DRY_RUN" "$HERE/record_env.sh" end >/dev/null 2>&1 && echo "[+] environment end snapshot written"
fi
echo "[+] next: python3 $HERE/qc_v2.py $MASTER --schedule $SCHEDULE"
