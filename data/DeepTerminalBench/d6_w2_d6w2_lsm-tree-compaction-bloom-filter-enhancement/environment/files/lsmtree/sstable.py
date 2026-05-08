"""
SSTable: Sorted String Table for the LSM-tree.
Handles reading and writing sorted, immutable key-value files.
Each SSTable is stored as a JSON file with sorted entries.
"""

import json
import os
import hashlib
import time
from typing import Optional, List, Tuple, Dict, Any


class SSTable:
    """An immutable sorted string table stored on disk.

    SSTables contain sorted key-value pairs and are created by
    flushing memtable contents to disk. Once written, an SSTable
    is never modified — updates create new SSTables.

    File format (JSON):
    {
        "metadata": {
            "id": "<unique_id>",
            "level": <int>,
            "created_at": <timestamp>,
            "entry_count": <int>,
            "min_key": "<string>",
            "max_key": "<string>",
            "size_bytes": <int>
        },
        "entries": [
            {"key": "<string>", "value": "<string>"},
            ...
        ]
    }
    """

    def __init__(self, filepath: str, level: int = 0):
        """Initialize SSTable reference.

        Args:
            filepath: Path to the SSTable file on disk.
            level: The compaction level (0 = freshly flushed).
        """
        self.filepath = filepath
        self.level = level
        self.metadata: Dict[str, Any] = {}
        self._entries: Optional[List[Tuple[str, str]]] = None

    @classmethod
    def create(cls, filepath: str, entries: List[Tuple[str, str]],
               level: int = 0, sstable_id: Optional[str] = None) -> 'SSTable':
        """Create a new SSTable from sorted key-value pairs.

        Args:
            filepath: Where to write the SSTable.
            entries: Sorted list of (key, value) tuples.
            level: Compaction level for this SSTable.
            sstable_id: Optional unique identifier.

        Returns:
            The newly created SSTable instance.
        """
        if not entries:
            raise ValueError("Cannot create SSTable with no entries")

        if sstable_id is None:
            sstable_id = hashlib.md5(
                f"{filepath}-{time.time()}".encode()
            ).hexdigest()[:12]

        metadata = {
            "id": sstable_id,
            "level": level,
            "created_at": time.time(),
            "entry_count": len(entries),
            "min_key": entries[0][0],
            "max_key": entries[-1][0],
        }

        data = {
            "metadata": metadata,
            "entries": [{"key": k, "value": v} for k, v in entries],
        }

        os.makedirs(os.path.dirname(filepath), exist_ok=True)
        with open(filepath, 'w') as f:
            json.dump(data, f, indent=2)

        metadata["size_bytes"] = os.path.getsize(filepath)

        sst = cls(filepath, level=level)
        sst.metadata = metadata
        sst._entries = list(entries)
        return sst

    def load(self) -> None:
        """Load SSTable data from disk into memory."""
        with open(self.filepath, 'r') as f:
            data = json.load(f)

        self.metadata = data["metadata"]
        self.level = self.metadata.get("level", 0)
        self._entries = [
            (e["key"], e["value"]) for e in data["entries"]
        ]

    def get(self, key: str) -> Optional[str]:
        """Look up a key using binary search.

        Args:
            key: The key to search for.

        Returns:
            The value if found, None otherwise.
        """
        if self._entries is None:
            self.load()

        # Binary search
        lo, hi = 0, len(self._entries) - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            mid_key = self._entries[mid][0]
            if mid_key == key:
                return self._entries[mid][1]
            elif mid_key < key:
                lo = mid + 1
            else:
                hi = mid - 1
        return None

    def entries(self) -> List[Tuple[str, str]]:
        """Return all entries as sorted (key, value) tuples."""
        if self._entries is None:
            self.load()
        return list(self._entries)

    def min_key(self) -> str:
        """Return the smallest key in this SSTable."""
        if not self.metadata and self._entries is None:
            self.load()
        if self.metadata:
            return self.metadata["min_key"]
        return self._entries[0][0]

    def max_key(self) -> str:
        """Return the largest key in this SSTable."""
        if not self.metadata and self._entries is None:
            self.load()
        if self.metadata:
            return self.metadata["max_key"]
        return self._entries[-1][0]

    def entry_count(self) -> int:
        """Return number of entries."""
        if self.metadata:
            return self.metadata["entry_count"]
        if self._entries is None:
            self.load()
        return len(self._entries)

    def overlaps(self, min_key: str, max_key: str) -> bool:
        """Check if this SSTable's key range overlaps with [min_key, max_key].

        Args:
            min_key: Start of range to check.
            max_key: End of range to check.

        Returns:
            True if there is overlap.
        """
        return self.min_key() <= max_key and self.max_key() >= min_key

    def __repr__(self) -> str:
        return (f"SSTable(path={self.filepath}, level={self.level}, "
                f"entries={self.entry_count()})")
