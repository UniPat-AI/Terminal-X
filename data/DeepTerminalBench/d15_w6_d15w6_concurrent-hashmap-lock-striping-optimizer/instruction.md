# Concurrent Hash Map Lock Striping Optimizer

Here's a thread-safe hash map in Python, used as a shared cache in a multi-threaded server. It handles gets, puts, deletes, TTL expiration, LRU eviction — all the basics. And it does so correctly. The problem is performance: with 8 threads hammering it, the system is nowhere near its throughput and latency targets because of 8 planted bottlenecks.

## The Codebase

Six modules under `/app/`:

* `hash_map.py` — Core hash map. Chaining for collision resolution, TTL support per entry.
* `cache_policy.py` — LRU eviction using a doubly-linked list.
* `server.py` — Multi-threaded cache server: 8 threads, 80/20 read/write split, 50,000 operations total.
* `stats.py` — Hit/miss rate tracking and latency statistics.
* `rehash.py` — Dynamic resizing when load factor exceeds threshold.
* `benchmark.py` — Performance measurement harness. **Do not touch this file.**

## What's Wrong

1. **One lock to rule them all** in `hash_map.py` — a single `threading.Lock` for every get, put, and delete. Eight threads all serialize through it, even when they're accessing completely different buckets.

2. **Global LRU lock** in `cache_policy.py` — every read updates the LRU list under one global lock. With 80% reads, most operations serialize through this bottleneck even for different keys.

3. **Stop-the-world rehash** in `hash_map.py`/`rehash.py` — when the table grows, an exclusive lock blocks everything while all entries are copied to the new table.

4. **No read-write separation** in `hash_map.py` — reads and writes both take the same exclusive lock. Concurrent reads that don't mutate anything still block each other.

5. **Busy-wait during rehash** in `rehash.py` — threads waiting for rehash poll with `time.sleep(0.01)`, wasting 10ms per cycle.

6. **Global stats lock** in `stats.py` — all 8 threads record through one lock, and percentile computation sorts the entire list every time: O(n log n).

7. **Linear expired entry scan** in `hash_map.py` — every `get()` scans all buckets looking for expired entries. O(n) under the global lock.

8. **No batch operations** in `hash_map.py` — `batch_get()` and `batch_put()` just call the single-item methods in a loop, acquiring and releasing the lock each time.

## SLO Targets

| Metric | Target | Baseline |
|--------|--------|----------|
| Throughput | 50,000 ops in < 4.0s | ~15s |
| P99 latency | < 500ms | ~2000ms |
| Lock contention | < 10% of runtime | ~40% |
| Worker utilization | > 75% active | ~35% |
| Cache hit rate | > 30% | ~5% |
| Stats overhead | < 5ms per call | ~50ms |

## Running It

```bash
python3 /app/benchmark.py --threads 8 --ops 50000 --keys 5000 --read-ratio 0.8 --output /app/output/
```

## Deliverables

1. Thread safety and data integrity preserved — no lost updates, no races
2. `/app/output/benchmark_results.json` with all performance metrics
3. `/app/output/optimization_report.md` explaining each fix
4. All SLOs must pass

## Constraints

- Only `threading` — no `multiprocessing`, no `asyncio`
- Keep the public API (class names, signatures)
- `benchmark.py` is read-only
- Thread safety is non-negotiable, no data races or lost updates
- All cache operations (get, put, delete) must remain atomic per key
