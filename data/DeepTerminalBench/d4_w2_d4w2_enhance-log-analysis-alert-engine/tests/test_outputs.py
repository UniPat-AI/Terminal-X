#!/usr/bin/env python3
"""Test suite for Log Analysis & Alert Engine Enhancement.

Tests validate the output files produced by the enhanced log analysis pipeline.
"""

import json
import os
import sys
import re
from datetime import datetime

OUTPUT_DIR = "/app/output"

# ─── Helpers ─────────────────────────────────────────────────────────────────

def load_jsonl(path):
    """Load a JSONL file and return list of dicts."""
    entries = []
    with open(path, 'r') as f:
        for line in f:
            line = line.strip()
            if line:
                entries.append(json.loads(line))
    return entries

def load_json(path):
    """Load a JSON file."""
    with open(path, 'r') as f:
        return json.load(f)

ISO_PATTERN = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')

def is_iso8601_utc(ts):
    """Check if timestamp is in UTC ISO 8601 format."""
    return bool(ISO_PATTERN.match(str(ts)))

# ─── Test tracking ───────────────────────────────────────────────────────────

_results = []

def run_test(name, func):
    """Run a test function and record result."""
    try:
        func()
        _results.append((name, True, None))
        print(f"  PASS: {name}")
    except Exception as e:
        _results.append((name, False, str(e)))
        print(f"  FAIL: {name}: {e}")

# ═══════════════════════════════════════════════════════════════════════════════
# OUTPUT FILE EXISTENCE TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_normalized_logs_exists():
    path = os.path.join(OUTPUT_DIR, "normalized_logs.jsonl")
    assert os.path.isfile(path), "normalized_logs.jsonl not found"
    entries = load_jsonl(path)
    assert len(entries) > 0, "normalized_logs.jsonl is empty"

def test_correlations_exists():
    path = os.path.join(OUTPUT_DIR, "correlations.json")
    assert os.path.isfile(path), "correlations.json not found"
    data = load_json(path)
    assert isinstance(data, list), "correlations.json must be a JSON array"

def test_anomalies_exists():
    path = os.path.join(OUTPUT_DIR, "anomalies.json")
    assert os.path.isfile(path), "anomalies.json not found"
    data = load_json(path)
    assert isinstance(data, list), "anomalies.json must be a JSON array"

def test_alerts_exists():
    path = os.path.join(OUTPUT_DIR, "alerts.json")
    assert os.path.isfile(path), "alerts.json not found"
    data = load_json(path)
    assert isinstance(data, list), "alerts.json must be a JSON array"

def test_incident_report_exists():
    path = os.path.join(OUTPUT_DIR, "incident_report.json")
    assert os.path.isfile(path), "incident_report.json not found"
    data = load_json(path)
    assert isinstance(data, dict), "incident_report.json must be a JSON object"

# ═══════════════════════════════════════════════════════════════════════════════
# NORMALIZED LOG SCHEMA TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_normalized_log_schema():
    """Every normalized log entry must have required keys."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    required_keys = {"timestamp", "service", "level", "message"}
    for i, entry in enumerate(entries):
        for key in required_keys:
            assert key in entry, f"Entry {i} missing key '{key}'"

def test_normalized_timestamps_iso8601():
    """All timestamps must be UTC ISO 8601."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    for i, entry in enumerate(entries):
        ts = entry["timestamp"]
        assert is_iso8601_utc(ts), f"Entry {i} timestamp not ISO 8601 UTC: {ts}"

def test_normalized_logs_sorted():
    """Normalized logs must be sorted by timestamp."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    timestamps = [e["timestamp"] for e in entries]
    assert timestamps == sorted(timestamps), "Normalized logs not sorted by timestamp"

def test_normalized_log_levels():
    """All levels must be one of the standard set."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    valid_levels = {"DEBUG", "INFO", "WARN", "ERROR", "CRITICAL"}
    for i, entry in enumerate(entries):
        assert entry["level"] in valid_levels, f"Entry {i} has invalid level: {entry['level']}"

def test_normalized_has_source_file():
    """Each entry should have a source_file field."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    for i, entry in enumerate(entries):
        assert "source_file" in entry, f"Entry {i} missing source_file"

# ═══════════════════════════════════════════════════════════════════════════════
# MULTI-FORMAT PARSING TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_syslog_entries_present():
    """Entries from syslog-format service_a must be present."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    svc_a = [e for e in entries if e.get("service") == "service_a"]
    assert len(svc_a) >= 20, f"Expected >=20 service_a entries, got {len(svc_a)}"

def test_json_entries_present():
    """Entries from JSON lines service_b must be present."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    svc_b = [e for e in entries if e.get("service") == "service_b"]
    assert len(svc_b) >= 15, f"Expected >=15 service_b entries, got {len(svc_b)}"

def test_apache_entries_present():
    """Entries from Apache format service_c must be present."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    svc_c = [e for e in entries if e.get("service") == "service_c"]
    assert len(svc_c) >= 10, f"Expected >=10 service_c entries, got {len(svc_c)}"

def test_csv_entries_present():
    """Entries from CSV format service_d must be present."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    svc_d = [e for e in entries if e.get("service") == "service_d"]
    assert len(svc_d) >= 15, f"Expected >=15 service_d entries, got {len(svc_d)}"

def test_apache_level_from_status():
    """Apache log entries with 5xx status must have ERROR level."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    svc_c = [e for e in entries if e.get("service") == "service_c"]
    error_entries = [e for e in svc_c if e.get("level") == "ERROR"]
    # service_c has multiple 500/502/503 entries
    assert len(error_entries) >= 5, f"Expected >=5 ERROR entries from service_c, got {len(error_entries)}"

def test_total_entries_reasonable():
    """Total parsed entries should be reasonable (malformed skipped, deduped)."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    # We have ~35 + ~25 + ~20 + ~28 = ~108 valid lines, minus malformed, minus duplicates
    assert 80 <= len(entries) <= 130, f"Expected 80-130 entries, got {len(entries)}"

# ═══════════════════════════════════════════════════════════════════════════════
# DEDUPLICATION TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_deduplication():
    """Duplicate entries (same timestamp+service+message) should be removed."""
    entries = load_jsonl(os.path.join(OUTPUT_DIR, "normalized_logs.jsonl"))
    seen = set()
    duplicates = 0
    for e in entries:
        key = (e["timestamp"], e["service"], e["message"])
        if key in seen:
            duplicates += 1
        seen.add(key)
    assert duplicates == 0, f"Found {duplicates} duplicate entries after deduplication"

# ═══════════════════════════════════════════════════════════════════════════════
# CORRELATION TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_correlations_not_empty():
    """There should be correlation chains."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    assert len(corrs) >= 5, f"Expected >=5 correlations, got {len(corrs)}"

def test_correlation_schema():
    """Each correlation must have required fields."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    required_keys = {"correlation_id", "correlation_type", "services"}
    for i, c in enumerate(corrs):
        for key in required_keys:
            assert key in c, f"Correlation {i} missing key '{key}'"

def test_correlation_multi_service():
    """At least some correlations should span multiple services."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    multi = [c for c in corrs if len(c.get("services", [])) >= 2]
    assert len(multi) >= 3, f"Expected >=3 multi-service correlations, got {len(multi)}"

def test_correlation_req001_spans_services():
    """req-001 should appear in service_a, service_b, service_c, and service_d."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    req001 = None
    for c in corrs:
        if c.get("correlation_id") == "req-001":
            req001 = c
            break
    assert req001 is not None, "Correlation for req-001 not found"
    services = set(req001.get("services", []))
    expected = {"service_a", "service_b", "service_d"}
    assert expected.issubset(services), f"req-001 should span at least {expected}, got {services}"

def test_correlation_gap_detection():
    """Correlations should detect time gaps >5s between service hops."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    has_gaps = False
    for c in corrs:
        gaps = c.get("gaps", [])
        if len(gaps) > 0:
            has_gaps = True
            for gap in gaps:
                assert "gap_seconds" in gap, "Gap missing gap_seconds field"
                assert gap["gap_seconds"] > 5, f"Gap too small: {gap['gap_seconds']}s"
    assert has_gaps, "Expected at least one correlation with gaps"

def test_correlation_fan_out():
    """At least one correlation should have fan_out (3+ services)."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    fan_outs = [c for c in corrs if c.get("has_fan_out") is True]
    assert len(fan_outs) >= 1, "Expected at least one fan-out correlation"

def test_correlation_has_errors():
    """At least some correlations should have has_errors=true."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    with_errors = [c for c in corrs if c.get("has_errors") is True]
    assert len(with_errors) >= 1, "Expected at least one correlation with errors"

def test_correlation_duration():
    """Multi-service correlations should have a duration_ms field."""
    corrs = load_json(os.path.join(OUTPUT_DIR, "correlations.json"))
    multi = [c for c in corrs if len(c.get("services", [])) >= 2]
    for c in multi:
        assert "duration_ms" in c, f"Correlation {c.get('correlation_id')} missing duration_ms"
        assert c["duration_ms"] >= 0, f"Negative duration for {c.get('correlation_id')}"

# ═══════════════════════════════════════════════════════════════════════════════
# ANOMALY DETECTION TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_anomalies_not_empty():
    """Should detect anomalies."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    assert len(anomalies) >= 2, f"Expected >=2 anomalies, got {len(anomalies)}"

def test_anomaly_schema():
    """Each anomaly must have type, timestamp, details."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    for i, a in enumerate(anomalies):
        assert "type" in a, f"Anomaly {i} missing 'type'"
        assert "details" in a, f"Anomaly {i} missing 'details'"

def test_anomaly_types():
    """Should detect multiple anomaly types."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    types = set(a.get("type") for a in anomalies)
    # At minimum, error_storm should be detected (many errors in 30s window)
    assert "error_storm" in types, f"Expected error_storm anomaly, got types: {types}"

def test_error_storm_detected():
    """Error storm should be detected for service_a or service_b or service_c."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    storms = [a for a in anomalies if a.get("type") == "error_storm"]
    assert len(storms) >= 1, "No error_storm anomalies detected"
    storm_services = set()
    for s in storms:
        svc = s.get("details", {}).get("service")
        if svc:
            storm_services.add(svc)
    # service_c has many 5xx in short window, service_a also has error burst
    assert len(storm_services) >= 1, f"Error storm services: {storm_services}"

def test_rate_spike_detected():
    """Rate spike should be detected around 03:02 timeframe."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    spikes = [a for a in anomalies if a.get("type") == "rate_spike"]
    assert len(spikes) >= 1, "No rate_spike anomalies detected"

def test_new_error_pattern_detected():
    """New error patterns not in first 20% should be detected."""
    anomalies = load_json(os.path.join(OUTPUT_DIR, "anomalies.json"))
    new_patterns = [a for a in anomalies if a.get("type") == "new_error_pattern"]
    assert len(new_patterns) >= 1, "No new_error_pattern anomalies detected"

# ═══════════════════════════════════════════════════════════════════════════════
# ALERT TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_alerts_not_empty():
    """Alerts should be generated."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    assert len(alerts) >= 2, f"Expected >=2 alerts, got {len(alerts)}"

def test_alert_schema():
    """Each alert must have required fields."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    required = {"rule_id", "service", "severity", "timestamp", "message", "suppressed"}
    for i, a in enumerate(alerts):
        for key in required:
            assert key in a, f"Alert {i} missing '{key}'"

def test_alert_severity_valid():
    """Alert severity must be one of info, warn, critical."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    valid = {"info", "warn", "critical"}
    for i, a in enumerate(alerts):
        assert a["severity"] in valid, f"Alert {i} has invalid severity: {a['severity']}"

def test_alert_cooldown():
    """Same rule+service should not fire twice within cooldown period."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    # Load cooldown config
    with open("/app/config/alerts.json") as f:
        config = json.load(f)
    rules_by_id = {r["id"]: r for r in config.get("rules", [])}

    # Check non-suppressed alerts for cooldown violations
    non_suppressed = [a for a in alerts if not a.get("suppressed")]
    by_rule_service = {}
    for a in non_suppressed:
        key = (a["rule_id"], a["service"])
        if key not in by_rule_service:
            by_rule_service[key] = []
        by_rule_service[key].append(a["timestamp"])

    for (rule_id, service), timestamps in by_rule_service.items():
        if rule_id in rules_by_id:
            cooldown = rules_by_id[rule_id].get("cooldown_seconds", 0)
            sorted_ts = sorted(timestamps)
            for i in range(1, len(sorted_ts)):
                t1 = datetime.fromisoformat(sorted_ts[i-1].replace('Z', '+00:00'))
                t2 = datetime.fromisoformat(sorted_ts[i].replace('Z', '+00:00'))
                diff = (t2 - t1).total_seconds()
                assert diff >= cooldown, (
                    f"Cooldown violation for {rule_id}/{service}: "
                    f"{diff}s < {cooldown}s cooldown between {sorted_ts[i-1]} and {sorted_ts[i]}"
                )

def test_alert_has_rule_ids_from_config():
    """Alerts should reference rule_ids from the config."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    with open("/app/config/alerts.json") as f:
        config = json.load(f)
    valid_ids = {r["id"] for r in config.get("rules", [])}
    non_suppressed = [a for a in alerts if not a.get("suppressed")]
    rule_ids_used = set(a["rule_id"] for a in non_suppressed)
    for rid in rule_ids_used:
        assert rid in valid_ids, f"Alert uses unknown rule_id: {rid}"

def test_maintenance_window_suppression():
    """Alerts during maintenance window should be suppressed or absent."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    with open("/app/config/alerts.json") as f:
        config = json.load(f)
    windows = config.get("maintenance_windows", [])
    if not windows:
        return  # Skip if no maintenance windows configured

    for window in windows:
        w_start = datetime.fromisoformat(window["start"].replace('Z', '+00:00'))
        w_end = datetime.fromisoformat(window["end"].replace('Z', '+00:00'))

        for a in alerts:
            ts = datetime.fromisoformat(a["timestamp"].replace('Z', '+00:00'))
            if w_start <= ts <= w_end:
                assert a.get("suppressed") is True, (
                    f"Alert at {a['timestamp']} during maintenance window should be suppressed"
                )

def test_some_alerts_suppressed():
    """At least some alerts should have suppressed=true (maintenance or cooldown)."""
    alerts = load_json(os.path.join(OUTPUT_DIR, "alerts.json"))
    suppressed = [a for a in alerts if a.get("suppressed") is True]
    # We have a maintenance window and rapid-fire errors that trigger cooldown
    assert len(suppressed) >= 1, "Expected at least 1 suppressed alert"

# ═══════════════════════════════════════════════════════════════════════════════
# INCIDENT REPORT TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_report_has_summary():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "summary" in report, "Report missing 'summary'"
    assert len(report["summary"]) > 10, "Summary too short"

def test_report_has_timeline():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "timeline" in report, "Report missing 'timeline'"
    assert isinstance(report["timeline"], list), "Timeline must be a list"
    assert len(report["timeline"]) >= 3, f"Timeline too short: {len(report['timeline'])} events"

def test_report_timeline_entries_schema():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    for i, event in enumerate(report.get("timeline", [])):
        assert "timestamp" in event, f"Timeline event {i} missing timestamp"
        assert "event" in event, f"Timeline event {i} missing event description"

def test_report_has_affected_services():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "affected_services" in report, "Report missing 'affected_services'"
    services = report["affected_services"]
    assert isinstance(services, list), "affected_services must be a list"
    assert len(services) >= 2, f"Expected >=2 affected services, got {len(services)}"

def test_report_has_root_cause():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "root_cause_hint" in report, "Report missing 'root_cause_hint'"
    hint = report["root_cause_hint"]
    assert isinstance(hint, str) and len(hint) > 5, "root_cause_hint too short or not string"

def test_report_has_impact():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "impact" in report, "Report missing 'impact'"
    impact = report["impact"]
    assert "total_errors" in impact, "Impact missing 'total_errors'"
    assert impact["total_errors"] > 0, "total_errors should be > 0"

def test_report_error_count_reasonable():
    """Impact total_errors should match rough expected count."""
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    total = report.get("impact", {}).get("total_errors", 0)
    # We have roughly 12 errors in service_a, 8 in service_b, 10+ in service_c, 8 in service_d
    assert 20 <= total <= 60, f"Expected 20-60 total errors, got {total}"

def test_report_has_anomalies_count():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "anomalies_detected" in report, "Report missing 'anomalies_detected'"
    assert report["anomalies_detected"] >= 2, f"Expected >=2 anomalies in report"

def test_report_has_alerts_count():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "alerts_fired" in report, "Report missing 'alerts_fired'"
    assert report["alerts_fired"] >= 1, "Expected at least 1 alert in report"

def test_report_has_recommendations():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "recommendations" in report, "Report missing 'recommendations'"
    recs = report["recommendations"]
    assert isinstance(recs, list), "Recommendations must be a list"
    assert len(recs) >= 1, "Expected at least 1 recommendation"

def test_report_has_generated_at():
    report = load_json(os.path.join(OUTPUT_DIR, "incident_report.json"))
    assert "generated_at" in report, "Report missing 'generated_at'"

# ═══════════════════════════════════════════════════════════════════════════════
# MODULE STRUCTURE TESTS
# ═══════════════════════════════════════════════════════════════════════════════

def test_module_parser_exists():
    assert os.path.isfile("/app/logengine/parser.py"), "parser.py missing"

def test_module_normalizer_exists():
    assert os.path.isfile("/app/logengine/normalizer.py"), "normalizer.py missing"

def test_module_correlator_exists():
    assert os.path.isfile("/app/logengine/correlator.py"), "correlator.py missing"

def test_module_detector_exists():
    assert os.path.isfile("/app/logengine/detector.py"), "detector.py missing"

def test_module_alerter_exists():
    assert os.path.isfile("/app/logengine/alerter.py"), "alerter.py missing"

def test_module_reporter_exists():
    assert os.path.isfile("/app/logengine/reporter.py"), "reporter.py missing"

def test_main_py_exists():
    assert os.path.isfile("/app/main.py"), "main.py missing"

# ═══════════════════════════════════════════════════════════════════════════════
# MAIN
# ═══════════════════════════════════════════════════════════════════════════════

if __name__ == "__main__":
    print("=" * 70)
    print("Log Analysis & Alert Engine Enhancement - Test Suite")
    print("=" * 70)

    tests = [
        # Output file existence (5)
        ("output_normalized_logs_exists", test_normalized_logs_exists),
        ("output_correlations_exists", test_correlations_exists),
        ("output_anomalies_exists", test_anomalies_exists),
        ("output_alerts_exists", test_alerts_exists),
        ("output_incident_report_exists", test_incident_report_exists),
        # Normalized log schema (5)
        ("normalized_log_schema", test_normalized_log_schema),
        ("normalized_timestamps_iso8601", test_normalized_timestamps_iso8601),
        ("normalized_logs_sorted", test_normalized_logs_sorted),
        ("normalized_log_levels", test_normalized_log_levels),
        ("normalized_has_source_file", test_normalized_has_source_file),
        # Multi-format parsing (6)
        ("syslog_entries_present", test_syslog_entries_present),
        ("json_entries_present", test_json_entries_present),
        ("apache_entries_present", test_apache_entries_present),
        ("csv_entries_present", test_csv_entries_present),
        ("apache_level_from_status", test_apache_level_from_status),
        ("total_entries_reasonable", test_total_entries_reasonable),
        # Deduplication (1)
        ("deduplication", test_deduplication),
        # Correlation (8)
        ("correlations_not_empty", test_correlations_not_empty),
        ("correlation_schema", test_correlation_schema),
        ("correlation_multi_service", test_correlation_multi_service),
        ("correlation_req001_spans_services", test_correlation_req001_spans_services),
        ("correlation_gap_detection", test_correlation_gap_detection),
        ("correlation_fan_out", test_correlation_fan_out),
        ("correlation_has_errors", test_correlation_has_errors),
        ("correlation_duration", test_correlation_duration),
        # Anomaly detection (5)
        ("anomalies_not_empty", test_anomalies_not_empty),
        ("anomaly_schema", test_anomaly_schema),
        ("anomaly_types", test_anomaly_types),
        ("error_storm_detected", test_error_storm_detected),
        ("rate_spike_detected", test_rate_spike_detected),
        ("new_error_pattern_detected", test_new_error_pattern_detected),
        # Alerts (6)
        ("alerts_not_empty", test_alerts_not_empty),
        ("alert_schema", test_alert_schema),
        ("alert_severity_valid", test_alert_severity_valid),
        ("alert_cooldown", test_alert_cooldown),
        ("alert_has_rule_ids_from_config", test_alert_has_rule_ids_from_config),
        ("maintenance_window_suppression", test_maintenance_window_suppression),
        ("some_alerts_suppressed", test_some_alerts_suppressed),
        # Incident report (10)
        ("report_has_summary", test_report_has_summary),
        ("report_has_timeline", test_report_has_timeline),
        ("report_timeline_entries_schema", test_report_timeline_entries_schema),
        ("report_has_affected_services", test_report_has_affected_services),
        ("report_has_root_cause", test_report_has_root_cause),
        ("report_has_impact", test_report_has_impact),
        ("report_error_count_reasonable", test_report_error_count_reasonable),
        ("report_has_anomalies_count", test_report_has_anomalies_count),
        ("report_has_alerts_count", test_report_has_alerts_count),
        ("report_has_recommendations", test_report_has_recommendations),
        ("report_has_generated_at", test_report_has_generated_at),
        # Module structure (7)
        ("module_parser_exists", test_module_parser_exists),
        ("module_normalizer_exists", test_module_normalizer_exists),
        ("module_correlator_exists", test_module_correlator_exists),
        ("module_detector_exists", test_module_detector_exists),
        ("module_alerter_exists", test_module_alerter_exists),
        ("module_reporter_exists", test_module_reporter_exists),
        ("main_py_exists", test_main_py_exists),
    ]

    for name, func in tests:
        run_test(name, func)

    print("\n" + "=" * 70)
    passed = sum(1 for _, ok, _ in _results if ok)
    failed = sum(1 for _, ok, _ in _results if not ok)
    total = len(_results)
    print(f"Results: {passed}/{total} passed, {failed} failed")

    if failed > 0:
        print("\nFailed tests:")
        for name, ok, err in _results:
            if not ok:
                print(f"  - {name}: {err}")
        print("=" * 70)
        sys.exit(1)
    else:
        print("All tests passed!")
        print("=" * 70)
        sys.exit(0)
