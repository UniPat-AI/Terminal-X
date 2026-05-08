"""Log parser module - currently handles only syslog format."""

import re
from datetime import datetime


class LogEntry:
    """Represents a single parsed log entry."""

    def __init__(self, timestamp, service, level, message,
                 request_id=None, trace_id=None, session_id=None,
                 source_file=None, original_line=None, response_time_ms=None):
        self.timestamp = timestamp
        self.service = service
        self.level = level
        self.message = message
        self.request_id = request_id
        self.trace_id = trace_id
        self.session_id = session_id
        self.source_file = source_file
        self.original_line = original_line
        self.response_time_ms = response_time_ms

    def to_dict(self):
        return {
            "timestamp": self.timestamp,
            "service": self.service,
            "level": self.level,
            "message": self.message,
            "request_id": self.request_id,
            "trace_id": self.trace_id,
            "session_id": self.session_id,
            "source_file": self.source_file,
            "original_line": self.original_line,
            "response_time_ms": self.response_time_ms,
        }


# Syslog pattern: MMM DD HH:MM:SS hostname service[pid]: message
SYSLOG_PATTERN = re.compile(
    r'^(\w{3}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+(\S+)\s+(\S+?)(?:\[(\d+)\])?:\s+(.*)'
)


class LogParser:
    """Parses log files into LogEntry objects.

    Currently supports only syslog format.
    TODO: Add support for JSON lines, Apache Combined, and CSV formats.
    """

    def __init__(self):
        self.malformed_count = 0
        self._entries = []

    def parse_file(self, filepath):
        """Parse a log file and return a list of LogEntry objects."""
        entries = []
        try:
            with open(filepath, 'r') as f:
                for line in f:
                    line = line.rstrip('\n')
                    if not line:
                        continue
                    entry = self._parse_syslog_line(line, filepath)
                    if entry:
                        entries.append(entry)
                    else:
                        self.malformed_count += 1
        except FileNotFoundError:
            pass
        self._entries.extend(entries)
        return entries

    def _parse_syslog_line(self, line, filepath):
        """Parse a single syslog format line."""
        m = SYSLOG_PATTERN.match(line)
        if not m:
            return None
        ts_str, hostname, service_raw, pid, message = m.groups()
        service = service_raw.split('/')[0] if '/' in service_raw else service_raw
        level = "INFO"
        msg_lower = message.lower()
        if "error" in msg_lower or "fail" in msg_lower or "exception" in msg_lower:
            level = "ERROR"
        elif "warn" in msg_lower:
            level = "WARN"
        elif "debug" in msg_lower:
            level = "DEBUG"
        # Extract request_id if present
        req_match = re.search(r'request_id=(\S+)', message)
        request_id = req_match.group(1) if req_match else None
        return LogEntry(
            timestamp=ts_str,
            service=service,
            level=level,
            message=message,
            request_id=request_id,
            source_file=filepath,
            original_line=line,
        )

    def get_all_entries(self):
        """Return all parsed entries."""
        return self._entries

    def get_malformed_count(self):
        """Return count of malformed lines."""
        return self.malformed_count
