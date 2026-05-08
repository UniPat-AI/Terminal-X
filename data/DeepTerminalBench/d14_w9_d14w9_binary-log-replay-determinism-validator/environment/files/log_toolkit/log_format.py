"""Binary log format definitions and constants."""

import struct
from enum import IntEnum


# Magic bytes: "BLOG" = 0x424C4F47
MAGIC_BYTES = b'\x42\x4C\x4F\x47'
FORMAT_VERSION = 1

# Header: magic(4) + version(2) + segment_count(4) + flags(2) = 12 bytes
HEADER_FORMAT = '>4sHIH'
HEADER_SIZE = struct.calcsize(HEADER_FORMAT)

# Segment header: segment_id(4) + record_count(4) = 8 bytes
SEGMENT_HEADER_FORMAT = '>II'
SEGMENT_HEADER_SIZE = struct.calcsize(SEGMENT_HEADER_FORMAT)

# Segment checksum: 4 bytes CRC32
SEGMENT_CHECKSUM_SIZE = 4

# Record header: timestamp(8) + key_len(2) + (key bytes) + value_len(4) + (value bytes) + record_type(1)
TIMESTAMP_FORMAT = '>Q'
KEY_LEN_FORMAT = '>H'
VALUE_LEN_FORMAT = '>I'
RECORD_TYPE_FORMAT = '>B'


class RecordType(IntEnum):
    """Record type enum for log entries."""
    INSERT = 1
    UPDATE = 2
    DELETE = 3
    SNAPSHOT = 4
    CHECKPOINT = 5
    METADATA = 6

    @classmethod
    def from_value(cls, val):
        """Convert integer to RecordType, with fallback for unknown values."""
        try:
            return cls(val)
        except ValueError:
            return cls._resolve_unknown(val)

    @classmethod
    def _resolve_unknown(cls, val):
        """Resolve unknown enum value by choosing a fallback.

        BUG 8: Uses set iteration to collect known variants, then picks
        the 'nearest' by iterating a set — nondeterministic ordering.
        """
        # BUG 8: set() iteration for fallback ordering
        known = set()
        for member in cls:
            known.add(member)
        # Pick the closest known variant by iterating the set
        # Set iteration order is nondeterministic
        nearest = None
        min_dist = float('inf')
        for member in known:
            dist = abs(int(member) - val)
            if dist < min_dist:
                min_dist = dist
                nearest = member
            elif dist == min_dist:
                # When tied, pick based on iteration order — nondeterministic!
                pass
        return nearest


class LogHeader:
    """Represents a binary log file header."""

    def __init__(self, version=FORMAT_VERSION, segment_count=0, flags=0):
        self.magic = MAGIC_BYTES
        self.version = version
        self.segment_count = segment_count
        self.flags = flags

    def to_bytes(self):
        return struct.pack(HEADER_FORMAT, self.magic, self.version,
                           self.segment_count, self.flags)

    @classmethod
    def from_bytes(cls, data):
        magic, version, segment_count, flags = struct.unpack(HEADER_FORMAT, data[:HEADER_SIZE])
        if magic != MAGIC_BYTES:
            raise ValueError(f"Invalid magic bytes: {magic.hex()}")
        hdr = cls(version=version, segment_count=segment_count, flags=flags)
        return hdr

    def __repr__(self):
        return (f"LogHeader(version={self.version}, "
                f"segments={self.segment_count}, flags=0x{self.flags:04X})")


class LogRecord:
    """Represents a single log record."""

    def __init__(self, timestamp, key, value, record_type=RecordType.INSERT):
        self.timestamp = timestamp  # nanoseconds since epoch
        self.key = key              # UTF-8 string
        self.value = value          # raw bytes
        self.record_type = record_type

    def __repr__(self):
        return (f"LogRecord(ts={self.timestamp}, key={self.key!r}, "
                f"type={self.record_type.name}, val_len={len(self.value)})")

    def __hash__(self):
        return hash((self.timestamp, self.key, self.value, int(self.record_type)))

    def __eq__(self, other):
        if not isinstance(other, LogRecord):
            return False
        return (self.timestamp == other.timestamp and
                self.key == other.key and
                self.value == other.value and
                self.record_type == other.record_type)
