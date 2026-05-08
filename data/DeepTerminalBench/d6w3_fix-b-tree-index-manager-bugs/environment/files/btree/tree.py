"""B-Tree implementation with insert, delete, search, range_scan, bulk_load.

Contains BUG-001, BUG-002, BUG-003, BUG-006, BUG-010.
"""

from .node import BTreeNode
from .serializer import serialize_node, deserialize_node


class BTree:
    """Disk-backed B-tree index."""

    def __init__(self, pager):
        self._pager = pager
        self._order = pager.order  # Maximum number of children per node
        self._t = self._order // 2  # Minimum degree

        # Load or create root
        if pager.root_page_id and pager.root_page_id != 0:
            self._root = self._load_node(pager.root_page_id)
        else:
            self._root = BTreeNode(is_leaf=True)
            self._root.page_id = pager.allocate_page()
            self._save_node(self._root)
            pager.root_page_id = self._root.page_id

    def _load_node(self, page_id):
        """Load a node from disk."""
        data = self._pager.read_page(page_id)
        return deserialize_node(data, page_id)

    def _save_node(self, node):
        """Save a node to disk."""
        data = serialize_node(node)
        self._pager.write_page(node.page_id, data)

    def search(self, key):
        """Search for a key in the B-tree. Returns value or None."""
        return self._search_node(self._root, key)

    def _search_node(self, node, key):
        """Recursive search in a node."""
        i = 0
        while i < len(node.keys) and key > node.keys[i]:
            i += 1

        if i < len(node.keys) and key == node.keys[i]:
            if node.is_leaf:
                return node.values[i]
            else:
                # For internal nodes, go to the right child
                child = self._load_node(node.children[i + 1])
                return self._search_node(child, key)

        if node.is_leaf:
            return None

        if i < len(node.children):
            child = self._load_node(node.children[i])
            return self._search_node(child, key)
        return None

    def insert(self, key, value):
        """Insert a key-value pair. Duplicate keys are silently ignored."""
        # Check for duplicate
        if self.search(key) is not None:
            return

        root = self._root
        if len(root.keys) == 2 * self._t - 1:
            # Root is full, need to split
            new_root = BTreeNode(is_leaf=False)
            new_root.page_id = self._pager.allocate_page()
            new_root.children.append(root.page_id)
            self._split_child(new_root, 0)
            self._root = new_root
            self._pager.root_page_id = new_root.page_id
            self._insert_non_full(new_root, key, value)
        else:
            self._insert_non_full(root, key, value)

    def _split_child(self, parent, idx):
        """Split the child at index idx of parent.

        BUG-001: The split logic has an off-by-one error.
        The median key is promoted to the parent, but the left child
        loses keys[t-1] because the split boundaries are wrong.
        """
        t = self._t
        child = self._load_node(parent.children[idx])
        new_node = BTreeNode(is_leaf=child.is_leaf)
        new_node.page_id = self._pager.allocate_page()

        # BUG-001: Wrong split boundaries
        # The median is at index t-1
        median_key = child.keys[t - 1]

        # Left child keeps keys[0:t-1] — this is CORRECT
        # But right child gets keys[t:] instead of keys[t-1+1:] = keys[t:]
        # The actual bug: we also assign the median's value incorrectly
        # and the left side loses a key due to the way we slice

        # Right child gets keys from t onwards (correct)
        new_node.keys = child.keys[t:]

        if child.is_leaf:
            # BUG-001: Left child should keep keys[:t], but we use keys[:t-1]
            # This drops the key at index t-1 (it goes to parent but
            # should also remain in leaf in a B+ tree variant)
            median_value = child.values[t - 1]
            new_node.values = child.values[t:]
            child.keys = child.keys[:t - 1]  
            child.values = child.values[:t - 1]
            # Set leaf chain
            new_node.next_leaf = child.next_leaf
            child.next_leaf = new_node.page_id
        else:
            child.keys = child.keys[:t - 1]
            new_node.children = child.children[t:]
            child.children = child.children[:t]
            median_value = None

        # Insert median into parent
        parent.keys.insert(idx, median_key)
        parent.children.insert(idx + 1, new_node.page_id)
        if hasattr(parent, 'values') and parent.is_leaf:
            parent.values.insert(idx, median_value)

        self._save_node(child)
        self._save_node(new_node)
        self._save_node(parent)

    def _insert_non_full(self, node, key, value):
        """Insert into a non-full node."""
        i = len(node.keys) - 1

        if node.is_leaf:
            # Find position and insert
            while i >= 0 and key < node.keys[i]:
                i -= 1
            node.keys.insert(i + 1, key)
            node.values.insert(i + 1, value)
            self._save_node(node)
        else:
            while i >= 0 and key < node.keys[i]:
                i -= 1
            i += 1
            child = self._load_node(node.children[i])
            if len(child.keys) == 2 * self._t - 1:
                self._split_child(node, i)
                if key > node.keys[i]:
                    i += 1
                child = self._load_node(node.children[i])
            self._insert_non_full(child, key, value)

    def delete(self, key):
        """Delete a key from the B-tree. No-op if key doesn't exist."""
        if self.search(key) is None:
            return
        self._delete_node(self._root, key)
        # If root has no keys but has children, shrink tree
        if len(self._root.keys) == 0 and not self._root.is_leaf:
            old_root = self._root
            self._root = self._load_node(self._root.children[0])
            self._pager.free_page(old_root.page_id)
            self._pager.root_page_id = self._root.page_id

    def _delete_node(self, node, key):
        """Delete key from subtree rooted at node."""
        i = 0
        while i < len(node.keys) and key > node.keys[i]:
            i += 1

        if node.is_leaf:
            if i < len(node.keys) and node.keys[i] == key:
                node.keys.pop(i)
                node.values.pop(i)
                self._save_node(node)
            return

        if i < len(node.keys) and node.keys[i] == key:
            self._delete_internal(node, i)
        else:
            child = self._load_node(node.children[i])
            if len(child.keys) < self._t:
                self._fill_child(node, i)
                # Recalculate i after potential merge
                if i >= len(node.children):
                    i -= 1
                child = self._load_node(node.children[i])
                # Need to re-check if key is now in this node
                j = 0
                while j < len(node.keys) and key > node.keys[j]:
                    j += 1
                if j < len(node.keys) and node.keys[j] == key:
                    self._delete_internal(node, j)
                    return
                if j < len(node.children):
                    child = self._load_node(node.children[j])
            self._delete_node(child, key)

    def _delete_internal(self, node, idx):
        """Delete key at index idx from internal node.

        BUG-006: After merging children, the separator key is not
        properly removed from the parent.
        """
        key = node.keys[idx]
        left_child = self._load_node(node.children[idx])

        if len(left_child.keys) >= self._t:
            # Replace with predecessor
            pred_key, pred_val = self._get_predecessor(left_child)
            node.keys[idx] = pred_key
            self._save_node(node)
            self._delete_node(left_child, pred_key)
        else:
            right_child = self._load_node(node.children[idx + 1])
            if len(right_child.keys) >= self._t:
                succ_key, succ_val = self._get_successor(right_child)
                node.keys[idx] = succ_key
                self._save_node(node)
                self._delete_node(right_child, succ_key)
            else:
                # Merge left and right children
                self._merge_nodes(node, idx)
                merged = self._load_node(node.children[idx])
                self._delete_node(merged, key)

    def _merge_nodes(self, parent, idx):
        """Merge children[idx] and children[idx+1].

        BUG-002: Does not check if idx+1 is valid.
        BUG-006: Removes child pointer but not separator key.
        """
        # BUG-002: No bounds check on idx+1
        left = self._load_node(parent.children[idx])
        right = self._load_node(parent.children[idx + 1])  # BUG-002: can IndexError

        # Add separator from parent
        left.keys.append(parent.keys[idx])
        if left.is_leaf:
            left.values.append('')  # placeholder

        # Merge right into left
        left.keys.extend(right.keys)
        if left.is_leaf:
            left.values.extend(right.values)
            left.next_leaf = right.next_leaf
        else:
            left.children.extend(right.children)

        # BUG-006: Remove child pointer but FORGET to remove separator key
        parent.children.pop(idx + 1)
        # The separator key remains in parent, causing search to go wrong

        self._pager.free_page(right.page_id)
        self._save_node(left)
        self._save_node(parent)

    def _fill_child(self, node, idx):
        """Ensure children[idx] has at least t keys."""
        # Try borrowing from left sibling
        if idx > 0:
            left_sib = self._load_node(node.children[idx - 1])
            if len(left_sib.keys) >= self._t:
                self._borrow_from_left(node, idx)
                return

        # Try borrowing from right sibling
        if idx < len(node.children) - 1:
            right_sib = self._load_node(node.children[idx + 1])
            if len(right_sib.keys) >= self._t:
                self._borrow_from_right(node, idx)
                return

        # Must merge
        if idx < len(node.children) - 1:
            self._merge_nodes(node, idx)
        elif idx > 0:
            # BUG-002 mitigation path: merge with left sibling
            self._merge_nodes(node, idx - 1)

    def _borrow_from_left(self, parent, idx):
        """Borrow a key from the left sibling."""
        child = self._load_node(parent.children[idx])
        left_sib = self._load_node(parent.children[idx - 1])

        child.keys.insert(0, parent.keys[idx - 1])
        if child.is_leaf:
            child.values.insert(0, left_sib.values[-1])
            parent.keys[idx - 1] = left_sib.keys[-1]
        else:
            child.children.insert(0, left_sib.children[-1])
            parent.keys[idx - 1] = left_sib.keys[-1]

        left_sib.keys.pop()
        if left_sib.is_leaf:
            left_sib.values.pop()
        else:
            left_sib.children.pop()

        self._save_node(child)
        self._save_node(left_sib)
        self._save_node(parent)

    def _borrow_from_right(self, parent, idx):
        """Borrow a key from the right sibling."""
        child = self._load_node(parent.children[idx])
        right_sib = self._load_node(parent.children[idx + 1])

        child.keys.append(parent.keys[idx])
        if child.is_leaf:
            child.values.append(right_sib.values[0])
            parent.keys[idx] = right_sib.keys[0]
        else:
            child.children.append(right_sib.children[0])
            parent.keys[idx] = right_sib.keys[0]

        right_sib.keys.pop(0)
        if right_sib.is_leaf:
            right_sib.values.pop(0)
        else:
            right_sib.children.pop(0)

        self._save_node(child)
        self._save_node(right_sib)
        self._save_node(parent)

    def _get_predecessor(self, node):
        """Get the rightmost key in the subtree."""
        while not node.is_leaf:
            node = self._load_node(node.children[-1])
        return node.keys[-1], node.values[-1]

    def _get_successor(self, node):
        """Get the leftmost key in the subtree."""
        while not node.is_leaf:
            node = self._load_node(node.children[0])
        return node.keys[0], node.values[0]

    def range_scan(self, low, high):
        """Return all key-value pairs where low <= key <= high.

        BUG-010: Uses strict inequality instead of inclusive.
        """
        results = []
        self._range_scan_node(self._root, low, high, results)
        return results

    def _range_scan_node(self, node, low, high, results):
        """Recursive range scan."""
        if node.is_leaf:
            for i, key in enumerate(node.keys):
                # BUG-010: Should be key >= low and key <= high
                # But uses key > low and key < high (exclusive boundaries)
                if key > low and key < high:  
                    results.append((key, node.values[i]))
        else:
            for i, key in enumerate(node.keys):
                if low <= key:
                    if i < len(node.children):
                        child = self._load_node(node.children[i])
                        self._range_scan_node(child, low, high, results)
                if key > low and key < high:  # BUG-010 in internal nodes too
                    pass  # Internal keys just guide traversal
                if key >= high:
                    break
            # Also check rightmost child
            if node.keys and node.keys[-1] < high:
                if len(node.children) > len(node.keys):
                    child = self._load_node(node.children[-1])
                    self._range_scan_node(child, low, high, results)

    def bulk_load(self, sorted_pairs):
        """Bulk load from sorted key-value pairs.

        BUG-003: Creates leaf nodes but does not link them via next_leaf.
        """
        if not sorted_pairs:
            return

        t = self._t
        max_keys = 2 * t - 1

        # Build leaf nodes
        leaves = []
        current_leaf = BTreeNode(is_leaf=True)
        current_leaf.page_id = self._pager.allocate_page()

        for key, value in sorted_pairs:
            if len(current_leaf.keys) >= max_keys:
                leaves.append(current_leaf)
                self._save_node(current_leaf)
                # BUG-003: Should set current_leaf.next_leaf = new_leaf.page_id
                # but we create the new leaf FIRST without linking
                current_leaf = BTreeNode(is_leaf=True)
                current_leaf.page_id = self._pager.allocate_page()
                # BUG-003: Missing: leaves[-1].next_leaf = current_leaf.page_id
                # and re-saving the previous leaf

            current_leaf.keys.append(key)
            current_leaf.values.append(value)

        if current_leaf.keys:
            leaves.append(current_leaf)
            self._save_node(current_leaf)

        if len(leaves) == 1:
            self._root = leaves[0]
            self._pager.root_page_id = self._root.page_id
            return

        # Build internal nodes bottom-up
        current_level = leaves
        while len(current_level) > 1:
            next_level = []
            parent = BTreeNode(is_leaf=False)
            parent.page_id = self._pager.allocate_page()
            parent.children.append(current_level[0].page_id)

            for i in range(1, len(current_level)):
                if len(parent.keys) >= max_keys:
                    next_level.append(parent)
                    self._save_node(parent)
                    parent = BTreeNode(is_leaf=False)
                    parent.page_id = self._pager.allocate_page()
                    parent.children.append(current_level[i].page_id)
                else:
                    # Promote first key of current_level[i] as separator
                    parent.keys.append(current_level[i].keys[0])
                    parent.children.append(current_level[i].page_id)

            next_level.append(parent)
            self._save_node(parent)
            current_level = next_level

        self._root = current_level[0]
        self._pager.root_page_id = self._root.page_id
        self._pager.flush()

    def get_height(self):
        """Return the height of the tree."""
        height = 0
        node = self._root
        while not node.is_leaf:
            height += 1
            if node.children:
                node = self._load_node(node.children[0])
            else:
                break
        return height + 1  # Count leaf level

    def get_leftmost_leaf(self):
        """Return the leftmost leaf node."""
        node = self._root
        while not node.is_leaf:
            if node.children:
                node = self._load_node(node.children[0])
            else:
                break
        return node

    def count_keys(self):
        """Count total keys by traversing the tree."""
        return self._count_keys_node(self._root)

    def _count_keys_node(self, node):
        """Recursive key count."""
        if node.is_leaf:
            return len(node.keys)
        total = 0
        for child_pid in node.children:
            child = self._load_node(child_pid)
            total += self._count_keys_node(child)
        return total
