"""Decision cache — STUB implementation.

Currently a no-op passthrough. Must be replaced with LRU memoization.
"""
from typing import Any, Optional, Dict


class DecisionCache:
    """Stub decision cache — does nothing."""

    def __init__(self, capacity: int = 10000):
        self.capacity = capacity
        self.hits = 0
        self.misses = 0
        self.evictions = 0

    def get(self, key) -> Optional[str]:
        """Look up a cached decision. Always misses in stub."""
        self.misses += 1
        return None

    def put(self, key, decision: str):
        """Store a decision. Does nothing in stub."""
        pass

    def invalidate(self):
        """Invalidate all cached entries."""
        pass

    def get_stats(self) -> Dict[str, Any]:
        total = self.hits + self.misses
        return {
            "hits": self.hits,
            "misses": self.misses,
            "hit_rate_pct": round(self.hits * 100 / max(1, total), 1),
            "evictions": self.evictions
        }
