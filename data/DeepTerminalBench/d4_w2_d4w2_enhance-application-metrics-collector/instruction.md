# Application Metrics Collector Enhancement

## Background

You are given an existing Python metrics collection system located at `/app/metrics/` with 6 modules. The system currently only stores raw metric values and exports a simple plain-text dump. You must enhance it to provide production-grade metrics capabilities including histogram bucketing, sliding-window rate calculations, SLO compliance tracking, cardinality limiting, and multi-format export (Prometheus exposition format + JSON).

## Existing Codebase

The codebase has the following structure:

```
/app/
├── main.py                    # Pipeline entry point
├── config/
│   └── metrics.json           # Configuration
├── data/
│   └── metrics_stream.jsonl   # Input metric events (~145 events)
├── metrics/
│   ├── __init__.py
│   ├── collector.py           # MetricsCollector — loads/stores raw events
│   ├── histogram.py           # HistogramMetric — placeholder, needs bucketing
│   ├── gauge.py               # GaugeMetric — set/inc/dec, needs min/max/timestamp
│   ├── counter.py             # CounterMetric — monotonic inc, needs rate/reset
│   ├── registry.py            # MetricRegistry — stores by name, needs cardinality
│   └── exporter.py            # MetricExporter — plain text only, needs Prom/JSON
└── output/                    # Output directory (initially empty)
```

## Required Enhancements

### 1. Histogram Bucketing (`histogram.py`)

Enhance `HistogramMetric` to implement Prometheus-style histograms:

- Accept configurable bucket boundaries (from config). Boundaries for `http_request_duration_seconds` are: `[0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0]`
- Maintain cumulative bucket counts: each bucket `le="X"` counts observations where `value <= X`
- Always include a `+Inf` bucket (equals total count)
- Track `_sum` (sum of all observed values) and `_count` (total number of observations)
- Track per-label-set histograms (group observations by their labels)
- Handle NaN values: skip NaN observations (do not count them in any bucket, sum, or count)
- Handle +Inf values: count +Inf only in the `+Inf` bucket, add to count but not to sum

### 2. Sliding-Window Rate Calculations (`counter.py`)

Enhance `CounterMetric` to compute rates:

- Calculate rate of change over configurable sliding windows (from `sliding_windows` config: 60s, 300s, 900s)
- Rate = (last_value - first_value) / (last_timestamp - first_timestamp) for each window
- Accept timestamped observations: `record(value, labels, timestamp)`
- Detect counter resets: if a new value is less than the previous value for the same label set, log it and treat the new value as starting a fresh counter from that point
- Store reset events for reporting
- The `rate()` method should return rates for each window duration per label set

### 3. Gauge Min/Max Tracking (`gauge.py`)

Enhance `GaugeMetric` to track:

- Minimum and maximum values observed per label set
- Timestamp of the last update per label set
- Accept timestamped observations: `record(value, labels, timestamp)`
- A `summary()` method returning `{labels_key: {"current": v, "min": min_v, "max": max_v, "last_updated": ts}}`

### 4. Cardinality Limiting (`registry.py`)

Enhance `MetricRegistry` to enforce cardinality limits:

- Accept cardinality limits per metric name (from `cardinality_limits` config). A `default` key provides the global default.
- Track the number of unique label combinations per metric
- When a metric exceeds its cardinality limit, evict the least-recently-used (LRU) label combination
- Record all eviction events (metric name, evicted labels, reason)
- Provide a cardinality report: per-metric unique label count, limit, evictions

### 5. Prometheus Exposition Format Export (`exporter.py`)

Enhance `MetricExporter` to generate proper Prometheus exposition format:

- Each metric family starts with `# HELP metric_name help_text` and `# TYPE metric_name type`
- Type is one of: `counter`, `gauge`, `histogram`
- Labels are formatted as `{key1="value1",key2="value2"}`
- Label values must be escaped: backslash → `\\`, double-quote → `\"`, newline → `\n`
- Histogram metrics produce lines for each bucket: `metric_name_bucket{le="boundary",...} count`, plus `metric_name_sum{...} sum` and `metric_name_count{...} count`
- The `+Inf` bucket uses `le="+Inf"`
- Counter values are plain: `metric_name{labels} value`
- Gauge values are plain: `metric_name{labels} value`
- NaN values in output should be written as `NaN`
- +Inf values should be written as `+Inf`
- Metrics with no labels omit the `{}`: `metric_name value`
- Write output to the path specified in `config.export.prometheus_file`

### 6. JSON Export (`exporter.py`)

Add a JSON export method:

- Output structure:
  ```json
  {
    "generated_at": "ISO-8601 timestamp",
    "metric_families": [
      {
        "name": "metric_name",
        "type": "histogram|counter|gauge",
        "help": "help text",
        "metrics": [
          {
            "labels": {"key": "value"},
            "value": 123,
            ... (type-specific fields)
          }
        ]
      }
    ]
  }
  ```
- For histograms: include `buckets`, `sum`, `count` per label set
- For counters: include `value` and `rates` (per window) per label set, plus `resets` list
- For gauges: include `value`, `min`, `max`, `last_updated` per label set
- Write output to the path specified in `config.export.json_file`

### 7. SLO Compliance Tracking

Add SLO compliance calculation (can be in `exporter.py` or a new module):

- Read SLO targets from `config.slo_targets`
- For `percentile` type SLOs: compute the Nth percentile from histogram observations and check against threshold
- For `ratio` type SLOs: compute the ratio of one metric's total to another's total and check against threshold
- For `max_value` type SLOs: check if the maximum observed value is within threshold
- If the metric referenced by an SLO does not exist, mark compliance as `"N/A"` (not `true`/`false`)
- Output an SLO report to `config.export.slo_report_file`:
  ```json
  {
    "generated_at": "ISO-8601 timestamp",
    "slo_results": [
      {
        "name": "slo_name",
        "metric": "metric_name",
        "target": "description string",
        "actual_value": 0.123,
        "threshold": 0.5,
        "compliant": true,
        "description": "..."
      }
    ],
    "overall_compliance_pct": 75.0
  }
  ```
- `overall_compliance_pct` = percentage of applicable SLOs (excluding N/A) that are compliant

### 8. Enhanced `main.py`

Update `main.py` to:

- Load configuration from `/app/config/metrics.json`
- Initialize all metrics with proper types based on naming convention: `*_total` → counter, metrics with configured histogram boundaries → histogram, everything else → gauge
- Feed timestamped events through the collector into typed metrics
- Apply cardinality limits from config
- Compute SLO compliance
- Export to all formats (Prometheus, JSON, SLO report, cardinality report)
- Write a cardinality report to `config.export.cardinality_report_file`:
  ```json
  {
    "generated_at": "ISO-8601 timestamp",
    "metrics": [
      {
        "name": "metric_name",
        "type": "histogram|counter|gauge",
        "unique_label_sets": 15,
        "cardinality_limit": 50,
        "evictions": 0,
        "evicted_labels": []
      }
    ],
    "total_evictions": 0
  }
  ```

## Expected Output Files

After running `python3 /app/main.py`, the following files must exist:

1. **`/app/output/metrics.prom`** — Prometheus exposition format
2. **`/app/output/metrics.json`** — JSON metrics dump
3. **`/app/output/slo_report.json`** — SLO compliance report
4. **`/app/output/cardinality_report.json`** — Cardinality statistics

## Constraints

- **No external packages** — use only Python standard library
- Preserve the existing module file structure (`metrics/` package with the same 6 module files)
- The existing `MetricsCollector.load_from_jsonl()` and `MetricsCollector.record()` signatures must remain backward-compatible
- All numeric values in JSON output should be native numbers (not strings), except `"N/A"` for missing SLOs
- Timestamps in reports should be ISO-8601 format strings
