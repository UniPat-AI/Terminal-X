"""
Manifest: Stub module for tracking SSTable metadata.

TODO: Implement manifest file that tracks:
- Which SSTables exist and their levels
- Min/max key ranges
- Bloom filter data
- File sizes and creation times
"""

import json
import os
from typing import Dict, List, Any, Optional


class Manifest:
    """Tracks SSTable metadata for the LSM-tree.

    Currently a stub — the engine tracks SSTables only in memory.
    On restart, all SSTable knowledge is lost unless files are
    manually re-scanned.
    """

    def __init__(self, filepath: str):
        """Initialize manifest.

        Args:
            filepath: Path to the manifest file.
        """
        self.filepath = filepath
        self.sstable_entries: List[Dict[str, Any]] = []
        self.sequence_number: int = 0

    def add_sstable(self, sstable_info: Dict[str, Any]) -> None:
        """Record a new SSTable in the manifest.

        Currently a no-op — data is not persisted.

        Args:
            sstable_info: Metadata about the SSTable.
        """
        # TODO: Implement — append to manifest and persist
        pass

    def remove_sstable(self, sstable_id: str) -> None:
        """Remove an SSTable from the manifest.

        Currently a no-op.

        Args:
            sstable_id: ID of the SSTable to remove.
        """
        # TODO: Implement
        pass

    def get_sstables(self) -> List[Dict[str, Any]]:
        """Get all tracked SSTables.

        Currently returns empty list.

        Returns:
            List of SSTable metadata dicts.
        """
        # TODO: Implement
        return []

    def save(self) -> None:
        """Persist manifest to disk.

        Currently a no-op.
        """
        # TODO: Implement
        pass

    def load(self) -> None:
        """Load manifest from disk.

        Currently a no-op.
        """
        # TODO: Implement
        pass
