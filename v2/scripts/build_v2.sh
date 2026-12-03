#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
gcc -O3 -pthread cpu_melter_bug2.c -o cpu_melter_bug2 -lm -ldl
gcc -shared -fPIC -O2 -pthread -o libryi2.so ryi_wrapper2.c -ldl
echo ">> built cpu_melter_bug2 and libryi2.so"
nm -D libryi2.so | grep -E ' T (ryi_mark_race|ryi_thread_yields|pthread_mutex_lock)$' | sed 's/^/   exported: /'
