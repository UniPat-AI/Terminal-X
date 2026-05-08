"""
Memtable: In-memory sorted key-value store for the LSM-tree.
Uses a sorted dictionary (via bisect) for ordered key storage.
Supports put, get, delete (via tombstone), and iteration.
"""

import bisect
from typing import Optional, Iterator, Tuple, List

# Tombstone sentinel value
TOMBSTONE = "__TOMBSTONE__"


class Memtable:
    """In-memory sorted key-value buffer.

    Keys are maintained in sorted order using bisect for efficient
    insertion and lookup. When the memtable reaches a size threshold,
    it should be flushed to an SSTable on disk.
    """

    def __init__(self, max_size: int = 1000):
        """Initialize memtable with maximum number of entries before flush.

        Args:
            max_size: Maximum number of entries before memtable is full.
        """
        self._keys: List[str] = []
        self._values: dict = {}
        self.max_size = max_size

    def put(self, key: str, value: str) -> None:
        """Insert or update a key-value pair.

        Args:
            key: The key to insert.
            value: The value to associate with the key.
        """
        if key not in self._values:
            bisect.insort(self._keys, key)
        self._values[key] = value

    def get(self, key: str) -> Optional[str]:
        """Retrieve a value by key.

        Args:
            key: The key to look up.

        Returns:
            The value if found, TOMBSTONE if deleted, None if not present.
        """
        return self._values.get(key, None)

    def delete(self, key: str) -> None:
        """Mark a key as deleted by writing a tombstone.

        Args:
            key: The key to delete.
        """
        self.put(key, TOMBSTONE)

    def is_full(self) -> bool:
        """Check if memtable has reached its size threshold."""
        return len(self._keys) >= self.max_size

    def size(self) -> int:
        """Return current number of entries."""
        return len(self._keys)

    def clear(self) -> None:
        """Clear all entries from the memtable."""
        self._keys.clear()
        self._values.clear()

    def items(self) -> List[Tuple[str, str]]:
        """Return all key-value pairs in sorted order.

        Returns:
            List of (key, value) tuples sorted by key.
        """
        return [(k, self._values[k]) for k in self._keys]

    def __contains__(self, key: str) -> bool:
        """Check if key exists in memtable."""
        return key in self._values

    def __len__(self) -> int:
        return len(self._keys)

    def __iter__(self) -> Iterator[Tuple[str, str]]:
        """Iterate over key-value pairs in sorted order."""
        for k in self._keys:
            yield (k, self._values[k])
