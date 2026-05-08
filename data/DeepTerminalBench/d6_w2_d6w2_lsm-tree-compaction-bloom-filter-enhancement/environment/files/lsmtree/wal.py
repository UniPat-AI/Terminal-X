"""
WAL (Write-Ahead Log): Stub module for crash recovery.

TODO: Implement WAL that records all writes before they
are applied to the memtable. On crash recovery, replay
the WAL to restore the memtable state.
"""

import json
import os
from typing import List, Tuple, Optional


class WriteAheadLog:
    """Append-only log for crash recovery.

    Currently a stub — no WAL is written, so memtable data
    is lost on crash or restart.
    """

    def __init__(self, filepath: str):
        """Initialize WAL.

        Args:
            filepath: Path to the WAL file.
        """
        self.filepath = filepath
        self._file = None

    def open(self) -> None:
        """Open WAL file for appending.

        Currently a no-op.
        """
        # TODO: Implement — open file in append mode
        pass

    def close(self) -> None:
        """Close WAL file.

        Currently a no-op.
        """
        # TODO: Implement
        pass

    def append(self, operation: str, key: str,
               value: Optional[str] = None) -> None:
        """Append a write operation to the WAL.

        Currently a no-op — writes are not logged.

        Args:
            operation: "PUT" or "DELETE"
            key: The key being modified.
            value: The value (None for DELETE).
        """
        # TODO: Implement — write entry to WAL file
        pass

    def replay(self) -> List[Tuple[str, str, Optional[str]]]:
        """Replay WAL entries for recovery.

        Currently returns empty list.

        Returns:
            List of (operation, key, value) tuples.
        """
        # TODO: Implement — read and parse WAL file
        return []

    def truncate(self) -> None:
        """Clear the WAL (after successful memtable flush).

        Currently a no-op.
        """
        # TODO: Implement — truncate WAL file
        pass
