Two changes in this round: a **conflict** with the previous `timeline` behavior and a new `snapshot` subcommand.

---

### Conflict: `timeline` dominant_type tiebreak change

The `dominant_type` field in `timeline` output previously broke ties alphabetically. **This is now changed.**

When multiple threat types share the highest count within a bucket, break the tie by the **highest mean `enriched_risk_score`** among the tied types (descending). If still tied, break alphabetically ascending (smallest string first).

All other `timeline` behavior remains unchanged.

---

### Extension: `secsentinel snapshot`

```
secsentinel snapshot [--campaign-window <int>] [--bucket-minutes <int>]
```

Read enriched threat JSON objects from stdin (one per line) and produce a single JSON summary report on stdout. The snapshot combines threat counting, campaign detection, timeline bucketing, and risk categorization into one output.

**Parameters**:

- `--campaign-window <int>`: Optional, default `60`. Time window in minutes for campaign detection (same semantics as `correlate --time-window`).
- `--bucket-minutes <int>`: Optional, default `60`. Bucket width in minutes for internal timeline analysis.

**Output** (single JSON object):

```json
{
  "total_threats": 10,
  "unique_sources": 5,
  "active_campaigns": 2,
  "max_campaign_size": 4,
  "risk_category": "high",
  "mean_enriched_risk": 250.0,
  "peak_bucket_avg": 350.0,
  "peak_bucket_start": "2024-01-15T08:00:00Z",
  "dominant_threat_type": "brute_force",
  "top_actor": "APT-29",
  "actor_threat_counts": {"APT-29": 5, "Lazarus": 3}
}
```

Field definitions:

- `total_threats`: integer, total number of input threats.
- `unique_sources`: integer, count of distinct `source_ip` values across all threats.
- `active_campaigns`: integer, number of campaigns detected using the same algorithm as `correlate` with the given `--campaign-window`. A campaign requires at least 2 threats sharing at least one threat actor within the time window.
- `max_campaign_size`: integer, size (threat count) of the largest campaign. `0` if no campaigns.
- `risk_category`: string. Based on `mean_enriched_risk`: `"low"` if < 100, `"medium"` if < 250, `"high"` if < 500, `"critical"` if >= 500.
- `mean_enriched_risk`: float, arithmetic mean of all `enriched_risk_score` values.
- `peak_bucket_avg`: float, the highest `avg_risk` among all timeline buckets (using the given `--bucket-minutes`). `0.0` if no threats.
- `peak_bucket_start`: string, the `bucket_start` timestamp of the peak bucket. Empty string `""` if no threats.
- `dominant_threat_type`: string, the most common `threat_type` across all input threats. Ties broken by highest mean `enriched_risk_score` among tied types, then alphabetically ascending.
- `top_actor`: string, the threat actor appearing in the most threats' `threat_actors` arrays. Ties broken alphabetically ascending. Empty string `""` if no actors present.
- `actor_threat_counts`: object mapping each threat actor to the number of threats that include that actor in their `threat_actors` array. Only include actors with count > 0. Empty object `{}` if no actors.

**Campaign detection**: Uses the same union-find algorithm as `correlate`: two threats belong to the same campaign if they share at least one threat actor AND their reference timestamps are within `--campaign-window` minutes of each other. Only groups with 2+ threats count as campaigns.

**Error Handling**:

- Empty stdin (no threats) -> output JSON with all zero/empty fields: `total_threats: 0`, `unique_sources: 0`, `active_campaigns: 0`, `max_campaign_size: 0`, `risk_category: "low"`, `mean_enriched_risk: 0.0`, `peak_bucket_avg: 0.0`, `peak_bucket_start: ""`, `dominant_threat_type: ""`, `top_actor: ""`, `actor_threat_counts: {}`.

All existing subcommands (`analyze`, `summarize`, `filter`, `respond`, `enrich`, `correlate`, `timeline`) must continue to work exactly as before, **except** for the `timeline` dominant_type tiebreak change described above.
