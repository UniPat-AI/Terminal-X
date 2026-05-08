A few things to keep in mind before diving in: the diagnostics script at "/app/run_diagnostics.py" is read-only and should not be modified. The public API — that is, `insert(key, value)`, `delete(key)`, `search(key) -> value`, `range_scan(low, high) -> [(key, value)]`, `bulk_load(sorted_pairs)`, `BTreeCursor(tree)`, `WriteAheadLog(path)`, and `RWLock()` — must remain unchanged. The binary page format uses 4096-byte pages,  little-endian throughout, and the only format-level change needed is the `num_keys` signedness fix described below.

There's a B-tree index manager for a lightweight embedded database living at "/app/btree/". It handles disk-backed B-tree indexing with page-level serialization, write-ahead logging, and thread-safe concurrent reads. The codebase is laid out as follows:

```
/app/btree/
  __init__.py
  node.py          # BTreeNode: keys[], children[], values[], is_leaf, page_id, next_leaf
  tree.py          # BTree: insert, delete, search, range_scan, bulk_load
  pager.py         # PageManager: read_page, write_page, allocate_page, free_page, flush
  serializer.py    # serialize_node / deserialize_node (binary page format, 4096-byte pages)
  cursor.py        # BTreeCursor: forward/backward iteration over leaf chain
  wal.py           # WriteAheadLog: append, checkpoint, recover
  concurrency.py   # RWLock: acquire_read, acquire_write, release
```

"/app/run_diagnostics.py" exercises the module and writes results to "/app/output/diagnostics.json".

After a refactor that touched all seven source files, 11 distinct bugs were introduced. QA filed the following tickets, and all of them need to be fixed.

BUG-001 — *Leaf-split key loss*: When keys 1..500 are inserted in ascending order, `range_scan(100, 200)` returns only 95 results instead of 101. The root cause is in `_split_child` — the median key is promoted to the parent but also left in the right child, so the left child silently loses keys[t-1].

BUG-002 — *Merge IndexError*: Deleting keys from a node with exactly `t-1` keys triggers an `IndexError` in `_merge_nodes` because it tries to access `parent.children[child_idx + 1]` when child_idx equals `len(parent.children) - 1`. The fix is to merge with the left sibling when the right sibling doesn't exist.

BUG-003 — *Bulk-load leaf chain broken*: `bulk_load` with 10000 pre-sorted keys builds a tree with correct height, but the next_leaf pointers between leaf pages are never set. This means `BTreeCursor` traversal stops after the first leaf. The bug is that `_build_leaves` creates leaf nodes but never links them via next_leaf.

BUG-004 — *Trailing child pointer lost on serialize*: `serialize_node` for internal nodes writes `len(keys)` child page-IDs instead of `len(keys) + 1`. The rightmost child pointer is silently dropped, and after a checkpoint + recovery cycle the tree ends up corrupted.

BUG-005 — *Cursor off-by-one*: `BTreeCursor.__next__` sets `self._key_idx = 1` when advancing to the next leaf instead of `0`,  skipping the first key of every non-first leaf page.

BUG-006 — *Merge orphans separator*: After merging two children, `_delete_internal` removes the child pointer but forgets to remove the corresponding separator key from the parent. Subsequent searches return `None` for keys that actually still exist in the tree.

BUG-007 — *Free-page reuse race*: `free_page` marks the page as available in the bitmap but does NOT append the page_id to `_free_list`. Meanwhile allocate_page only checks `_free_list`, so freed pages are never reused and the data file grows without bound.

BUG-008 — *Header signedness*: `serialize_node` packs num_keys with struct format `'h'` — that is, signed int16. For nodes with >= 32768 keys (possible during bulk-load of large datasets with small page sizes), the value wraps negative and `deserialize_node` raises `ValueError`.

BUG-009 — *WAL recovery replays aborted transactions*: `wal.recover()` scans the log and replays every WRITE record, but records whose transaction_id appears in the ABORT set should be skipped. After a crash, aborted writes reappear in the tree.

BUG-010 — *Range-scan boundary*: `range_scan(low, high)` uses `key > low` instead of `key >= low` for the start condition, so for instance `range_scan(100, 100)` returns an empty list instead of the single matching key. Similarly the upper bound uses `key < high` instead of `key <= high`.

BUG-011 — *RWLock starvation*: `RWLock.acquire_write()` spins on a `while self._readers > 0: pass` busy-loop without yielding, causing 100% CPU when concurrent readers hold the lock. `threading.Condition` should be used to wait/notify properly.

There are several edge cases that must work correctly after all fixes are applied:

- Empty tree operations
- Single-key tree
- Duplicate inserts (should be silently ignored)
- Delete of a non-existent key (should be a no-op)
- range_scan with low==high
- WAL recovery with interleaved commit/abort

Once everything is fixed, `python3 /app/run_diagnostics.py` should be run. It produces "/app/output/diagnostics.json" with the following structure:

```json
{
  "bugs_fixed": ["BUG-001", ..., "BUG-011"],
  "tree_stats": {"height": int, "num_pages": int, "free_pages": int},
  "range_scan_test": {"query": [100, 200], "expected": 101, "actual": int},
  "range_scan_boundary": {"query": [100, 100], "expected": 1, "actual": int},
  "cursor_count": int,
  "serialization_roundtrip": "PASS" | "FAIL",
  "wal_recovery_test": "PASS" | "FAIL",
  "concurrency_test": {"deadlocks": int, "cpu_spike": bool}
}
```

To summarize what matters most: all 11 bugs need to be fixed, the public API must not change, and the diagnostics script should not be touched. Language is Python 3.
