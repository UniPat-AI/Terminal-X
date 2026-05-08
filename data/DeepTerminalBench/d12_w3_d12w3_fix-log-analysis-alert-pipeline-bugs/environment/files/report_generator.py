"""Report Generator Module - Generates summary reports from analysis data."""

import os
from datetime import datetime
from collections import defaultdict, Counter
from typing import List, Dict, Optional


def generate_hourly_summary(entries):
    """Generate log counts grouped by hour, service, and level."""
    summary = defaultdict(lambda: defaultdict(lambda: defaultdict(int)))

    for entry in entries:
        hour = entry.timestamp.strftime('%Y-%m-%d %H:00')
        summary[hour][entry.service][entry.level] += 1

    return dict(summary)


def generate_top_errors(entries, top_n=10):
    """Get the most frequent error messages."""
    error_entries = [e for e in entries if e.level in ('ERROR', 'CRITICAL', 'EMERGENCY', 'ALERT')]
    msg_counts = Counter(e.message for e in error_entries)
    return msg_counts.most_common(top_n)


def calculate_trend(current_counts, previous_counts):
    """Calculate percentage change between current and previous period.

    Returns dict mapping metric name to percentage change.
    """
    trends = {}
    all_keys = set(list(current_counts.keys()) + list(previous_counts.keys()))

    for key in all_keys:
        current = current_counts.get(key, 0)
        previous = previous_counts.get(key, 0)

        if previous == 0:
            if current > 0:
                trends[key] = 100.0  # New metric
            else:
                trends[key] = 0.0
        else:
            # BUG 7: Formula is inverted — (previous - current) instead of (current - previous)
            trends[key] = round((previous - current) / previous * 100, 1)

    return trends


def generate_severity_chart(entries, width=40):
    """Generate a text-based bar chart of severity distribution."""
    level_counts = Counter(e.level for e in entries)
    if not level_counts:
        return "No data"

    max_count = max(level_counts.values())
    lines = []
    levels_order = ['CRITICAL', 'ERROR', 'WARNING', 'NOTICE', 'INFO', 'DEBUG']

    for level in levels_order:
        count = level_counts.get(level, 0)
        if count == 0:
            continue
        bar_len = int(count / max_count * width) if max_count > 0 else 0
        bar = '█' * bar_len
        lines.append(f"  {level:>10s} │ {bar} ({count})")

    return '\n'.join(lines)


def generate_analysis_report(entries, detections, alerts, stats, output_path,
                              previous_counts=None):
    """Generate the full analysis report in Markdown format."""
    os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)

    now = datetime.now().strftime('%Y-%m-%d %H:%M:%S')
    total = len(entries)

    # Count by source
    source_counts = Counter(e.source_file for e in entries)
    # Count by level
    level_counts = Counter(e.level for e in entries)
    # Count by service
    service_counts = Counter(e.service for e in entries)

    lines = []
    lines.append(f"# Log Analysis Report")
    lines.append(f"")
    lines.append(f"**Generated**: {now}")
    lines.append(f"**Total Entries Parsed**: {total}")
    lines.append(f"")

    # Source breakdown
    lines.append(f"## Log Sources")
    lines.append(f"")
    for src, count in source_counts.most_common():
        fname = os.path.basename(src)
        lines.append(f"- {fname}: {count} entries")
    lines.append(f"")

    # Severity distribution
    lines.append(f"## Severity Distribution")
    lines.append(f"")
    lines.append(f"```")
    lines.append(generate_severity_chart(entries))
    lines.append(f"```")
    lines.append(f"")

    # Level counts
    lines.append(f"## Log Counts by Level")
    lines.append(f"")
    lines.append(f"| Level | Count |")
    lines.append(f"|-------|-------|")
    for level in ['CRITICAL', 'ERROR', 'WARNING', 'NOTICE', 'INFO', 'DEBUG']:
        count = level_counts.get(level, 0)
        if count > 0:
            lines.append(f"| {level} | {count} |")
    lines.append(f"")

    # Top errors
    lines.append(f"## Top Errors")
    lines.append(f"")
    top_errors = generate_top_errors(entries)
    if top_errors:
        lines.append(f"| # | Count | Message |")
        lines.append(f"|---|-------|---------|")
        for i, (msg, count) in enumerate(top_errors, 1):
            lines.append(f"| {i} | {count} | {msg[:80]} |")
    else:
        lines.append(f"No errors found.")
    lines.append(f"")

    # Trend analysis
    if previous_counts:
        lines.append(f"## Trend Analysis")
        lines.append(f"")
        trends = calculate_trend(level_counts, previous_counts)
        lines.append(f"| Metric | Change |")
        lines.append(f"|--------|--------|")
        for metric, change in sorted(trends.items()):
            direction = "↑" if change > 0 else ("↓" if change < 0 else "→")
            lines.append(f"| {metric} | {direction} {abs(change):.1f}% |")
        lines.append(f"")

    # Detections
    lines.append(f"## Anomaly Detections")
    lines.append(f"")
    lines.append(f"**Total Detections**: {len(detections)}")
    lines.append(f"")
    for i, det in enumerate(detections, 1):
        lines.append(f"### Detection {i}: {det.pattern_type}")
        lines.append(f"- **Severity**: {det.severity}")
        lines.append(f"- **Affected Entries**: {det.affected_entries}")
        for k, v in det.details.items():
            lines.append(f"- **{k}**: {v}")
        lines.append(f"")

    # Alerts
    lines.append(f"## Alerts Generated")
    lines.append(f"")
    lines.append(f"**New Alerts**: {len(alerts)}")
    lines.append(f"")
    for alert in alerts:
        lines.append(f"- [{alert['priority']}] {alert['message']} (service: {alert['service']})")
    lines.append(f"")

    # Statistics
    if stats:
        lines.append(f"## Alert Statistics")
        lines.append(f"")
        lines.append(f"- Total alerts: {stats.get('total', 0)}")
        by_priority = stats.get('by_priority', {})
        for p in ['P1', 'P2', 'P3', 'P4']:
            if p in by_priority:
                lines.append(f"- {p}: {by_priority[p]}")
        lines.append(f"")

    report_content = '\n'.join(lines)
    with open(output_path, 'w', encoding='utf-8') as f:
        f.write(report_content)

    return output_path


def generate_status_report(alert_manager):
    """Generate a status report showing current alerts."""
    stats = alert_manager.get_statistics()
    lines = []
    lines.append(f"# Alert Status Report")
    lines.append(f"")
    lines.append(f"**Generated**: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    lines.append(f"**Total Alerts**: {stats['total']}")
    lines.append(f"")

    lines.append(f"## By Priority")
    for p in ['P1', 'P2', 'P3', 'P4']:
        count = stats['by_priority'].get(p, 0)
        if count > 0:
            lines.append(f"- {p}: {count}")

    lines.append(f"")
    lines.append(f"## By Service")
    for svc, count in sorted(stats['by_service'].items()):
        lines.append(f"- {svc}: {count}")

    lines.append(f"")
    lines.append(f"## Active Alerts")
    for alert_id, alert in alert_manager.alerts.items():
        if alert['status'] in ('active', 'escalated'):
            lines.append(f"- [{alert['priority']}] {alert['message']} ({alert['status']})")

    return '\n'.join(lines)
