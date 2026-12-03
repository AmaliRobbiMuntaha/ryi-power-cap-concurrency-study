/*
 * cpu_melter_bug2.c -- v1 benchmark plus:
 *   (a) race-site markers (ryi_mark_race) so the wrapper can tell the read-site
 *       and write-site mutex acquisitions apart;
 *   (b) RYI_DURATION  : run length in seconds (default 10);
 *   (c) RYI_DELAY     : iterations of the delay loop between the read and the
 *                       write (default 100 = v1 value). Used for the delay sweep;
 *   (d) RYI_GAP=1     : GAP PROBE (reviewer point 7). Timestamps (lfence+rdtsc)
 *                       are taken right after the shared counter is READ and right
 *                       before it is WRITTEN, so the sample is exactly the window in
 *                       which another thread's update can be lost. It includes the
 *                       unlock, the delay loop, the marker call, any injected yield
 *                       and the wait for the write-site lock. Samples go to
 *                       $RYI_GAPLOG (one row per iteration per thread), plus a flag
 *                       "a yield was taken inside this window" obtained from the
 *                       wrapper's ryi_thread_yields() when it is preloaded.
 *
 * NOTE: rdtsc counts at the (constant) TSC rate, not at the core clock, so a gap in
 * TSC ticks is a WALL-TIME measurement. Core cycles are estimated downstream as
 * wall_ns * Bzy_MHz / 1000 (see analysis/analyze_gap_v2.py).
 * The race logic, the compute load and the oracle are unchanged from v1. In every
 * run (probe or not) the same code path executes; the probe only adds the stamps
 * behind a predictable branch, so probe runs are analysed separately.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#if defined(__x86_64__) || defined(__i386__)
#include <x86intrin.h>
#define HAVE_TSC 1
#endif

#define NUM_THREADS 8
#define GAP_MAX 8192 /* samples kept per thread (a 10 s run has ~700) */

pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
long long shared_balance = 0;
pthread_mutex_t expected_lock = PTHREAD_MUTEX_INITIALIZER;
long long expected_updates = 0;
volatile double blackhole = 0;
static int duration_s = 10;
static int delay_iters = 100;
static int gap_on = 0;

static uint64_t gap_ticks[NUM_THREADS][GAP_MAX];
static uint8_t gap_yield[NUM_THREADS][GAP_MAX];
static int gap_n[NUM_THREADS];
static long gap_dropped[NUM_THREADS];

static void noop_mark(int site) { (void)site; }
static void (*mark)(int) = noop_mark;
static unsigned (*yfn)(void) = NULL;

static inline uint64_t stamp(void) {
#ifdef HAVE_TSC
  _mm_lfence();
  uint64_t t = __rdtsc();
  _mm_lfence();
  return t;
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
#endif
}

static double calibrate_tsc_hz(void) {
#ifdef HAVE_TSC
  struct timespec a, b, req = {0, 200000000L};
  clock_gettime(CLOCK_MONOTONIC_RAW, &a);
  uint64_t t0 = stamp();
  nanosleep(&req, NULL);
  uint64_t t1 = stamp();
  clock_gettime(CLOCK_MONOTONIC_RAW, &b);
  double dt = (double)(b.tv_sec - a.tv_sec) + (double)(b.tv_nsec - a.tv_nsec) * 1e-9;
  return (double)(t1 - t0) / dt;
#else
  return 1e9;
#endif
}

void *worker(void *arg) {
  int id = (int)(intptr_t)arg;
  time_t start = time(NULL);
  long long local_updates = 0;

  while (time(NULL) - start < duration_s) {
    double x = 1.5;
    for (int i = 0; i < 500000; i++) {
      x = sin(x) * cos(x) + 1.0001;
    }
    blackhole = x;

    mark(1); /* read-site acquisition */
    pthread_mutex_lock(&lock);
    mark(0);
    long long temp = shared_balance;
    unsigned y0 = 0;
    uint64_t t0 = 0;
    if (gap_on) {
      y0 = yfn ? yfn() : 0;
      t0 = stamp(); /* window opens: counter has just been read */
    }
    pthread_mutex_unlock(&lock);

    for (volatile int k = 0; k < delay_iters; k++)
      ;

    mark(2); /* write-site acquisition */
    pthread_mutex_lock(&lock);
    mark(0);
    uint64_t t1 = 0;
    unsigned y1 = 0;
    if (gap_on) {
      t1 = stamp(); /* window closes: just before the write */
      y1 = yfn ? yfn() : 0;
    }
    shared_balance = temp + 10;
    pthread_mutex_unlock(&lock);

    if (gap_on) { /* recorded outside the window */
      int n = gap_n[id];
      if (n < GAP_MAX) {
        gap_ticks[id][n] = t1 - t0;
        gap_yield[id][n] = (y1 != y0);
        gap_n[id] = n + 1;
      } else {
        gap_dropped[id]++;
      }
    }
    local_updates++;
  }

  pthread_mutex_lock(&expected_lock);
  expected_updates += local_updates;
  pthread_mutex_unlock(&expected_lock);
  return NULL;
}

int main(void) {
  const char *d = getenv("RYI_DURATION");
  if (d && atoi(d) > 0) duration_s = atoi(d);
  const char *dl = getenv("RYI_DELAY");
  if (dl && atoi(dl) > 0) delay_iters = atoi(dl);
  const char *g = getenv("RYI_GAP");
  if (g && atoi(g) > 0) gap_on = 1;
  const char *gap_log = getenv("RYI_GAPLOG");
  void (*m)(int) = (void (*)(int))dlsym(RTLD_DEFAULT, "ryi_mark_race");
  if (m) mark = m;
  yfn = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "ryi_thread_yields");
  double tsc_hz = gap_on ? calibrate_tsc_hz() : 0.0;

  pthread_t t[NUM_THREADS];
  printf("Starting the Thermal Burner + Bug Simulator (Duration: %d Seconds)...\n",
         duration_s);
  for (int i = 0; i < NUM_THREADS; i++)
    pthread_create(&t[i], NULL, worker, (void *)(intptr_t)i);
  for (int i = 0; i < NUM_THREADS; i++) pthread_join(t[i], NULL);

  if (gap_on && gap_log) {
    FILE *f = fopen(gap_log, "w");
    if (f) {
      long dropped = 0;
      for (int i = 0; i < NUM_THREADS; i++) dropped += gap_dropped[i];
      fprintf(f, "# tsc_hz=%.0f delay=%d duration=%d threads=%d dropped=%ld wrapper=%s\n",
              tsc_hz, delay_iters, duration_s, NUM_THREADS, dropped, yfn ? "yes" : "no");
      fprintf(f, "# G,thread,iter,ticks,yield_in_gap\n");
      for (int i = 0; i < NUM_THREADS; i++)
        for (int k = 0; k < gap_n[i]; k++)
          fprintf(f, "G,%d,%d,%llu,%d\n", i, k, (unsigned long long)gap_ticks[i][k],
                  (int)gap_yield[i][k]);
      fclose(f);
    }
  }

  long long expected_balance = expected_updates * 10;
  printf("Final Results: %lld | It should be: %lld\n", shared_balance, expected_balance);
  if (shared_balance != expected_balance) {
    printf(">>> BUG DETECTED! <<<\n");
    return 134;
  }
  printf(">>> OK <<<\n");
  return 0;
}
