"""
hash_map.py -- Thread-safe hash map with chaining collision resolution.

Used as the core shared cache in a multi-threaded server.

BOTTLENECK: Single global threading.Lock for ALL operations (get, put, delete).
All threads contend on one lock regardless of which bucket they access.
"""
import threading
import time
from typing import Any, Optional, List, Tuple


class Entry:
    """Single entry in the hash map chain."""

    def __init__(self, key: str, value: Any, ttl: float = 0.0):
        self.key = key
        self.value = value
        self.created_at = time.monotonic()
        self.ttl = ttl  # 0 means no expiration
        self.access_count = 0

    def is_expired(self) -> bool:
        if self.ttl <= 0:
            return False
        return (time.monotonic() - self.created_at) > self.ttl


class ConcurrentHashMap:
    """Thread-safe hash map with chaining collision resolution.

    BOTTLENECK: Uses a single global Lock for ALL operations.
    With 8+ threads, this serializes all cache access.
    """

    def __init__(self, initial_capacity: int = 256, load_factor: float = 0.75):
        self._capacity = initial_capacity
        self._load_factor = load_factor
        self._size = 0
        self._buckets: List[List[Entry]] = [[] for _ in range(self._capacity)]

        # BOTTLENECK #1: Single global lock for ALL operations
        self._lock = threading.Lock()

        self._rehash_count = 0
        self._is_rehashing = False

    def _hash(self, key: str) -> int:
        """Compute bucket index for key."""
        h = hash(key)
        return h % self._capacity

    def get(self, key: str) -> Optional[Any]:
        """Get value by key. Returns None if not found.

        BOTTLENECK: Acquires global lock even for reads.
        Also performs linear scan of ALL buckets for expired entries.
        """
        with self._lock:
            # BOTTLENECK #7: Linear scan for expired entries on EVERY get
            self._scan_expired_entries()

            # BOTTLENECK #5: Busy-wait if rehashing
            while self._is_rehashing:
                self._lock.release()
                time.sleep(0.01)  # busy-wait
                self._lock.acquire()

            idx = self._hash(key)
            chain = self._buckets[idx]
            for entry in chain:
                if entry.key == key:
                    if entry.is_expired():
                        chain.remove(entry)
                        self._size -= 1
                        return None
                    entry.access_count += 1
                    return entry.value
            return None

    def put(self, key: str, value: Any, ttl: float = 0.0) -> bool:
        """Insert or update a key-value pair.

        BOTTLENECK: Acquires global lock, blocking all reads and other writes.
        """
        with self._lock:
            # BOTTLENECK #5: Busy-wait if rehashing
            while self._is_rehashing:
                self._lock.release()
                time.sleep(0.01)
                self._lock.acquire()

            idx = self._hash(key)
            chain = self._buckets[idx]
            for entry in chain:
                if entry.key == key:
                    entry.value = value
                    entry.ttl = ttl
                    entry.created_at = time.monotonic()
                    entry.access_count += 1
                    return False  # updated existing

            new_entry = Entry(key, value, ttl)
            chain.append(new_entry)
            self._size += 1

            # Check if rehash needed
            if self._size > self._capacity * self._load_factor:
                self._rehash()

            return True  # new entry

    def delete(self, key: str) -> bool:
        """Delete a key. Returns True if key existed.

        BOTTLENECK: Acquires same global lock as get/put.
        """
        with self._lock:
            idx = self._hash(key)
            chain = self._buckets[idx]
            for i, entry in enumerate(chain):
                if entry.key == key:
                    chain.pop(i)
                    self._size -= 1
                    return True
            return False

    def contains(self, key: str) -> bool:
        """Check if key exists."""
        with self._lock:
            idx = self._hash(key)
            chain = self._buckets[idx]
            for entry in chain:
                if entry.key == key and not entry.is_expired():
                    return True
            return False

    def size(self) -> int:
        """Return number of entries."""
        with self._lock:
            return self._size

    def keys(self) -> List[str]:
        """Return all non-expired keys."""
        with self._lock:
            result = []
            for chain in self._buckets:
                for entry in chain:
                    if not entry.is_expired():
                        result.append(entry.key)
            return result

    def _scan_expired_entries(self):
        """BOTTLENECK #7: Scan ALL buckets for expired entries on every get().
        This is O(n) and holds the global lock the entire time.
        """
        expired = []
        for chain in self._buckets:
            for entry in chain:
                if entry.is_expired():
                    expired.append((chain, entry))
        for chain, entry in expired:
            chain.remove(entry)
            self._size -= 1

    def _rehash(self):
        """BOTTLENECK #3: Stop-the-world rehash.
        Doubles capacity and copies ALL entries while holding the global lock.
        Blocks all get/put/delete operations during rehash.
        """
        self._is_rehashing = True
        old_buckets = self._buckets
        self._capacity *= 2
        self._buckets = [[] for _ in range(self._capacity)]
        self._size = 0

        for chain in old_buckets:
            for entry in chain:
                if not entry.is_expired():
                    idx = self._hash(entry.key)
                    self._buckets[idx].append(entry)
                    self._size += 1

        self._rehash_count += 1
        self._is_rehashing = False

    def get_stats(self) -> dict:
        """Return map statistics."""
        with self._lock:
            total_chain_len = sum(len(chain) for chain in self._buckets)
            non_empty = sum(1 for chain in self._buckets if chain)
            return {
                "size": self._size,
                "capacity": self._capacity,
                "load_factor": self._size / self._capacity if self._capacity > 0 else 0,
                "rehash_count": self._rehash_count,
                "avg_chain_length": total_chain_len / non_empty if non_empty > 0 else 0,
                "non_empty_buckets": non_empty,
            }

    def batch_get(self, keys: List[str]) -> dict:
        """Get multiple keys. BOTTLENECK #8: Each key is a separate lock acquire.
        No batching — calls self.get() individually.
        """
        results = {}
        for key in keys:
            results[key] = self.get(key)
        return results

    def batch_put(self, items: List[Tuple[str, Any, float]]) -> int:
        """Put multiple items. BOTTLENECK #8: Each item is a separate lock acquire.
        No batching — calls self.put() individually.
        """
        new_count = 0
        for key, value, ttl in items:
            if self.put(key, value, ttl):
                new_count += 1
        return new_count
