#!/bin/bash
# scope_check.sh -- verifies that libryi2.so is mapped into the benchmark process ONLY (not into timeout / perf).
# Usage: sudo ./scope_check.sh        (takes ~12 s; also called by preflight_v2.sh)
HERE="$(cd "$(dirname "$0")" && pwd)"
WR="$HERE/libryi2.so"
[ -f "$WR" ] || { echo "missing $WR (run ./build_v2.sh)"; exit 1; }
if command -v perf >/dev/null 2>&1; then
  timeout 12s perf stat -x, -o /dev/null -- env LD_PRELOAD="$WR" RYI_ARM=wrap0 sleep 8 >/dev/null 2>&1 &
  CHECK="timeout perf sleep"
else
  timeout 12s env LD_PRELOAD="$WR" RYI_ARM=wrap0 sleep 8 >/dev/null 2>&1 &
  CHECK="timeout sleep"
fi
sleep 2
SCOPE=0
for p in $CHECK; do
  pid=$(pgrep -n -x "$p")
  if [ -n "$pid" ] && [ -r "/proc/$pid/maps" ]; then n=$(grep -c libryi2 "/proc/$pid/maps"); else n="n/a"; fi
  echo "    $p (pid ${pid:-none}): libryi2 mapped = $n"
  if [ "$p" = "sleep" ]; then
    [ "$n" != "n/a" ] && [ "$n" -ge 1 ] || SCOPE=1      # the benchmark stand-in MUST have it
  else
    [ "$n" = "0" ] || SCOPE=1                           # timeout / perf must NOT have it
  fi
done
wait 2>/dev/null
[ $SCOPE -eq 0 ] && echo "    scope OK (wrapper only in the benchmark process)" || echo "    SCOPE CHECK FAILED"
exit $SCOPE
