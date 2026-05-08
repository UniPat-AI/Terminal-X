"""
Compaction: Stub module for SSTable compaction.

TODO: Implement tiered compaction strategy.
Currently this module only contains placeholder functions.
The LSM-tree does NOT perform any compaction — SSTables accumulate
at level 0 indefinitely, which degrades read performance.
"""

from typing import List
from lsmtree.sstable import SSTable


class CompactionManager:
    """Manages SSTable compaction across levels.

    Currently a stub — no actual compaction is performed.
    """

    def __init__(self, data_dir: str, max_l0_sstables: int = 4,
                 size_ratio: int = 4):
        """Initialize compaction manager.

        Args:
            data_dir: Directory containing SSTable files.
            max_l0_sstables: Max SSTables at L0 before triggering compaction.
            size_ratio: Size ratio between adjacent levels.
        """
        self.data_dir = data_dir
        self.max_l0_sstables = max_l0_sstables
        self.size_ratio = size_ratio

    def needs_compaction(self, sstables_by_level: dict) -> bool:
        """Check if compaction should be triggered.

        Currently always returns False (compaction not implemented).

        Args:
            sstables_by_level: Dict mapping level -> list of SSTables.

        Returns:
            True if compaction is needed.
        """
        # TODO: Implement — should return True when L0 has too many SSTables
        return False

    def compact(self, sstables_by_level: dict) -> dict:
        """Perform compaction.

        Currently a no-op — returns the input unchanged.

        Args:
            sstables_by_level: Dict mapping level -> list of SSTables.

        Returns:
            Updated sstables_by_level after compaction.
        """
        # TODO: Implement tiered compaction
        # 1. Select SSTables from L0 that overlap with L1
        # 2. Merge them with overlapping L1 SSTables
        # 3. Write new SSTables at L1
        # 4. Remove old SSTables
        # 5. Repeat for L1 -> L2 if needed
        return sstables_by_level
