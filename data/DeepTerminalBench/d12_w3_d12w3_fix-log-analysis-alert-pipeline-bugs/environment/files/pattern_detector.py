"""Pattern Detector Module - Detects anomaly patterns in log streams."""

from datetime import datetime, timedelta
from dataclasses import dataclass, field
from typing import List, Dict, Optional, Tuple
from collections import defaultdict


@dataclass
class Detection:
    pattern_type: str       # rate_spike, error_burst, repeated_message, pattern_match
    severity: str           # critical, high, medium, low
    affected_entries: int
    details: dict = field(default_factory=dict)
    timestamp: datetime = field(default_factory=datetime.now)


def detect_rate_spikes(entries, window_minutes=5, history_windows=6):
    """Detect rate spikes: when current window volume exceeds 2x rolling average.

    Args:
        entries: List of LogEntry objects (sorted by timestamp)
        window_minutes: Size of each time window in minutes
        history_windows: Number of historical windows for rolling average
    """
    if not entries or len(entries) < 10:
        return []

    detections = []
    window_delta = timedelta(minutes=window_minutes)

    # Bucket entries into time windows
    min_time = min(e.timestamp for e in entries)
    max_time = max(e.timestamp for e in entries)

    windows = []
    current_start = min_time
    while current_start <= max_time:
        window_end = current_start + window_delta
        count = sum(1 for e in entries if current_start <= e.timestamp < window_end)
        windows.append((current_start, count))
        current_start = window_end

    # Check each window against rolling average of previous windows
    for i in range(history_windows, len(windows)):
        current_count = windows[i][1]
        current_start = windows[i][0]

        # Calculate rolling average of previous windows
        history_start = max(0, i - history_windows)
        history_counts = [windows[j][1] for j in range(history_start, i)]

        if not history_counts:
            continue

        # BUG 3: Divides by (window_count - 1) instead of window_count for average
        window_count = len(history_counts)
        if window_count <= 1:
            avg = history_counts[0] if history_counts else 0
        else:
            avg = sum(history_counts) / (window_count - 1)

        # BUG 3 (part 2): Uses >= instead of > for the 2x threshold
        if avg > 0 and current_count >= 2 * avg:
            severity = 'critical' if current_count >= 4 * avg else 'high'
            detections.append(Detection(
                pattern_type='rate_spike',
                severity=severity,
                affected_entries=current_count,
                details={
                    'window_start': current_start.isoformat(),
                    'current_count': current_count,
                    'rolling_average': round(avg, 2),
                    'spike_ratio': round(current_count / avg, 2) if avg > 0 else 0
                },
                timestamp=current_start
            ))

    return detections


def detect_error_bursts(entries, threshold=5, window_minutes=10):
    """Detect error bursts: too many error-level logs in a time window."""
    if not entries:
        return []

    error_entries = [e for e in entries if e.level in ('ERROR', 'CRITICAL', 'EMERGENCY', 'ALERT')]
    if len(error_entries) < threshold:
        return []

    detections = []
    window_delta = timedelta(minutes=window_minutes)

    # Sliding window
    for i, entry in enumerate(error_entries):
        window_end = entry.timestamp + window_delta
        window_errors = [e for e in error_entries[i:] if e.timestamp <= window_end]

        if len(window_errors) >= threshold:
            services = set(e.service for e in window_errors)
            severity = 'critical' if len(window_errors) >= threshold * 2 else 'high'
            detections.append(Detection(
                pattern_type='error_burst',
                severity=severity,
                affected_entries=len(window_errors),
                details={
                    'window_start': entry.timestamp.isoformat(),
                    'window_end': window_end.isoformat(),
                    'error_count': len(window_errors),
                    'services': list(services),
                    'threshold': threshold
                },
                timestamp=entry.timestamp
            ))
            break  # Report first burst only

    return detections


def detect_repeated_messages(entries, min_count=5, window_minutes=30):
    """Detect repeated messages within a time window."""
    if not entries:
        return []

    detections = []
    window_delta = timedelta(minutes=window_minutes)

    # Group by time windows
    min_time = min(e.timestamp for e in entries)
    max_time = max(e.timestamp for e in entries)

    current_start = min_time
    while current_start <= max_time:
        window_end = current_start + window_delta
        window_entries = [e for e in entries if current_start <= e.timestamp < window_end]

        # BUG 4: Includes timestamp in comparison key AND uses case-sensitive matching
        # This makes it nearly impossible to detect repeated messages
        msg_counts = defaultdict(list)
        for e in window_entries:
            key = f"{e.timestamp.isoformat()}_{e.message}"  
            msg_counts[key].append(e)

        for key, group in msg_counts.items():
            if len(group) >= min_count:
                detections.append(Detection(
                    pattern_type='repeated_message',
                    severity='medium',
                    affected_entries=len(group),
                    details={
                        'message': group[0].message,
                        'count': len(group),
                        'window_start': current_start.isoformat(),
                        'services': list(set(e.service for e in group))
                    },
                    timestamp=current_start
                ))

        current_start = window_end

    return detections


def detect_pattern_matches(entries, patterns):
    """Match log messages against configured regex patterns."""
    import re

    if not entries or not patterns:
        return []

    detections = []
    compiled_patterns = []

    for pat in patterns:
        try:
            compiled_patterns.append({
                'name': pat.get('name', 'unnamed'),
                'regex': re.compile(pat['pattern']),
                'severity': pat.get('severity', 'medium')
            })
        except (re.error, KeyError):
            continue

    for pat_info in compiled_patterns:
        matches = [e for e in entries if pat_info['regex'].search(e.message)]
        if matches:
            detections.append(Detection(
                pattern_type='pattern_match',
                severity=pat_info['severity'],
                affected_entries=len(matches),
                details={
                    'pattern_name': pat_info['name'],
                    'match_count': len(matches),
                    'sample_messages': [m.message for m in matches[:3]],
                    'services': list(set(m.service for m in matches))
                },
                timestamp=matches[0].timestamp
            ))

    return detections


def run_all_detections(entries, config):
    """Run all detection algorithms and return combined results."""
    detections = []

    # Rate spikes
    spike_config = config.get('rate_spike', {})
    detections.extend(detect_rate_spikes(
        entries,
        window_minutes=spike_config.get('window_minutes', 5),
        history_windows=spike_config.get('history_windows', 6)
    ))

    # Error bursts
    burst_config = config.get('error_burst', {})
    detections.extend(detect_error_bursts(
        entries,
        threshold=burst_config.get('threshold', 5),
        window_minutes=burst_config.get('window_minutes', 10)
    ))

    # Repeated messages
    repeat_config = config.get('repeated_message', {})
    detections.extend(detect_repeated_messages(
        entries,
        min_count=repeat_config.get('min_count', 5),
        window_minutes=repeat_config.get('window_minutes', 30)
    ))

    # Pattern matches
    pattern_list = config.get('patterns', [])
    detections.extend(detect_pattern_matches(entries, pattern_list))

    return detections
