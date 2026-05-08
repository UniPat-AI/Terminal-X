"""Log Parser Module - Parses logs in syslog, JSONL, and CSV formats."""

import re
import csv
import json
import io
from datetime import datetime
from dataclasses import dataclass, field
from typing import List, Optional


@dataclass
class LogEntry:
    timestamp: datetime
    level: str
    service: str
    message: str
    source_file: str
    raw_line: str = ""
    extra_data: dict = field(default_factory=dict)


# BUG 1: Syslog priority regex uses [0-9] instead of [0-9]+ — fails on multi-digit priorities
SYSLOG_PATTERN = re.compile(
    r'^<([0-9])>\s*'                          # priority (BUG: single digit only)
    r'(\w{3}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+'  # timestamp
    r'(\S+)\s+'                                # hostname
    r'(\S+?)(?:\[(\d+)\])?:\s+'               # app[pid]
    r'(.+)$'                                   # message
)

SYSLOG_PATTERN_ALT = re.compile(
    r'^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})?)\s+'
    r'(\S+)\s+'
    r'(\S+?)(?:\[(\d+)\])?:\s+'
    r'(.+)$'
)


def parse_syslog_line(line: str, source_file: str) -> Optional[LogEntry]:
    """Parse a single syslog-format line."""
    line = line.strip()
    if not line:
        return None

    match = SYSLOG_PATTERN.match(line)
    if match:
        priority, timestamp_str, hostname, app, pid, message = match.groups()
        # Derive level from priority
        priority_val = int(priority)
        severity = priority_val % 8
        level_map = {0: 'EMERGENCY', 1: 'ALERT', 2: 'CRITICAL', 3: 'ERROR',
                     4: 'WARNING', 5: 'NOTICE', 6: 'INFO', 7: 'DEBUG'}
        level = level_map.get(severity, 'INFO')

        try:
            current_year = datetime.now().year
            timestamp = datetime.strptime(f"{current_year} {timestamp_str}", "%Y %b %d %H:%M:%S")
        except ValueError:
            timestamp = datetime.now()

        return LogEntry(
            timestamp=timestamp,
            level=level,
            service=app,
            message=message,
            source_file=source_file,
            raw_line=line,
            extra_data={'hostname': hostname, 'pid': pid, 'priority': priority_val}
        )

    match_alt = SYSLOG_PATTERN_ALT.match(line)
    if match_alt:
        timestamp_str, hostname, app, pid, message = match_alt.groups()
        try:
            timestamp = datetime.fromisoformat(timestamp_str.replace('Z', '+00:00'))
            timestamp = timestamp.replace(tzinfo=None)
        except ValueError:
            timestamp = datetime.now()

        level = 'INFO'
        for lvl in ('EMERGENCY', 'ALERT', 'CRITICAL', 'ERROR', 'WARNING', 'NOTICE', 'DEBUG'):
            if lvl.lower() in message.lower()[:50]:
                level = lvl
                break

        return LogEntry(
            timestamp=timestamp, level=level, service=app,
            message=message, source_file=source_file, raw_line=line,
            extra_data={'hostname': hostname, 'pid': pid}
        )

    return None


def parse_jsonl_line(line: str, source_file: str) -> Optional[LogEntry]:
    """Parse a single JSON Lines format line."""
    line = line.strip()
    if not line:
        return None

    try:
        data = json.loads(line)
    except json.JSONDecodeError:
        return None

    timestamp_str = data.get('timestamp', '')
    try:
        timestamp = datetime.fromisoformat(timestamp_str.replace('Z', '+00:00'))
        timestamp = timestamp.replace(tzinfo=None)
    except (ValueError, AttributeError):
        timestamp = datetime.now()

    return LogEntry(
        timestamp=timestamp,
        level=data.get('level', 'INFO').upper(),
        service=data.get('service', 'unknown'),
        message=data.get('message', ''),
        source_file=source_file,
        raw_line=line,
        extra_data={k: v for k, v in data.items()
                    if k not in ('timestamp', 'level', 'service', 'message')}
    )


def parse_csv_file(filepath: str) -> List[LogEntry]:
    """Parse a CSV log file."""
    entries = []
    try:
        with open(filepath, 'r', encoding='utf-8') as f:
            # BUG 2: Uses semicolon delimiter instead of comma
            reader = csv.DictReader(f, delimiter=';')
            for row in reader:
                timestamp_str = row.get('timestamp', '').strip()
                try:
                    timestamp = datetime.fromisoformat(timestamp_str)
                except (ValueError, AttributeError):
                    timestamp = datetime.now()

                level = row.get('level', 'INFO').strip().upper()
                service = row.get('service', 'unknown').strip()
                message = row.get('message', '').strip()
                extra = row.get('extra_data', '').strip()

                extra_dict = {}
                if extra:
                    try:
                        extra_dict = json.loads(extra)
                    except json.JSONDecodeError:
                        extra_dict = {'raw_extra': extra}

                entries.append(LogEntry(
                    timestamp=timestamp,
                    level=level if level else 'INFO',
                    service=service if service else 'unknown',
                    message=message,
                    source_file=filepath,
                    raw_line=str(row),
                    extra_data=extra_dict
                ))
    except FileNotFoundError:
        pass

    return entries


def parse_syslog_file(filepath: str) -> List[LogEntry]:
    """Parse a syslog-format file."""
    entries = []
    failed = 0
    try:
        with open(filepath, 'r', encoding='utf-8') as f:
            for line in f:
                entry = parse_syslog_line(line, filepath)
                if entry:
                    entries.append(entry)
                elif line.strip():
                    failed += 1
    except FileNotFoundError:
        pass

    if failed > 0:
        import sys
        print(f"WARNING: {failed} lines failed to parse in {filepath}", file=sys.stderr)

    return entries


def parse_jsonl_file(filepath: str) -> List[LogEntry]:
    """Parse a JSON Lines file."""
    entries = []
    try:
        with open(filepath, 'r', encoding='utf-8') as f:
            for line in f:
                entry = parse_jsonl_line(line, filepath)
                if entry:
                    entries.append(entry)
    except FileNotFoundError:
        pass

    return entries


def parse_log_file(filepath: str) -> List[LogEntry]:
    """Auto-detect format and parse a log file."""
    if filepath.endswith('.jsonl') or filepath.endswith('.json'):
        return parse_jsonl_file(filepath)
    elif filepath.endswith('.csv'):
        return parse_csv_file(filepath)
    else:
        return parse_syslog_file(filepath)
