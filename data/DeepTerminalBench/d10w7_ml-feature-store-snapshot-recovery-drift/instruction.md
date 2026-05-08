# ML Feature Store Snapshot Recovery & Drift Detection



## Background

You're responsible for the feature store behind a recommendation system. It holds 5 feature groups that get refreshed in weekly batch cycles:

- **user_profile** — Demographics and behavioral features for users
- **item_catalog** — Product catalog features
- **interaction_history** — User-item interaction events
- **user_embeddings** — Pre-computed user embedding vectors
- **context_features** — Contextual stuff like device type, time of day, etc.

Each group keeps multiple versioned snapshots as CSV files (`v1.csv`, `v2.csv`, ...) with version metadata tracked in JSON sidecar files.

During the most recent batch update, the job hit a `MemoryError` and crashed partway through. Two feature groups (`user_profile` and `interaction_history`) were left in a partially-written state. You need to figure out what happened, find the problems, and put together a recovery plan.

## Where Everything Lives

All feature store data is under `/app/feature_store/`:
- `{group_name}/v{N}.csv` — Versioned feature data
- `metadata/{group_name}_versions.json` — Version metadata (JSON array)
- `config.json` — Schema definitions, constraints, FK relationships, freshness SLAs
- `crash_log.json` — Details about the crash event

## What You Need to Build

Write a Python program at `/app/recover.py` that reads through the feature store data and produces 6 output files in `/app/output/`:

### 1. `feature_audit.json`

Audit each version of every feature group. For each version, report:
```json
{
  "group_name": "...",
  "version_id": "v1",
  "row_count": 50,
  "column_count": 7,
  "columns": ["col1", "col2", ...],
  "schema_hash": "...",
  "null_primary_keys": 0,
  "null_counts": {"col1": 0, "col2": 3, ...},
  "status": "complete"
}
```
Output as a JSON array of all version audits, sorted by group_name then version_id.

- `schema_hash` should match what's in the metadata file for that version.
- `null_primary_keys`: how many rows have an empty or missing primary key.
- `null_counts`: for each column, how many rows have an empty string or missing value.
- `status`: pulled straight from the metadata ("complete" or "partial").

### 2. `schema_drift_report.json`

For each feature group, compare consecutive version pairs and report any schema changes:
```json
{
  "group_name": "...",
  "from_version": "v2",
  "to_version": "v3",
  "drift_type": "column_added|column_removed|column_type_changed",
  "column_name": "...",
  "details": "..."
}
```
Output as a JSON array, sorted by group_name, then from_version, then column_name.

- `drift_type` must be one of: `column_added`, `column_removed`, `column_type_changed`.
- For `column_added`: `details` = `"New column '{name}' of type '{type}' added in {to_version}"`
- For `column_removed`: `details` = `"Column '{name}' removed in {to_version}"`
- For `column_type_changed`: `details` = `"Column '{name}' type changed from '{old_type}' to '{new_type}' in {to_version}"`
- Use the column type info from the metadata JSON, not from looking at the CSV values themselves.

### 3. `integrity_violations.json`

Check each version for data quality issues:

**a) Null Primary Keys** — Rows where the primary key is empty or missing:
```json
{
  "group_name": "...",
  "version_id": "v4",
  "violation_type": "null_primary_key",
  "row_index": 2,
  "column": "user_id",
  "details": "Primary key is null/empty at row index 2"
}
```

**b) Foreign Key Violations** — Rows where a FK value doesn't exist in the referenced group's latest *complete* version. Only check FK integrity for complete versions of the referencing group.
```json
{
  "group_name": "...",
  "version_id": "v2",
  "violation_type": "foreign_key_orphan",
  "row_index": 4,
  "column": "user_id",
  "value": "9999",
  "references_group": "user_profile",
  "details": "FK value 9999 in column 'user_id' not found in user_profile.user_id"
}
```

**c) Out-of-Range Values** — Rows where a value violates min/max constraints from config.json. Only check numeric columns that have min/max constraints defined. Skip empty values.
```json
{
  "group_name": "...",
  "version_id": "v2",
  "violation_type": "out_of_range",
  "row_index": 3,
  "column": "price",
  "value": "-5.0",
  "constraint": {"min": 0.01, "max": 99999.99},
  "details": "Value -5.0 in column 'price' outside range [0.01, 99999.99]"
}
```

Output as a JSON array, sorted by group_name, version_id, violation_type, then row_index.

- `row_index` is 0-based — the first data row after the header is index 0.
- For FK checks: the "latest complete version" of the referenced group is the most recent version with status="complete".
- Compare FK values as strings (after stripping whitespace).

### 4. `recovery_plan.json`

Build a point-in-time recovery plan:
```json
{
  "crash_timestamp": "2025-12-22T00:00:00",
  "recovery_strategy": "rollback_to_consistent_point",
  "group_recovery": {
    "user_profile": {
      "current_version": "v4",
      "current_status": "partial",
      "recovery_version": "v3",
      "recovery_reason": "v4 is partial (crash); rolling back to last complete version",
      "rows_recovered": 55,
      "rows_lost": 0
    },
    ...
  },
  "cross_group_consistency": {
    "all_groups_at_complete_versions": true,
    "recovery_versions": {
      "user_profile": "v3",
      "item_catalog": "v3",
      "interaction_history": "v3",
      "user_embeddings": "v3",
      "context_features": "v3"
    },
    "fk_integrity_check": "..."
  }
}
```

Rules:
- For groups whose latest version is "partial", roll back to the last "complete" version.
- For groups where everything is "complete", keep the latest version.
- `rows_recovered`: row count of the recovery version.
- `rows_lost`: difference between the partial version's expected row count (from crash_log) and 0 (we're recovering from a complete snapshot, so nothing is actually lost from the complete version).
  - For groups not affected by the crash: `rows_lost` = 0.
- After picking recovery versions, check whether FK relationships hold across them. Report as `fk_integrity_check`:
  - `"pass"` if all FK references resolve.
  - `"fail: {details}"` if any are broken.

### 5. `freshness_report.json`

Compute feature freshness based on the recovery versions:
```json
{
  "reference_time": "2025-12-22T00:00:00",
  "reference_time_epoch": 1734825600,
  "group_freshness": {
    "user_profile": {
      "latest_version_timestamp": "...",
      "latest_version_epoch": ...,
      "staleness_seconds": ...,
      "max_staleness_seconds": ...,
      "staleness_pct": ...,
      "status": "fresh|warning|stale",
      "sla_compliant": true
    },
    ...
  },
  "overall_status": "...",
  "stale_groups": [...],
  "warning_groups": [...]
}
```

Rules:
- `reference_time` is the crash timestamp from crash_log.json.
- `staleness_seconds` = reference_time_epoch - latest_version_epoch of the *recovery* version.
- `max_staleness_seconds` comes from config's freshness_slas.
- `staleness_pct` = (staleness_seconds / max_staleness_seconds) * 100, rounded to 2 decimal places.
- Status classification: `"fresh"` if staleness_pct < warning_threshold_pct, `"warning"` if >= warning_threshold_pct but <= 100, `"stale"` if > 100%.
- `sla_compliant`: true if status is "fresh" or "warning".
- `overall_status`: `"healthy"` if no stale groups, `"degraded"` if any warning groups, `"critical"` if any stale groups.
- `stale_groups` and `warning_groups`: lists of the relevant group names.

### 6. `validation_checks.json`

Generate validation rules that downstream model serving can use, based on the recovery versions:
```json
{
  "generated_for_recovery": true,
  "checks": [
    {
      "check_id": "chk_001",
      "group_name": "user_profile",
      "check_type": "not_null",
      "column": "user_id",
      "description": "Primary key 'user_id' must not be null"
    },
    {
      "check_id": "chk_002",
      "group_name": "user_profile",
      "check_type": "range",
      "column": "age",
      "min": 13,
      "max": 120,
      "description": "Column 'age' must be between 13 and 120"
    },
    {
      "check_id": "chk_003",
      "group_name": "user_profile",
      "check_type": "allowed_values",
      "column": "gender",
      "allowed": ["M", "F", "NB", "U"],
      "description": "Column 'gender' must be one of: M, F, NB, U"
    },
    {
      "check_id": "chk_004",
      "group_name": "interaction_history",
      "check_type": "foreign_key",
      "column": "user_id",
      "references_group": "user_profile",
      "references_column": "user_id",
      "description": "Column 'user_id' must reference existing user_profile.user_id"
    },
    ...
  ]
}
```

Generate these from the config.json schema definitions:
- **not_null** check for every column with `"not_null": true`.
- **range** check for every numeric column with min/max constraints.
- **allowed_values** check for every column with an `"allowed"` list.
- **foreign_key** check for every FK relationship in config.
- Check IDs go `chk_001`, `chk_002`, etc., numbered sequentially.
- Ordering: iterate groups alphabetically, then columns in their definition order, then FK checks after column checks.

## Requirements

- Write everything in `/app/recover.py`.
- Output goes in `/app/output/` with exactly the 6 filenames listed above.
- All JSON output uses 2-space indentation.
- Row indices are 0-based.
- Store values in violations as strings.
- Handle empty/missing values in CSV gracefully — treat empty strings as null.
