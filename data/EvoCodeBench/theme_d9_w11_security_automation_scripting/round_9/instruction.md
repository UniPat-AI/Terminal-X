### Extension: `secsentinel diff`

```
secsentinel diff
```

Read exactly **two** aggregate JSON objects from stdin (one per line, as output by `secsentinel aggregate`). The first line is the **baseline** (earlier period) and the second line is the **current** (later period). Output a single JSON object describing what changed between them.

**Output** (single JSON object):

```json
{
  "threat_count_delta": 3,
  "threat_count_pct_change": 60.0,
  "risk_delta": 150.0,
  "risk_pct_change": 75.0,
  "risk_trend": "increasing",
  "new_actors": ["APT-41"],
  "gone_actors": [],
  "persistent_actors": ["APT-29", "Lazarus"],
  "actor_count_deltas": {"APT-29": 2, "APT-41": 2, "Lazarus": -1},
  "type_shift": {"brute_force": 2, "lateral_movement": 3, "port_scan": -2},
  "campaign_delta": 2,
  "risk_category_change": {"from": "medium", "to": "high"},
  "escalation": true
}
```

**Field definitions**:

- `threat_count_delta`: integer, `current.total_threats - baseline.total_threats`
- `threat_count_pct_change`: float, `(threat_count_delta / baseline.total_threats) * 100`. Edge case: if `baseline.total_threats == 0`, output `100.0` if delta > 0, `-100.0` if delta < 0, `0.0` if delta == 0.
- `risk_delta`: float, `current.global_mean_risk - baseline.global_mean_risk`
- `risk_pct_change`: float, `(risk_delta / baseline.global_mean_risk) * 100`. Edge case: if `baseline.global_mean_risk == 0`, output `100.0` if delta > 0, `-100.0` if delta < 0, `0.0` if delta == 0.
- `risk_trend`: string, `"increasing"` if `risk_delta > 0`, `"decreasing"` if `risk_delta < 0`, `"stable"` if `risk_delta == 0`.
- `new_actors`: array of strings, actors present in current's `combined_actor_counts` but NOT in baseline's. Sorted alphabetically ascending.
- `gone_actors`: array of strings, actors present in baseline's `combined_actor_counts` but NOT in current's. Sorted alphabetically ascending.
- `persistent_actors`: array of strings, actors present in BOTH. Sorted alphabetically ascending.
- `actor_count_deltas`: object, for **every** actor that appears in either snapshot: `current_count - baseline_count`. If an actor is absent from one side, its count on that side is 0.
- `type_shift`: object, for **every** type key that appears in either snapshot's `type_counts`: `current_count - baseline_count`. If a type is absent from one side, its count on that side is 0.
- `campaign_delta`: integer, `current.total_campaigns - baseline.total_campaigns`
- `risk_category_change`: object with `"from"` and `"to"` keys, showing the baseline and current `global_risk_category` values.
- `escalation`: boolean, `true` if the current risk category is **strictly higher** than the baseline's. Category ordering: low < medium < high < critical. `false` if same or lower.

**Error Handling**:
- Fewer than 2 valid JSON lines on stdin → print error to stderr, exit 1
- Malformed JSON → print error to stderr, exit 2

All existing subcommands must continue to work exactly as before.
