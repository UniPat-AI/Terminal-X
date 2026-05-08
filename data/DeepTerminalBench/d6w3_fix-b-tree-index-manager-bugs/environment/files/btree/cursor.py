"""B-Tree Cursor for iterating over leaf chain.

BUG-005: When advancing to next leaf, key_idx is set to 1 instead of 0.
"""


class BTreeCursor:
    """Forward iterator over all key-value pairs in the B-tree via leaf chain."""

    def __init__(self, tree):
        self._tree = tree
        self._pager = tree._pager
        # Start at leftmost leaf
        self._current_leaf = tree.get_leftmost_leaf()
        self._key_idx = 0

    def __iter__(self):
        return self

    def __next__(self):
        """Return next (key, value) pair.

        BUG-005: When advancing to next leaf, sets _key_idx to 1
        instead of 0, skipping the first key of every non-first leaf.
        """
        while True:
            if self._current_leaf is None:
                raise StopIteration

            if self._key_idx < len(self._current_leaf.keys):
                key = self._current_leaf.keys[self._key_idx]
                val = self._current_leaf.values[self._key_idx]
                self._key_idx += 1
                return (key, val)
            else:
                # Advance to next leaf
                if self._current_leaf.next_leaf is not None:
                    self._current_leaf = self._tree._load_node(
                        self._current_leaf.next_leaf)
                    # BUG-005: Should be 0, but set to 1
                    self._key_idx = 1  
                else:
                    raise StopIteration
