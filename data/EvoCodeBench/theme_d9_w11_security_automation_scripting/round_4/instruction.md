Add a new `timeline` subcommand that groups enriched threats into time buckets for temporal analysis.

---

### Extension: `secsentinel timeline`

```
secsentinel timeline --bucket-minutes <int> [--top-n <int>]
```

Read enriched threat JSON objects from stdin (one per line, as output by `secsentinel enrich`) and group them into fixed-width time buckets for temporal analysis.

**Bucket Alignment**: Bucket boundaries are aligned to multiples of `--bucket-minutes` minutes from the Unix epoch (UTC). A threat belongs to the bucket where:

```
bucket_start_seconds = floor(reference_timestamp_unix_seconds / (bucket_minutes * 60)) * (bucket_minutes * 60)
```

Reference timestamp: `first_seen` for most threat types; `timestamp` for `privilege_escalation` threats (same convention as `enrich` and `correlate`).

**Parameters**:

- `--bucket-minutes <int>`: Required. Positive integer, the width of each time bucket in minutes.
- `--top-n <int>`: Optional, default `3`. Maximum number of top threats to include per bucket.

**Per-bucket output** (JSON, one per line):

```json
{
  "bucket_start": "2024-01-15T08:00:00Z",
  "bucket_end": "2024-01-15T08:30:00Z",
  "threat_count": 5,
  "avg_risk": 150.0,
  "max_risk": 300.0,
  "min_risk": 50.0,
  "risk_std_dev": 79.06,
  "dominant_type": "brute_force",
  "type_distribution": {"brute_force": 3, "port_scan": 2},
  "unique_actors": ["APT-29", "Lazarus"],
  "severity_histogram": {"none": 0, "low": 1, "medium": 2, "high": 1, "critical": 1},
  "escalation_index": 0.417,
  "risk_trend": 6.667,
  "burst_score": 0.125,
  "top_threats": [...]
}
```

Field definitions:

- `bucket_start`: ISO 8601 formatted start of the time bucket (inclusive).
- `bucket_end`: ISO 8601 formatted end of the time bucket (exclusive). Equal to `bucket_start + bucket_minutes` minutes.
- `threat_count`: integer, number of threats in the bucket.
- `avg_risk`: float, arithmetic mean of `enriched_risk_score` values across all threats in the bucket.
- `max_risk`: float, maximum `enriched_risk_score` in the bucket.
- `min_risk`: float, minimum `enriched_risk_score` in the bucket.
- `risk_std_dev`: float, **population** standard deviation of `enriched_risk_score` values: `sqrt(sum((x_i - mean)^2) / n)`. `0.0` if `n == 1`.
- `dominant_type`: string, the `threat_type` that appears most frequently in the bucket. Ties broken alphabetically (smallest string value first).
- `type_distribution`: object mapping each `threat_type` present in the bucket to its count. Only include types with count > 0.
- `unique_actors`: sorted unique list of all actors from all threats' `threat_actors` arrays in the bucket. Flatten and deduplicate across all threats. Empty array `[]` if no actors are present.
- `severity_histogram`: object with **all five** severity levels as keys: `"none"`, `"low"`, `"medium"`, `"high"`, `"critical"`. Values are counts of threats with that `ioc_severity` in the bucket. **All five keys must always be present**, even when the count is 0.
- `escalation_index`: float. Sort threats in the bucket by reference timestamp ascending; ties broken by `threat_type` alphabetically. For each consecutive pair (threat[i], threat[i+1]), compute `delta = sev_rank(threat[i+1].ioc_severity) - sev_rank(threat[i].ioc_severity)`. Sum only the **positive** deltas. Divide by `4 * (n - 1)`, where n is `threat_count` and 4 is the maximum single-step escalation (from `none` rank 0 to `critical` rank 4). Result is `0.0` if `n < 2`. Severity ranks: `none=0`, `low=1`, `medium=2`, `high=3`, `critical=4`.
- `risk_trend`: float. The slope of the ordinary least squares (OLS) linear regression line fitting `enriched_risk_score` as a function of time offset in **minutes** from `bucket_start`. For each threat, the independent variable is the number of minutes between its reference timestamp and the bucket's start time. Output `0.0` when `n < 2` or when all threats in the bucket share the same reference timestamp.
- `burst_score`: float. Measures temporal clustering density within the bucket. For every **unordered pair** of threats (i, j) where i < j (by input order), compute `pair_proximity = 1.0 / (1.0 + abs_time_diff_minutes)` where `abs_time_diff_minutes` is the absolute difference between their reference timestamps in minutes. Sum all pair proximities, then divide by the number of pairs `n*(n-1)/2`. Output `0.0` when `n < 2`.
- `top_threats`: array of the top N enriched threat JSON objects, where N is `--top-n` (default 3). Sorted by `enriched_risk_score` descending; ties broken by reference timestamp ascending; further ties by `threat_type` alphabetically. If fewer than N threats exist in the bucket, include all of them.

**Output Sorting**: Buckets sorted by `bucket_start` ascending.

**Error Handling**:

- `--bucket-minutes` flag missing -> print error to stderr, exit 1
- `--bucket-minutes` value <= 0 -> print error to stderr, exit 1
- Malformed JSON input line -> print error to stderr, exit 2

All existing subcommands (`analyze`, `summarize`, `filter`, `respond`, `enrich`, `correlate`) must continue to work exactly as before.
