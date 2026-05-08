# Metrics Collection & Dashboard Builder — Bug Diagnosis and Fix

There's a Python metrics collection, aggregation, and dashboard system at `/app/`. It collects counter, gauge, and histogram metrics from multiple service endpoints (JSON files), stores them in a time-series database, computes aggregations (sum, avg, percentiles, rates), evaluates alert rules, builds text-based dashboards, and exports everything to JSON and CSV.

Someone recently rewrote parts of it and introduced several bugs. Users have been filing reports, and the system is producing wrong data across the board. Here's what people are seeing:

1. **Counter deltas go negative after service restarts** — When a service restarts and its counter resets to zero, the delta calculation produces large negative numbers instead of treating the new value as a fresh start. The dashboard shows impossible negative request counts.

2. **Histogram bucketing puts everything in the wrong bucket** — Values like 15ms latency end up in the [500,1000] bucket instead of [10,25]. The bucket distribution is completely wrong, with almost all observations landing in the highest bucket.

3. **Range queries miss the last data point** — When querying metrics for a time range like `[1700000100, 1700000500]`, the point at timestamp 1700000500 is missing from results. This causes the most recent sample to be dropped from aggregations.

4. **Downsampled averages are tiny nonsensical numbers** — Downsampling a series with values around 50-70 into 200-second windows produces averages like 0.25 instead of ~55. The numbers are off by orders of magnitude.

5. **Percentile calculations crash or return garbage** — Computing p95 or p99 on a series with 5 values either raises an IndexError or returns values way outside the actual data range. p50 also seems wrong.

6. **Rate calculation doesn't match wall-clock time** — The per-second rate for a counter that goes from 150 to 800 over 400 seconds should be ~1.625/s, but instead shows 130.0. The rate seems to scale with the number of samples, not elapsed time.

7. **Absent-metric alerts fire immediately on startup** — The "missing metric" alert for a health check endpoint triggers even before the system has had a chance to collect any data. Every metric that hasn't been seen before is immediately flagged as absent.

8. **Dashboard crashes on constant-value metrics** — When a gauge reports the same value for every sample (like `batch_size` always being 100), rendering the sparkline chart throws a ZeroDivisionError and the dashboard fails to build.

9. **CSV export has scrambled columns** — The CSV header says `timestamp,metric,labels,value` but the actual data rows have the columns in a different order. Importing the CSV into analysis tools produces garbage because timestamps are being read as values.

What you need to do:

1. **Find each bug** — Go through the source files in `/app/` and identify exactly where each of these 9 issues occurs.
2. **Fix them all** — Patch the source files. All 9, no partial credit.
3. **Write up a bug report** — Create `/app/output/bug_report.json` in this format:

```json
[
  {
    "bug_id": 1,
    "file": "collector.py",
    "function": "function_name",
    "line_number": 42,
    "symptom": "Which reported symptom this corresponds to",
    "root_cause": "Technical explanation of the bug",
    "fix_description": "What was changed to fix it"
  }
]
```

4. **Run the pipeline** — Execute `python3 /app/pipeline.py` to verify the system works end-to-end after fixes. Output files go to `/app/output/`.

## Source Files

- `/app/collector.py` — Metric collection from service JSON files (counters, gauges, histograms)
- `/app/time_series.py` — Time-series storage with range queries and downsampling
- `/app/aggregator.py` — Statistical aggregation (sum, avg, min, max, percentiles, rate)
- `/app/alerter.py` — Alert rule evaluation (threshold, rate change, absent metric)
- `/app/dashboard.py` — Text-based dashboard rendering (sparklines, status widgets, top-N tables)
- `/app/exporter.py` — JSON and CSV export
- `/app/pipeline.py` — Main orchestration and CLI entry point (DO NOT MODIFY)
- `/app/config.json` — Pipeline configuration (DO NOT MODIFY)
- `/app/metrics_data/` — Service metric data files (DO NOT MODIFY)

## Constraints

- Fix ALL 9 bugs. Partial fixes are not acceptable.
- Do NOT modify `pipeline.py`, `config.json`, or files in `metrics_data/`.
- Bug fixes must be minimal and targeted.
- The bug report must accurately identify file, function, and root cause for each bug.
- All output files go to `/app/output/`.
- Function signatures and return types must remain unchanged.
