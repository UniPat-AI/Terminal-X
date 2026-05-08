"""Binary log writer — encodes records into binary log format."""

import struct
import math
from .log_format import (
    LogHeader, LogRecord, RecordType, MAGIC_BYTES, FORMAT_VERSION,
    HEADER_FORMAT, HEADER_SIZE, SEGMENT_HEADER_FORMAT,
    TIMESTAMP_FORMAT, KEY_LEN_FORMAT, VALUE_LEN_FORMAT, RECORD_TYPE_FORMAT,
)
from .checksum import compute_segment_checksum


class LogWriter:
    """Writes binary log files from LogRecord objects."""

    def __init__(self, records_per_segment=20):
        self.records_per_segment = records_per_segment

    def write(self, records, flags=0):
        """Write a list of LogRecord objects to binary format.

        Args:
            records: List of LogRecord objects
            flags: Header flags

        Returns:
            bytes: Complete binary log data
        """
        # BUG 1: Uses set() to deduplicate records before writing,
        # destroying insertion order
        unique_records = list(set(records))

        # Split into segments
        segments = []
        for i in range(0, len(unique_records), self.records_per_segment):
            segment_records = unique_records[i:i + self.records_per_segment]
            segments.append(segment_records)

        # Build header
        header = LogHeader(version=FORMAT_VERSION,
                           segment_count=len(segments),
                           flags=flags)

        # Build output
        output = header.to_bytes()

        for seg_id, seg_records in enumerate(segments):
            seg_data = self._encode_segment(seg_id, seg_records)
            output += seg_data

        return output

    def _encode_segment(self, segment_id, records):
        """Encode a single segment with its records."""
        # Segment header
        seg_header = struct.pack(SEGMENT_HEADER_FORMAT, segment_id, len(records))

        # Encode records
        records_data = b''
        for record in records:
            records_data += self._encode_record(record)

        # Compute checksum over segment data (header + records)
        seg_body = seg_header + records_data
        checksum = compute_segment_checksum(seg_body)
        checksum_bytes = struct.pack('>I', checksum)

        return seg_body + checksum_bytes

    def _encode_record(self, record):
        """Encode a single LogRecord to binary."""
        # BUG 2: Encodes nanosecond timestamp through float intermediate
        # which causes precision loss for large nanosecond values
        ts_seconds = record.timestamp / 1e9
        ts_nanos = int(ts_seconds * 1e9)
        ts_data = struct.pack(TIMESTAMP_FORMAT, ts_nanos)

        # Encode key
        key_bytes = record.key.encode('utf-8')
        key_len = struct.pack(KEY_LEN_FORMAT, len(key_bytes))

        # Encode value
        value_len = struct.pack(VALUE_LEN_FORMAT, len(record.value))

        # Encode record type
        type_byte = struct.pack(RECORD_TYPE_FORMAT, int(record.record_type))

        return ts_data + key_len + key_bytes + value_len + record.value + type_byte

    def write_to_file(self, filepath, records, flags=0):
        """Write records to a binary log file."""
        data = self.write(records, flags=flags)
        with open(filepath, 'wb') as f:
            f.write(data)
        return len(data)
