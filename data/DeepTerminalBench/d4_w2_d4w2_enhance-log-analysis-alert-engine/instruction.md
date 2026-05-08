# Log Analysis & Alert Engine Enhancement

## Overview

You are given an existing Python log analysis system located at `/app/logengine/` with 6 modules and an entry point at `/app/main.py`. The system currently has basic functionality but needs significant enhancements to support multi-format log parsing, cross-service correlation, anomaly detection, alert rule evaluation, and incident reporting.

## Current System

The existing codebase has these modules:
- `/app/logengine/parser.py` — Parses only syslog format logs
- `/app/logengine/normalizer.py` — Normalizes only one timestamp format
- `/app/logengine/correlator.py` — Placeholder with empty implementation
- `/app/logengine/detector.py` — Only detects ERROR level logs
- `/app/logengine/alerter.py` — Sends an alert on every error (no rules, no cooldown)
- `/app/logengine/reporter.py` — Generates a single-line text summary

Configuration files:
- `/app/config/alerts.json` — Alert rules, cooldown periods, maintenance windows
- `/app/config/services.json` — Service metadata and dependencies

Log data (4 services):
- `/app/data/service_a.log` — Syslog format
- `/app/data/service_b.jsonl` — JSON lines format
- `/app/data/service_c.log` — Apache Combined Log Format
- `/app/data/service_d.csv` — CSV format with headers

## Required Enhancements

### 1. Multi-Format Log Parsing (`parser.py`)

Enhance `LogParser` to handle all 4 log formats:

- **Syslog**: `MMM DD HH:MM:SS hostname service[pid]: message`
- **JSON lines**: Each line is a JSON object with keys: `timestamp`, `service`, `level`, `request_id`, `message`, and optional `trace_id`, `session_id`, `response_time_ms`
- **Apache Combined**: `IP - - [DD/Mon/YYYY:HH:MM:SS +ZZZZ] "METHOD /path HTTP/1.1" status size "referer" "user-agent"` — extract level from status code (2xx=INFO, 3xx=INFO, 4xx=WARN, 5xx=ERROR)
- **CSV**: Standard CSV with headers `timestamp,service,level,request_id,message`

Each parsed line must produce a normalized `LogEntry` dict with keys: `timestamp`, `service`, `level`, `message`, `request_id` (nullable), `trace_id` (nullable), `session_id` (nullable), `source_file`, `original_line`, `response_time_ms` (nullable).

Multi-line stack traces (lines starting with whitespace after an ERROR line) must be appended to the previous entry's message.

Malformed lines must be skipped (increment a `malformed_count` counter, do not crash).

### 2. Timestamp Normalization (`normalizer.py`)

Enhance `LogNormalizer` to convert all timestamps to UTC ISO 8601 format (`YYYY-MM-DDTHH:MM:SSZ`).

Supported input formats:
- **Unix epoch** (float): e.g., `1706184000.123`
- **ISO 8601 with timezone**: e.g., `2025-01-25T10:00:00+08:00`
- **Syslog format**: e.g., `Jan 25 10:00:00` (assume current year, UTC)
- **Apache format**: e.g., `25/Jan/2025:10:00:00 +0000`
- **Relative timestamps**: e.g., `5m ago`, `2h ago` (relative to a configurable reference time)

Logs without timezone info default to UTC. The normalizer should also deduplicate entries: if two entries have the same `timestamp` + `service` + `message`, keep only the first.

### 3. Cross-Service Correlation (`correlator.py`)

Implement `RequestCorrelator` to:

- Group log entries by `request_id`, `trace_id`, or `session_id`
- For each correlation group, build a timeline sorted by timestamp showing which services were involved
- Detect **gaps**: if consecutive entries in a correlation chain are >5 seconds apart, flag as a gap
- Detect **fan-out**: if a single request_id appears in 3+ distinct services within a single correlation chain
- Entries without any correlation ID (`request_id`, `trace_id`, `session_id` all null) cannot be correlated and are excluded

Output format per correlation:
```json
{
  "correlation_id": "req-001",
  "correlation_type": "request_id",
  "entries": [...],
  "services": ["service_a", "service_b"],
  "duration_ms": 1234,
  "gaps": [{"from_service": "a", "to_service": "b", "gap_seconds": 7.2}],
  "has_fan_out": true,
  "has_errors": false
}
```

### 4. Anomaly Detection (`detector.py`)

Enhance `AnomalyDetector` to detect:

- **Rate spike**: If the log rate in any 1-minute window exceeds 3x the baseline rate (baseline = average rate over first 20% of time range), flag it. Report the window start time, actual rate, and baseline rate.
- **New error pattern**: Error messages (after stripping numbers/IDs) not seen in the first 20% of logs. Report the pattern and first occurrence time.
- **Error storm**: More than 10 ERROR-level entries in any 30-second window from the same service. Report service, window, and count.
- **Service degradation**: If a service's median response time increases in 3 consecutive 1-minute windows. Report the service and the window response times.

### 5. Alert Rule Evaluation (`alerter.py`)

Enhance `AlertEngine` to:

- Load alert rules from `/app/config/alerts.json`
- Each rule has: `id`, `name`, `condition` (type + threshold), `severity` (info/warn/critical), `cooldown_seconds`
- **Cooldown**: After firing an alert for a given rule+service, suppress further alerts for that rule+service within the cooldown period
- **Severity escalation**: If the same rule fires for the same service more than `escalation_count` times (from config), escalate severity (info->warn->critical)
- **Maintenance windows**: During configured maintenance windows (start/end times), suppress ALL alerts. Maintenance windows are in the config.
- **Alert grouping**: Group alerts by rule_id and service for the output

### 6. Incident Report Generation (`reporter.py`)

Enhance `IncidentReporter` to generate a structured incident report:

```json
{
  "generated_at": "ISO timestamp",
  "summary": "Brief description of the incident",
  "timeline": [{"timestamp": "...", "event": "...", "service": "...", "severity": "..."}],
  "affected_services": ["service_a", "service_b"],
  "root_cause_hint": "First error in the cascade chain",
  "impact": {
    "total_errors": 42,
    "error_rate_percent": 15.3,
    "affected_endpoints": ["/api/orders", "/api/payments"],
    "affected_request_count": 12
  },
  "anomalies_detected": 5,
  "alerts_fired": 8,
  "recommendations": ["Investigate service_b database connection pool", "..."]
}
```

The `root_cause_hint` should identify the first error entry in the earliest correlation chain that contains errors.

## Entry Point

`python3 /app/main.py` should:
1. Parse all log files from `/app/data/`
2. Normalize timestamps and deduplicate
3. Correlate across services
4. Detect anomalies
5. Evaluate alert rules
6. Generate incident report
7. Write all outputs to `/app/output/`

## Output Files

All output files go to `/app/output/`:
- `normalized_logs.jsonl` — One JSON object per line, all normalized log entries sorted by timestamp
- `correlations.json` — JSON array of correlation objects
- `anomalies.json` — JSON array of anomaly objects, each with `type`, `details`, `timestamp`
- `alerts.json` — JSON array of alert objects with `rule_id`, `service`, `severity`, `timestamp`, `message`, `suppressed` (bool)
- `incident_report.json` — Single JSON object with the incident report

## Constraints

- Use only Python standard library (no external packages)
- Malformed lines must be skipped gracefully
- Empty log files must not crash the system
- All timestamps in output must be UTC ISO 8601
- Preserve the existing module structure and class names
- The `main.py` entry point structure should be preserved (enhance, don't rewrite from scratch)
