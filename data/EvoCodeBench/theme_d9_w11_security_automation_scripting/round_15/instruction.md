### Correction: `secsentinel forecast` alert thresholds

The alert level thresholds in `secsentinel forecast` are being adjusted for earlier detection:

- `critical`: ratio >= **0.4** (was 0.5)
- `warning`: ratio >= **0.15** (was 0.2)
- `normal`: ratio < 0.15 (was < 0.2)

Everything else about the forecast subcommand remains unchanged.

### Extension: `secsentinel rate`

```
secsentinel rate [--min-snapshots N]
```

Read aggregate JSON objects from stdin (one per line, same format as `secsentinel forecast` input: objects with `global_mean_risk` float and `total_threats` integer). Compute the rate of change between consecutive snapshots for each metric.

**Algorithm:**

1. Parse all snapshots from stdin.
2. For each consecutive pair of snapshots at indices `i` and `i+1`, compute the delta:
   - `risk_delta[i] = snapshots[i+1].global_mean_risk - snapshots[i].global_mean_risk`
   - `threats_delta[i] = snapshots[i+1].total_threats - snapshots[i].total_threats`
3. For each metric, compute:
   - `mean_rate`: arithmetic mean of all deltas (rounded to 4 decimal places)
   - `max_rate`: maximum absolute delta value (the actual delta value with sign, not abs; pick the one with largest absolute magnitude; if tied, pick the positive one)
   - `min_rate`: minimum absolute delta value (actual delta with smallest absolute magnitude; if tied, pick the positive one)
   - `volatility`: population standard deviation of the deltas (rounded to 4 decimal places)
4. Determine `stability` for each metric:
   - `"stable"` if `volatility < 0.1 * max(abs(mean_rate), 1.0)`
   - `"volatile"` otherwise
5. Determine `overall_stability`:
   - `"stable"` if both metrics are stable
   - `"volatile"` if either metric is volatile

**Output format** (single JSON object):

```json
{
  "input_count": 5,
  "step_count": 4,
  "metrics": {
    "global_mean_risk": {
      "mean_rate": 50.0,
      "max_rate": 80.0,
      "min_rate": 20.0,
      "volatility": 22.3607,
      "stability": "volatile",
      "deltas": [20.0, 40.0, 60.0, 80.0]
    },
    "total_threats": {
      "mean_rate": 2.0,
      "max_rate": 3.0,
      "min_rate": 1.0,
      "volatility": 0.7071,
      "stability": "stable",
      "deltas": [1, 2, 3, 2]
    }
  },
  "overall_stability": "volatile"
}
```

**Field definitions:**

- `input_count`: number of input snapshots
- `step_count`: number of deltas computed (`input_count - 1`)
- `metrics`: object with per-metric rate analysis
  - `mean_rate`: average rate of change (float, rounded to 4 decimal places)
  - `max_rate`: delta with the largest absolute magnitude (preserves sign; float for risk, integer for threats)
  - `min_rate`: delta with the smallest absolute magnitude (preserves sign; float for risk, integer for threats)
  - `volatility`: population standard deviation of deltas (float, rounded to 4 decimal places)
  - `stability`: `"stable"` or `"volatile"`
  - `deltas`: array of all computed deltas (float for risk, integer for threats)
- `overall_stability`: `"stable"` if both metrics stable, else `"volatile"`

**Type rules:**
- `total_threats` deltas and `max_rate`/`min_rate` are integers (since threats are always integers)
- `global_mean_risk` deltas and `max_rate`/`min_rate` are floats

**Defaults:**
- `--min-snapshots`: 2

**Error handling:**
- Fewer than `min-snapshots` valid JSON lines → print error to stderr, exit 1
- Malformed JSON on any line → print error to stderr, exit 2
- `--min-snapshots` < 2 → print error to stderr, exit 1

All existing subcommands must continue to work exactly as before (except for the forecast alert threshold correction above).
