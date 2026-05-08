#ifndef UTILS_POOL_H
#define UTILS_POOL_H

#include <stddef.h>

typedef struct {
    void *memory;
    size_t capacity;
    size_t used;
} MemoryPool;

MemoryPool *pool_create(size_t capacity);
void *pool_alloc(MemoryPool *pool, size_t size);
void pool_reset(MemoryPool *pool);
void pool_destroy(MemoryPool *pool);

#endif /* UTILS_POOL_H */
