"""Cache Manager - Content-addressable build cache.

Currently a no-op stub. OPTIMIZE THIS to implement SHA-256 based caching.
"""

import os


class CacheManager:
    """No-op cache manager - all operations are stubs."""

    def __init__(self, cache_dir="/app/cache"):
        self.cache_dir = cache_dir
        os.makedirs(cache_dir, exist_ok=True)
        self.hits = 0
        self.misses = 0

    def get(self, cache_key):
        """Look up a cached build result. Currently always returns None."""
        self.misses += 1
        return None

    def put(self, cache_key, artifact_path):
        """Store a build result in cache. Currently a no-op."""
        pass

    def compute_cache_key(self, target_name, source_hashes, dep_hashes, config_hash):
        """Compute cache key. Currently returns a dummy key."""
        return f"dummy_{target_name}"

    def get_stats(self):
        """Return cache statistics."""
        return {
            "total_targets": 0,
            "cache_hits": self.hits,
            "cache_misses": self.misses,
            "cache_hit_rate": 0.0,
            "cache_size_bytes": 0,
            "cached_targets": []
        }
