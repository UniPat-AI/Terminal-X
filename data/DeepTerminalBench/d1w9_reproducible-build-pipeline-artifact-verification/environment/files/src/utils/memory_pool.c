#include "utils/pool.h"
#include <stdlib.h>
#include <string.h>

MemoryPool *pool_create(size_t capacity) {
    MemoryPool *pool = malloc(sizeof(MemoryPool));
    if (!pool) return NULL;
    pool->memory = malloc(capacity);
    if (!pool->memory) {
        free(pool);
        return NULL;
    }
    pool->capacity = capacity;
    pool->used = 0;
    return pool;
}

void *pool_alloc(MemoryPool *pool, size_t size) {
    if (!pool || pool->used + size > pool->capacity) {
        return NULL;
    }
    void *ptr = (char *)pool->memory + pool->used;
    pool->used += size;
    return ptr;
}

void pool_reset(MemoryPool *pool) {
    if (pool) {
        pool->used = 0;
    }
}

void pool_destroy(MemoryPool *pool) {
    if (pool) {
        free(pool->memory);
        free(pool);
    }
}
