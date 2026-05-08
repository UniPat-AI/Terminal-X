Add IPv4 exact-match shadowing to the `enrich` subcommand and add a new `correlate` subcommand that groups enriched threats into attack campaigns.

---

### Correction: IPv4 Exact-Match Shadowing in `enrich`

Modify the `enrich` subcommand so that exact `ipv4` IOC matches take priority over `ipv4_cidr` matches when they target the same (field, IP address) pair on a threat.

**Rule**: After processing all non-CIDR IOC matches (exact `ipv4`, `port`, `user`), collect every (field_name, IP_address) pair that was matched by at least one exact `ipv4` IOC (that passed freshness and min-confidence filtering). These pairs form the **shadow set**. During CIDR candidate collection, skip any (field_name, IP_address) pair that appears in the shadow set. CIDR specificity resolution then proceeds only among unshadowed pairs.

**Updated Order of Operations**:

1. Compute `base_effective_confidence` for all IOCs (freshness tier)
2. Filter by `--min-confidence` using `base_effective_confidence`
3. Process all non-CIDR IOC matches (exact `ipv4`, `port`, `user`)
4. **NEW**: Build shadow set from exact `ipv4` matches in step 3
5. Collect CIDR candidates, **skipping shadowed (field, IP) pairs**
6. Resolve CIDR specificity (longest prefix wins) among remaining candidates
7. Determine final `matched_fields` from steps 3 + 6
8. Compute `adjusted_confidence` using matched_fields multipliers
9. Use `adjusted_confidence` for scoring formula, sorting, and output

**Granularity**: Shadowing is per (field_name, IP_address), not per field_name alone. For array fields (`dest_ips`, `compromised_hosts`), each element IP is considered independently. An exact `ipv4` IOC matching indicator `"10.0.0.50"` through `dest_ips` only shadows the specific element `"10.0.0.50"` in that array — other elements in the same array may still be matched by CIDR IOCs.

**Example**:

- IOC-A: `ipv4`, indicator `"10.0.0.50"` — matches `source_ip`
- IOC-B: `ipv4_cidr`, indicator `"10.0.0.0/24"`
- Threat: `source_ip="10.0.0.50"`, `dest_ips=["10.0.0.100"]`
- Shadow set: `{(source_ip, 10.0.0.50)}`
- IOC-B cannot claim `(source_ip, 10.0.0.50)` — shadowed
- IOC-B can claim `(dest_ips, 10.0.0.100)` — not shadowed (no exact ipv4 IOC matched `10.0.0.100`)
- Result: IOC-A `matched_fields=["source_ip"]`, IOC-B `matched_fields=["dest_ips"]`

Without the shadow rule, IOC-B would also claim `source_ip`, giving `matched_fields=["dest_ips", "source_ip"]`.

All other `enrich` behavior (freshness tiers, field confidence adjustment, scoring formula, sorting, etc.) remains unchanged.

---

### Extension: `secsentinel correlate`

```
secsentinel correlate --time-window <minutes> [--min-campaign-size <int>]
```

Read enriched threat JSON objects from stdin (one per line, as output by `secsentinel enrich`) and group them into attack campaigns based on shared threat actors and temporal proximity.

**Campaign Formation**:

Two threats are "linked" if **both** conditions are met:

1. They share at least one threat actor (the intersection of their `threat_actors` arrays is non-empty)
2. The absolute time difference between their reference timestamps is ≤ `--time-window` minutes

Reference timestamp: `first_seen` for most threat types; `timestamp` for `privilege_escalation` threats (same convention as `enrich`).

A **campaign** is a connected component in the link graph: if threat A is linked to threat B, and threat B is linked to threat C, then A, B, and C belong to the same campaign — even if A and C are not directly linked.

Threats with an empty `threat_actors` array (`[]`) can never be linked to another threat (since no shared actors exist).

**Parameters**:

- `--time-window <minutes>`: Required. Integer, the maximum temporal distance (in minutes) for two threats to be linkable.
- `--min-campaign-size <int>`: Optional, default `2`. Only output campaigns with at least this many threats. Threats not in any qualifying campaign are excluded from output.

**Campaign Output**:

For each qualifying campaign, output a single JSON object per line with these fields:

```json
{
  "campaign_id": "CAMP-001",
  "threat_count": 3,
  "threat_types": ["brute_force", "lateral_movement"],
  "shared_actors": ["APT-29"],
  "all_actors": ["APT-29", "DarkSide"],
  "combined_risk": 1234.5,
  "direct_link_count": 2,
  "cohesion": 0.6667,
  "propagation_score": 55.0,
  "max_severity": "critical",
  "time_span_minutes": 120.0,
  "earliest": "2024-01-15T08:00:00Z",
  "latest": "2024-01-15T10:00:00Z",
  "threats": [ ... ]
}
```

Field definitions:

- `campaign_id`: `"CAMP-NNN"` where NNN is a 3-digit zero-padded sequence number (starting at 001). Campaign IDs are assigned after sorting all qualifying campaigns by `earliest` reference timestamp ascending; ties broken by lexicographically smallest `threat_type` value within the campaign.
- `threat_count`: integer, number of threats in the campaign.
- `threat_types`: sorted unique list of `threat_type` values from all threats in the campaign.
- `shared_actors`: actors present in **every** threat's `threat_actors` array (set intersection across all threats in the campaign). Sorted alphabetically. Empty array `[]` if no actor appears in all threats.
- `all_actors`: actors present in **any** threat's `threat_actors` array (set union across all threats). Sorted alphabetically.
- `combined_risk`: float, sum of `enriched_risk_score` across all threats in the campaign.
- `direct_link_count`: integer, the number of distinct unordered pairs (i, j) of threats within the campaign that are directly linked (share at least one threat actor AND have reference timestamp difference ≤ `--time-window` minutes). This counts actual pairwise links, not transitive reachability.
- `cohesion`: float, `direct_link_count / (threat_count * (threat_count - 1) / 2.0)`. Measures how densely interconnected the campaign's threat graph is. A fully connected campaign has `cohesion = 1.0`; a chain-linked campaign (A-B-C where A and C are not directly linked) has `cohesion < 1.0`.
- `propagation_score`: float. For each directly linked pair (i, j) in the campaign, count the number of shared threat actors between threat i and threat j (`shared_count`). Apply a multiplier based on `shared_count`: if `shared_count >= 2`, multiplier is `0.1`; if `shared_count == 1`, multiplier is `0.05`. The pair's contribution is `(enriched_risk_score_i + enriched_risk_score_j) * multiplier`. `propagation_score` is the sum of all pair contributions across every directly linked pair in the campaign.
- `max_severity`: the highest `ioc_severity` among all threats in the campaign, using ordering `none` < `low` < `medium` < `high` < `critical`.
- `time_span_minutes`: float, `(latest_ref_timestamp - earliest_ref_timestamp)` converted to minutes (i.e., difference in seconds / 60.0). `0.0` if all threats share the same timestamp.
- `earliest`: ISO 8601 formatted earliest reference timestamp among the campaign's threats.
- `latest`: ISO 8601 formatted latest reference timestamp among the campaign's threats.
- `threats`: array of the original enriched threat JSON objects, sorted by `enriched_risk_score` descending; ties broken by reference timestamp ascending; further ties by `threat_type` alphabetically.

**Output Sorting**:

Sort campaigns by `combined_risk` descending, then by `cohesion` descending, then by `campaign_id` ascending.

**Error Handling**:

- `--time-window` flag missing → print error to stderr, exit 1
- Malformed JSON input line → print error to stderr, exit 2

All existing subcommands (`analyze`, `summarize`, `filter`, `respond`, `enrich`) must continue to work exactly as before, except for the IPv4 shadow correction to `enrich`.
