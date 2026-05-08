### Extension: `secsentinel compliance`

```
secsentinel compliance [--max-risk R] [--max-threats T] [--min-snapshots N]
```

Read aggregate JSON objects from stdin (one per line, same format as `secsentinel anomaly`/`forecast` input: objects with `global_mean_risk` float and `total_threats` integer). Check each snapshot against configurable security policy thresholds and report compliance status.

**Algorithm:**

1. Parse all snapshots from stdin.
2. For each snapshot at index `i`, check compliance:
   - A snapshot **passes** if: `global_mean_risk <= max_risk` AND `total_threats <= max_threats`
   - A snapshot **violates** if either condition fails.
3. For each violation, record which thresholds were exceeded:
   - `"risk_exceeded"` if `global_mean_risk > max_risk`
   - `"threats_exceeded"` if `total_threats > max_threats`
   - The `reasons` array is sorted alphabetically.
4. Compute compliance percentage and overall status.

**Output format** (single JSON object):

```json
{
  "total_snapshots": 5,
  "compliant_count": 3,
  "violation_count": 2,
  "compliance_percentage": 60.0,
  "status": "partial",
  "policy": {
    "max_risk": 300.0,
    "max_threats": 20
  },
  "violations": [
    {"index": 2, "global_mean_risk": 350.0, "total_threats": 15, "reasons": ["risk_exceeded"]},
    {"index": 3, "global_mean_risk": 250.0, "total_threats": 25, "reasons": ["threats_exceeded"]}
  ],
  "summary": {
    "worst_risk": 350.0,
    "worst_threats": 25,
    "mean_risk": 220.0,
    "mean_threats": 13.0
  }
}
```

**Field definitions:**

- `total_snapshots`: number of input snapshots processed
- `compliant_count`: number of snapshots meeting ALL thresholds
- `violation_count`: number of snapshots failing ANY threshold
- `compliance_percentage`: `compliant_count / total_snapshots * 100`, rounded to 4 decimal places
- `status`:
  - `"full"` if compliance_percentage == 100.0
  - `"partial"` if compliance_percentage > 0.0 and < 100.0
  - `"none"` if compliance_percentage == 0.0
- `policy`: object showing the thresholds used
  - `max_risk`: the max_risk threshold (float)
  - `max_threats`: the max_threats threshold (integer)
- `violations`: array of violation records, sorted by index ascending
  - `index`: 0-based position of the violating snapshot
  - `global_mean_risk`: the actual risk value at this snapshot
  - `total_threats`: the actual threats value (integer)
  - `reasons`: sorted array of strings indicating which thresholds were exceeded
- `summary`: statistics across ALL snapshots (not just violations)
  - `worst_risk`: maximum global_mean_risk across all snapshots
  - `worst_threats`: maximum total_threats across all snapshots (integer)
  - `mean_risk`: arithmetic mean of all global_mean_risk values (rounded to 4 decimal places)
  - `mean_threats`: arithmetic mean of all total_threats values (rounded to 4 decimal places)

**Rounding:** `compliance_percentage`, `mean_risk`, and `mean_threats` are rounded to 4 decimal places.

**Defaults:**
- `--max-risk`: 300.0
- `--max-threats`: 20
- `--min-snapshots`: 1

**Error handling:**
- Fewer than `min-snapshots` valid JSON lines → print error to stderr, exit 1
- Malformed JSON on any line → print error to stderr, exit 2
- `--max-risk` <= 0 → print error to stderr, exit 1
- `--max-threats` <= 0 → print error to stderr, exit 1

**Edge cases:**
- If no violations exist, the `violations` array is empty (`[]`).
- A snapshot with `global_mean_risk` exactly equal to `max_risk` is compliant (uses `<=`).
- A snapshot with `total_threats` exactly equal to `max_threats` is compliant (uses `<=`).

All existing subcommands must continue to work exactly as before.
