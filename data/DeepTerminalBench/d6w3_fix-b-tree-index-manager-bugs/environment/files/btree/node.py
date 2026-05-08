"""B-Tree Node implementation."""


class BTreeNode:
    """Represents a single node in the B-tree."""

    def __init__(self, is_leaf=True, page_id=None):
        self.keys = []
        self.values = []       # Only used in leaf nodes (key-value pairs)
        self.children = []     # Page IDs of child nodes (internal nodes only)
        self.is_leaf = is_leaf
        self.page_id = page_id
        self.next_leaf = None  # Page ID of next leaf node (leaf chain)

    def __repr__(self):
        return (f"BTreeNode(page_id={self.page_id}, is_leaf={self.is_leaf}, "
                f"keys={self.keys[:5]}{'...' if len(self.keys) > 5 else ''}, "
                f"num_children={len(self.children)})")
