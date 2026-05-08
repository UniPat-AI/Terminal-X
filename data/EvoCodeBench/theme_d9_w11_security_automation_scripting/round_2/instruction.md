Add a new `enrich` subcommand to `secsentinel` that correlates detected threats with an IOC (Indicators of Compromise) database, performing IP-to-CIDR matching, TTL-based expiry, confidence filtering, and composite risk score enrichment.

---

### `secsentinel enrich --ioc <path> [--reference-time <timestamp>] [--min-confidence <float>]`

Read threat JSON objects from stdin (one per line, as output by `secsentinel analyze`) and an IOC database file. For each threat, match it against the IOC database entries, compute enriched scores, and output the enriched threat as a JSON object to stdout.

**IOC Database Format**:

The file at `<path>` is a JSON array of IOC entries:

```json
[
  {
    "id": "IOC-001",
    "indicator": "10.0.0.0/24",
    "indicator_type": "ipv4_cidr",
    "threat_actor": "APT-29",
    "confidence": 0.95,
    "tags": ["apt", "nation-state"],
    "severity": "critical",
    "last_updated": "2024-01-10T00:00:00Z",
    "ttl_hours": 720
  }
]
```

Fields:

- `id`: unique string identifier
- `indicator`: the indicator value (format depends on `indicator_type`)
- `indicator_type`: one of:
  - `"ipv4"`: exact IPv4 address match (e.g. `"10.0.0.5"`)
  - `"ipv4_cidr"`: CIDR range match (e.g. `"10.0.0.0/24"`, `"192.168.1.0/16"`)
  - `"port"`: port number as string (e.g. `"22"`)
  - `"user"`: exact username match (e.g. `"admin"`)
- `threat_actor`: string name of the attributed threat actor
- `confidence`: float from 0.0 to 1.0
- `tags`: array of strings (known values include `"apt"`, `"ransomware"`, `"botnet"`, `"scanner"`, `"phishing"`, `"cryptominer"`)
- `severity`: one of `"low"`, `"medium"`, `"high"`, `"critical"`
- `last_updated`: ISO 8601 timestamp
- `ttl_hours`: integer, number of hours the IOC remains valid after `last_updated`

**Matching Rules**:

For each input threat, check every IOC entry for a match:

- `ipv4` indicators: match if the indicator exactly equals any of these threat fields: `source_ip`, `dest_ip`, any element of `dest_ips`, any element of `compromised_hosts`.
- `ipv4_cidr` indicators: match if any of those same IP fields falls within the CIDR network range.
- `port` indicators: match if the indicator (parsed as integer) equals any element of the threat's `ports_scanned`.
- `user` indicators: match if the indicator exactly equals the threat's `user` field or any element of `target_users`.

Only check fields that exist in the threat object. For example, `dest_ips` only exists on `data_exfiltration` threats, `ports_scanned` only on `port_scan`, etc.

**Matched field names**: When an IOC matches through a specific threat field, record the JSON field name:
- `"source_ip"`, `"dest_ip"`, `"dest_ips"`, `"compromised_hosts"` for IP matches
- `"ports_scanned"` for port matches
- `"user"`, `"target_users"` for user matches

**TTL Validity**:

**Freshness Tiers** (replaces binary TTL):

Compute the IOC's age and freshness fraction relative to the reference time:

```
age_hours = (reference_time_unix - last_updated_unix) / 3600
freshness_fraction = age_hours / ttl_hours
```

Map the freshness fraction to a tier and freshness factor:

| Freshness fraction     | Tier     | Factor |
|------------------------|----------|--------|
| < 0.25                 | fresh    | 1.0    |
| >= 0.25 and < 0.50     | recent   | 0.9    |
| >= 0.50 and < 0.75     | aging    | 0.7    |
| >= 0.75 and < 1.00     | stale    | 0.5    |
| >= 1.00                | expired  | 0.0    |

Compute: `base_effective_confidence = confidence * freshness_factor`

An IOC with freshness_fraction >= 1.0 is expired and excluded from matching entirely (same as the old binary TTL behavior at the boundary).

The reference time is:
- The value of `--reference-time` if provided (a single ISO 8601 timestamp applied to all threats)
- Otherwise, the threat's `first_seen` field (or `timestamp` for `privilege_escalation` threats)

**Confidence Filter**:

`--min-confidence <float>` (default `0.0`): Only IOC entries with `base_effective_confidence >= min_confidence` participate in matching. Note: this filters on the freshness-adjusted confidence, not the raw confidence from the IOC database.

**Field Confidence Adjustment**:

After determining which fields an IOC matched through (including CIDR specificity resolution), compute the final adjusted confidence using field-specific multipliers:

| Matched field        | Multiplier |
|----------------------|------------|
| `source_ip`          | 1.0        |
| `dest_ip`            | 1.0        |
| `dest_ips`           | 0.8        |
| `compromised_hosts`  | 1.0        |
| `ports_scanned`      | 0.6        |
| `user`               | 1.0        |
| `target_users`       | 0.8        |

For each matching IOC: `adjusted_confidence = base_effective_confidence * max(multiplier for each of its matched_fields)`

**Order of operations** (critical):
1. Compute `base_effective_confidence` from freshness tier (for each IOC)
2. Filter by `--min-confidence` using `base_effective_confidence`
3. Resolve CIDR specificity using `base_effective_confidence` for tie-breaking
4. Determine final matched_fields from CIDR resolution + non-CIDR matches
5. Compute `adjusted_confidence` using matched_fields multipliers
6. Use `adjusted_confidence` for: scoring formula, `max_ioc_confidence` output, `ioc_matches` sorting

**IOC Deduplication**:

If the same IOC entry (by `id`) matches a single threat through multiple fields (e.g., `source_ip` and an element of `dest_ips` both fall in the same CIDR range), include that IOC only once in the `ioc_matches` array. Collect all matched field names into the `matched_fields` array, sorted alphabetically.

**Enriched Output**:

For each input threat, output a JSON object with all original threat fields preserved, plus these additional fields:

- `ioc_matches`: array of matching IOC entries. Each element:
  ```json
  {
    "ioc_id": "IOC-001",
    "indicator": "10.0.0.0/24",
    "indicator_type": "ipv4_cidr",
    "threat_actor": "APT-29",
    "confidence": 0.95,
    "tags": ["apt", "nation-state"],
    "matched_fields": ["source_ip"]
  }
  ```
  Empty array `[]` if no IOCs matched.

- `enriched_risk_score`: float, computed per the formula below.

- `threat_actors`: sorted unique list of `threat_actor` strings from all matching IOCs. Empty array `[]` if none.

- `max_ioc_confidence`: float, the maximum `adjusted_confidence` among all matching IOCs. `0.0` if no matches.

- `ioc_severity`: the highest `severity` among matching IOCs, using ordering low < medium < high < critical. The string `"none"` if no IOCs matched.

**Enriched Risk Score Formula**:

```
max_confidence = max(adjusted_confidence of each matching IOC), or 0.0 if none
tag_bonus = sum of recency-weighted per-tag bonuses across all matching IOCs (see below)
enriched_risk_score = risk_score * (1.0 + max_confidence) + tag_bonus + multi_vector_bonus + severity_contribution + actor_correlation_bonus
```

Note: `max_confidence` in the formula refers to the maximum `adjusted_confidence` (after freshness and field adjustment), not the raw confidence from the IOC database. The `confidence` field in each `ioc_matches` entry remains the raw IOC database value.

Per-tag bonus values:
- `"apt"` → 100.0
- `"ransomware"` → 75.0
- `"botnet"` → 50.0
- `"phishing"` → 30.0
- `"scanner"` → 25.0
- `"cryptominer"` → 20.0
- Any other tag string → 0.0

**Recency-Weighted Tag Bonus**:

Each unique tag is weighted by the maximum `freshness_factor` (the tier factor from the freshness table: 1.0, 0.9, 0.7, 0.5, or 0.0) among all matching IOCs carrying that tag:

1. For each matching IOC, note its `freshness_factor` (the tier factor, not `base_effective_confidence`).
2. For each unique tag across all matching IOCs, find the maximum `freshness_factor` among IOCs carrying that tag.
3. Multiply the tag's base bonus value by this maximum freshness factor.
4. Sum across all unique tags: `tag_bonus = Σ (tag_value × max_freshness_factor_for_tag)`.

Example: if IOC-A (freshness_factor=1.0) has tags `["apt"]` and IOC-B (freshness_factor=0.7) has tags `["apt", "botnet"]`:
- `apt` → max(1.0, 0.7) = 1.0 → 100.0 × 1.0 = 100.0
- `botnet` → max(0.7) = 0.7 → 50.0 × 0.7 = 35.0
- `tag_bonus` = 135.0

Important: use `freshness_factor` (the tier value: 1.0/0.9/0.7/0.5), not `base_effective_confidence` (= `confidence × freshness_factor`). These differ when the IOC's raw confidence ≠ 1.0.

**CIDR Specificity Resolution**:

When multiple `ipv4_cidr` IOC entries match the same IP address through the same threat field, only the most specific CIDR (longest prefix length) produces a match for that (field, IP address) pair. If two CIDRs have the same prefix length for the same (field, IP), prefer the one with higher `base_effective_confidence`; if still tied, prefer the lower IOC `id` (lexicographically).

This resolution is applied independently per threat field and per IP address within that field. For array fields like `dest_ips` or `compromised_hosts`, each element IP is resolved independently: an IOC receives credit for the field if it wins the specificity contest for at least one element.

This rule only applies to `ipv4_cidr` indicators. Exact `ipv4` matches are not affected by this resolution.

Example: if `source_ip` = `10.0.0.50` and two IOCs match via `10.0.0.0/8` (IOC-A) and `10.0.0.0/24` (IOC-B), only IOC-B matches through `source_ip` because /24 is more specific than /8. However, if `compromised_hosts` includes `10.1.0.1` which falls in IOC-A's /8 range but not IOC-B's /24 range, IOC-A still matches through `compromised_hosts` for that IP.

**Multi-Vector Bonus**:

Count the number of distinct `indicator_type` values among all matching IOCs (after CIDR specificity resolution):

- 0 or 1 distinct type → `multi_vector_bonus = 0.0`
- 2 distinct types → `multi_vector_bonus = 25.0`
- 3 or more distinct types → `multi_vector_bonus = 50.0`

**Severity Contribution**:

Each matching IOC contributes a severity-weighted score. Sum the weights across all matching IOCs (each IOC counted once, regardless of how many fields it matched through):

- `"low"` → 5
- `"medium"` → 10
- `"high"` → 20
- `"critical"` → 40

If no IOCs match the threat: `enriched_risk_score` equals the original `risk_score` (all bonus terms are zero).

**Actor Correlation Bonus**:

Count the number of distinct `threat_actor` values among all matching IOCs:

- 0 or 1 distinct actor → `actor_correlation_bonus = 0.0`
- 2 distinct actors → `actor_correlation_bonus = 15.0`
- 3 or more distinct actors → `actor_correlation_bonus = 30.0`

**Sorting Rules**:

- `ioc_matches` within each threat: sort by `adjusted_confidence` descending, then by `ioc_id` ascending. Note: the `confidence` field in the output remains the raw IOC database value, but the sort key is `adjusted_confidence`.
- Output threats: sort by `enriched_risk_score` descending. Ties broken by `first_seen` ascending (use `timestamp` for `privilege_escalation`). Further ties broken by `threat_type` alphabetically.

**Error Handling**:

- `--ioc` flag missing → print error to stderr, exit 1
- IOC file not found → print error to stderr, exit 1
- Invalid JSON in IOC file → print error to stderr, exit 2
- Malformed threat input line → print error to stderr, exit 2

All existing subcommands (`analyze`, `summarize`, `filter`, `respond`) must continue to work exactly as before.
