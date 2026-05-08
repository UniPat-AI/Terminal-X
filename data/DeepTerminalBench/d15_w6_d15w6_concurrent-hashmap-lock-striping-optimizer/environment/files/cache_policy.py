"""
cache_policy.py -- LRU eviction policy for the concurrent hash map.

Tracks access order to evict least-recently-used entries when capacity is reached.

BOTTLENECK: Single global lock for ALL access order updates.
Every read operation updates the LRU list under the same global lock.
"""
import threading
import time
from typing import Optional, List, Tuple


class LRUNode:
    """Doubly-linked list node for LRU tracking."""

    def __init__(self, key: str):
        self.key = key
        self.prev: Optional['LRUNode'] = None
        self.next: Optional['LRUNode'] = None
        self.last_access = time.monotonic()


class CachePolicy:
    """LRU cache eviction policy with doubly-linked list.

    BOTTLENECK #2: Single global lock for ALL access tracking operations.
    Every get() call must update the LRU list under this lock, serializing
    all read operations through one lock.
    """

    def __init__(self, max_size: int = 10000):
        self.max_size = max_size
        self._head: Optional[LRUNode] = None  # most recently used
        self._tail: Optional[LRUNode] = None  # least recently used
        self._nodes: dict = {}  # key -> LRUNode
        self._size = 0

        # BOTTLENECK #2: Global lock for ALL LRU operations
        self._lock = threading.Lock()

    def on_access(self, key: str):
        """Record an access to move key to front of LRU list.

        BOTTLENECK: Every read acquires the global LRU lock to update list ordering.
        With 80% read workload and 8 threads, this serializes most operations.
        """
        with self._lock:
            if key in self._nodes:
                node = self._nodes[key]
                node.last_access = time.monotonic()
                self._move_to_front(node)
            else:
                node = LRUNode(key)
                self._nodes[key] = node
                self._add_to_front(node)
                self._size += 1

    def on_insert(self, key: str):
        """Record a new insertion."""
        with self._lock:
            if key not in self._nodes:
                node = LRUNode(key)
                self._nodes[key] = node
                self._add_to_front(node)
                self._size += 1

    def on_delete(self, key: str):
        """Remove key from LRU tracking."""
        with self._lock:
            if key in self._nodes:
                node = self._nodes[key]
                self._remove_node(node)
                del self._nodes[key]
                self._size -= 1

    def evict(self) -> Optional[str]:
        """Evict the least-recently-used key. Returns evicted key or None."""
        with self._lock:
            if self._tail is None:
                return None
            node = self._tail
            self._remove_node(node)
            key = node.key
            del self._nodes[key]
            self._size -= 1
            return key

    def get_eviction_candidates(self, count: int) -> List[str]:
        """Get the N least-recently-used keys for batch eviction.

        BOTTLENECK: Iterates from tail under global lock.
        """
        with self._lock:
            candidates = []
            node = self._tail
            while node is not None and len(candidates) < count:
                candidates.append(node.key)
                node = node.prev
            return candidates

    def should_evict(self) -> bool:
        """Check if eviction is needed."""
        with self._lock:
            return self._size > self.max_size

    def current_size(self) -> int:
        with self._lock:
            return self._size

    def _move_to_front(self, node: LRUNode):
        """Move an existing node to the front (most recent)."""
        if node == self._head:
            return
        self._remove_node(node)
        self._add_to_front(node)

    def _add_to_front(self, node: LRUNode):
        """Add node at the front of the list."""
        node.prev = None
        node.next = self._head
        if self._head is not None:
            self._head.prev = node
        self._head = node
        if self._tail is None:
            self._tail = node

    def _remove_node(self, node: LRUNode):
        """Remove node from the list."""
        if node.prev is not None:
            node.prev.next = node.next
        else:
            self._head = node.next
        if node.next is not None:
            node.next.prev = node.prev
        else:
            self._tail = node.prev
        node.prev = None
        node.next = None

    def get_stats(self) -> dict:
        """Return LRU policy statistics."""
        with self._lock:
            return {
                "tracked_keys": self._size,
                "max_size": self.max_size,
                "utilization": self._size / self.max_size if self.max_size > 0 else 0,
            }
