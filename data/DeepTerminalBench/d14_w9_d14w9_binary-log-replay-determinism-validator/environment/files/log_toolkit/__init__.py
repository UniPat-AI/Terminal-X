"""Binary Log Toolkit - Custom binary log format for structured event logging."""

from .log_format import RecordType, LogHeader, MAGIC_BYTES, FORMAT_VERSION
from .writer import LogWriter
from .reader import LogReader
from .replayer import LogReplayer
from .merger import LogMerger
from .checksum import compute_segment_checksum, verify_segment_checksum
