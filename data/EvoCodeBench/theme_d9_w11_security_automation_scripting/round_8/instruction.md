### Extension: `secsentinel prioritize`

```
secsentinel prioritize --reference-time <RFC3339>
```

Read enriched threat events from stdin (one JSON per line) and output a prioritized list with composite threat scores. Each event is scored using a weighted multi-factor model, then sorted by priority.

**Scoring Model**

The composite `priority_score` is computed as:

```
priority_score = W_severity * severity_component
               + W_recency * recency_component
               + W_risk * risk_component
               + W_confidence * confidence_component
               + W_actor * actor_component
```

Fixed weights:
- `W_severity` = 0.30
- `W_recency` = 0.25
- `W_risk` = 0.25
- `W_confidence` = 0.15
- `W_actor` = 0.05

Component definitions:
- `severity_component` = `severity_rank / 4.0` where ranks are: none=0, low=1, medium=2, high=3, critical=4
- `recency_component` = `2^(-age_minutes / 60.0)` where `age_minutes = (reference_time - event_time).Minutes()`. If age is negative (event in the future), clamp to 0 (i.e., recency = 1.0). The event_time is determined from `first_seen`, or `timestamp` for `privilege_escalation` events.
- `risk_component` = `min(enriched_risk_score / 500.0, 1.0)`
- `confidence_component` = `max_ioc_confidence`
- `actor_component` = `min(len(threat_actors) / 3.0, 1.0)` (float division)

**Priority Labels** based on `priority_score`:
- `"critical"` if score >= 0.75
- `"high"` if score >= 0.50
- `"medium"` if score >= 0.25
- `"low"` if score < 0.25

**Output**: One JSON object per line, sorted by `priority_score` descending. Ties broken by `source_ip` ascending (lexicographic).

Each output JSON contains:

```json
{
  "source_ip": "10.0.0.1",
  "threat_type": "brute_force",
  "priority_score": 0.7117,
  "priority_label": "high",
  "components": {
    "severity": 0.75,
    "recency": 1.0,
    "risk": 0.4,
    "confidence": 0.8,
    "actor": 0.3333
  },
  "enriched_risk_score": 200.0,
  "ioc_severity": "high",
  "threat_actors": ["APT-29"],
  "reference_time": "2024-01-15T08:00:00Z"
}
```

Field notes:
- `reference_time` in the output is the **event's own** reference timestamp (not the `--reference-time` flag value).
- `threat_actors` is the array as-is from input (preserved order).
- `components` values are the raw component scores (0.0–1.0 range, before weight multiplication).

**Error Handling**:
- Missing `--reference-time` flag → print error to stderr, exit 1
- Invalid reference-time format → print error to stderr, exit 1
- Malformed JSON input → print error to stderr, exit 2

All existing subcommands must continue to work exactly as before.
