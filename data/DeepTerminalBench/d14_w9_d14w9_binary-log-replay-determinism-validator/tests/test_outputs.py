"""Test suite for Binary Log Replay Determinism Validator."""

import json
import os
import sys
import struct
import hashlib
import subprocess
import re
import zlib

sys.path.insert(0, '/app')


# ============================================================
# Helper functions
# ============================================================

def get_source(filepath):
    """Read source file content."""
    with open(filepath, 'r') as f:
        return f.read()


def get_non_comment_lines(source):
    """Get source lines excluding comments and docstrings."""
    lines = []
    in_docstring = False
    for line in source.split('\n'):
        stripped = line.strip()
        if stripped.startswith('"""') or stripped.startswith("'''"):
            if stripped.count('"""') == 2 or stripped.count("'''") == 2:
                continue  # single-line docstring
            in_docstring = not in_docstring
            continue
        if in_docstring:
            continue
        if stripped.startswith('#'):
            continue
        lines.append(stripped)
    return '\n'.join(lines)


def init_toolkit():
    """Initialize toolkit components."""
    from log_toolkit.reader import LogReader
    from log_toolkit.writer import LogWriter
    from log_toolkit.replayer import LogReplayer
    from log_toolkit.merger import LogMerger
    reader = LogReader(verify_checksums=True)
    writer = LogWriter()
    replayer = LogReplayer()
    merger = LogMerger()
    return reader, writer, replayer, merger


def read_log(reader, name):
    """Read a test log file."""
    header, segments = reader.read_from_file(f'/app/test_data/{name}.blog')
    return header, segments


def flatten_records(segments):
    """Flatten segments into a single record list."""
    records = []
    for seg_id, recs in segments:
        records.extend(recs)
    return records


# ============================================================
# Bug 1: writer.py -- Record ordering (set() dedup)
# ============================================================

def test_bug1_no_set_dedup_in_writer():
    """Writer must not use set() to deduplicate records."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/writer.py'))
    assert 'list(set(' not in src and 'set(records)' not in src, \
        "writer.py should not use set() for record deduplication"


def test_bug1_preserves_all_records():
    """Writer preserves all records including duplicates."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    # Create records with duplicates
    records = [
        LogRecord(1000, "key_a", b"value1", RecordType.INSERT),
        LogRecord(2000, "key_b", b"value2", RecordType.INSERT),
        LogRecord(1000, "key_a", b"value1", RecordType.INSERT),  # exact dup
        LogRecord(3000, "key_c", b"value3", RecordType.INSERT),
        LogRecord(2000, "key_b", b"value2", RecordType.INSERT),  # exact dup
    ]

    data = writer.write(records)
    header, segments = reader.read(data)
    all_recs = flatten_records(segments)
    assert len(all_recs) == 5, f"Should preserve 5 records (with dups), got {len(all_recs)}"


def test_bug1_preserves_insertion_order():
    """Writer preserves original insertion order of records."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter(records_per_segment=100)
    reader = LogReader(verify_checksums=True)

    records = [
        LogRecord(3000, "third", b"3", RecordType.INSERT),
        LogRecord(1000, "first", b"1", RecordType.INSERT),
        LogRecord(2000, "second", b"2", RecordType.INSERT),
    ]

    data = writer.write(records)
    _, segments = reader.read(data)
    all_recs = flatten_records(segments)
    assert all_recs[0].key == "third", f"First record should be 'third', got '{all_recs[0].key}'"
    assert all_recs[1].key == "first", f"Second record should be 'first', got '{all_recs[1].key}'"
    assert all_recs[2].key == "second", f"Third record should be 'second', got '{all_recs[2].key}'"


def test_bug1_app_events_record_count():
    """app_events.blog preserves all 60 records after write-read round-trip."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')
    all_recs = flatten_records(segments)
    data = writer.write(all_recs, flags=header.flags)
    _, segments2 = reader.read(data)
    all_recs2 = flatten_records(segments2)
    assert len(all_recs2) == 60, f"Expected 60 records, got {len(all_recs2)}"


# ============================================================
# Bug 2: writer.py -- Timestamp encoding (float precision)
# ============================================================

def test_bug2_no_float_timestamp_in_writer():
    """Writer must not convert timestamps through float."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/writer.py'))
    assert '1e9' not in src and '1e-9' not in src and '/ 1e' not in src, \
        "writer.py should not use float conversion for timestamps"


def test_bug2_large_timestamp_preserved():
    """Timestamps > 2^53 survive write-read round-trip without precision loss."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    large_ts = 9007199254740993  # 2^53 + 1
    records = [LogRecord(large_ts, "test", b"value", RecordType.INSERT)]
    data = writer.write(records)
    _, segments = reader.read(data)
    all_recs = flatten_records(segments)
    assert all_recs[0].timestamp == large_ts, \
        f"Large timestamp lost precision: expected {large_ts}, got {all_recs[0].timestamp}"


def test_bug2_timestamp_exact_nanoseconds():
    """Various nanosecond timestamps are preserved exactly."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    test_timestamps = [
        0,
        1,
        1000000000,  # 1 second
        1700000000000000000,  # normal range
        9007199254740993,  # 2^53 + 1
        9007199254740997,  # 2^53 + 5
        18446744073709551615,  # max uint64
    ]

    for ts in test_timestamps:
        records = [LogRecord(ts, "ts_test", b"v", RecordType.INSERT)]
        data = writer.write(records)
        _, segments = reader.read(data)
        all_recs = flatten_records(segments)
        assert all_recs[0].timestamp == ts, \
            f"Timestamp {ts} changed to {all_recs[0].timestamp}"


def test_bug2_app_events_large_timestamps():
    """app_events.blog records with large timestamps survive round-trip."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')
    all_recs = flatten_records(segments)

    # Records 50-54 have timestamps > 2^53
    large_ts_records = [r for r in all_recs if r.timestamp > 9007199254740992]
    assert len(large_ts_records) >= 1, "Should have records with large timestamps"

    data = writer.write(all_recs, flags=header.flags)
    _, segments2 = reader.read(data)
    all_recs2 = flatten_records(segments2)

    for orig, rt in zip(all_recs, all_recs2):
        assert orig.timestamp == rt.timestamp, \
            f"Timestamp mismatch: {orig.timestamp} -> {rt.timestamp}"


# ============================================================
# Bug 3: reader.py -- Field deserialization (set of tuples)
# ============================================================

def test_bug3_no_set_in_reader():
    """Reader must not use set() for field collection."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/reader.py'))
    # Check for set() usage in field parsing
    assert 'fields = set()' not in src and 'set()' not in src, \
        "reader.py should not use set() for field collection"


def test_bug3_fields_correctly_parsed():
    """Reader correctly reconstructs all record fields."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    original = LogRecord(
        timestamp=1700000001000000000,
        key="test.field.order",
        value=b'{"data": "hello world"}',
        record_type=RecordType.UPDATE,
    )

    data = writer.write([original])
    _, segments = reader.read(data)
    all_recs = flatten_records(segments)
    parsed = all_recs[0]

    assert parsed.timestamp == original.timestamp, \
        f"Timestamp mismatch: {parsed.timestamp} vs {original.timestamp}"
    assert parsed.key == original.key, \
        f"Key mismatch: {parsed.key!r} vs {original.key!r}"
    assert parsed.value == original.value, \
        f"Value mismatch: {parsed.value!r} vs {original.value!r}"
    assert int(parsed.record_type) == int(original.record_type), \
        f"Record type mismatch: {parsed.record_type} vs {original.record_type}"


def test_bug3_all_record_types_parsed():
    """Reader correctly parses all record types."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    records = []
    for rt in RecordType:
        records.append(LogRecord(1000 + int(rt), f"key_{rt.name}", b"val", rt))

    data = writer.write(records)
    _, segments = reader.read(data)
    all_recs = flatten_records(segments)

    assert len(all_recs) == len(records)
    for orig, parsed in zip(records, all_recs):
        assert int(parsed.record_type) == int(orig.record_type), \
            f"Record type mismatch for {orig.record_type.name}"


# ============================================================
# Bug 4: replayer.py -- State merge (hash-based ordering)
# ============================================================

def test_bug4_no_hash_sort_in_replayer():
    """Replayer must not use hash() for sorting concurrent updates."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/replayer.py'))
    assert 'hash(r.key)' not in src and 'hash(record.key)' not in src, \
        "replayer.py should not use hash() for sorting"


def test_bug4_concurrent_updates_deterministic():
    """Concurrent updates produce deterministic state."""
    from log_toolkit.replayer import LogReplayer
    from log_toolkit.log_format import LogRecord, RecordType

    replayer = LogReplayer()

    # Create concurrent updates (same timestamp)
    ts = 1000000
    records = [
        LogRecord(ts, "zebra", b"z_value", RecordType.INSERT),
        LogRecord(ts, "apple", b"a_value", RecordType.INSERT),
        LogRecord(ts, "mango", b"m_value", RecordType.INSERT),
        LogRecord(ts, "banana", b"b_value", RecordType.INSERT),
    ]

    segments = [(0, records)]
    state1 = replayer.replay(segments)

    # Replay again
    replayer2 = LogReplayer()
    state2 = replayer2.replay(segments)

    assert state1 == state2, "Concurrent update replay should be deterministic"


def test_bug4_concurrent_key_sort_order():
    """Concurrent updates with same key resolve by key-sorted order."""
    from log_toolkit.replayer import LogReplayer
    from log_toolkit.log_format import LogRecord, RecordType

    replayer = LogReplayer()
    ts = 5000

    # Two updates to same key at same timestamp — key sort means
    # both have same key "data", so insertion order within sorted should apply
    records = [
        LogRecord(ts, "data", b"first", RecordType.INSERT),
        LogRecord(ts, "data", b"second", RecordType.UPDATE),
    ]

    segments = [(0, records)]
    results = set()
    for _ in range(20):
        r = LogReplayer()
        state = r.replay(segments)
        results.add(state.get("data", b""))
    assert len(results) == 1, f"Same-key concurrent updates should be deterministic: {results}"


def test_bug4_app_events_concurrent_records():
    """app_events.blog concurrent records (ts=30) produce deterministic state."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')

    results = set()
    for _ in range(10):
        from log_toolkit.replayer import LogReplayer
        replayer = LogReplayer()
        state = replayer.replay(segments)
        state_hash = replayer.get_state_hash()
        results.add(state_hash)

    assert len(results) == 1, f"Replay state should be deterministic, got {len(results)} variants"


# ============================================================
# Bug 5: replayer.py -- Checkpoint ID ordering (id())
# ============================================================

def test_bug5_no_id_in_replayer():
    """Replayer must not use id() for checkpoint ordering."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/replayer.py'))
    assert "id(cp[" not in src and "id(cp)" not in src, \
        "replayer.py should not use id() for checkpoint sorting"


def test_bug5_checkpoints_ordered_by_timestamp_key():
    """Checkpoints are ordered by (timestamp, key)."""
    from log_toolkit.replayer import LogReplayer
    from log_toolkit.log_format import LogRecord, RecordType

    records = [
        LogRecord(3000, "cp_third", b"data3", RecordType.CHECKPOINT),
        LogRecord(1000, "cp_first", b"data1", RecordType.CHECKPOINT),
        LogRecord(2000, "cp_second", b"data2", RecordType.CHECKPOINT),
    ]

    replayer = LogReplayer()
    replayer.replay([(0, records)])
    cps = replayer.get_checkpoints()

    assert len(cps) == 3
    assert cps[0]['key'] == "cp_first", f"First checkpoint should be cp_first, got {cps[0]['key']}"
    assert cps[1]['key'] == "cp_second", f"Second should be cp_second, got {cps[1]['key']}"
    assert cps[2]['key'] == "cp_third", f"Third should be cp_third, got {cps[2]['key']}"


def test_bug5_checkpoints_deterministic():
    """Checkpoint ordering is deterministic across multiple replays."""
    from log_toolkit.replayer import LogReplayer
    from log_toolkit.log_format import LogRecord, RecordType

    records = [
        LogRecord(5000, "beta_cp", b"b", RecordType.CHECKPOINT),
        LogRecord(5000, "alpha_cp", b"a", RecordType.CHECKPOINT),
        LogRecord(3000, "gamma_cp", b"g", RecordType.CHECKPOINT),
    ]

    orderings = set()
    for _ in range(20):
        r = LogReplayer()
        r.replay([(0, records)])
        cps = r.get_checkpoints()
        ordering = tuple(cp['key'] for cp in cps)
        orderings.add(ordering)

    assert len(orderings) == 1, f"Checkpoint ordering not deterministic: {orderings}"


def test_bug5_app_events_checkpoints():
    """app_events.blog checkpoints are in deterministic order."""
    reader, _, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')

    orderings = set()
    for _ in range(10):
        from log_toolkit.replayer import LogReplayer
        r = LogReplayer()
        r.replay(segments)
        cps = r.get_checkpoints()
        ordering = tuple(cp['key'] for cp in cps)
        orderings.add(ordering)

    assert len(orderings) == 1, f"app_events checkpoint ordering not deterministic: {orderings}"


# ============================================================
# Bug 6: merger.py -- Multi-log merge (hash tiebreaker)
# ============================================================

def test_bug6_no_hash_in_merger():
    """Merger must not use hash() as tiebreaker."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/merger.py'))
    assert 'hash(record)' not in src and 'hash(r)' not in src, \
        "merger.py should not use hash() as tiebreaker"


def test_bug6_merge_deterministic():
    """Merging records from multiple sources is deterministic."""
    from log_toolkit.merger import LogMerger
    from log_toolkit.log_format import LogRecord, RecordType

    merger = LogMerger()

    source1 = [
        (0, [
            LogRecord(1000, "a_key", b"src1_a", RecordType.INSERT),
            LogRecord(2000, "b_key", b"src1_b", RecordType.INSERT),
        ]),
    ]
    source2 = [
        (0, [
            LogRecord(1000, "c_key", b"src2_c", RecordType.INSERT),
            LogRecord(2000, "d_key", b"src2_d", RecordType.INSERT),
        ]),
    ]

    orderings = set()
    for _ in range(20):
        merged = merger.merge([("src1", source1), ("src2", source2)])
        ordering = tuple(r.key for r in merged)
        orderings.add(ordering)

    assert len(orderings) == 1, f"Merge ordering not deterministic: {orderings}"


def test_bug6_merge_sorted_by_timestamp():
    """Merged records are sorted primarily by timestamp."""
    from log_toolkit.merger import LogMerger
    from log_toolkit.log_format import LogRecord, RecordType

    merger = LogMerger()

    source1 = [(0, [
        LogRecord(3000, "late", b"v", RecordType.INSERT),
        LogRecord(1000, "early", b"v", RecordType.INSERT),
    ])]
    source2 = [(0, [
        LogRecord(2000, "middle", b"v", RecordType.INSERT),
    ])]

    merged = merger.merge([("s1", source1), ("s2", source2)])
    timestamps = [r.timestamp for r in merged]
    assert timestamps == sorted(timestamps), \
        f"Merged records not sorted by timestamp: {timestamps}"


def test_bug6_merge_three_sources():
    """Three-source merge is deterministic."""
    reader, _, _, merger = init_toolkit()

    h1, seg1 = read_log(reader, 'app_events')
    h2, seg2 = read_log(reader, 'metrics')
    h3, seg3 = read_log(reader, 'audit_trail')

    orderings = set()
    for _ in range(10):
        from log_toolkit.merger import LogMerger
        m = LogMerger()
        merged = m.merge([
            ("app_events", seg1),
            ("metrics", seg2),
            ("audit_trail", seg3),
        ])
        ordering = tuple((r.timestamp, r.key) for r in merged)
        orderings.add(ordering)

    assert len(orderings) == 1, \
        f"Three-source merge not deterministic: {len(orderings)} variants"


# ============================================================
# Bug 7: checksum.py -- Segment checksum (hash() vs crc32)
# ============================================================

def test_bug7_no_hash_in_checksum():
    """Checksum must not use Python's hash() function."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/checksum.py'))
    lines = [l for l in src.split('\n')
             if 'hash(' in l and 'hashlib' not in l
             and 'check' not in l.lower() and 'def' not in l]
    assert len(lines) == 0, \
        f"checksum.py should not use hash() builtin: {lines}"


def test_bug7_uses_crc32():
    """Checksum module uses zlib.crc32."""
    src = get_source('/app/log_toolkit/checksum.py')
    assert 'crc32' in src, "checksum.py should use zlib.crc32"


def test_bug7_checksum_deterministic():
    """Checksum is deterministic for same input."""
    from log_toolkit.checksum import compute_segment_checksum
    test_data = b'Hello World! Test data for checksum verification in binary log format.'
    results = set()
    for _ in range(100):
        results.add(compute_segment_checksum(test_data))
    assert len(results) == 1, f"Checksum produced {len(results)} different values"


def test_bug7_cross_process_checksum():
    """Checksum is consistent across processes with different PYTHONHASHSEED."""
    script = '''
import sys
sys.path.insert(0, '/app')
from log_toolkit.checksum import compute_segment_checksum
data = b'Cross-process determinism test for binary log checksum'
print(compute_segment_checksum(data))
'''
    results = set()
    for seed in ['0', '42', '99999']:
        env = os.environ.copy()
        env['PYTHONHASHSEED'] = seed
        result = subprocess.run(
            [sys.executable, '-c', script],
            capture_output=True, text=True, env=env
        )
        assert result.returncode == 0, f"Subprocess failed: {result.stderr}"
        results.add(result.stdout.strip())
    assert len(results) == 1, f"Checksum varies across processes: {results}"


def test_bug7_checksum_matches_crc32():
    """Checksum value matches expected CRC32 computation."""
    from log_toolkit.checksum import compute_segment_checksum
    data = b'Known test vector for CRC32'
    expected = zlib.crc32(data) & 0xFFFFFFFF
    # For single chunk < 64 bytes, should equal crc32 of whole data
    # Actually the chunked approach with crc32(chunk, running) should produce same as crc32(all)
    actual = compute_segment_checksum(data)
    assert actual == expected, f"Checksum {actual} != expected CRC32 {expected}"


def test_bug7_write_read_checksum_valid():
    """Written data can be read back with checksum verification enabled."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    reader = LogReader(verify_checksums=True)

    records = [
        LogRecord(1000, "a", b"val_a", RecordType.INSERT),
        LogRecord(2000, "b", b"val_b", RecordType.UPDATE),
        LogRecord(3000, "c", b"val_c", RecordType.DELETE),
    ]

    data = writer.write(records)
    # This should not raise an exception
    header, segments = reader.read(data)
    all_recs = flatten_records(segments)
    assert len(all_recs) == 3


# ============================================================
# Bug 8: log_format.py -- Enum fallback ordering (set iteration)
# ============================================================

def test_bug8_no_set_in_enum_resolve():
    """Enum _resolve_unknown must not use set() for member collection."""
    src = get_non_comment_lines(get_source('/app/log_toolkit/log_format.py'))
    # Check the _resolve_unknown method doesn't use set()
    assert 'known = set()' not in src, \
        "log_format.py _resolve_unknown should not use set()"


def test_bug8_unknown_type_deterministic():
    """Unknown record type resolves deterministically."""
    from log_toolkit.log_format import RecordType
    results = set()
    for _ in range(50):
        resolved = RecordType.from_value(7)  # 7 is unknown, equidistant from 6(METADATA) and nothing above
        results.add(int(resolved))
    assert len(results) == 1, f"Unknown type resolution not deterministic: {results}"


def test_bug8_equidistant_tiebreak():
    """When two known types are equidistant from unknown value, lower value wins."""
    from log_toolkit.log_format import RecordType

    # Value 7 is closest to METADATA(6) — distance 1
    resolved = RecordType.from_value(7)
    assert int(resolved) == 6, \
        f"Value 7 should resolve to METADATA(6), got {int(resolved)}"

    # For a hypothetical distant value, nearest should be deterministic
    resolved_100 = RecordType.from_value(100)
    results = set()
    for _ in range(20):
        results.add(int(RecordType.from_value(100)))
    assert len(results) == 1, f"Distant unknown type not deterministic: {results}"


# ============================================================
# Report validation
# ============================================================

def test_report_exists():
    """reproducibility_report.md must exist."""
    assert os.path.exists('/app/reproducibility_report.md'), \
        "reproducibility_report.md not found"


def test_report_has_8_bugs():
    """Report must document exactly 8 bugs."""
    with open('/app/reproducibility_report.md', 'r') as f:
        content = f.read()
    bug_refs = re.findall(r'(?:^|\n)#{1,4}\s*(?:Bug|bug)\s*(\d+)', content)
    unique_bugs = set(bug_refs)
    assert len(unique_bugs) >= 8, \
        f"Report should have 8 bug entries, found {len(unique_bugs)}: {unique_bugs}"


def test_report_mentions_files():
    """Report mentions the relevant source files."""
    with open('/app/reproducibility_report.md', 'r') as f:
        content = f.read()
    for filename in ['writer.py', 'reader.py', 'replayer.py', 'merger.py',
                     'checksum.py', 'log_format.py']:
        assert filename in content, f"Report should mention {filename}"


def test_report_explains_root_causes():
    """Report explains Python-specific root causes."""
    with open('/app/reproducibility_report.md', 'r') as f:
        content = f.read().lower()
    root_cause_terms = ['set', 'hash', 'float', 'id(', 'precision', 'order', 'crc32']
    found = sum(1 for term in root_cause_terms if term in content)
    assert found >= 5, f"Report should explain root causes, found {found}/7 key terms"


# ============================================================
# Verification results
# ============================================================

def test_verification_results_exist():
    """verification_results.json must exist."""
    assert os.path.exists('/app/verification_results.json'), \
        "verification_results.json not found"


def test_verification_all_passed():
    """All verification checks must pass."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    assert results.get('all_passed') is True, \
        f"Verification not all passed: {json.dumps(results, indent=2)}"


def test_verification_determinism():
    """Determinism checks all show identical=true."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    for dataset in ['app_events', 'metrics', 'audit_trail']:
        check = results.get('determinism_check', {}).get(dataset, {})
        assert check.get('identical') is True, \
            f"Determinism check failed for {dataset}: {check}"


def test_verification_roundtrip():
    """Round-trip checks all show identical=true."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    for dataset in ['app_events', 'metrics', 'audit_trail']:
        check = results.get('roundtrip_check', {}).get(dataset, {})
        assert check.get('identical') is True, \
            f"Round-trip check failed for {dataset}: {check}"


def test_verification_checksums():
    """Checksum checks all show valid=true."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    for dataset in ['app_events', 'metrics', 'audit_trail']:
        check = results.get('checksum_check', {}).get(dataset, {})
        assert check.get('valid') is True, \
            f"Checksum check failed for {dataset}: {check}"


def test_verification_cross_process():
    """Cross-process checks all show identical=true."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    for dataset in ['app_events', 'metrics', 'audit_trail']:
        check = results.get('cross_process_check', {}).get(dataset, {})
        assert check.get('identical') is True, \
            f"Cross-process check failed for {dataset}: {check}"


def test_verification_bugs_count():
    """Bugs fixed count should be 8."""
    with open('/app/verification_results.json', 'r') as f:
        results = json.load(f)
    assert results.get('bugs_fixed') >= 8, \
        f"Expected 8 bugs fixed, got {results.get('bugs_fixed')}"


# ============================================================
# Checksums file
# ============================================================

def test_checksums_file_exists():
    """checksums.txt must exist."""
    assert os.path.exists('/app/checksums.txt'), "checksums.txt not found"


def test_checksums_format():
    """checksums.txt has correct format."""
    with open('/app/checksums.txt', 'r') as f:
        lines = [l.strip() for l in f.readlines() if l.strip()]
    assert len(lines) == 3, f"Expected 3 checksum lines, got {len(lines)}"
    for line in lines:
        parts = line.split('  ')
        assert len(parts) == 2, f"Invalid checksum format: {line}"
        digest, filename = parts
        assert len(digest) == 64, f"SHA-256 digest should be 64 hex chars: {digest}"
        assert all(c in '0123456789abcdef' for c in digest), \
            f"Digest should be lowercase hex: {digest}"
        assert filename.endswith('.blog'), f"Filename should end with .blog: {filename}"


def test_checksums_deterministic():
    """Re-encoding produces same checksums as stored."""
    reader, writer, _, _ = init_toolkit()

    with open('/app/checksums.txt', 'r') as f:
        stored_lines = [l.strip() for l in f.readlines() if l.strip()]

    stored_digests = {}
    for line in stored_lines:
        digest, filename = line.split('  ')
        name = filename.replace('.blog', '')
        stored_digests[name] = digest

    for name in ['app_events', 'metrics', 'audit_trail']:
        header, segments = read_log(reader, name)
        all_recs = flatten_records(segments)
        data = writer.write(all_recs, flags=header.flags)
        digest = hashlib.sha256(data).hexdigest()
        assert digest == stored_digests[name], \
            f"Checksum mismatch for {name}: stored={stored_digests[name]}, computed={digest}"


# ============================================================
# Replayed state
# ============================================================

def test_replayed_state_dir_exists():
    """replayed_state/ directory must exist."""
    assert os.path.isdir('/app/replayed_state'), "replayed_state/ directory not found"


def test_replayed_state_files_exist():
    """All three state files must exist."""
    for name in ['app_events', 'metrics', 'audit_trail']:
        path = f'/app/replayed_state/{name}_state.json'
        assert os.path.exists(path), f"{path} not found"


def test_replayed_state_valid_json():
    """Replayed state files are valid JSON."""
    for name in ['app_events', 'metrics', 'audit_trail']:
        path = f'/app/replayed_state/{name}_state.json'
        with open(path, 'r') as f:
            data = json.load(f)
        assert isinstance(data, dict), f"{name} state should be a dict"


def test_replayed_state_deterministic():
    """Replayed state is deterministic across multiple replays."""
    reader, _, _, _ = init_toolkit()

    for name in ['app_events', 'metrics', 'audit_trail']:
        header, segments = read_log(reader, name)
        hashes = set()
        for _ in range(10):
            from log_toolkit.replayer import LogReplayer
            r = LogReplayer()
            r.replay(segments)
            hashes.add(r.get_state_hash())
        assert len(hashes) == 1, \
            f"{name} replayed state not deterministic: {len(hashes)} variants"


# ============================================================
# End-to-end determinism
# ============================================================

def test_e2e_app_events_deterministic():
    """app_events encoding is deterministic across 10 runs."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')
    all_recs = flatten_records(segments)

    outputs = set()
    for _ in range(10):
        data = writer.write(all_recs, flags=header.flags)
        outputs.add(hashlib.sha256(data).hexdigest())
    assert len(outputs) == 1, f"app_events encoding produced {len(outputs)} different outputs"


def test_e2e_metrics_deterministic():
    """metrics encoding is deterministic across 10 runs."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'metrics')
    all_recs = flatten_records(segments)

    outputs = set()
    for _ in range(10):
        data = writer.write(all_recs, flags=header.flags)
        outputs.add(hashlib.sha256(data).hexdigest())
    assert len(outputs) == 1, f"metrics encoding produced {len(outputs)} different outputs"


def test_e2e_audit_trail_deterministic():
    """audit_trail encoding is deterministic across 10 runs."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'audit_trail')
    all_recs = flatten_records(segments)

    outputs = set()
    for _ in range(10):
        data = writer.write(all_recs, flags=header.flags)
        outputs.add(hashlib.sha256(data).hexdigest())
    assert len(outputs) == 1, f"audit_trail encoding produced {len(outputs)} different outputs"


def test_e2e_app_events_roundtrip():
    """app_events round-trip produces identical bytes."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'app_events')
    all_recs = flatten_records(segments)
    original = writer.write(all_recs, flags=header.flags)
    _, seg2 = reader.read(original)
    recs2 = flatten_records(seg2)
    reencoded = writer.write(recs2, flags=header.flags)
    assert original == reencoded, "app_events round-trip produced different bytes"


def test_e2e_metrics_roundtrip():
    """metrics round-trip produces identical bytes."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'metrics')
    all_recs = flatten_records(segments)
    original = writer.write(all_recs, flags=header.flags)
    _, seg2 = reader.read(original)
    recs2 = flatten_records(seg2)
    reencoded = writer.write(recs2, flags=header.flags)
    assert original == reencoded, "metrics round-trip produced different bytes"


def test_e2e_audit_trail_roundtrip():
    """audit_trail round-trip produces identical bytes."""
    reader, writer, _, _ = init_toolkit()
    header, segments = read_log(reader, 'audit_trail')
    all_recs = flatten_records(segments)
    original = writer.write(all_recs, flags=header.flags)
    _, seg2 = reader.read(original)
    recs2 = flatten_records(seg2)
    reencoded = writer.write(recs2, flags=header.flags)
    assert original == reencoded, "audit_trail round-trip produced different bytes"


# ============================================================
# Cross-process verification
# ============================================================

def test_cross_process_app_events():
    """app_events encoding identical across processes with different PYTHONHASHSEED."""
    _cross_process_check('app_events')


def test_cross_process_metrics():
    """metrics encoding identical across processes with different PYTHONHASHSEED."""
    _cross_process_check('metrics')


def test_cross_process_audit_trail():
    """audit_trail encoding identical across processes with different PYTHONHASHSEED."""
    _cross_process_check('audit_trail')


def _cross_process_check(dataset_name):
    """Helper for cross-process checks."""
    script = f'''
import sys, hashlib
sys.path.insert(0, '/app')
from log_toolkit.reader import LogReader
from log_toolkit.writer import LogWriter
reader = LogReader(verify_checksums=True)
writer = LogWriter()
header, segments = reader.read_from_file('/app/test_data/{dataset_name}.blog')
all_records = []
for seg_id, records in segments:
    all_records.extend(records)
output = writer.write(all_records, flags=header.flags)
print(hashlib.sha256(output).hexdigest())
'''
    hashes = set()
    for seed in ['0', '42', '12345', '99999']:
        env = os.environ.copy()
        env['PYTHONHASHSEED'] = seed
        result = subprocess.run(
            [sys.executable, '-c', script],
            capture_output=True, text=True, env=env
        )
        assert result.returncode == 0, \
            f"Cross-process check failed (seed={seed}): {result.stderr}"
        hashes.add(result.stdout.strip())
    assert len(hashes) == 1, \
        f"Cross-process encoding for {dataset_name} not deterministic: {hashes}"


def test_cross_process_replay_state():
    """Replay state hash is consistent across processes."""
    script = '''
import sys, json
sys.path.insert(0, '/app')
from log_toolkit.reader import LogReader
from log_toolkit.replayer import LogReplayer
reader = LogReader(verify_checksums=True)
results = {}
for name in ['app_events', 'metrics', 'audit_trail']:
    header, segments = reader.read_from_file(f'/app/test_data/{name}.blog')
    replayer = LogReplayer()
    replayer.replay(segments)
    results[name] = replayer.get_state_hash()
print(json.dumps(results))
'''
    all_results = []
    for seed in ['0', '42', '12345']:
        env = os.environ.copy()
        env['PYTHONHASHSEED'] = seed
        result = subprocess.run(
            [sys.executable, '-c', script],
            capture_output=True, text=True, env=env
        )
        assert result.returncode == 0, \
            f"Cross-process replay failed (seed={seed}): {result.stderr}"
        all_results.append(json.loads(result.stdout.strip()))

    for name in ['app_events', 'metrics', 'audit_trail']:
        hashes = set(r[name] for r in all_results)
        assert len(hashes) == 1, \
            f"Cross-process replay state for {name} not deterministic: {hashes}"


# ============================================================
# Source code integrity checks
# ============================================================

def test_no_eval_exec():
    """No use of eval() or exec() in toolkit."""
    for filename in ['writer.py', 'reader.py', 'replayer.py', 'merger.py',
                     'checksum.py', 'log_format.py']:
        src = get_non_comment_lines(get_source(f'/app/log_toolkit/{filename}'))
        assert 'eval(' not in src, f"{filename} should not use eval()"
        assert 'exec(' not in src, f"{filename} should not use exec()"


def test_no_pickle():
    """No use of pickle in toolkit."""
    for filename in ['writer.py', 'reader.py', 'replayer.py', 'merger.py',
                     'checksum.py', 'log_format.py']:
        src = get_source(f'/app/log_toolkit/{filename}')
        assert 'import pickle' not in src, f"{filename} should not use pickle"


# ============================================================
# Format checks
# ============================================================

def test_file_header_magic():
    """Written files start with BLOG magic bytes."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    records = [LogRecord(1000, "test", b"v", RecordType.INSERT)]
    data = writer.write(records)
    assert data[:4] == b'\x42\x4C\x4F\x47', f"Magic should be BLOG, got {data[:4].hex()}"


def test_file_header_version():
    """Written files have version 1."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter()
    records = [LogRecord(1000, "test", b"v", RecordType.INSERT)]
    data = writer.write(records)
    version = struct.unpack_from('>H', data, 4)[0]
    assert version == 1, f"Version should be 1, got {version}"


def test_segment_count_correct():
    """Header segment count matches actual segments."""
    from log_toolkit.writer import LogWriter
    from log_toolkit.reader import LogReader
    from log_toolkit.log_format import LogRecord, RecordType

    writer = LogWriter(records_per_segment=5)
    reader = LogReader(verify_checksums=True)

    records = [LogRecord(i * 1000, f"key_{i}", b"v", RecordType.INSERT) for i in range(12)]
    data = writer.write(records)
    header, segments = reader.read(data)
    assert header.segment_count == 3, f"Expected 3 segments, got {header.segment_count}"
    assert len(segments) == 3
