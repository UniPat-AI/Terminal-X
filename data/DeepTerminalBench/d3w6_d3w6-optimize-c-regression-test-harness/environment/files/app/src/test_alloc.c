/*
 * test_alloc.c - Memory allocation helpers for the test harness.
 * BASELINE: Simple malloc/free wrappers with no pooling or arena.
 */

#include <stdlib.h>
#include <stdio.h>
#include "harness.h"

void *harness_malloc(size_t size) {
    void *ptr = malloc(size);
    if (!ptr) {
        fprintf(stderr, "harness_malloc: out of memory (requested %zu bytes)\n", size);
        abort();
    }
    return ptr;
}

void harness_free(void *ptr) {
    free(ptr);
}
