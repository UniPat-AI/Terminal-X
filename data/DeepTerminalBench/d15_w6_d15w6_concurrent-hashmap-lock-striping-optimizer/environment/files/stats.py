"""
stats.py -- Performance statistics collector for the cache server.

Collects hit/miss rates, operation latencies, and per-worker metrics.

BOTTLENECK #6: Global counter lock, O(n) aggregation for percentiles.
All worker threads contend on a single lock for every stat recording.
"""
import threading
import time
from typing import Dict, List, Optional


class StatsCollector:
    """Performance statistics collector.

    BOTTLENECK #6: Single global Lock for all stat recording.
    Every operation records stats under this lock, serializing all 8 threads.
    Percentile computation sorts the entire list each time: O(n log n).
    """

    def __init__(self):
        # BOTTLENECK: Single global lock for ALL stats operations
        self._lock = threading.Lock()

        self._read_latencies: List[float] = []
        self._write_latencies: List[float] = []
        self._total_reads = 0
        self._total_writes = 0
        self._total_hits = 0
        self._total_misses = 0
        self._start_time: Optional[float] = None

        # Per-worker operation counts (but still under global lock)
        self._worker_ops: Dict[int, int] = {}

    def start(self):
        """Start the stats collection timer."""
        with self._lock:
            self._start_time = time.monotonic()

    def record_operation(self, op_type: str, latency_ms: float, worker_id: int):
        """Record a single operation.

        BOTTLENECK: Acquires global lock for EVERY operation.
        With 50000 operations across 8 threads, this creates massive contention.
        """
        with self._lock:
            if op_type == "read":
                self._read_latencies.append(latency_ms)
                self._total_reads += 1
            else:
                self._write_latencies.append(latency_ms)
                self._total_writes += 1

            self._worker_ops[worker_id] = self._worker_ops.get(worker_id, 0) + 1

    def record_hit(self):
        """Record a cache hit."""
        with self._lock:
            self._total_hits += 1

    def record_miss(self):
        """Record a cache miss."""
        with self._lock:
            self._total_misses += 1

    def get_read_percentiles(self) -> Dict[str, float]:
        """Compute read latency percentiles.

        BOTTLENECK: Sorts entire list every call — O(n log n).
        """
        with self._lock:
            if not self._read_latencies:
                return {"p50": 0, "p95": 0, "p99": 0}
            # BOTTLENECK: Full sort every time
            sorted_lats = sorted(self._read_latencies)
            n = len(sorted_lats)
            return {
                "p50": sorted_lats[int(n * 0.50)],
                "p95": sorted_lats[int(n * 0.95)],
                "p99": sorted_lats[min(int(n * 0.99), n - 1)],
            }

    def get_write_percentiles(self) -> Dict[str, float]:
        """Compute write latency percentiles.

        BOTTLENECK: Sorts entire list every call — O(n log n).
        """
        with self._lock:
            if not self._write_latencies:
                return {"p50": 0, "p95": 0, "p99": 0}
            sorted_lats = sorted(self._write_latencies)
            n = len(sorted_lats)
            return {
                "p50": sorted_lats[int(n * 0.50)],
                "p95": sorted_lats[int(n * 0.95)],
                "p99": sorted_lats[min(int(n * 0.99), n - 1)],
            }

    def get_throughput(self) -> float:
        """Compute operations per second."""
        with self._lock:
            if self._start_time is None:
                return 0.0
            elapsed = time.monotonic() - self._start_time
            total = self._total_reads + self._total_writes
            return total / elapsed if elapsed > 0 else 0.0

    def get_hit_rate(self) -> float:
        """Compute cache hit rate."""
        with self._lock:
            total = self._total_hits + self._total_misses
            return self._total_hits / total if total > 0 else 0.0

    def get_worker_distribution(self) -> Dict[int, int]:
        """Get per-worker operation counts."""
        with self._lock:
            return dict(self._worker_ops)

    def get_summary(self) -> dict:
        """Get complete stats summary.

        BOTTLENECK: Acquires lock and sorts all latency lists.
        """
        read_pct = self.get_read_percentiles()
        write_pct = self.get_write_percentiles()
        return {
            "total_reads": self._total_reads,
            "total_writes": self._total_writes,
            "throughput": round(self.get_throughput(), 1),
            "hit_rate": round(self.get_hit_rate(), 4),
            "read_latency_p99": round(read_pct.get("p99", 0), 3),
            "write_latency_p99": round(write_pct.get("p99", 0), 3),
            "worker_distribution": self.get_worker_distribution(),
        }

    def measure_overhead(self) -> float:
        """Measure the overhead of percentile computation in ms."""
        start = time.monotonic()
        self.get_read_percentiles()
        self.get_write_percentiles()
        end = time.monotonic()
        return (end - start) * 1000
