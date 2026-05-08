Two changes in this round: a **correction** to timeline's `escalation_index` and a new `aggregate` subcommand.

---

### Correction: `timeline` escalation_index formula

The `escalation_index` in `timeline` was previously defined to sum only **positive** severity deltas. This is corrected: it should sum the **absolute value** of all consecutive severity deltas (both escalations and de-escalations).

New formula: Sort threats by reference timestamp ascending (ties by `threat_type` alphabetically). For each consecutive pair, compute `delta = sev_rank(threat[i+1]) - sev_rank(threat[i])`. Sum `abs(delta)` for all pairs. Divide by `4 * (n - 1)`. Result is `0.0` if `n < 2`.

This measures **severity volatility** rather than just escalation.

---

### Extension: `secsentinel aggregate`

```
secsentinel aggregate
```

Read multiple snapshot JSON objects from stdin (one per line, as output by `secsentinel snapshot`) and produce a single consolidated aggregate report on stdout.

**Output** (single JSON object):

```json
{
  "snapshot_count": 3,
  "total_threats": 25,
  "total_campaigns": 5,
  "global_mean_risk": 225.0,
  "global_max_mean_risk": 350.0,
  "global_risk_category": "medium",
  "combined_actor_counts": {"APT-29": 10, "Lazarus": 5},
  "top_actor": "APT-29",
  "dominant_threat_type": "brute_force",
  "type_counts": {"brute_force": 8, "port_scan": 5, "lateral_movement": 7}
}
```

Field definitions:

- `snapshot_count`: integer, number of snapshot JSON objects read.
- `total_threats`: integer, sum of all `total_threats` values across snapshots.
- `total_campaigns`: integer, sum of all `active_campaigns` values across snapshots.
- `global_mean_risk`: float, **weighted** mean of `mean_enriched_risk` values, weighted by each snapshot's `total_threats`. Formula: `sum(snapshot.mean_enriched_risk * snapshot.total_threats) / sum(snapshot.total_threats)`. `0.0` if total_threats is 0.
- `global_max_mean_risk`: float, the maximum `mean_enriched_risk` among all snapshots. `0.0` if no snapshots.
- `global_risk_category`: string, based on `global_mean_risk` using the same thresholds as snapshot: `"low"` if < 100, `"medium"` if < 250, `"high"` if < 500, `"critical"` if >= 500.
- `combined_actor_counts`: object, merge of all `actor_threat_counts` from all snapshots. For each actor, sum the counts across snapshots.
- `top_actor`: string, the actor with the highest combined count. Ties broken alphabetically ascending. Empty string `""` if no actors.
- `dominant_threat_type`: string, the `dominant_threat_type` that appears most frequently across snapshots. If multiple types each dominate the same number of snapshots, break ties alphabetically ascending. Empty string `""` if no snapshots.
- `type_counts`: object, not directly from snapshots. For each snapshot, add its `total_threats` count attributed to its `dominant_threat_type`. This approximates the global type distribution based on snapshot dominance. Empty object `{}` if no snapshots.

**Empty input**: If stdin is empty (no snapshots), output: `snapshot_count: 0`, `total_threats: 0`, `total_campaigns: 0`, `global_mean_risk: 0.0`, `global_max_mean_risk: 0.0`, `global_risk_category: "low"`, `combined_actor_counts: {}`, `top_actor: ""`, `dominant_threat_type: ""`, `type_counts: {}`.

**Error Handling**:

- Malformed JSON input -> print error to stderr, exit 2

All existing subcommands must continue to work exactly as before, **except** for the corrected `escalation_index` in `timeline`.
