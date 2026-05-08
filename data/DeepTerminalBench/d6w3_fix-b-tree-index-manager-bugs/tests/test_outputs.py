"""Test suite for B-Tree Index Manager bug fixes.

Validates all 11 bugs are fixed by checking diagnostics.json and
performing direct functional tests.
"""

import json
import os
import sys
import tempfile
import struct
import threading
import time

import pytest

sys.path.insert(0, '/app')

DIAG_PATH = '/app/output/diagnostics.json'


def get_diagnostics():
    """Load diagnostics.json."""
    assert os.path.exists(DIAG_PATH), f"diagnostics.json not found at {DIAG_PATH}"
    with open(DIAG_PATH, 'r') as f:
        return json.load(f)


# ============================================================
# Diagnostics file checks
# ============================================================

class TestDiagnosticsFile:
    def test_diagnostics_exists(self):
        assert os.path.exists(DIAG_PATH)

    def test_diagnostics_valid_json(self):
        diag = get_diagnostics()
        assert isinstance(diag, dict)

    def test_diagnostics_has_required_fields(self):
        diag = get_diagnostics()
        required = ['bugs_fixed', 'tree_stats', 'range_scan_test',
                     'range_scan_boundary', 'cursor_count',
                     'serialization_roundtrip', 'wal_recovery_test',
                     'concurrency_test']
        for field in required:
            assert field in diag, f"Missing field: {field}"

    def test_all_11_bugs_fixed(self):
        diag = get_diagnostics()
        bugs = set(diag['bugs_fixed'])
        expected = {f'BUG-{i:03d}' for i in range(1, 12)}
        assert bugs == expected, f"Missing bugs: {expected - bugs}"


# ============================================================
# BUG-001: Leaf split key loss
# ============================================================

class TestBug001:
    def test_range_scan_101_results(self):
        diag = get_diagnostics()
        assert diag['range_scan_test']['actual'] == 101

    def test_range_scan_direct(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        for i in range(1, 201):
            tree.insert(i, f"v{i}")
        pager.flush()
        results = tree.range_scan(50, 150)
        assert len(results) == 101, f"Expected 101 results, got {len(results)}"


# ============================================================
# BUG-002: Merge IndexError
# ============================================================

class TestBug002:
    def test_delete_no_errors(self):
        diag = get_diagnostics()
        assert len(diag.get('merge_test', {}).get('delete_errors', [])) == 0

    def test_delete_heavy_direct(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=6)
        tree = BTree(pager)
        for i in range(1, 51):
            tree.insert(i, f"v{i}")
        pager.flush()
        # Delete all but last 5
        for i in range(1, 46):
            tree.delete(i)  # Should not raise IndexError
        pager.flush()
        # Verify remaining
        for i in range(46, 51):
            assert tree.search(i) is not None


# ============================================================
# BUG-003: Bulk-load leaf chain
# ============================================================

class TestBug003:
    def test_cursor_count_10000(self):
        diag = get_diagnostics()
        assert diag['cursor_count'] == 10000

    def test_bulk_load_cursor_direct(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        from btree.cursor import BTreeCursor
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=16)
        tree = BTree(pager)
        pairs = [(i, f"v{i}") for i in range(1, 501)]
        tree.bulk_load(pairs)
        pager.flush()
        count = sum(1 for _ in BTreeCursor(tree))
        assert count == 500, f"Expected 500, got {count}"


# ============================================================
# BUG-004: Serialization roundtrip
# ============================================================

class TestBug004:
    def test_serialization_roundtrip_pass(self):
        diag = get_diagnostics()
        assert diag['serialization_roundtrip'] == 'PASS'

    def test_serialization_children_preserved(self):
        from btree.node import BTreeNode
        from btree.serializer import serialize_node, deserialize_node
        node = BTreeNode(is_leaf=False, page_id=10)
        node.keys = [100, 200, 300]
        node.children = [1, 2, 3, 4]
        data = serialize_node(node)
        restored = deserialize_node(data, page_id=10)
        assert restored.children == [1, 2, 3, 4], \
            f"Expected [1,2,3,4], got {restored.children}"


# ============================================================
# BUG-005: Cursor off-by-one
# ============================================================

class TestBug005:
    def test_cursor_no_skip(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        from btree.cursor import BTreeCursor
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=6)
        tree = BTree(pager)
        for i in range(1, 101):
            tree.insert(i, f"v{i}")
        pager.flush()
        keys = [k for k, v in BTreeCursor(tree)]
        assert len(keys) == 100, f"Expected 100, got {len(keys)}"
        # Check no gaps
        assert keys == sorted(keys), "Keys not sorted"
        expected = list(range(1, 101))
        assert keys == expected, f"Missing keys: {set(expected) - set(keys)}"


# ============================================================
# BUG-006: Merge orphans separator
# ============================================================

class TestBug006:
    def test_search_after_merge(self):
        diag = get_diagnostics()
        assert len(diag.get('merge_test', {}).get('search_failures', [])) == 0

    def test_search_after_merge_direct(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=6)
        tree = BTree(pager)
        for i in range(1, 51):
            tree.insert(i, f"v{i}")
        pager.flush()
        for i in range(1, 41):
            tree.delete(i)
        pager.flush()
        for i in range(41, 51):
            result = tree.search(i)
            assert result is not None, f"Key {i} not found after merge"


# ============================================================
# BUG-007: Free page reuse
# ============================================================

class TestBug007:
    def test_pages_reused(self):
        diag = get_diagnostics()
        ft = diag.get('free_page_test', {})
        assert ft.get('pages_reused', False), \
            f"Pages not reused: after_insert={ft.get('pages_after_insert')}, after_reinsert={ft.get('pages_after_reinsert')}"

    def test_free_page_direct(self):
        from btree.pager import PageManager
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        p1 = pager.allocate_page()
        p2 = pager.allocate_page()
        pager.free_page(p2)
        assert pager.free_pages >= 1, "Free page not tracked"
        p3 = pager.allocate_page()
        assert p3 == p2, f"Expected reuse of page {p2}, got new page {p3}"


# ============================================================
# BUG-008: Header signedness
# ============================================================

class TestBug008:
    def test_signedness_pass(self):
        diag = get_diagnostics()
        assert diag.get('signedness_test', {}).get('result') == 'PASS'

    def test_unsigned_header_direct(self):
        from btree.serializer import HEADER_FORMAT
        # The format should use 'H' (unsigned) not 'h' (signed)
        # Pack 32768 — should not raise error or wrap negative
        try:
            packed = struct.pack(HEADER_FORMAT, 1, 32768, 0, 1, b'\x00' * 5)
            _, num_keys, _, _, _ = struct.unpack(HEADER_FORMAT, packed)
            assert num_keys == 32768, f"num_keys={num_keys}, expected 32768"
        except struct.error as e:
            pytest.fail(f"struct.pack failed for num_keys=32768: {e}")


# ============================================================
# BUG-009: WAL recovery
# ============================================================

class TestBug009:
    def test_wal_recovery_pass(self):
        diag = get_diagnostics()
        assert diag['wal_recovery_test'] == 'PASS'

    def test_wal_recovery_skips_aborted(self):
        from btree.wal import WriteAheadLog
        tmpdir = tempfile.mkdtemp()
        wal = WriteAheadLog(os.path.join(tmpdir, 'test.wal'))
        # Committed txn
        t1 = wal.begin_transaction()
        wal.append_write(t1, 'INSERT', 'k1', new_value='v1')
        wal.commit(t1)
        # Aborted txn
        t2 = wal.begin_transaction()
        wal.append_write(t2, 'INSERT', 'k2', new_value='v2')
        wal.abort(t2)

        wal2 = WriteAheadLog(os.path.join(tmpdir, 'test.wal'))
        replayed = wal2.recover()
        txn_ids = {w['txn_id'] for w in replayed}
        assert t2 not in txn_ids, f"Aborted txn {t2} was replayed"
        assert len(replayed) == 1, f"Expected 1 replay, got {len(replayed)}"


# ============================================================
# BUG-010: Range scan boundary
# ============================================================

class TestBug010:
    def test_range_scan_boundary(self):
        diag = get_diagnostics()
        assert diag['range_scan_boundary']['actual'] == 1

    def test_range_scan_inclusive_direct(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        for i in range(1, 11):
            tree.insert(i, f"v{i}")
        pager.flush()
        # low == high
        assert len(tree.range_scan(5, 5)) == 1
        # Boundary included
        assert len(tree.range_scan(1, 10)) == 10
        assert len(tree.range_scan(1, 1)) == 1
        assert len(tree.range_scan(10, 10)) == 1


# ============================================================
# BUG-011: RWLock
# ============================================================

class TestBug011:
    def test_no_deadlocks(self):
        diag = get_diagnostics()
        assert diag['concurrency_test']['deadlocks'] == 0

    def test_no_cpu_spike(self):
        diag = get_diagnostics()
        assert diag['concurrency_test']['cpu_spike'] is False

    def test_rwlock_uses_condition(self):
        """Verify RWLock implementation uses Condition, not busy-wait."""
        from btree.concurrency import RWLock
        import inspect
        source = inspect.getsource(RWLock)
        assert 'Condition' in source, "RWLock should use threading.Condition"
        # Check no bare 'pass' in a while loop (busy-wait pattern)
        lines = source.split('\n')
        for i, line in enumerate(lines):
            stripped = line.strip()
            if stripped == 'pass' and i > 0:
                prev = lines[i - 1].strip()
                if prev.startswith('while') and 'readers' in prev:
                    pytest.fail("RWLock still uses busy-wait loop")


# ============================================================
# Edge cases
# ============================================================

class TestEdgeCases:
    def test_empty_tree_search(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        assert tree.search(42) is None

    def test_empty_tree_range_scan(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        assert tree.range_scan(1, 100) == []

    def test_empty_tree_cursor(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        from btree.cursor import BTreeCursor
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        items = list(BTreeCursor(tree))
        assert len(items) == 0

    def test_duplicate_insert_ignored(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        tree.insert(42, "v1")
        tree.insert(42, "v2")
        results = tree.range_scan(1, 100)
        count_42 = sum(1 for k, v in results if k == 42)
        assert count_42 == 1

    def test_delete_nonexistent_noop(self):
        from btree.pager import PageManager
        from btree.tree import BTree
        tmpdir = tempfile.mkdtemp()
        pager = PageManager(os.path.join(tmpdir, 'test.db'), order=8)
        tree = BTree(pager)
        tree.insert(1, "v1")
        tree.delete(999)  # Should not raise
        assert tree.search(1) == "v1"

    def test_public_api_present(self):
        from btree.tree import BTree
        from btree.cursor import BTreeCursor
        from btree.wal import WriteAheadLog
        from btree.concurrency import RWLock
        assert callable(getattr(BTree, 'insert', None))
        assert callable(getattr(BTree, 'delete', None))
        assert callable(getattr(BTree, 'search', None))
        assert callable(getattr(BTree, 'range_scan', None))
        assert callable(getattr(BTree, 'bulk_load', None))
        assert callable(getattr(WriteAheadLog, 'recover', None))
        assert callable(getattr(RWLock, 'acquire_read', None))
        assert callable(getattr(RWLock, 'acquire_write', None))
