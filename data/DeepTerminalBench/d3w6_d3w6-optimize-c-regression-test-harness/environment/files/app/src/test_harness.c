/*
 * test_harness.c - Main entry point for the test harness.
 * BASELINE: Sequential execution, no parallelism, no caching.
 * Reads test configurations from test_data.h (generated at build time).
 * Writes results to /app/build/results.json.
 */

#define _POSIX_C_SOURCE 199309L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "harness.h"
#include "test_data.h"

/*
 * Get peak RSS in MB from /proc/self/status.
 */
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
    return (double)vm_peak / 1024.0;  /* kB to MB */
}

/*
 * Write results.json
 */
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

int main(void) {
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);

    harness_results_t results;
    memset(&results, 0, sizeof(results));
    results.total = NUM_TESTS;
    results.workers_used = 1;  /* Baseline: sequential */
    results.groups_parallel = 1;
    results.cache_hits = 0;
    results.cache_misses = NUM_TESTS;  /* No caching in baseline */

    test_result_t *all_results = (test_result_t *)harness_malloc(
        (size_t)NUM_TESTS * sizeof(test_result_t));

    /* Run all tests sequentially */
    for (int i = 0; i < NUM_TESTS; i++) {
        const test_config_t *tc = &test_configs[i];
        all_results[i] = run_single_test(tc->test_id, tc->operation,
                                          tc->array_size, tc->seed,
                                          tc->expected_checksum);
    }

    /* Count results */
    for (int i = 0; i < NUM_TESTS; i++) {
        switch (all_results[i].status) {
        case TEST_PASS: results.passed++; break;
        case TEST_FAIL: results.failed++; break;
        case TEST_SKIP: results.skipped++; break;
        }
    }

    /* Free messages */
    for (int i = 0; i < NUM_TESTS; i++) {
        free(all_results[i].message);
    }
    harness_free(all_results);

    clock_gettime(CLOCK_MONOTONIC, &end);
    double elapsed = (double)(end.tv_sec - start.tv_sec) +
                     (double)(end.tv_nsec - start.tv_nsec) / 1e9;
    results.time_seconds = elapsed;
    results.peak_memory_mb = get_peak_memory_mb();

    write_results(&results);

    printf("Harness complete: %d/%d passed in %.1fs (%.1f MB peak)\n",
           results.passed, results.total, results.time_seconds,
           results.peak_memory_mb);

    return (results.failed > 0) ? 1 : 0;
}
