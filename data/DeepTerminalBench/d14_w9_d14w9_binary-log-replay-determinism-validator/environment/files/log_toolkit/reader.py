"""Binary log reader — decodes binary log format back to records."""

import struct
from .log_format import (
    LogHeader, LogRecord, RecordType,
    HEADER_SIZE, SEGMENT_HEADER_FORMAT, SEGMENT_HEADER_SIZE,
    TIMESTAMP_FORMAT, KEY_LEN_FORMAT, VALUE_LEN_FORMAT, RECORD_TYPE_FORMAT,
)
from .checksum import verify_segment_checksum


class LogReader:
    """Reads binary log files and yields LogRecord objects."""

    def __init__(self, verify_checksums=True):
        self.verify_checksums = verify_checksums

    def read(self, data):
        """Read binary log data and return header + list of (segment_id, records) tuples.

        Args:
            data: bytes of the complete binary log

        Returns:
            Tuple of (LogHeader, list of (segment_id, list of LogRecord))
        """
        header = LogHeader.from_bytes(data[:HEADER_SIZE])
        offset = HEADER_SIZE

        segments = []
        for _ in range(header.segment_count):
            seg_id, records, new_offset = self._read_segment(data, offset)
            segments.append((seg_id, records))
            offset = new_offset

        return header, segments

    def _read_segment(self, data, offset):
        """Read a single segment from the data."""
        # Read segment header
        seg_id, record_count = struct.unpack_from(SEGMENT_HEADER_FORMAT, data, offset)
        seg_header_end = offset + SEGMENT_HEADER_SIZE

        # Read records
        records = []
        pos = seg_header_end
        for _ in range(record_count):
            record, pos = self._read_record(data, pos)
            records.append(record)

        # Read and verify checksum
        checksum = struct.unpack_from('>I', data, pos)[0]
        seg_body = data[offset:pos]

        if self.verify_checksums:
            if not verify_segment_checksum(seg_body, checksum):
                raise ValueError(f"Segment {seg_id} checksum verification failed")

        return seg_id, records, pos + 4

    def _read_record(self, data, offset):
        """Read a single record from the data.

        BUG 3: Uses dict() on field tuples without preserving the binary
        format field order. When fields are extracted, they're stored as
        a dict keyed by field name, and the iteration order of the dict
        reconstruction affects how the LogRecord is built.
        """
        pos = offset

        # Read timestamp (8 bytes nanoseconds)
        ts_nanos = struct.unpack_from(TIMESTAMP_FORMAT, data, pos)[0]
        pos += 8

        # Read key
        key_len = struct.unpack_from(KEY_LEN_FORMAT, data, pos)[0]
        pos += 2
        key = data[pos:pos + key_len].decode('utf-8')
        pos += key_len

        # Read value
        value_len = struct.unpack_from(VALUE_LEN_FORMAT, data, pos)[0]
        pos += 4
        value = data[pos:pos + value_len]
        pos += value_len

        # Read record type
        record_type_val = struct.unpack_from(RECORD_TYPE_FORMAT, data, pos)[0]
        pos += 1

        # BUG 3: Store fields in a dict, then reconstruct — dict() on
        # an unordered set of tuples loses the binary format order
        fields = set()
        fields.add(('timestamp', ts_nanos))
        fields.add(('key', key))
        fields.add(('value', value))
        fields.add(('record_type', record_type_val))

        field_dict = dict(fields)

        record = LogRecord(
            timestamp=field_dict['timestamp'],
            key=field_dict['key'],
            value=field_dict['value'],
            record_type=RecordType.from_value(field_dict['record_type']),
        )

        return record, pos

    def read_from_file(self, filepath):
        """Read a binary log file."""
        with open(filepath, 'rb') as f:
            data = f.read()
        return self.read(data)
