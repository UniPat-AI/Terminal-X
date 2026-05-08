### Conflict: `secsentinel prioritize` recency decay change

The recency component half-life is **reduced from 60 minutes to 30 minutes**. The updated formula is:

```
recency_component = 2^(-age_minutes / 30.0)
```

Previously it was `2^(-age_minutes / 60.0)`. All other aspects of `prioritize` remain unchanged (weights, other components, output format, sorting, error handling).

---

### Extension: `secsentinel track`

```
secsentinel track
```

Read enriched threat events from stdin (one JSON per line). Group events by `source_ip` and output one JSON object per unique IP (one per line), summarizing the activity from that source.

**Output fields** (per IP, single JSON object per line):

```json
{
  "source_ip": "10.0.0.1",
  "event_count": 3,
  "max_enriched_risk": 300.0,
  "threat_types": ["brute_force", "port_scan"],
  "threat_actors": ["APT-29", "Lazarus"],
  "first_activity": "2024-01-15T08:00:00Z",
  "last_activity": "2024-01-15T09:05:00Z",
  "threat_level": "high"
}
```

**Field definitions**:

- `source_ip`: the grouped IP address
- `event_count`: integer, number of events from this IP
- `max_enriched_risk`: float, maximum `enriched_risk_score` across all events from this IP
- `threat_types`: sorted array (ascending alphabetically) of unique `threat_type` values observed from this IP
- `threat_actors`: sorted array (ascending alphabetically) of unique actors across all events from this IP (flattened from each event's `threat_actors` array)
- `first_activity`: earliest `first_seen` timestamp (string comparison) across events from this IP
- `last_activity`: latest `last_seen` timestamp (string comparison) across events from this IP
- `threat_level`: string classification, evaluated in order (first match wins):
  - `"critical"` if `event_count >= 5` OR `max_enriched_risk >= 500.0`
  - `"high"` if `event_count >= 3` OR `max_enriched_risk >= 300.0`
  - `"medium"` if `event_count >= 2` OR `max_enriched_risk >= 150.0`
  - `"low"` otherwise

**Output ordering**: sorted by `max_enriched_risk` descending. Ties broken by `source_ip` ascending (lexicographic string comparison).

**Error handling**:
- Malformed JSON on any line → print error to stderr, exit 2
- Empty input (no events) → no output, exit 0

All existing subcommands must continue to work exactly as before (except for the `prioritize` recency change described above).
