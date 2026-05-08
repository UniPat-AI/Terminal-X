Add a new `alert` subcommand that evaluates enriched threats against configurable alert rules.

---

### Extension: `secsentinel alert`

```
secsentinel alert --rules <file> [--dedup-window <int>]
```

Read enriched threat JSON objects from stdin (one per line) and evaluate each against a set of alert rules loaded from a JSON file. Output one alert JSON per triggered rule match (after deduplication).

**Rules File Format**: JSON array of rule objects:

```json
[
  {
    "id": "R001",
    "name": "High-Risk Brute Force",
    "priority": 3,
    "conditions": {
      "threat_types": ["brute_force", "credential_stuffing"],
      "min_enriched_risk": 200.0,
      "min_severity_rank": 3,
      "actor_pattern": "APT-.*"
    }
  }
]
```

Rule fields:

- `id`: string, unique rule identifier.
- `name`: string, human-readable rule name.
- `priority`: integer (1-5), rule priority. Higher = more urgent.
- `conditions`: object with zero or more of the following keys. A threat matches a rule if **all present conditions** are satisfied (AND logic). If `conditions` is empty or missing all keys, the rule matches every threat.
  - `threat_types`: array of strings. Threat matches if its `threat_type` is in this list. If absent or empty, any type matches.
  - `min_enriched_risk`: float. Threat matches if its `enriched_risk_score >= min_enriched_risk`. If absent, any score matches.
  - `min_severity_rank`: integer (0-4). Threat matches if `sevRank(ioc_severity) >= min_severity_rank`. Severity ranks: none=0, low=1, medium=2, high=3, critical=4. If absent, any severity matches.
  - `actor_pattern`: string, a regular expression. Threat matches if **at least one** element in its `threat_actors` array matches this pattern (full string match, i.e., `^pattern$`). If `threat_actors` is empty, this condition fails. If absent, any actors (including empty) match.

**Deduplication**: Within a sliding window of `--dedup-window` minutes (default: `0`, meaning no dedup), if two threats trigger the same rule AND have the same `source_ip`, only output one alert — the one with the **higher** `enriched_risk_score`. The dedup window is based on reference timestamps. If `--dedup-window` is 0, no deduplication is performed (every match produces an alert).

**Per-alert output** (JSON, one per line, in input order — first occurrence of each dedup group):

```json
{
  "rule_id": "R001",
  "rule_name": "High-Risk Brute Force",
  "alert_priority": 600.0,
  "threat_type": "brute_force",
  "source_ip": "10.0.0.1",
  "enriched_risk_score": 200.0,
  "ioc_severity": "high",
  "reference_time": "2024-01-15T08:00:00Z",
  "matched_actors": ["APT-29"]
}
```

Field definitions:

- `rule_id`: string, the `id` of the matching rule.
- `rule_name`: string, the `name` of the matching rule.
- `alert_priority`: float, computed as `rule.priority * enriched_risk_score`.
- `threat_type`: string, from the matching threat.
- `source_ip`: string, from the matching threat.
- `enriched_risk_score`: float, from the matching threat (or the highest in a dedup group).
- `ioc_severity`: string, from the matching threat (matching the highest ERS in dedup group).
- `reference_time`: string, ISO 8601 reference timestamp of the matching threat.
- `matched_actors`: array of strings from the threat's `threat_actors` that matched the `actor_pattern` (if present in the rule). Sorted alphabetically. If the rule has no `actor_pattern`, this is the full sorted `threat_actors` array. Empty array `[]` if no actors.

**Output Ordering**: Alerts are output in the order threats are read from stdin. For each threat, rules are evaluated in the order they appear in the rules file. If a threat matches multiple rules, output one alert per matched rule.

**Error Handling**:

- `--rules` flag missing -> print error to stderr, exit 1
- Rules file not found or invalid JSON -> print error to stderr, exit 1
- Malformed threat JSON on stdin -> print error to stderr, exit 2

All existing subcommands must continue to work exactly as before.
