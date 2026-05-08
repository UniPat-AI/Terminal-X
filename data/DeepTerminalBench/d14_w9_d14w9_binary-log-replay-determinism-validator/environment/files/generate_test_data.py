"""Generate test binary log files for determinism verification."""

import struct
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from log_toolkit.log_format import (
    LogHeader, LogRecord, RecordType, FORMAT_VERSION,
    HEADER_FORMAT, SEGMENT_HEADER_FORMAT, TIMESTAMP_FORMAT,
    KEY_LEN_FORMAT, VALUE_LEN_FORMAT, RECORD_TYPE_FORMAT,
    HEADER_SIZE,
)
import zlib


def compute_crc32_checksum(segment_data):
    """Compute a correct CRC32 checksum (what the fixed code should produce)."""
    crc = 0
    chunk_size = 64
    for i in range(0, len(segment_data), chunk_size):
        chunk = segment_data[i:i + chunk_size]
        crc = zlib.crc32(chunk, crc)
    return crc & 0xFFFFFFFF


def encode_record_raw(timestamp, key, value, record_type):
    """Encode a record to raw bytes (no bugs)."""
    ts_data = struct.pack('>Q', timestamp)
    key_bytes = key.encode('utf-8')
    key_len = struct.pack('>H', len(key_bytes))
    value_len = struct.pack('>I', len(value))
    type_byte = struct.pack('>B', record_type)
    return ts_data + key_len + key_bytes + value_len + value + type_byte


def write_blog_file(filepath, records_data, records_per_segment=20):
    """Write a .blog file with correct checksums.

    records_data: list of (timestamp, key, value_bytes, record_type_int) tuples
    """
    # Split into segments
    segments_raw = []
    for i in range(0, len(records_data), records_per_segment):
        chunk = records_data[i:i + records_per_segment]
        segments_raw.append(chunk)

    # Build header
    header = struct.pack(HEADER_FORMAT, b'\x42\x4C\x4F\x47', FORMAT_VERSION,
                         len(segments_raw), 0)

    output = header

    for seg_id, seg_records in enumerate(segments_raw):
        seg_header = struct.pack(SEGMENT_HEADER_FORMAT, seg_id, len(seg_records))
        records_bytes = b''
        for ts, key, value, rtype in seg_records:
            records_bytes += encode_record_raw(ts, key, value, rtype)

        seg_body = seg_header + records_bytes
        checksum = compute_crc32_checksum(seg_body)
        checksum_bytes = struct.pack('>I', checksum)
        output += seg_body + checksum_bytes

    with open(filepath, 'wb') as f:
        f.write(output)

    return len(output)


def generate_app_events():
    """Generate app_events.blog with 60 records."""
    records = []

    # Various app events with diverse keys and timestamps
    base_ts = 1700000000000000000  # ~2023-11-14 in nanoseconds

    events = [
        ("user.login", b'{"user_id": "alice", "ip": "192.168.1.10"}', RecordType.INSERT),
        ("user.login", b'{"user_id": "bob", "ip": "10.0.0.5"}', RecordType.INSERT),
        ("session.create", b'{"session": "s001", "user": "alice"}', RecordType.INSERT),
        ("session.create", b'{"session": "s002", "user": "bob"}', RecordType.INSERT),
        ("page.view", b'{"path": "/dashboard", "user": "alice"}', RecordType.INSERT),
        ("page.view", b'{"path": "/settings", "user": "bob"}', RecordType.INSERT),
        ("api.call", b'{"endpoint": "/api/v1/users", "method": "GET"}', RecordType.INSERT),
        ("api.call", b'{"endpoint": "/api/v1/orders", "method": "POST"}', RecordType.INSERT),
        ("cache.hit", b'{"key": "user:alice:profile", "ttl": 300}', RecordType.INSERT),
        ("cache.miss", b'{"key": "user:charlie:profile"}', RecordType.INSERT),
        ("db.query", b'{"table": "users", "rows": 42}', RecordType.INSERT),
        ("db.query", b'{"table": "orders", "rows": 156}', RecordType.INSERT),
        ("error.500", b'{"path": "/api/v1/payments", "msg": "timeout"}', RecordType.INSERT),
        ("queue.push", b'{"queue": "emails", "size": 1024}', RecordType.INSERT),
        ("queue.pop", b'{"queue": "emails", "item": "welcome_alice"}', RecordType.INSERT),
    ]

    # Add 60 records with incrementing timestamps
    for i in range(60):
        evt = events[i % len(events)]
        key = evt[0]
        # Add sequence number to value
        base_val = json.loads(evt[1])
        base_val['seq'] = i
        value = json.dumps(base_val).encode('utf-8')
        ts = base_ts + i * 1000000  # 1ms apart
        rtype = int(evt[2])

        # Add some concurrent timestamps (same ts for pairs)
        if i >= 30 and i < 40:
            ts = base_ts + 30 * 1000000  # all these share same ts

        # Add some checkpoints
        if i == 19:
            rtype = int(RecordType.CHECKPOINT)
            key = "checkpoint.1"
            value = b'{"state": "segment_0_complete"}'
        if i == 39:
            rtype = int(RecordType.CHECKPOINT)
            key = "checkpoint.2"
            value = b'{"state": "segment_1_complete"}'
        if i == 59:
            rtype = int(RecordType.CHECKPOINT)
            key = "checkpoint.3"
            value = b'{"state": "segment_2_complete"}'

        # Add some deletes
        if i in (25, 45):
            rtype = int(RecordType.DELETE)
            key = "cache.hit" if i == 25 else "cache.miss"
            value = b''

        # Add some updates
        if i in (22, 42):
            rtype = int(RecordType.UPDATE)
            key = "user.login"
            value = json.dumps({"user_id": "alice", "ip": "192.168.1.20", "updated": True, "seq": i}).encode('utf-8')

        # Add some metadata
        if i == 0:
            rtype = int(RecordType.METADATA)
            key = "log.version"
            value = b'1.0'

        # Use large nanosecond timestamps that trigger precision loss
        if i >= 50 and i < 55:
            ts = 9007199254740993 + i  # > 2^53, triggers float precision loss

        records.append((ts, key, value, rtype))

    return records


def generate_metrics():
    """Generate metrics.blog with 55 records."""
    records = []
    base_ts = 1700100000000000000

    metric_names = [
        "cpu.usage", "mem.used", "disk.io.read", "disk.io.write",
        "net.rx.bytes", "net.tx.bytes", "proc.count", "load.avg.1m",
        "swap.used", "connections.active", "gc.pause.ms",
    ]

    for i in range(55):
        name = metric_names[i % len(metric_names)]
        value_num = 50.0 + (i * 3.7) % 100
        ts = base_ts + i * 500000000  # 500ms apart

        value = json.dumps({"metric": name, "value": value_num, "host": f"srv-{i % 4:02d}"}).encode('utf-8')
        rtype = int(RecordType.INSERT)

        # Add concurrent metrics
        if i >= 20 and i < 28:
            ts = base_ts + 20 * 500000000  # all share same ts

        # Large timestamps
        if i >= 45 and i < 50:
            ts = 9007199254740993 + i * 7

        # Checkpoints
        if i == 27:
            rtype = int(RecordType.CHECKPOINT)
            name = "metrics.checkpoint.1"
            value = b'{"collected": 28}'

        if i == 54:
            rtype = int(RecordType.CHECKPOINT)
            name = "metrics.checkpoint.2"
            value = b'{"collected": 55}'

        # Some updates
        if i in (15, 35):
            rtype = int(RecordType.UPDATE)
            name = "cpu.usage"
            value = json.dumps({"metric": "cpu.usage", "value": 99.5, "host": "srv-00", "alert": True}).encode('utf-8')

        # Metadata
        if i == 0:
            rtype = int(RecordType.METADATA)
            name = "metrics.source"
            value = b'prometheus-exporter'

        # Use unknown record type to trigger bug 8
        if i == 10:
            rtype = 7  # Unknown type, triggers RecordType._resolve_unknown

        records.append((ts, name, value, rtype))

    return records


def generate_audit_trail():
    """Generate audit_trail.blog with 52 records."""
    records = []
    base_ts = 1700200000000000000

    actions = [
        "auth.login", "auth.logout", "data.read", "data.write",
        "config.change", "perm.grant", "perm.revoke", "audit.export",
        "backup.create", "backup.restore", "user.create", "user.delete",
    ]

    for i in range(52):
        action = actions[i % len(actions)]
        actor = f"admin-{i % 3}"
        target = f"resource-{i % 7:03d}"
        ts = base_ts + i * 2000000000  # 2 seconds apart

        value = json.dumps({
            "action": action,
            "actor": actor,
            "target": target,
            "result": "success" if i % 5 != 0 else "denied",
            "seq": i,
        }).encode('utf-8')
        rtype = int(RecordType.INSERT)

        # Concurrent audit events
        if i >= 10 and i < 18:
            ts = base_ts + 10 * 2000000000

        # Large timestamps
        if i >= 40 and i < 45:
            ts = 9007199254740993 + i * 13

        # Checkpoints
        if i == 25:
            rtype = int(RecordType.CHECKPOINT)
            action = "audit.checkpoint.1"
            value = b'{"audited": 26}'
        if i == 51:
            rtype = int(RecordType.CHECKPOINT)
            action = "audit.checkpoint.2"
            value = b'{"audited": 52}'

        # Deletes
        if i in (30, 40):
            rtype = int(RecordType.DELETE)

        # Updates
        if i in (20, 35):
            rtype = int(RecordType.UPDATE)

        # Metadata
        if i == 1:
            rtype = int(RecordType.METADATA)
            action = "audit.policy"
            value = b'retain-90-days'

        # Unknown record type to trigger bug 8
        if i == 48:
            rtype = 7

        records.append((ts, action, value, rtype))

    return records


def main():
    test_data_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'test_data')
    os.makedirs(test_data_dir, exist_ok=True)

    app_records = generate_app_events()
    metrics_records = generate_metrics()
    audit_records = generate_audit_trail()

    s1 = write_blog_file(os.path.join(test_data_dir, 'app_events.blog'), app_records)
    s2 = write_blog_file(os.path.join(test_data_dir, 'metrics.blog'), metrics_records)
    s3 = write_blog_file(os.path.join(test_data_dir, 'audit_trail.blog'), audit_records)

    print(f"Generated app_events.blog: {s1} bytes, {len(app_records)} records")
    print(f"Generated metrics.blog: {s2} bytes, {len(metrics_records)} records")
    print(f"Generated audit_trail.blog: {s3} bytes, {len(audit_records)} records")


if __name__ == '__main__':
    main()
