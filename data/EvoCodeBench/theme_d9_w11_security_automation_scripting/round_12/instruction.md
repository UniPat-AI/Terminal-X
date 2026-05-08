### Correction: `secsentinel prioritize` label boundaries

The `prioritize` command has incorrect priority_label thresholds. The boundaries are too lenient, causing events to be classified at higher priority than appropriate.

**Fix:** Update the priority_label boundaries to:
- `"critical"` if priority_score >= 0.80 (was 0.75)
- `"high"` if priority_score >= 0.55 (was 0.50)
- `"medium"` if priority_score >= 0.30 (was 0.25)
- `"low"` if priority_score < 0.30

All other behavior of the `prioritize` command remains unchanged (weights, recency formula, component calculations, sorting, etc.).

---

### Extension: `secsentinel forecast`

```
secsentinel forecast [--steps N]
```

Read aggregate JSON objects from stdin (one per line, same format as `secsentinel anomaly` input: objects with `global_mean_risk` float and `total_threats` integer). Uses OLS (Ordinary Least Squares) linear regression to predict future metric values and assess trends.

**Algorithm:**

1. Parse all input snapshots. Assign each snapshot index `x = 0, 1, 2, ...` as the independent variable.

2. For each metric (`global_mean_risk` and `total_threats`, treating threats as float):
   - Compute OLS regression parameters for line `y = slope * x + intercept`:
     - `slope = (n * Σ(x_i * y_i) - Σx_i * Σy_i) / (n * Σ(x_i²) - (Σx_i)²)`
     - `intercept = (Σy_i - slope * Σx_i) / n`
   - Generate predictions for indices `n, n+1, ..., n+steps-1` using the fitted line.
   - Determine trend from the rounded slope value:
     - `"increasing"` if `round4(slope) > 0`
     - `"decreasing"` if `round4(slope) < 0`
     - `"stable"` if `round4(slope) == 0`

3. Determine `overall_trend` from individual metric trends:
   - `"increasing"` if at least one metric is "increasing" AND no metric is "decreasing"
   - `"decreasing"` if at least one metric is "decreasing" AND no metric is "increasing"
   - `"mixed"` if one metric is "increasing" and the other is "decreasing"
   - `"stable"` if both metrics are "stable"

4. Determine `alert_level` from slope magnitudes:
   - For each metric with `slope > 0`: compute `ratio = slope / max(mean_of_all_values, 1.0)`
   - `"critical"` if any ratio >= 0.5
   - `"warning"` if any ratio >= 0.2
   - `"normal"` otherwise
   - (Metrics with slope <= 0 are ignored for alert calculation)

**Output format** (single JSON object):

```json
{
  "input_count": 5,
  "metrics": {
    "global_mean_risk": {
      "slope": 20.0,
      "intercept": 100.0,
      "trend": "increasing",
      "last_value": 180.0,
      "predictions": [200.0, 220.0, 240.0]
    },
    "total_threats": {
      "slope": 0.0,
      "intercept": 5.0,
      "trend": "stable",
      "last_value": 5,
      "predictions": [5.0, 5.0, 5.0]
    }
  },
  "overall_trend": "increasing",
  "alert_level": "normal"
}
```

**Field definitions:**

- `input_count`: number of valid input snapshots
- `metrics`: object with exactly two keys (`global_mean_risk` and `total_threats`), each containing:
  - `slope`: OLS slope parameter (rounded to 4 decimal places)
  - `intercept`: OLS intercept parameter (rounded to 4 decimal places)
  - `trend`: "increasing", "decreasing", or "stable" (based on rounded slope sign)
  - `last_value`: the last input snapshot's raw value for this metric (integer for `total_threats`, float for `global_mean_risk`)
  - `predictions`: array of N predicted values for the next N indices (each rounded to 4 decimal places)
- `overall_trend`: "increasing", "decreasing", "mixed", or "stable"
- `alert_level`: "critical", "warning", or "normal"

**Rounding:** All computed float outputs (`slope`, `intercept`, prediction values) are rounded to exactly 4 decimal places. The `last_value` field preserves the original type (integer for threats, float for risk).

**Defaults:**
- `--steps`: 3

**Error handling:**
- Fewer than 3 valid JSON lines on stdin → print error to stderr, exit 1
- Malformed JSON on any line → print error to stderr, exit 2
- `--steps` value less than 1 → print error to stderr, exit 1

**Edge cases:**
- Predictions may be negative (mathematical projection, not clamped).
- If all input values for a metric are identical, slope=0, intercept=that_value, predictions are all that value.
- The `total_threats` `last_value` must output as integer in JSON (e.g., `5` not `5.0`).

All existing subcommands must continue to work exactly as before (with the corrected `prioritize` boundaries above).
