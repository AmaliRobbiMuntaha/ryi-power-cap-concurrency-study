/*
 * ryi_wrapper2.c  --  v2 interposition library (isolates the RYI treatment)
 *
 * Differences from v1 (pct_wrapper.c):
 *   1. No rand()/srand(): each thread has its own lock-free xorshift64* stream,
 *      so glibc's internal rand() lock is no longer inside the read-write window.
 *   2. A random draw is made at EVERY intercepted acquisition in EVERY wrapper
 *      arm, so interposition + RNG cost is identical across arms; arms differ
 *      only in whether a yield is actually taken:
 *        wrap0      never yields (wrapper loaded at 0% yield probability)
 *        ryi_all    yields before any acquisition (process-wide; as in v1)
 *        ryi_race   yields only before the two race-site acquisitions
 *        ryi_read   yields only before the read-site acquisition
 *        ryi_write  yields only before the write-site acquisition
 *        legacy_ryi v1 behaviour (glibc rand(), process-wide) for bridging
 *   3. Race sites are identified through ryi_mark_race(site), which the
 *      benchmark calls (site 1 = read acquisition, 2 = write acquisition,
 *      0 = everything else). No change to the benchmark's logic is needed.
 *   4. ryi_thread_yields() lets the benchmark's gap probe flag windows with a yield.
 *   5. Every yield decision is logged (thread slot, draw index, site) and
 *      written once at process exit to $RYI_LOG.
 *
 * Environment: RYI_ARM, RYI_PROB (default 10), RYI_SEED, RYI_LOG.
 * No heap allocation is done inside the interposed function.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_THREADS 64
#define MAX_REC 4096
#define TLS_IE __attribute__((tls_model("initial-exec")))

enum { ARM_WRAP0 = 0, ARM_ALL, ARM_RACE, ARM_READ, ARM_WRITE, ARM_LEGACY };

typedef struct {
  uint64_t state;
  uint32_t draws;
  uint32_t acq[3];  /* [0]=other [1]=read site [2]=write site */
  uint32_t yld[3];
  uint32_t nrec;
  uint32_t dropped; /* yields not logged because rec[] was full */
  uint32_t rec[MAX_REC]; /* (draw_index << 2) | site, yields only */
  int used;
} tstate_t;

static tstate_t slots[MAX_THREADS];
static atomic_int next_slot = 0;
static int (*real_lock)(pthread_mutex_t *) = NULL;
static int arm = ARM_WRAP0;
static int prob = 10;
static uint64_t base_seed = 42;
static const char *log_path = NULL;
static const char *arm_name = "wrap0";
static TLS_IE __thread tstate_t *ts = NULL;
static TLS_IE __thread int cur_site = 0;

static uint64_t splitmix(uint64_t *x) {
  uint64_t z = (*x += 0x9E3779B97F4A7C15ULL);
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
  return z ^ (z >> 31);
}

static inline uint64_t xorshift64star(tstate_t *t) {
  uint64_t x = t->state;
  x ^= x >> 12;
  x ^= x << 25;
  x ^= x >> 27;
  t->state = x;
  return x * 2685821657736338717ULL;
}

static tstate_t *get_ts(void) {
  if (ts) return ts;
  int i = atomic_fetch_add(&next_slot, 1);
  if (i >= MAX_THREADS) i = MAX_THREADS - 1;
  tstate_t *t = &slots[i];
  if (!t->used) {
    uint64_t x = base_seed * 0x100000001B3ULL + (uint64_t)i;
    t->state = splitmix(&x) | 1ULL;
    t->used = 1;
  }
  ts = t;
  return t;
}

/* Called by the benchmark around its two race-site acquisitions. */
void ryi_mark_race(int site) { cur_site = site; }

/* Cumulative number of yields taken by the calling thread (used by the gap probe
 * in cpu_melter_bug2 to flag read->write windows that contained a yield). */
uint32_t ryi_thread_yields(void) {
  tstate_t *t = ts;
  return t ? (t->yld[0] + t->yld[1] + t->yld[2]) : 0u;
}

__attribute__((constructor(101))) static void ryi_init(void) {
  real_lock = (int (*)(pthread_mutex_t *))dlsym(RTLD_NEXT, "pthread_mutex_lock");
  const char *a = getenv("RYI_ARM");
  if (a) {
    arm_name = a;
    if (!strcmp(a, "wrap0")) arm = ARM_WRAP0;
    else if (!strcmp(a, "ryi_all")) arm = ARM_ALL;
    else if (!strcmp(a, "ryi_race")) arm = ARM_RACE;
    else if (!strcmp(a, "ryi_read")) arm = ARM_READ;
    else if (!strcmp(a, "ryi_write")) arm = ARM_WRITE;
    else if (!strcmp(a, "legacy_ryi")) arm = ARM_LEGACY;
    else { fprintf(stderr, "libryi2: unknown RYI_ARM=%s\n", a); exit(2); }
  }
  const char *p = getenv("RYI_PROB");
  if (p) prob = atoi(p);
  const char *s = getenv("RYI_SEED");
  base_seed = s ? strtoull(s, NULL, 10) : 42ULL;
  log_path = getenv("RYI_LOG");
  if (arm == ARM_LEGACY) srand((unsigned)base_seed);
}

int pthread_mutex_lock(pthread_mutex_t *m) {
  if (__builtin_expect(!real_lock, 0))
    real_lock = (int (*)(pthread_mutex_t *))dlsym(RTLD_NEXT, "pthread_mutex_lock");
  int site = cur_site;
  tstate_t *t = get_ts();
  t->acq[site]++;
  int yield = 0;
  uint32_t idx = t->draws++;
  if (arm == ARM_LEGACY) {
    yield = (rand() % 100) < prob; /* glibc rand(): internal lock, as in v1 */
  } else {
    int draw = (int)((uint32_t)(xorshift64star(t) >> 32) % 100u) < prob;
    switch (arm) {
      case ARM_ALL:   yield = draw; break;
      case ARM_RACE:  yield = draw && site != 0; break;
      case ARM_READ:  yield = draw && site == 1; break;
      case ARM_WRITE: yield = draw && site == 2; break;
      default:        yield = 0; break; /* wrap0 */
    }
  }
  if (yield) {
    t->yld[site]++;
    if (t->nrec < MAX_REC) t->rec[t->nrec++] = (idx << 2) | (uint32_t)site;
    else t->dropped++;
    sched_yield();
  }
  return real_lock(m);
}

__attribute__((destructor)) static void ryi_dump(void) {
  if (!log_path) return;
  FILE *f = fopen(log_path, "w");
  if (!f) return;
  fprintf(f, "# arm=%s prob=%d seed=%llu\n", arm_name, prob, (unsigned long long)base_seed);
  fprintf(f, "# T,slot,draws,acq_other,acq_read,acq_write,yld_other,yld_read,yld_write,dropped\n");
  fprintf(f, "# Y,slot,draw_index,site\n");
  int n = atomic_load(&next_slot);
  if (n > MAX_THREADS) n = MAX_THREADS;
  for (int i = 0; i < n; i++) {
    tstate_t *t = &slots[i];
    if (!t->used) continue;
    fprintf(f, "T,%d,%u,%u,%u,%u,%u,%u,%u,%u\n", i, t->draws, t->acq[0], t->acq[1],
            t->acq[2], t->yld[0], t->yld[1], t->yld[2], t->dropped);
    for (uint32_t r = 0; r < t->nrec; r++)
      fprintf(f, "Y,%d,%u,%u\n", i, t->rec[r] >> 2, t->rec[r] & 3u);
  }
  fclose(f);
}
