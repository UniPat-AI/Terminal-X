#!/bin/bash
# solve.sh - Oracle solution for the C test harness optimization task.
# Implements: arena allocator, hash-table caching, pthread parallelism, string optimization.
set -e

###############################################################################
# 1. Optimized harness.h
###############################################################################
cat > /app/include/harness.h << 'HEADER_EOF'
#ifndef HARNESS_H
#define HARNESS_H

#include <stddef.h>
#include <pthread.h>

/*
 * Test result status
 */
typedef enum {
    TEST_PASS = 0,
    TEST_FAIL = 1,
    TEST_SKIP = 2
} test_status_t;

/*
 * Arena allocator (region-based allocation)
 */
typedef struct {
    char  *base;
    size_t capacity;
    size_t offset;
} arena_t;

arena_t *arena_create(size_t capacity);
void    *arena_alloc(arena_t *a, size_t size);
void     arena_reset(arena_t *a);
void     arena_destroy(arena_t *a);

/*
 * Result from a single test execution
 */
typedef struct {
    int test_id;
    test_status_t status;
    char message[256];  /* inline buffer, no heap alloc */
} test_result_t;

/*
 * Aggregate results structure
 */
typedef struct {
    int total;
    int passed;
    int failed;
    int skipped;
    double time_seconds;
    double peak_memory_mb;
    int cache_hits;
    int cache_misses;
    int groups_parallel;
    int workers_used;
} harness_results_t;

/*
 * Cache entry for test result caching
 */
typedef struct cache_entry {
    unsigned long long config_hash;
    test_result_t result;
    int occupied;
    struct cache_entry *next;
} cache_entry_t;

#define CACHE_BUCKETS 1024

typedef struct {
    cache_entry_t *buckets[CACHE_BUCKETS];
    pthread_mutex_t lock;
    int hits;
    int misses;
} result_cache_t;

result_cache_t *cache_create(void);
void            cache_destroy(result_cache_t *c);
int             cache_lookup(result_cache_t *c, unsigned long long hash, test_result_t *out);
void            cache_insert(result_cache_t *c, unsigned long long hash, const test_result_t *r);

/*
 * Test runner interface
 */
test_result_t run_single_test(int test_id, int operation, int array_size,
                               int seed, unsigned int expected_checksum,
                               arena_t *arena, result_cache_t *cache);

/*
 * Assertion message helper (thread-safe, no heap-copy)
 */
void format_assert_msg(char *buf, size_t bufsz, const char *fmt, ...);

#endif /* HARNESS_H */
HEADER_EOF

###############################################################################
# 2. Optimized test_alloc.c with arena allocator
###############################################################################
cat > /app/src/test_alloc.c << 'ALLOC_EOF'
/*
 * test_alloc.c - Arena (region-based) allocator + hash-table cache.
 * Replaces per-test malloc/free with bump-pointer arena allocation.
 */

#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include "harness.h"

/* ---- Arena allocator --------------------------------------------------- */

arena_t *arena_create(size_t capacity) {
    arena_t *a = (arena_t *)malloc(sizeof(arena_t));
    if (!a) { fprintf(stderr, "arena_create: OOM\n"); abort(); }
    a->base = (char *)malloc(capacity);
    if (!a->base) { fprintf(stderr, "arena_create: OOM for %zu bytes\n", capacity); abort(); }
    a->capacity = capacity;
    a->offset = 0;
    return a;
}

void *arena_alloc(arena_t *a, size_t size) {
    /* 16-byte alignment */
    size_t aligned = (size + 15u) & ~(size_t)15u;
    if (a->offset + aligned > a->capacity) {
        return NULL;  /* arena exhausted */
    }
    void *ptr = a->base + a->offset;
    a->offset += aligned;
    return ptr;
}

void arena_reset(arena_t *a) {
    a->offset = 0;
}

void arena_destroy(arena_t *a) {
    if (a) {
        free(a->base);
        free(a);
    }
}

/* ---- Result cache (hash table, chained) -------------------------------- */

result_cache_t *cache_create(void) {
    result_cache_t *c = (result_cache_t *)calloc(1, sizeof(result_cache_t));
    if (!c) abort();
    pthread_mutex_init(&c->lock, NULL);
    c->hits = 0;
    c->misses = 0;
    return c;
}

void cache_destroy(result_cache_t *c) {
    if (!c) return;
    for (int i = 0; i < CACHE_BUCKETS; i++) {
        cache_entry_t *e = c->buckets[i];
        while (e) {
            cache_entry_t *next = e->next;
            free(e);
            e = next;
        }
    }
    pthread_mutex_destroy(&c->lock);
    free(c);
}

int cache_lookup(result_cache_t *c, unsigned long long hash, test_result_t *out) {
    pthread_mutex_lock(&c->lock);
    unsigned int idx = (unsigned int)(hash % CACHE_BUCKETS);
    cache_entry_t *e = c->buckets[idx];
    while (e) {
        if (e->occupied && e->config_hash == hash) {
            *out = e->result;
            c->hits++;
            pthread_mutex_unlock(&c->lock);
            return 1;
        }
        e = e->next;
    }
    c->misses++;
    pthread_mutex_unlock(&c->lock);
    return 0;
}

void cache_insert(result_cache_t *c, unsigned long long hash, const test_result_t *r) {
    pthread_mutex_lock(&c->lock);
    unsigned int idx = (unsigned int)(hash % CACHE_BUCKETS);
    cache_entry_t *e = (cache_entry_t *)malloc(sizeof(cache_entry_t));
    if (!e) { pthread_mutex_unlock(&c->lock); return; }
    e->config_hash = hash;
    e->result = *r;
    e->occupied = 1;
    e->next = c->buckets[idx];
    c->buckets[idx] = e;
    pthread_mutex_unlock(&c->lock);
}
ALLOC_EOF

###############################################################################
# 3. Optimized test_runner.c with caching + string optimization
###############################################################################
cat > /app/src/test_runner.c << 'RUNNER_EOF'
/*
 * test_runner.c - Individual test execution engine.
 * OPTIMIZED: hash-table caching, thread-local assertion buffers (no heap string copies).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include "harness.h"
#include "test_data.h"

/*
 * Thread-local assertion message buffer (no heap-copy, no heap alloc).
 */
static _Thread_local char tls_assert_buf[4096];

void format_assert_msg(char *buf, size_t bufsz, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, bufsz, fmt, ap);
    va_end(ap);
}

/*
 * Fill an array with pseudo-random data based on a seed.
 */
static void fill_array(int *arr, int size, int seed) {
    unsigned int s = (unsigned int)seed;
    for (int i = 0; i < size; i++) {
        s = s * 1103515245u + 12345u;
        arr[i] = (int)(s >> 16) & 0x7FFF;
    }
}

/*
 * Compute FNV-1a checksum of an int array.
 */
static unsigned int compute_checksum(const int *arr, int size) {
    unsigned int h = 2166136261u;
    for (int i = 0; i < size; i++) {
        h ^= (unsigned int)arr[i];
        h *= 16777619u;
    }
    return h;
}

static int cmp_asc(const void *a, const void *b) {
    int ia = *(const int *)a;
    int ib = *(const int *)b;
    return (ia > ib) - (ia < ib);
}

static int cmp_desc(const void *a, const void *b) {
    int ia = *(const int *)a;
    int ib = *(const int *)b;
    return (ib > ia) - (ib < ia);
}

/*
 * Execute a data processing operation.
 */
static unsigned int execute_operation(int *arr, int size, int operation) {
    switch (operation) {
    case OP_SORT_ASC:
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        break;
    case OP_SORT_DESC:
        qsort(arr, (size_t)size, sizeof(int), cmp_desc);
        break;
    case OP_REVERSE:
        for (int i = 0, j = size - 1; i < j; i++, j--) {
            int tmp = arr[i]; arr[i] = arr[j]; arr[j] = tmp;
        }
        break;
    case OP_SUM: {
        int s = 0;
        for (int i = 0; i < size; i++) s += arr[i];
        arr[0] = s;
        break;
    }
    case OP_PREFIX_SUM:
        for (int i = 1; i < size; i++) arr[i] += arr[i - 1];
        break;
    case OP_MAX: {
        int m = arr[0];
        for (int i = 1; i < size; i++) if (arr[i] > m) m = arr[i];
        arr[0] = m;
        break;
    }
    case OP_MIN: {
        int m = arr[0];
        for (int i = 1; i < size; i++) if (arr[i] < m) m = arr[i];
        arr[0] = m;
        break;
    }
    case OP_COUNT_EVEN: {
        int c = 0;
        for (int i = 0; i < size; i++) if (arr[i] % 2 == 0) c++;
        arr[0] = c;
        break;
    }
    case OP_COUNT_ODD: {
        int c = 0;
        for (int i = 0; i < size; i++) if (arr[i] % 2 != 0) c++;
        arr[0] = c;
        break;
    }
    case OP_DOT_PRODUCT: {
        int half = size / 2;
        long long dot = 0;
        for (int i = 0; i < half; i++) dot += (long long)arr[i] * arr[i + half];
        arr[0] = (int)(dot & 0x7FFFFFFF);
        break;
    }
    case OP_ROTATE_LEFT:
        if (size > 0) {
            int first = arr[0];
            for (int i = 0; i < size - 1; i++) arr[i] = arr[i + 1];
            arr[size - 1] = first;
        }
        break;
    case OP_ROTATE_RIGHT:
        if (size > 0) {
            int last = arr[size - 1];
            for (int i = size - 1; i > 0; i--) arr[i] = arr[i - 1];
            arr[0] = last;
        }
        break;
    case OP_BINARY_SEARCH: {
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        int target = arr[size / 2];
        int lo = 0, hi = size - 1, found = 0;
        while (lo <= hi) {
            int mid = lo + (hi - lo) / 2;
            if (arr[mid] == target) { found = 1; break; }
            else if (arr[mid] < target) lo = mid + 1;
            else hi = mid - 1;
        }
        arr[0] = found;
        break;
    }
    case OP_MERGE_SORTED: {
        int half = size / 2;
        qsort(arr, (size_t)half, sizeof(int), cmp_asc);
        qsort(arr + half, (size_t)(size - half), sizeof(int), cmp_asc);
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        break;
    }
    case OP_DEDUPLICATE: {
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        int w = 1;
        for (int i = 1; i < size; i++) {
            if (arr[i] != arr[w - 1]) arr[w++] = arr[i];
        }
        for (int i = w; i < size; i++) arr[i] = 0;
        break;
    }
    case OP_HISTOGRAM: {
        int hist[256];
        memset(hist, 0, sizeof(hist));
        for (int i = 0; i < size; i++) hist[arr[i] & 0xFF]++;
        int n = size < 256 ? size : 256;
        for (int i = 0; i < n; i++) arr[i] = hist[i];
        break;
    }
    default:
        break;
    }
    return compute_checksum(arr, size);
}

/*
 * Compute a deterministic hash of the test configuration for caching.
 * FNV-1a over (operation, array_size, seed, expected_checksum).
 */
static unsigned long long config_hash(int operation, int array_size,
                                       int seed, unsigned int expected_checksum) {
    unsigned long long h = 14695981039346656037ULL;
    unsigned char buf[16];
    memcpy(buf + 0, &operation, 4);
    memcpy(buf + 4, &array_size, 4);
    memcpy(buf + 8, &seed, 4);
    memcpy(buf + 12, &expected_checksum, 4);
    for (int i = 0; i < 16; i++) {
        h ^= buf[i];
        h *= 1099511628211ULL;
    }
    return h;
}

/*
 * Run a single test case. OPTIMIZED: arena allocation, caching, no heap-copy.
 */
test_result_t run_single_test(int test_id, int operation, int array_size,
                               int seed, unsigned int expected_checksum,
                               arena_t *arena, result_cache_t *cache) {
    test_result_t result;
    result.test_id = test_id;
    result.message[0] = '\0';

    /* Check cache first */
    unsigned long long chash = config_hash(operation, array_size, seed, expected_checksum);
    if (cache) {
        test_result_t cached;
        if (cache_lookup(cache, chash, &cached)) {
            /* Cache hit: reuse result, update test_id */
            cached.test_id = test_id;
            return cached;
        }
    }

    /* Arena allocation for array */
    arena_reset(arena);
    int *arr = (int *)arena_alloc(arena, (size_t)array_size * sizeof(int));
    if (!arr) {
        result.status = TEST_FAIL;
        format_assert_msg(result.message, sizeof(result.message),
                          "test_%03d: arena OOM", test_id);
        return result;
    }

    fill_array(arr, array_size, seed);
    unsigned int actual = execute_operation(arr, array_size, operation);

    if (actual == expected_checksum) {
        result.status = TEST_PASS;
        /* Lazy formatting: only use TLS buffer, write into result.message */
        format_assert_msg(tls_assert_buf, sizeof(tls_assert_buf),
                          "test_%03d PASSED: checksum 0x%08X", test_id, actual);
        format_assert_msg(result.message, sizeof(result.message),
                          "%s", tls_assert_buf);
    } else {
        result.status = TEST_FAIL;
        format_assert_msg(tls_assert_buf, sizeof(tls_assert_buf),
                          "test_%03d FAILED: expected 0x%08X, got 0x%08X",
                          test_id, expected_checksum, actual);
        format_assert_msg(result.message, sizeof(result.message),
                          "%s", tls_assert_buf);
    }

    /* Insert into cache */
    if (cache) {
        cache_insert(cache, chash, &result);
    }

    /* No free needed: arena_reset at next test handles it */
    return result;
}
RUNNER_EOF

###############################################################################
# 4. Optimized test_harness.c with pthread parallelism
###############################################################################
cat > /app/src/test_harness.c << 'HARNESS_EOF'
/*
 * test_harness.c - Main entry point with parallel test group execution.
 * OPTIMIZED: pthread-based worker pool, per-worker arena, group scheduling.
 */

#define _POSIX_C_SOURCE 199309L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include "harness.h"
#include "test_data.h"

/* ---- Globals for worker pool ------------------------------------------- */

/* Per-group test list */
typedef struct {
    int start_idx;  /* index into sorted_cfgs */
    int count;      /* number of tests in this group */
} group_info_t;

static group_info_t groups[NUM_GROUPS];
static test_result_t all_results[NUM_TESTS];
static test_config_t sorted_cfgs[NUM_TESTS];

/* Work queue */
static int next_group;
static pthread_mutex_t queue_mutex = PTHREAD_MUTEX_INITIALIZER;

/* Shared cache */
static result_cache_t *shared_cache;

/* ---- Peak memory tracking ---------------------------------------------- */

static double get_peak_memory_mb(void) {
    FILE *f = fopen("/proc/self/status", "r");
    if (!f) return 0.0;
    char line[256];
    long vm_peak = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "VmHWM:", 6) == 0) {
            sscanf(line + 6, "%ld", &vm_peak);
            break;
        }
    }
    fclose(f);
    return (double)vm_peak / 1024.0;
}

/* ---- Write results.json ------------------------------------------------ */

static void write_results(const harness_results_t *r) {
    FILE *f = fopen("/app/build/results.json", "w");
    if (!f) {
        fprintf(stderr, "Cannot open /app/build/results.json for writing\n");
        return;
    }
    fprintf(f, "{\n");
    fprintf(f, "  \"total\": %d,\n", r->total);
    fprintf(f, "  \"passed\": %d,\n", r->passed);
    fprintf(f, "  \"failed\": %d,\n", r->failed);
    fprintf(f, "  \"skipped\": %d,\n", r->skipped);
    fprintf(f, "  \"time_seconds\": %.1f,\n", r->time_seconds);
    fprintf(f, "  \"peak_memory_mb\": %.1f,\n", r->peak_memory_mb);
    fprintf(f, "  \"cache_hits\": %d,\n", r->cache_hits);
    fprintf(f, "  \"cache_misses\": %d,\n", r->cache_misses);
    fprintf(f, "  \"groups_parallel\": %d,\n", r->groups_parallel);
    fprintf(f, "  \"workers_used\": %d\n", r->workers_used);
    fprintf(f, "}\n");
    fclose(f);
}

/* ---- Worker thread function -------------------------------------------- */

static void *worker_func(void *arg) {
    (void)arg;
    /* Per-worker arena: 1 MB (largest array = 5000 * 4 = 20KB) */
    arena_t *arena = arena_create(1024 * 1024);

    for (;;) {
        int gid;
        pthread_mutex_lock(&queue_mutex);
        gid = next_group++;
        pthread_mutex_unlock(&queue_mutex);

        if (gid >= NUM_GROUPS) break;

        /* Run all tests in this group sequentially */
        int base = groups[gid].start_idx;
        int cnt = groups[gid].count;
        for (int j = 0; j < cnt; j++) {
            int idx = base + j;
            const test_config_t *tc = &sorted_cfgs[idx];
            all_results[idx] = run_single_test(
                tc->test_id, tc->operation, tc->array_size,
                tc->seed, tc->expected_checksum, arena, shared_cache);
        }
    }

    arena_destroy(arena);
    return NULL;
}

/* ---- Main -------------------------------------------------------------- */

int main(void) {
    struct timespec start_ts, end_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);

    /* Parse HARNESS_WORKERS */
    int num_workers = 4;
    const char *wenv = getenv("HARNESS_WORKERS");
    if (wenv) {
        int w = atoi(wenv);
        if (w >= 1) num_workers = w;
    }

    /* Build group info.
     * test_configs has group_id per test. We sort tests contiguously by group.
     */

    /* Count per group */
    int gcounts[NUM_GROUPS];
    memset(gcounts, 0, sizeof(gcounts));
    for (int i = 0; i < NUM_TESTS; i++) {
        int g = test_configs[i].group_id - 1;
        gcounts[g]++;
    }

    /* Compute group offsets */
    int goffsets[NUM_GROUPS];
    goffsets[0] = 0;
    for (int g = 1; g < NUM_GROUPS; g++) {
        goffsets[g] = goffsets[g - 1] + gcounts[g - 1];
    }
    for (int g = 0; g < NUM_GROUPS; g++) {
        groups[g].start_idx = goffsets[g];
        groups[g].count = gcounts[g];
    }

    /* Scatter tests into sorted_cfgs grouped contiguously */
    int gpos[NUM_GROUPS];
    memcpy(gpos, goffsets, sizeof(goffsets));
    for (int i = 0; i < NUM_TESTS; i++) {
        int g = test_configs[i].group_id - 1;
        sorted_cfgs[gpos[g]++] = test_configs[i];
    }

    /* Create cache */
    shared_cache = cache_create();

    /* Reset work queue */
    next_group = 0;

    if (num_workers == 1) {
        /* Sequential mode: single-threaded */
        arena_t *arena = arena_create(1024 * 1024);
        for (int g = 0; g < NUM_GROUPS; g++) {
            int base = groups[g].start_idx;
            int cnt = groups[g].count;
            for (int j = 0; j < cnt; j++) {
                int idx = base + j;
                const test_config_t *tc = &sorted_cfgs[idx];
                all_results[idx] = run_single_test(
                    tc->test_id, tc->operation, tc->array_size,
                    tc->seed, tc->expected_checksum, arena, shared_cache);
            }
        }
        arena_destroy(arena);
    } else {
        /* Parallel mode */
        /* Cap workers to number of groups */
        if (num_workers > NUM_GROUPS) num_workers = NUM_GROUPS;

        pthread_t *threads = (pthread_t *)malloc((size_t)num_workers * sizeof(pthread_t));
        if (!threads) abort();

        for (int i = 0; i < num_workers; i++) {
            pthread_create(&threads[i], NULL, worker_func, NULL);
        }
        for (int i = 0; i < num_workers; i++) {
            pthread_join(threads[i], NULL);
        }
        free(threads);
    }

    /* Count results */
    harness_results_t results;
    memset(&results, 0, sizeof(results));
    results.total = NUM_TESTS;
    results.workers_used = num_workers;
    results.groups_parallel = NUM_GROUPS;
    results.cache_hits = shared_cache->hits;
    results.cache_misses = shared_cache->misses;

    for (int i = 0; i < NUM_TESTS; i++) {
        switch (all_results[i].status) {
        case TEST_PASS: results.passed++; break;
        case TEST_FAIL: results.failed++; break;
        case TEST_SKIP: results.skipped++; break;
        }
    }

    cache_destroy(shared_cache);

    clock_gettime(CLOCK_MONOTONIC, &end_ts);
    double elapsed = (double)(end_ts.tv_sec - start_ts.tv_sec) +
                     (double)(end_ts.tv_nsec - start_ts.tv_nsec) / 1e9;
    results.time_seconds = elapsed;
    results.peak_memory_mb = get_peak_memory_mb();

    write_results(&results);

    printf("Harness complete: %d/%d passed in %.1fs (%.1f MB peak)\n",
           results.passed, results.total, results.time_seconds,
           results.peak_memory_mb);

    return (results.failed > 0) ? 1 : 0;
}
HARNESS_EOF

###############################################################################
# 5. Optimized Makefile (with -Werror -pthread)
###############################################################################
cat > /app/Makefile << 'MAKE_EOF'
CC = gcc
CFLAGS = -Wall -Wextra -Werror -std=c11 -pthread -O2
LDFLAGS = -lm -pthread
INCLUDES = -I/app/include
SRCDIR = /app/src
BUILDDIR = /app/build

SOURCES = $(SRCDIR)/test_harness.c $(SRCDIR)/test_runner.c $(SRCDIR)/test_alloc.c
OBJECTS = $(BUILDDIR)/test_harness.o $(BUILDDIR)/test_runner.o $(BUILDDIR)/test_alloc.o
TARGET = $(BUILDDIR)/test_harness

.PHONY: all clean

all: $(TARGET)

$(TARGET): $(OBJECTS)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS)

$(BUILDDIR)/test_harness.o: $(SRCDIR)/test_harness.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

$(BUILDDIR)/test_runner.o: $(SRCDIR)/test_runner.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

$(BUILDDIR)/test_alloc.o: $(SRCDIR)/test_alloc.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

clean:
	rm -rf $(BUILDDIR)
MAKE_EOF

echo "=== Building optimized version ==="
make -C /app clean all

echo "=== Running optimized harness ==="
/app/build/test_harness

echo "=== Running benchmark validation ==="
bash /app/benchmark.sh

echo "=== Solution complete ==="
