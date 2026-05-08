"""File Hasher - SHA-256 file hashing utilities.

Currently reads and hashes files every time. OPTIMIZE THIS to cache
hashes based on mtime to reduce I/O.
"""

import hashlib
import os


class FileHasher:
    """File hasher without caching - reads files every time."""

    def __init__(self):
        self.total_files_read = 0
        self.total_bytes_read = 0
        self.cache_hits = 0
        self.cache_misses = 0

    def hash_file(self, filepath):
        """Compute SHA-256 hash of a file. No caching."""
        self.cache_misses += 1
        try:
            with open(filepath, "rb") as f:
                data = f.read()
                self.total_files_read += 1
                self.total_bytes_read += len(data)
                return hashlib.sha256(data).hexdigest()
        except FileNotFoundError:
            return None

    def hash_string(self, s):
        """Hash a string."""
        return hashlib.sha256(s.encode()).hexdigest()

    def get_stats(self):
        """Return I/O statistics."""
        total = self.cache_hits + self.cache_misses
        return {
            "total_files_read": self.total_files_read,
            "total_bytes_read": self.total_bytes_read,
            "hash_cache_hits": self.cache_hits,
            "hash_cache_misses": self.cache_misses,
            "hash_cache_hit_rate": round(self.cache_hits / max(total, 1), 4)
        }
