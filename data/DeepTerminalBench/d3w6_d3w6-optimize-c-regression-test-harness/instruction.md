You have a C project at `/app/` containing a regression test harness for a data-processing library. The harness currently takes ~180 seconds to execute 500 test cases and peaks at 512 MB of memory. Your task is to optimize the test harness code to reduce execution time and memory footprint while maintaining full test correctness.

**Project structure:**
- `/app/src/test_harness.c` — main entry point, test registration, result reporting
- `/app/src/test_runner.c` — individual test execution engine
- `/app/src/test_alloc.c` — memory allocation helpers used by tests
- `/app/include/harness.h` — shared header with structs and prototypes
- `/app/benchmark.sh` — validation script (runs the harness, checks time + memory + correctness)
- `/app/Makefile` — builds via `make -C /app clean all`

**Current performance problems (you must diagnose and fix):**
1. Every test case calls `malloc`/`free` independently during setup and teardown, causing thousands of small allocations per run.
2. Test assertion messages are constructed via repeated `sprintf` + `strdup`, creating excessive heap-allocated strings that are never freed until program exit.
3. All 500 tests run sequentially in a single thread, even though many test groups are independent of each other.
4. Some tests produce identical inputs and expected outputs but are re-executed every time (no caching of results for duplicate configurations).

**Performance targets (enforced by `/app/benchmark.sh`):**
- Total execution time: < 15 seconds
- Peak memory (RSS): < 64 MB
- All 500 test cases must still pass (exit code 0 from benchmark.sh)

**Test group model** (`/app/tests/groups.json`):
- Format: `{"group_name": ["test_001", "test_002", ...], ...}`
- Tests within the same group must run sequentially (shared state)
- Tests in different groups are independent and may run concurrently
- If groups.json is missing, each test is its own group (all independent)

**What you must deliver:**
Modify the source files under `/app/src/` and `/app/include/` to achieve the performance targets. You may add new source files under `/app/src/` and new headers under `/app/include/`, but `/app/Makefile` must still build the project via `make -C /app clean all` (you may modify the Makefile to include new source files).

**Required optimization strategies:**

1. **Arena Allocator**: Replace per-test `malloc`/`free` with an arena (region-based) allocator in `test_alloc.c`:
   - `arena_create(size_t capacity)` — allocates a single contiguous block
   - `arena_alloc(arena_t *a, size_t size)` — bump-pointer allocation from the arena
   - `arena_reset(arena_t *a)` — resets the bump pointer to start (O(1) bulk free)
   - `arena_destroy(arena_t *a)` — frees the underlying block
   - All test setup/teardown allocations must use the arena, not direct `malloc`

2. **Test Result Caching**: In `test_runner.c`, implement a hash-table-based cache:
   - Hash each test's configuration (input parameters + expected output) using a deterministic hash function
   - On cache hit, return the stored result without re-executing the test body
   - On cache miss, execute and store the result
   - The cache must handle at least 500 entries with O(1) average lookup

3. **Parallel Test Group Execution**: In `test_harness.c`, execute independent test groups concurrently:
   - Use either `fork()` with shared-memory result collection, or `pthread_create` with proper synchronization
   - The number of parallel workers is controlled by the `HARNESS_WORKERS` environment variable (default: 4, minimum: 1)
   - Shared results must be protected by a mutex or written to per-worker result files that are merged
   - With `HARNESS_WORKERS=1`, execution must be fully sequential

4. **String Optimization**: Eliminate `strdup` in assertion hot paths:
   - Use a fixed-size thread-local buffer for assertion messages
   - Only allocate on heap for messages that exceed the buffer (overflow fallback)
   - Format messages lazily: only construct the full string if the assertion actually fails

**Output format** (`/app/build/results.json`):
```json
{
  "total": 500,
  "passed": 500,
  "failed": 0,
  "skipped": 0,
  "time_seconds": 12.4,
  "peak_memory_mb": 48.2,
  "cache_hits": 73,
  "cache_misses": 427,
  "groups_parallel": 8,
  "workers_used": 4
}
```

**Constraints:**
- Must compile cleanly with `gcc -Wall -Wextra -Werror -std=c11 -pthread`
- Must not use external libraries beyond POSIX and the C standard library
- Must not introduce data races (verifiable via `gcc -fsanitize=thread`)
- Arena allocator functions must be defined in `test_alloc.c` with prototypes in `harness.h`
- The executable is `/app/build/test_harness`

**Validation:** Run `bash /app/benchmark.sh` — exits 0 on success, 1 on failure.
