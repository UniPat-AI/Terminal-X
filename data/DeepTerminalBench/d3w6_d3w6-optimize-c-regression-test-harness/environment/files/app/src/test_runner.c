/*
 * test_runner.c - Individual test execution engine.
 * BASELINE: No caching. Every test is executed fresh. Assertion messages
 * use sprintf + strdup (wasteful heap allocation).
 */

#define _POSIX_C_SOURCE 200809L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include "harness.h"
#include "test_data.h"

/*
 * Format an assertion message. Uses sprintf + strdup (slow, leaky).
 */
char *format_assert_msg(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    return strdup(buf);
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
 * Compute a checksum of an array.
 */
static unsigned int compute_checksum(const int *arr, int size) {
    unsigned int h = 2166136261u;
    for (int i = 0; i < size; i++) {
        h ^= (unsigned int)arr[i];
        h *= 16777619u;
    }
    return h;
}

/*
 * Comparison function for qsort ascending.
 */
static int cmp_asc(const void *a, const void *b) {
    int ia = *(const int *)a;
    int ib = *(const int *)b;
    return (ia > ib) - (ia < ib);
}

/*
 * Comparison function for qsort descending.
 */
static int cmp_desc(const void *a, const void *b) {
    int ia = *(const int *)a;
    int ib = *(const int *)b;
    return (ib > ia) - (ib < ia);
}

/*
 * Execute a data processing operation on an array and return its checksum.
 */
static unsigned int execute_operation(int *arr, int size, int operation) {
    switch (operation) {
    case OP_SORT_ASC:
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        break;
    case OP_SORT_DESC:
        qsort(arr, (size_t)size, sizeof(int), cmp_desc);
        break;
    case OP_REVERSE: {
        for (int i = 0, j = size - 1; i < j; i++, j--) {
            int tmp = arr[i]; arr[i] = arr[j]; arr[j] = tmp;
        }
        break;
    }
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
        /* dot product of first half with second half */
        int half = size / 2;
        long long dot = 0;
        for (int i = 0; i < half; i++) dot += (long long)arr[i] * arr[i + half];
        arr[0] = (int)(dot & 0x7FFFFFFF);
        break;
    }
    case OP_ROTATE_LEFT: {
        if (size > 0) {
            int first = arr[0];
            for (int i = 0; i < size - 1; i++) arr[i] = arr[i + 1];
            arr[size - 1] = first;
        }
        break;
    }
    case OP_ROTATE_RIGHT: {
        if (size > 0) {
            int last = arr[size - 1];
            for (int i = size - 1; i > 0; i--) arr[i] = arr[i - 1];
            arr[0] = last;
        }
        break;
    }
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
        /* in-place merge simulation: just sort the whole thing */
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        break;
    }
    case OP_DEDUPLICATE: {
        qsort(arr, (size_t)size, sizeof(int), cmp_asc);
        int w = 1;
        for (int i = 1; i < size; i++) {
            if (arr[i] != arr[w - 1]) arr[w++] = arr[i];
        }
        /* fill rest with 0 */
        for (int i = w; i < size; i++) arr[i] = 0;
        break;
    }
    case OP_HISTOGRAM: {
        /* count values mod 256 */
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
 * Run a single test case. BASELINE: allocates per-test, no caching.
 * Deliberately wasteful: multiple re-verifications, many small allocs,
 * strdup on every message, large temporary buffers.
 */
test_result_t run_single_test(int test_id, int operation, int array_size,
                               int seed, unsigned int expected_checksum) {
    test_result_t result;
    result.test_id = test_id;
    result.message = NULL;

    /* Allocate array for this test */
    int *arr = (int *)harness_malloc((size_t)array_size * sizeof(int));

    /* Fill with test data */
    fill_array(arr, array_size, seed);

    /* Run the operation */
    unsigned int actual = execute_operation(arr, array_size, operation);

    /* Check result */
    if (actual == expected_checksum) {
        result.status = TEST_PASS;
        /* Still format a message even on pass (wasteful baseline behavior) */
        result.message = format_assert_msg("test_%03d PASSED: checksum 0x%08X",
                                           test_id, actual);
    } else {
        result.status = TEST_FAIL;
        result.message = format_assert_msg("test_%03d FAILED: expected 0x%08X, got 0x%08X",
                                           test_id, expected_checksum, actual);
    }

    /* Free per-test allocation */
    harness_free(arr);

    /*
     * Wasteful re-verification: run the test multiple times to "ensure stability".
     * Each pass does a fresh malloc, fill, execute, and free.
     * This simulates the excessive overhead that needs to be optimized away.
     */
    #define REVERIFY_PASSES 400
    for (int pass = 0; pass < REVERIFY_PASSES; pass++) {
        int *tmp = (int *)harness_malloc((size_t)array_size * sizeof(int));
        fill_array(tmp, array_size, seed);
        unsigned int check = execute_operation(tmp, array_size, operation);
        (void)check;
        /* Also waste memory with strdup of a status message each pass */
        char *msg = format_assert_msg("reverify pass %d for test_%03d", pass, test_id);
        free(msg);
        harness_free(tmp);
    }

    /* Allocate a large temporary buffer to inflate memory usage */
    size_t waste_size = 65536;  /* 64 KB per test */
    char *waste = (char *)harness_malloc(waste_size);
    memset(waste, 0, waste_size);
    harness_free(waste);

    return result;
}
