"""Main CLI Entry Point - Log Analysis & Alert Pipeline."""

import argparse
import os
import sys
from collections import Counter

from log_parser import parse_log_file
from pattern_detector import run_all_detections
from alert_manager import AlertManager
from report_generator import generate_analysis_report, generate_status_report
from config_loader import load_config, validate_config
from state_manager import StateManager


def cmd_analyze(args):
    """Run full analysis pipeline."""
    config = load_config(args.config)
    errors = validate_config(config)
    if errors:
        print(f"Config validation errors: {errors}", file=sys.stderr)
        return 1

    log_dir = args.log_dir or config.get('log_dir', 'logs/')
    output_dir = args.output_dir or config.get('output_dir', 'output/')
    os.makedirs(output_dir, exist_ok=True)

    state_dir = os.path.join(output_dir, 'state')
    state_mgr = StateManager(state_dir=state_dir)

    # Discover log files
    log_files = []
    if os.path.isdir(log_dir):
        for fname in sorted(os.listdir(log_dir)):
            fpath = os.path.join(log_dir, fname)
            if os.path.isfile(fpath):
                log_files.append(fpath)

    if not log_files:
        print(f"No log files found in {log_dir}")
        return 1

    # Parse logs with incremental processing
    all_entries = []
    new_entries = 0

    for log_file in log_files:
        file_size = os.path.getsize(log_file)
        last_pos = state_mgr.get_file_position(log_file)

        if last_pos >= file_size:
            continue  # Already fully processed

        entries = parse_log_file(log_file)

        # Filter to only new entries (approximate by skipping already-counted entries)
        if last_pos > 0:
            # Skip entries from already-processed portion
            skip_count = 0
            with open(log_file, 'r') as f:
                data = f.read(last_pos)
                skip_count = data.count('\n')
            entries = entries[skip_count:]

        all_entries.extend(entries)
        new_entries += len(entries)
        state_mgr.set_file_position(log_file, file_size)

    print(f"Parsed {new_entries} new entries from {len(log_files)} files")

    if not all_entries:
        print("No new entries to process.")
        state_mgr.save_state()
        return 0

    # Sort entries by timestamp
    all_entries.sort(key=lambda e: e.timestamp)

    # Run detection
    detection_config = config.get('detection', {})
    detections = run_all_detections(all_entries, detection_config)
    print(f"Found {len(detections)} anomaly detections")

    # Process alerts
    alert_state_file = os.path.join(output_dir, config['alerts'].get('state_file', 'alert_state.json'))
    cooldown = config['alerts'].get('cooldown_minutes', 30)
    alert_mgr = AlertManager(state_file=alert_state_file, cooldown_minutes=cooldown)

    service_crit = config.get('services', {})
    new_alerts, deduplicated = alert_mgr.process_detections(detections, service_crit)
    print(f"Generated {len(new_alerts)} new alerts ({deduplicated} deduplicated)")

    # Check escalations
    escalated = alert_mgr.check_escalations(
        config['alerts'].get('escalation_minutes', 15)
    )

    # Get previous counts for trend
    previous_counts = state_mgr.get_previous_counts()

    # Generate report
    stats = alert_mgr.get_statistics()
    report_path = os.path.join(output_dir, 'analysis_report.md')
    generate_analysis_report(
        all_entries, detections, new_alerts, stats, report_path,
        previous_counts=previous_counts if previous_counts else None
    )
    print(f"Report generated: {report_path}")

    # Save current counts for next trend
    level_counts = dict(Counter(e.level for e in all_entries))
    state_mgr.set_current_counts(level_counts)
    state_mgr.save_state()

    return 0


def cmd_report(args):
    """Generate report from existing state."""
    config = load_config(args.config)
    output_dir = args.output_dir or config.get('output_dir', 'output/')

    alert_state_file = os.path.join(output_dir, config['alerts'].get('state_file', 'alert_state.json'))
    alert_mgr = AlertManager(state_file=alert_state_file)

    report = generate_status_report(alert_mgr)
    report_path = os.path.join(output_dir, 'status_report.md')
    os.makedirs(output_dir, exist_ok=True)
    with open(report_path, 'w') as f:
        f.write(report)

    print(report)
    print(f"\nReport saved: {report_path}")
    return 0


def cmd_status(args):
    """Show current alert status."""
    config = load_config(args.config) if args.config else {}
    output_dir = args.output_dir or 'output/'
    alerts_config = config.get('alerts', {})
    alert_state_file = os.path.join(output_dir, alerts_config.get('state_file', 'alert_state.json'))

    alert_mgr = AlertManager(state_file=alert_state_file)
    stats = alert_mgr.get_statistics()

    print(f"Total alerts: {stats['total']}")
    print(f"By priority: {stats['by_priority']}")
    print(f"By status: {stats['by_status']}")
    print(f"By service: {stats['by_service']}")
    return 0


def cmd_reset(args):
    """Reset all state."""
    output_dir = args.output_dir or 'output/'
    state_dir = os.path.join(output_dir, 'state')
    state_mgr = StateManager(state_dir=state_dir)
    state_mgr.reset()
    print("State reset complete.")
    return 0


def main():
    parser = argparse.ArgumentParser(description='Log Analysis & Alert Pipeline')
    subparsers = parser.add_subparsers(dest='command', help='Available commands')

    # analyze
    p_analyze = subparsers.add_parser('analyze', help='Run full analysis pipeline')
    p_analyze.add_argument('--config', required=True, help='Config YAML file')
    p_analyze.add_argument('--log-dir', help='Directory containing log files')
    p_analyze.add_argument('--output-dir', help='Output directory')

    # report
    p_report = subparsers.add_parser('report', help='Generate report from state')
    p_report.add_argument('--config', required=True, help='Config YAML file')
    p_report.add_argument('--output-dir', help='Output directory')

    # status
    p_status = subparsers.add_parser('status', help='Show alert status')
    p_status.add_argument('--config', help='Config YAML file')
    p_status.add_argument('--output-dir', help='Output directory')

    # reset
    p_reset = subparsers.add_parser('reset', help='Reset state')
    p_reset.add_argument('--output-dir', help='Output directory')

    args = parser.parse_args()

    if not args.command:
        parser.print_help()
        return 1

    commands = {
        'analyze': cmd_analyze,
        'report': cmd_report,
        'status': cmd_status,
        'reset': cmd_reset,
    }

    return commands[args.command](args)


if __name__ == '__main__':
    sys.exit(main())
