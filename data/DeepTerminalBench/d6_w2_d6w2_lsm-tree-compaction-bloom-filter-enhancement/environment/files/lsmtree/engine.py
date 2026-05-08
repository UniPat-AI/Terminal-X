"""
LSM-Tree Storage Engine: Main engine module.

Coordinates memtable, SSTables, and (future) compaction/bloom/WAL.
Currently supports basic put/get/delete with memtable flush to L0 SSTables.
"""

import os
import time
import json
from typing import Optional, List, Dict, Any

from lsmtree.memtable import Memtable, TOMBSTONE
from lsmtree.sstable import SSTable
from lsmtree.compaction import CompactionManager
from lsmtree.bloom import BloomFilter
from lsmtree.manifest import Manifest
from lsmtree.wal import WriteAheadLog


class LSMTree:
    """Log-Structured Merge-Tree key-value storage engine.

    Architecture:
    - Writes go to an in-memory Memtable
    - When Memtable is full, it's flushed to an SSTable at Level 0
    - Reads check Memtable first, then SSTables from newest to oldest
    - (TODO) Compaction merges SSTables across levels
    - (TODO) Bloom filters skip unnecessary SSTable reads
    - (TODO) WAL provides crash recovery
    - (TODO) Batch writes for atomicity
    - (TODO) Range scans across all levels
    - (TODO) Statistics tracking

    The engine currently has several limitations:
    - No compaction: SSTables accumulate at L0, degrading read performance
    - No bloom filters: Every SSTable is checked on reads
    - No WAL: Memtable data is lost on crash
    - No batch writes: Each write is independent
    - No range scans: Only point lookups supported
    - No manifest persistence: SSTable tracking lost on restart
    - No statistics: No visibility into engine performance
    """

    def __init__(self, data_dir: str = "/app/data",
                 memtable_size: int = 1000):
        """Initialize the LSM-tree engine.

        Args:
            data_dir: Directory for SSTable and metadata storage.
            memtable_size: Max entries in memtable before flush.
        """
        self.data_dir = data_dir
        self.sstable_dir = os.path.join(data_dir, "sstables")
        self.wal_path = os.path.join(data_dir, "wal.log")
        self.manifest_path = os.path.join(data_dir, "manifest.json")

        os.makedirs(self.sstable_dir, exist_ok=True)

        self.memtable = Memtable(max_size=memtable_size)
        self.memtable_size = memtable_size

        # SSTables organized by level
        self.sstables: Dict[int, List[SSTable]] = {0: [], 1: [], 2: []}

        # Stub components (not yet functional)
        self.compaction = CompactionManager(self.sstable_dir)
        self.manifest = Manifest(self.manifest_path)
        self.wal = WriteAheadLog(self.wal_path)

        # Bloom filters per SSTable (stub — not used)
        self.bloom_filters: Dict[str, BloomFilter] = {}

        # SSTable counter for unique file names
        self._sstable_counter = 0

        # Load existing SSTables from disk
        self._load_existing_sstables()

    def _load_existing_sstables(self) -> None:
        """Scan sstable directory and load any existing SSTables."""
        if not os.path.exists(self.sstable_dir):
            return

        for filename in sorted(os.listdir(self.sstable_dir)):
            if filename.endswith('.json'):
                filepath = os.path.join(self.sstable_dir, filename)
                try:
                    sst = SSTable(filepath)
                    sst.load()
                    level = sst.level
                    if level not in self.sstables:
                        self.sstables[level] = []
                    self.sstables[level].append(sst)
                    self._sstable_counter += 1
                except Exception:
                    pass  # Skip corrupt files

    def put(self, key: str, value: str) -> None:
        """Insert or update a key-value pair.

        Writes to the memtable. If memtable is full after this write,
        it is flushed to a new L0 SSTable.

        Args:
            key: The key (must be a non-empty string).
            value: The value to store.
        """
        if not isinstance(key, str) or not key:
            raise ValueError("Key must be a non-empty string")
        if not isinstance(value, str):
            raise ValueError("Value must be a string")

        self.memtable.put(key, value)

        if self.memtable.is_full():
            self._flush_memtable()

    def get(self, key: str) -> Optional[str]:
        """Retrieve a value by key.

        Search order:
        1. Memtable (most recent writes)
        2. L0 SSTables (newest first)
        3. L1 SSTables (newest first)
        4. L2 SSTables (newest first)

        Args:
            key: The key to look up.

        Returns:
            The value if found, None if not found or deleted.
        """
        # Check memtable first
        value = self.memtable.get(key)
        if value is not None:
            if value == TOMBSTONE:
                return None
            return value

        # Check SSTables from L0 to L2, newest first
        for level in sorted(self.sstables.keys()):
            for sst in reversed(self.sstables[level]):
                value = sst.get(key)
                if value is not None:
                    if value == TOMBSTONE:
                        return None
                    return value

        return None

    def delete(self, key: str) -> None:
        """Delete a key by writing a tombstone marker.

        The key will appear as deleted in subsequent reads.
        The tombstone will be cleaned up during compaction.

        Args:
            key: The key to delete.
        """
        if not isinstance(key, str) or not key:
            raise ValueError("Key must be a non-empty string")

        self.memtable.delete(key)

        if self.memtable.is_full():
            self._flush_memtable()

    def _flush_memtable(self) -> None:
        """Flush the current memtable to a new L0 SSTable."""
        if self.memtable.size() == 0:
            return

        entries = self.memtable.items()
        self._sstable_counter += 1
        filename = f"sstable_L0_{self._sstable_counter:06d}.json"
        filepath = os.path.join(self.sstable_dir, filename)

        sst = SSTable.create(filepath, entries, level=0)
        self.sstables[0].append(sst)

        self.memtable.clear()

    def flush(self) -> None:
        """Force flush the memtable to disk (for testing/shutdown)."""
        self._flush_memtable()

    def close(self) -> None:
        """Shutdown the engine cleanly."""
        self._flush_memtable()

    # ---- STUB METHODS (to be implemented) ----

    def batch_write(self, operations: list) -> None:
        """Apply a batch of operations atomically.

        Currently NOT implemented — raises NotImplementedError.

        Args:
            operations: List of dicts with 'op' ('put'/'delete'),
                       'key', and optionally 'value'.
        """
        raise NotImplementedError(
            "Batch writes not yet implemented. "
            "Each operation is applied individually."
        )

    def range_scan(self, start_key: str, end_key: str) -> list:
        """Scan a range of keys [start_key, end_key].

        Currently NOT implemented — raises NotImplementedError.

        Args:
            start_key: Start of range (inclusive).
            end_key: End of range (inclusive).

        Returns:
            List of (key, value) tuples in sorted order.
        """
        raise NotImplementedError(
            "Range scans not yet implemented. "
            "Only point lookups via get() are supported."
        )

    def get_statistics(self) -> dict:
        """Get engine performance statistics.

        Currently NOT implemented — raises NotImplementedError.

        Returns:
            Dict with write_amplification, read_amplification,
            space_amplification, bloom_filter_stats, etc.
        """
        raise NotImplementedError(
            "Statistics not yet implemented."
        )

    def recover(self) -> int:
        """Recover from crash by replaying WAL.

        Currently NOT implemented — raises NotImplementedError.

        Returns:
            Number of entries recovered.
        """
        raise NotImplementedError(
            "WAL recovery not yet implemented."
        )
