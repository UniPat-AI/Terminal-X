#ifndef HARNESS_H
#define HARNESS_H

#include <stddef.h>

/*
 * Test result status
 */
typedef enum {
    TEST_PASS = 0,
    TEST_FAIL = 1,
    TEST_SKIP = 2
} test_status_t;

/*
 * Result from a single test execution
 */
typedef struct {
    int test_id;
    test_status_t status;
    char *message;  /* assertion message (heap-allocated) */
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
 * Memory allocation helpers
 */
void *harness_malloc(size_t size);
void harness_free(void *ptr);

/*
 * Test runner interface
 */
test_result_t run_single_test(int test_id, int operation, int array_size,
                               int seed, unsigned int expected_checksum);

/*
 * Assertion message helper
 */
char *format_assert_msg(const char *fmt, ...);

#endif /* HARNESS_H */
