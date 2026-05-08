### Extension: `secsentinel anomaly`

```
secsentinel anomaly [--window W] [--threshold T]
```

Read aggregate JSON objects from stdin (one per line, in chronological order as output by `secsentinel aggregate`). Detect statistical anomalies using a dual-metric rolling z-score approach.

**Algorithm:**

1. Extract two metrics from each aggregate snapshot:
   - `risk` = `global_mean_risk` (float)
   - `threats` = `total_threats` (integer, treated as float for calculation)

2. For each snapshot at index `i` (0-based):
   - Compute the baseline window: the previous `min(W, i)` snapshots (i.e., indices from `max(0, i-W)` to `i-1` inclusive).
   - If the baseline contains fewer than 2 snapshots: **skip** this index (cannot compute standard deviation).
   - For **each** metric independently, compute from the baseline values:
     - `mean` = arithmetic mean of the baseline values
     - `stddev` = **population** standard deviation (divide by N, not N-1)
     - Z-score:
       - If `stddev == 0` and `current_value == mean`: `z = 0.0`
       - If `stddev == 0` and `current_value > mean`: `z = 999.0`
       - If `stddev == 0` and `current_value < mean`: `z = -999.0`
       - Otherwise: `z = (current_value - mean) / stddev`
   - Compute combined score: `combined_z = sqrt(z_risk² + z_threats²)`
   - If `combined_z >= threshold`: emit an anomaly record.

3. Sort output by `combined_z` descending. Ties broken by `index` ascending.

**Output format** (one JSON object per line, per anomaly):

```json
{
  "index": 6,
  "metrics": {
    "global_mean_risk": {
      "value": 400.0,
      "baseline_mean": 100.0,
      "baseline_stddev": 14.1421,
      "z_score": 21.2132
    },
    "total_threats": {
      "value": 5,
      "baseline_mean": 5.0,
      "baseline_stddev": 0.6325,
      "z_score": 0.0
    }
  },
  "combined_z": 21.2132,
  "baseline_count": 5,
  "direction": "above",
  "severity": "extreme"
}
```

**Field definitions:**

- `index`: 0-based position in the input sequence
- `metrics`: object with exactly two keys (`global_mean_risk` and `total_threats`), each containing:
  - `value`: the current snapshot's raw value for this metric (float for risk, integer cast to float for threats — output as number)
  - `baseline_mean`: mean of the baseline window values for this metric (rounded to 4 decimal places)
  - `baseline_stddev`: population standard deviation of the baseline window (rounded to 4 decimal places)
  - `z_score`: individual z-score for this metric (rounded to 4 decimal places)
- `combined_z`: `sqrt(z_risk² + z_threats²)` rounded to 4 decimal places
- `baseline_count`: integer, number of snapshots in the baseline window used for this point
- `direction`: determined by individual z-score signs:
  - `"above"` if `z_risk >= 0` AND `z_threats >= 0`
  - `"below"` if `z_risk <= 0` AND `z_threats <= 0`
  - `"mixed"` if one z-score is strictly positive and the other is strictly negative
- `severity`: based on `combined_z` value:
  - `"extreme"` if `combined_z >= 4.0`
  - `"high"` if `combined_z >= 3.0`
  - `"moderate"` if `combined_z >= 2.0` (this is the minimum since threshold defaults to 2.0)

**Rounding:** All float outputs (`baseline_mean`, `baseline_stddev`, `z_score`, `combined_z`) are rounded to exactly 4 decimal places. Use standard rounding (round half up). Integer values in `value` fields are output as integers (no decimal point) when the original field is `total_threats`.

**Defaults:**
- `--window`: 5
- `--threshold`: 2.0

**Error handling:**
- Fewer than 3 valid JSON lines on stdin → print error to stderr, exit 1
- Malformed JSON on any line → print error to stderr, exit 2
- `--window` value less than 2 → print error to stderr, exit 1

**Edge cases:**
- A snapshot may have `global_mean_risk: 0.0` or `total_threats: 0` — these are valid values.
- The `total_threats` field in the `metrics.total_threats.value` output must be a number (integer value, e.g., `5` not `5.0`).

All existing subcommands must continue to work exactly as before.
