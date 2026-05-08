#!/bin/bash
set -e

cat > /app/repo/analyzer.py << 'PYEOF'
#!/usr/bin/env python3
"""Microservice Crash Cascade Forensic Analyzer."""

import json
import sys
from collections import deque
from datetime import datetime, timedelta, timezone


def parse_iso8601(ts_str):
    """Parse ISO 8601 timestamp string to datetime object."""
    ts_str = ts_str.replace('Z', '+00:00')
    try:
        return datetime.fromisoformat(ts_str)
    except ValueError:
        for fmt in [
            '%Y-%m-%dT%H:%M:%S.%f%z',
            '%Y-%m-%dT%H:%M:%S%z',
            '%Y-%m-%dT%H:%M:%S.%f',
            '%Y-%m-%dT%H:%M:%S',
        ]:
            try:
                return datetime.strptime(ts_str, fmt)
            except ValueError:
                continue
        raise ValueError(f"Cannot parse timestamp: {ts_str}")


def format_utc(dt):
    """Format datetime as UTC ISO 8601 with Z suffix and milliseconds."""
    utc_dt = dt.astimezone(timezone.utc)
    return utc_dt.strftime('%Y-%m-%dT%H:%M:%S.') + f'{utc_dt.microsecond // 1000:03d}Z'


def bfs_shortest_path(graph, start, end):
    """BFS to find shortest path from start to end in directed graph.
    At each level, process neighbors in sorted order for deterministic results."""
    if start == end:
        return [start]
    visited = {start}
    queue = deque([(start, [start])])
    while queue:
        node, path = queue.popleft()
        neighbors = graph.get(node, [])
        for neighbor in sorted(neighbors):
            if neighbor in visited:
                continue
            new_path = path + [neighbor]
            if neighbor == end:
                return new_path
            visited.add(neighbor)
            queue.append((neighbor, new_path))
    return None


def analyze(entries):
    """Analyze log entries and produce forensic report."""
    if not entries:
        return {
            'timeline': [],
            'root_cause': None,
            'impact_summary': {},
            'propagation_chain': [],
            'dependency_graph': {},
            'cascade_paths': {},
            'trace_analysis': {},
            'error_windows': [],
            'service_health_scores': {},
            'error_burst_detection': [],
        }

    for entry in entries:
        entry['_parsed_ts'] = parse_iso8601(entry['timestamp'])

    # --- timeline ---
    severity_entries = [
        e for e in entries if e['level'] in ('WARN', 'ERROR', 'FATAL')
    ]
    severity_entries.sort(key=lambda e: (e['_parsed_ts'], e['service']))
    timeline = [{
        'timestamp': e['timestamp'],
        'service': e['service'],
        'level': e['level'],
        'message': e['message'],
        'error_code': e.get('error_code', None),
    } for e in severity_entries]

    # --- root_cause ---
    error_fatal = [e for e in entries if e['level'] in ('ERROR', 'FATAL')]
    service_first_error = {}
    for e in error_fatal:
        svc = e['service']
        if svc not in service_first_error or e['_parsed_ts'] < service_first_error[svc]['_parsed_ts']:
            service_first_error[svc] = e

    root_cause = None
    if service_first_error:
        root_svc = min(service_first_error,
                       key=lambda s: (service_first_error[s]['_parsed_ts'], s))
        root_entry = service_first_error[root_svc]
        root_cause = {
            'service': root_svc,
            'timestamp': root_entry['timestamp'],
            'error_code': root_entry.get('error_code', None),
            'message': root_entry['message'],
        }

    # --- impact_summary ---
    impact_summary = {}
    for e in entries:
        svc = e['service']
        if svc not in impact_summary:
            impact_summary[svc] = {
                'total_events': 0, 'error_count': 0, 'warn_count': 0,
                'first_error_time': None, '_first_error_parsed': None,
                'error_codes': set(),
            }
        s = impact_summary[svc]
        s['total_events'] += 1
        if e['level'] in ('ERROR', 'FATAL'):
            s['error_count'] += 1
            ec = e.get('error_code', None)
            if ec is not None:
                s['error_codes'].add(ec)
            if s['_first_error_parsed'] is None or e['_parsed_ts'] < s['_first_error_parsed']:
                s['first_error_time'] = e['timestamp']
                s['_first_error_parsed'] = e['_parsed_ts']
        elif e['level'] == 'WARN':
            s['warn_count'] += 1

    for svc in impact_summary:
        s = impact_summary[svc]
        s['error_codes'] = sorted(s['error_codes'])
        del s['_first_error_parsed']

    # --- propagation_chain ---
    propagation = []
    if service_first_error:
        propagation = sorted(
            service_first_error.keys(),
            key=lambda s: (service_first_error[s]['_parsed_ts'], s)
        )

    # --- dependency_graph ---
    dep_graph = {}
    for e in entries:
        ds = e.get('downstream', None)
        if ds is not None:
            caller = e['service']
            if caller not in dep_graph:
                dep_graph[caller] = set()
            dep_graph[caller].add(ds)
    for caller in dep_graph:
        dep_graph[caller] = sorted(dep_graph[caller])

    # --- cascade_paths ---
    cascade_paths = {}
    if propagation and root_cause:
        root_svc = root_cause['service']
        for svc in propagation:
            if svc == root_svc:
                continue
            path = bfs_shortest_path(dep_graph, root_svc, svc)
            cascade_paths[svc] = path

    # --- trace_analysis ---
    trace_map = {}
    for e in entries:
        tid = e.get('trace_id', None)
        if tid is None:
            continue
        if tid not in trace_map:
            trace_map[tid] = []
        trace_map[tid].append(e)

    trace_analysis = {}
    for tid, tevts in trace_map.items():
        services = set(e['service'] for e in tevts)
        if len(services) < 2:
            continue
        tevts.sort(key=lambda e: (e['_parsed_ts'], e['service']))
        trace_analysis[tid] = [{
            'timestamp': e['timestamp'],
            'service': e['service'],
            'level': e['level'],
            'message': e['message'],
        } for e in tevts]

    # --- error_windows (floor-aligned 5-second UTC boundaries) ---
    error_windows = []
    if entries and error_fatal:
        all_parsed = [e['_parsed_ts'] for e in entries]
        min_ts = min(all_parsed)
        max_ts = max(all_parsed)

        # Normalize to UTC
        min_utc = min_ts.astimezone(timezone.utc)
        max_utc = max_ts.astimezone(timezone.utc)

        # Floor to nearest 5-second boundary
        floored_sec = (min_utc.second // 5) * 5
        window_start = min_utc.replace(second=floored_sec, microsecond=0)

        window_size = timedelta(seconds=5)

        error_utc = [(e['_parsed_ts'].astimezone(timezone.utc), e['service'])
                     for e in error_fatal]

        while window_start <= max_utc:
            window_end = window_start + window_size
            count = 0
            svcs = set()
            for ets, esvc in error_utc:
                if window_start <= ets < window_end:
                    count += 1
                    svcs.add(esvc)
            if count > 0:
                error_windows.append({
                    'window_start': format_utc(window_start),
                    'window_end': format_utc(window_end),
                    'error_count': count,
                    'services_affected': sorted(svcs),
                })
            window_start = window_end

    # --- service_health_scores ---
    service_health_scores = {}
    for svc, s in impact_summary.items():
        total = s['total_events']
        if total == 0:
            service_health_scores[svc] = 100.0
            continue
        fatal_c = sum(1 for e in entries if e['service'] == svc and e['level'] == 'FATAL')
        error_c = sum(1 for e in entries if e['service'] == svc and e['level'] == 'ERROR')
        warn_c = s['warn_count']
        raw = 100.0 * (1.0 - (2.0 * fatal_c + 1.5 * error_c + 0.5 * warn_c) / (total * 2.0))
        clamped = max(0.0, min(100.0, raw))
        service_health_scores[svc] = round(clamped, 2)

    # --- error_burst_detection ---
    error_burst_detection = []
    if error_fatal:
        sorted_errors = sorted(error_fatal, key=lambda e: (e['_parsed_ts'], e['service']))
        utc_errors = [(e['_parsed_ts'].astimezone(timezone.utc), e['service']) for e in sorted_errors]
        n = len(utc_errors)
        in_burst = [False] * n
        two_sec = timedelta(seconds=2)

        for i in range(n):
            j = i
            while j < n and utc_errors[j][0] <= utc_errors[i][0] + two_sec:
                j += 1
            if j - i >= 3:
                for k in range(i, j):
                    in_burst[k] = True

        # Build burst intervals from marked entries, splitting when time gap > 2s
        bursts = []
        i = 0
        while i < n:
            if in_burst[i]:
                start_idx = i
                while i + 1 < n and in_burst[i + 1] and utc_errors[i + 1][0] <= utc_errors[i][0] + two_sec:
                    i += 1
                end_idx = i
                burst_entries_ts = [utc_errors[k] for k in range(start_idx, end_idx + 1)]
                bursts.append({
                    'burst_start': format_utc(burst_entries_ts[0][0]),
                    'burst_end': format_utc(burst_entries_ts[-1][0]),
                    'error_count': len(burst_entries_ts),
                    'services_involved': sorted(set(s for _, s in burst_entries_ts)),
                })
            i += 1
        error_burst_detection = bursts

    return {
        'timeline': timeline,
        'root_cause': root_cause,
        'impact_summary': impact_summary,
        'propagation_chain': propagation,
        'dependency_graph': dep_graph,
        'cascade_paths': cascade_paths,
        'trace_analysis': trace_analysis,
        'error_windows': error_windows,
        'service_health_scores': service_health_scores,
        'error_burst_detection': error_burst_detection,
    }


def main():
    if len(sys.argv) != 3:
        print("Usage: python3 analyzer.py <input_json> <output_json>", file=sys.stderr)
        sys.exit(1)
    with open(sys.argv[1], 'r') as f:
        entries = json.load(f)
    report = analyze(entries)
    with open(sys.argv[2], 'w') as f:
        json.dump(report, f, indent=2, ensure_ascii=False)


if __name__ == '__main__':
    main()
PYEOF

chmod +x /app/repo/analyzer.py

if [ -f /tests/sample_logs.json ]; then
    python3 /app/repo/analyzer.py /tests/sample_logs.json /logs/agent/report.json
fi

echo "Solution applied successfully."
