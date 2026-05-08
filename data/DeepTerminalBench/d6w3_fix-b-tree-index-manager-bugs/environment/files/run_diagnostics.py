#!/usr/bin/env python3
"""B-Tree Diagnostics Runner.

Exercises the btree module and writes results to /app/output/diagnostics.json.
DO NOT MODIFY THIS FILE.
"""

import json
import os
import sys
import tempfile
import threading
import time

# Add app to path
sys.path.insert(0, '/app')

from btree.node import BTreeNode
from btree.tree import BTree
from btree.pager import PageManager
from btree.serializer import serialize_node, deserialize_node
from btree.cursor import BTreeCursor
from btree.wal import WriteAheadLog
from btree.concurrency import RWLock


def test_range_scan(tmpdir):
    """Test BUG-001 and BUG-010: range_scan correctness."""
    pager = PageManager(os.path.join(tmpdir, 'range_test.db'), order=8)
    tree = BTree(pager)

    # Insert 1..500
    for i in range(1, 501):
        tree.insert(i, f"val_{i}")
    pager.flush()

    # Test BUG-001: range_scan(100, 200) should return 101 results
    results = tree.range_scan(100, 200)
    range_test = {
        "query": [100, 200],
        "expected": 101,
        "actual": len(results)
    }

    # Test BUG-010: range_scan(100, 100) should return 1 result
    boundary_results = tree.range_scan(100, 100)
    boundary_test = {
        "query": [100, 100],
        "expected": 1,
        "actual": len(boundary_results)
    }

    return range_test, boundary_test


def test_delete_merge(tmpdir):
    """Test BUG-002 and BUG-006: delete, merge, and search after merge."""
    pager = PageManager(os.path.join(tmpdir, 'delete_test.db'), order=8)
    tree = BTree(pager)

    # Insert 100 keys
    for i in range(1, 101):
        tree.insert(i, f"val_{i}")
    pager.flush()

    # Delete 80 keys — should trigger many merges
    errors = []
    for i in range(1, 81):
        try:
            tree.delete(i)
        except Exception as e:
            errors.append(f"Delete key {i}: {type(e).__name__}: {e}")

    # Search for remaining 20 keys (81-100)
    search_failures = []
    for i in range(81, 101):
        result = tree.search(i)
        if result is None:
            search_failures.append(i)

    pager.flush()
    return {
        "delete_errors": errors,
        "search_failures": search_failures,
        "merge_ok": len(errors) == 0 and len(search_failures) == 0
    }


def test_bulk_load_cursor(tmpdir):
    """Test BUG-003 and BUG-005: bulk_load + cursor traversal."""
    pager = PageManager(os.path.join(tmpdir, 'bulk_test.db'), order=64)
    tree = BTree(pager)

    # Bulk load 10000 sorted pairs
    pairs = [(i, f"val_{i}") for i in range(1, 10001)]
    tree.bulk_load(pairs)
    pager.flush()

    # Count via cursor
    cursor = BTreeCursor(tree)
    count = 0
    for _ in cursor:
        count += 1

    height = tree.get_height()

    return {
        "cursor_count": count,
        "expected_count": 10000,
        "height": height
    }


def test_serialization_roundtrip(tmpdir):
    """Test BUG-004: serialization roundtrip preserves children."""
    # Create an internal node with 5 keys and 6 children
    node = BTreeNode(is_leaf=False, page_id=42)
    node.keys = [10, 20, 30, 40, 50]
    node.children = [1, 2, 3, 4, 5, 6]  # 6 children for 5 keys

    data = serialize_node(node)
    restored = deserialize_node(data, page_id=42)

    children_match = (restored.children == node.children)
    keys_match = (restored.keys == node.keys)

    return {
        "original_children": node.children,
        "restored_children": restored.children,
        "children_match": children_match,
        "keys_match": keys_match,
        "result": "PASS" if (children_match and keys_match) else "FAIL"
    }


def test_free_page_reuse(tmpdir):
    """Test BUG-007: free pages should be reused."""
    pager = PageManager(os.path.join(tmpdir, 'freepage_test.db'), order=8)
    tree = BTree(pager)

    # Insert keys to create many pages
    for i in range(1, 201):
        tree.insert(i, f"val_{i}")
    pager.flush()
    pages_after_insert = pager.num_pages

    # Delete most keys to free pages
    for i in range(1, 181):
        tree.delete(i)
    pager.flush()
    free_after_delete = pager.free_pages

    # Insert new keys — should reuse freed pages
    for i in range(1001, 1101):
        tree.insert(i, f"val_{i}")
    pager.flush()
    pages_after_reinsert = pager.num_pages

    return {
        "pages_after_insert": pages_after_insert,
        "free_after_delete": free_after_delete,
        "pages_after_reinsert": pages_after_reinsert,
        "pages_reused": pages_after_reinsert <= pages_after_insert
    }


def test_header_signedness():
    """Test BUG-008: num_keys signedness."""
    # Create a leaf node with many keys (simulate large node)
    node = BTreeNode(is_leaf=True, page_id=99)
    # We can't actually fit 32768 keys in 4096 bytes, so test the
    # serializer's handling of the num_keys field directly
    import struct
    from btree.serializer import HEADER_FORMAT, HEADER_SIZE

    # Try to pack 32768 into the header format
    try:
        header = struct.pack(HEADER_FORMAT, 1, 32768, 0, 99, b'\x00' * 5)
        _, num_keys, _, _, _ = struct.unpack(HEADER_FORMAT, header)
        signedness_ok = (num_keys == 32768)
    except struct.error:
        signedness_ok = False

    return {
        "signedness_ok": signedness_ok,
        "result": "PASS" if signedness_ok else "FAIL"
    }


def test_wal_recovery(tmpdir):
    """Test BUG-009: WAL recovery should skip aborted transactions."""
    wal_path = os.path.join(tmpdir, 'test.wal')

    wal = WriteAheadLog(wal_path)

    # Transaction 1: committed
    txn1 = wal.begin_transaction()
    wal.append_write(txn1, 'INSERT', 'key_a', old_value=None, new_value='val_a')
    wal.append_write(txn1, 'INSERT', 'key_b', old_value=None, new_value='val_b')
    wal.commit(txn1)

    # Transaction 2: aborted
    txn2 = wal.begin_transaction()
    wal.append_write(txn2, 'INSERT', 'key_c', old_value=None, new_value='val_c')
    wal.append_write(txn2, 'UPDATE', 'key_a', old_value='val_a', new_value='val_a_bad')
    wal.abort(txn2)

    # Transaction 3: committed
    txn3 = wal.begin_transaction()
    wal.append_write(txn3, 'INSERT', 'key_d', old_value=None, new_value='val_d')
    wal.commit(txn3)

    # Recover — should only replay txn1 and txn3 writes
    wal2 = WriteAheadLog(wal_path)
    replayed = wal2.recover()

    # Expected: 3 writes (2 from txn1 + 1 from txn3)
    # BUG-009 would give: 5 writes (including 2 from aborted txn2)
    committed_writes = [w for w in replayed if w['txn_id'] in (txn1, txn3)]
    aborted_writes = [w for w in replayed if w['txn_id'] == txn2]

    return {
        "total_replayed": len(replayed),
        "expected_replayed": 3,
        "aborted_writes_replayed": len(aborted_writes),
        "result": "PASS" if (len(replayed) == 3 and len(aborted_writes) == 0) else "FAIL"
    }


def test_concurrency(tmpdir):
    """Test BUG-011: RWLock should not use busy-wait."""
    lock = RWLock()
    deadlocks = 0
    cpu_spike = False

    # Test basic functionality
    def reader(barrier, results, idx):
        try:
            barrier.wait(timeout=5)
            lock.acquire_read()
            time.sleep(0.01)
            lock.release_read()
            results[idx] = 'ok'
        except Exception as e:
            results[idx] = f'error: {e}'

    def writer(barrier, results, idx):
        try:
            barrier.wait(timeout=5)
            lock.acquire_write()
            time.sleep(0.01)
            lock.release_write()
            results[idx] = 'ok'
        except Exception as e:
            results[idx] = f'error: {e}'

    # Run 4 readers and 2 writers concurrently
    num_readers = 4
    num_writers = 2
    total = num_readers + num_writers
    barrier = threading.Barrier(total)
    results = ['pending'] * total
    threads = []

    for i in range(num_readers):
        t = threading.Thread(target=reader, args=(barrier, results, i))
        threads.append(t)
    for i in range(num_writers):
        t = threading.Thread(target=writer, args=(barrier, results, num_readers + i))
        threads.append(t)

    start_time = time.time()
    for t in threads:
        t.start()

    # Wait with timeout
    for t in threads:
        t.join(timeout=10)

    elapsed = time.time() - start_time

    # Check for issues
    for t in threads:
        if t.is_alive():
            deadlocks += 1

    # Check CPU usage heuristic: if elapsed > 5s for simple ops, likely busy-wait issue
    if elapsed > 5.0:
        cpu_spike = True

    # Check results
    errors = [r for r in results if r != 'ok']

    return {
        "deadlocks": deadlocks,
        "cpu_spike": cpu_spike,
        "errors": errors,
        "elapsed_seconds": round(elapsed, 3)
    }


def test_edge_cases(tmpdir):
    """Test edge cases: empty tree, duplicate insert, delete non-existent."""
    pager = PageManager(os.path.join(tmpdir, 'edge_test.db'), order=8)
    tree = BTree(pager)

    results = {}

    # Empty tree
    results['empty_search'] = tree.search(42) is None
    results['empty_range'] = tree.range_scan(1, 100) == []
    cursor = BTreeCursor(tree)
    cursor_items = list(cursor)
    results['empty_cursor'] = len(cursor_items) == 0

    # Duplicate insert
    tree.insert(42, "val_42")
    tree.insert(42, "val_42_dup")  # Should be ignored
    scan = tree.range_scan(1, 100)
    count_42 = sum(1 for k, v in scan if k == 42)
    results['duplicate_ignored'] = count_42 == 1

    # Delete non-existent
    try:
        tree.delete(999)
        results['delete_nonexistent_ok'] = True
    except Exception:
        results['delete_nonexistent_ok'] = False

    pager.flush()
    return results


def main():
    tmpdir = tempfile.mkdtemp(prefix='btree_diag_')
    diagnostics = {}
    bugs_fixed = []

    try:
        # Test range_scan (BUG-001, BUG-010)
        range_test, boundary_test = test_range_scan(tmpdir)
        diagnostics['range_scan_test'] = range_test
        diagnostics['range_scan_boundary'] = boundary_test
        if range_test['actual'] == 101:
            bugs_fixed.append('BUG-001')
        if boundary_test['actual'] == 1:
            bugs_fixed.append('BUG-010')

        # Test delete/merge (BUG-002, BUG-006)
        merge_test = test_delete_merge(tmpdir)
        diagnostics['merge_test'] = merge_test
        if len(merge_test['delete_errors']) == 0:
            bugs_fixed.append('BUG-002')
        if len(merge_test['search_failures']) == 0:
            bugs_fixed.append('BUG-006')

        # Test bulk_load + cursor (BUG-003, BUG-005)
        bulk_cursor = test_bulk_load_cursor(tmpdir)
        diagnostics['cursor_count'] = bulk_cursor['cursor_count']
        diagnostics['tree_stats'] = {
            'height': bulk_cursor['height'],
            'num_pages': 0,
            'free_pages': 0
        }
        if bulk_cursor['cursor_count'] == 10000:
            bugs_fixed.append('BUG-003')
            bugs_fixed.append('BUG-005')

        # Test serialization (BUG-004)
        serial_test = test_serialization_roundtrip(tmpdir)
        diagnostics['serialization_roundtrip'] = serial_test['result']
        if serial_test['result'] == 'PASS':
            bugs_fixed.append('BUG-004')

        # Test free page reuse (BUG-007)
        free_test = test_free_page_reuse(tmpdir)
        diagnostics['free_page_test'] = free_test
        diagnostics['tree_stats']['num_pages'] = free_test['pages_after_reinsert']
        diagnostics['tree_stats']['free_pages'] = free_test['free_after_delete']
        if free_test['pages_reused']:
            bugs_fixed.append('BUG-007')

        # Test header signedness (BUG-008)
        sign_test = test_header_signedness()
        diagnostics['signedness_test'] = sign_test
        if sign_test['result'] == 'PASS':
            bugs_fixed.append('BUG-008')

        # Test WAL recovery (BUG-009)
        wal_test = test_wal_recovery(tmpdir)
        diagnostics['wal_recovery_test'] = wal_test['result']
        diagnostics['wal_details'] = wal_test
        if wal_test['result'] == 'PASS':
            bugs_fixed.append('BUG-009')

        # Test concurrency (BUG-011)
        conc_test = test_concurrency(tmpdir)
        diagnostics['concurrency_test'] = {
            'deadlocks': conc_test['deadlocks'],
            'cpu_spike': conc_test['cpu_spike']
        }
        if conc_test['deadlocks'] == 0 and not conc_test['cpu_spike']:
            bugs_fixed.append('BUG-011')

        # Test edge cases
        edge_test = test_edge_cases(tmpdir)
        diagnostics['edge_cases'] = edge_test

    except Exception as e:
        diagnostics['error'] = f"{type(e).__name__}: {e}"
        import traceback
        diagnostics['traceback'] = traceback.format_exc()

    diagnostics['bugs_fixed'] = sorted(bugs_fixed)

    # Write output
    os.makedirs('/app/output', exist_ok=True)
    with open('/app/output/diagnostics.json', 'w') as f:
        json.dump(diagnostics, f, indent=2)

    print(f"Diagnostics written to /app/output/diagnostics.json")
    print(f"Bugs fixed: {diagnostics['bugs_fixed']}")
    print(f"Total: {len(diagnostics['bugs_fixed'])}/11")

    return 0 if len(diagnostics['bugs_fixed']) == 11 else 1


if __name__ == '__main__':
    sys.exit(main())
