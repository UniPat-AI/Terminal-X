"""
rehash.py -- Dynamic resizing manager for the concurrent hash map.

Handles capacity growth when load factor exceeds threshold.

BOTTLENECK #3: Stop-the-world rehash blocks ALL operations.
When rehash triggers, all get/put/delete must wait until
complete table copy finishes.
"""
import threading
import time
from typing import List, Optional


class RehashManager:
    """Manages rehashing/resizing of the hash map.

    BOTTLENECK #3: Stop-the-world rehash.
    Acquires exclusive lock, copies ALL entries to new table,
    blocking all concurrent operations for the entire duration.
    """

    def __init__(self):
        self._rehash_count = 0
        self._total_rehash_time = 0.0
        self._lock = threading.Lock()
        self._is_rehashing = False
        self._rehash_log: List[dict] = []

    def is_rehashing(self) -> bool:
        """Check if rehash is in progress."""
        with self._lock:
            return self._is_rehashing

    def begin_rehash(self):
        """Signal that rehash is starting.

        BOTTLENECK: Sets flag that causes all other threads to busy-wait.
        """
        with self._lock:
            self._is_rehashing = True

    def end_rehash(self, old_capacity: int, new_capacity: int, duration: float):
        """Signal that rehash is complete."""
        with self._lock:
            self._is_rehashing = False
            self._rehash_count += 1
            self._total_rehash_time += duration
            self._rehash_log.append({
                "old_capacity": old_capacity,
                "new_capacity": new_capacity,
                "duration_ms": round(duration * 1000, 2),
                "timestamp": time.monotonic(),
            })

    def wait_for_rehash(self):
        """Wait for rehash to complete.

        BOTTLENECK #5: Busy-wait with time.sleep(0.01).
        Each waiting thread wastes 10ms per sleep cycle.
        """
        while self.is_rehashing():
            time.sleep(0.01)  # BOTTLENECK: 10ms busy-wait

    def get_stats(self) -> dict:
        """Return rehash statistics."""
        with self._lock:
            return {
                "rehash_count": self._rehash_count,
                "total_rehash_time_ms": round(self._total_rehash_time * 1000, 2),
                "is_rehashing": self._is_rehashing,
                "rehash_log": list(self._rehash_log),
            }

    def should_rehash(self, current_size: int, capacity: int,
                       load_factor: float = 0.75) -> bool:
        """Check if rehash is needed based on load factor."""
        return current_size > capacity * load_factor

    def estimate_rehash_time(self, num_entries: int) -> float:
        """Estimate rehash time based on entry count.
        Linear complexity — O(n) to copy all entries.
        """
        # Rough estimate: ~0.001ms per entry
        return num_entries * 0.000001
