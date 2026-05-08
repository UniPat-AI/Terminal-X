### Extension: `secsentinel histogram`

```
secsentinel histogram [--buckets N] [--min MIN] [--max MAX]
```

Read enriched threat events from stdin (one JSON object per line, same format as `secsentinel prioritize` input). Compute a distribution histogram and descriptive statistics based on the `enriched_risk_score` field.

**Algorithm:**

1. Parse all events from stdin. Extract `enriched_risk_score` (float) from each event.
2. Compute bucket boundaries:
   - `bucket_width = (max - min) / buckets`
   - Bucket `i` (0-indexed) covers `[min + i*width, min + (i+1)*width)` for `i = 0..buckets-2`
   - Last bucket covers `[min + (buckets-1)*width, max]` (inclusive upper bound)
   - Values < `min` are assigned to bucket 0
   - Values > `max` are assigned to the last bucket
3. Compute descriptive statistics from all values.

**Percentile method** (linear interpolation):
- Sort all values ascending.
- For percentile `p` (0-100): `rank = p/100 * (n-1)` where `n` = number of values.
- `lower = floor(rank)`, `upper = ceil(rank)`, `frac = rank - lower`
- `result = values[lower] + frac * (values[upper] - values[lower])`
- If `n = 1`: all percentiles equal the single value.

**Output format** (single JSON object):

```json
{
  "event_count": 5,
  "bucket_width": 100.0,
  "buckets": [
    {"range_start": 0.0, "range_end": 100.0, "count": 1, "percentage": 20.0},
    {"range_start": 100.0, "range_end": 200.0, "count": 1, "percentage": 20.0},
    {"range_start": 200.0, "range_end": 300.0, "count": 1, "percentage": 20.0},
    {"range_start": 300.0, "range_end": 400.0, "count": 1, "percentage": 20.0},
    {"range_start": 400.0, "range_end": 500.0, "count": 1, "percentage": 20.0}
  ],
  "statistics": {
    "min": 50.0,
    "max": 450.0,
    "mean": 250.0,
    "median": 250.0,
    "p90": 410.0,
    "p95": 430.0,
    "stddev": 141.4214
  }
}
```

**Field definitions:**

- `event_count`: total number of events processed
- `bucket_width`: width of each bucket (rounded to 4 decimal places)
- `buckets`: array of bucket objects ordered from lowest to highest range
  - `range_start`: lower bound of the bucket (inclusive)
  - `range_end`: upper bound of the bucket (exclusive for all except last bucket which is inclusive)
  - `count`: number of events falling in this bucket
  - `percentage`: `count / event_count * 100`, rounded to 4 decimal places
- `statistics`: computed from all `enriched_risk_score` values
  - `min`: minimum value
  - `max`: maximum value
  - `mean`: arithmetic mean (rounded to 4 decimal places)
  - `median`: 50th percentile using linear interpolation (rounded to 4 decimal places)
  - `p90`: 90th percentile using linear interpolation (rounded to 4 decimal places)
  - `p95`: 95th percentile using linear interpolation (rounded to 4 decimal places)
  - `stddev`: population standard deviation (divide by N, rounded to 4 decimal places)

**Rounding:** All computed float outputs are rounded to exactly 4 decimal places.

**Defaults:**
- `--buckets`: 5
- `--min`: 0
- `--max`: 500

**Error handling:**
- No valid events (empty input or all blank lines) → print error to stderr, exit 1
- Malformed JSON on any line → print error to stderr, exit 2
- `--buckets` value less than 2 → print error to stderr, exit 1
- `--min` >= `--max` → print error to stderr, exit 1

**Edge cases:**
- A single event is valid input (stddev = 0, all percentiles equal the single value).
- Values exactly at bucket boundaries: a value equal to `range_start` of bucket `i` belongs to bucket `i`. A value equal to `max` belongs to the last bucket.
- The `enriched_risk_score` field is the only field used from each input event; all other fields are ignored.

All existing subcommands must continue to work exactly as before.
