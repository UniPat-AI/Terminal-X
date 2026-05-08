# Data Ingestion Queue Dead Letter Recovery

## Overview

You're a data reliability engineer, and a recent incident caused a spike in your data ingestion pipeline's dead letter queue (DLQ). The pipeline handles three message formats -- JSON events, CSV batches, and XML documents -- and anything that fails gets routed to the DLQ for later triage.

Your job is to build a recovery tool that goes through each DLQ entry, figures out what went wrong, decides whether the message can be recovered, and if so, applies the right fix. You'll also need to handle dependencies between messages, enforce the retry policy, and leave behind a clear audit trail of every decision.

## System Architecture

The ingestion pipeline accepts messages from multiple producers:

- **JSON events**: Individual event records (user actions, system alerts, metrics)
- **CSV batches**: Multi-row batch uploads (each CSV file contains multiple records separated by newlines)
- **XML documents**: Structured documents (configuration updates, inventory manifests)

Each message has a unique `message_id` in the format `MSG-XXXX` (zero-padded 4-digit number).

## Input Files

All input files are located under `/app/queue/`:

### `/app/queue/messages/`
Contains the original message files. Each file is named `{message_id}.{format}` where format is `json`, `csv`, or `xml`. Some message files may be intentionally corrupted (truncated JSON, invalid encoding bytes, malformed XML).

### `/app/queue/dlq_log.jsonl`
A JSON Lines file where each line records a DLQ entry with:
```json
{
  "message_id": "MSG-0001",
  "original_format": "json",
  "failure_reason": "schema_violation",
  "failure_category": "validation",
  "retry_count": 2,
  "first_failure_ts": "2025-01-15T10:00:00Z",
  "last_retry_ts": "2025-01-15T10:05:30Z",
  "error_detail": "Missing required field 'event_type'",
  "original_payload_ref": "messages/MSG-0001.json",
  "parent_message_id": null,
  "idempotency_key": "idem-abc123",
  "batch_info": null
}
```

Key fields:
- `failure_reason`: One of `schema_violation`, `corrupt_payload`, `encoding_error`, `timeout`, `rate_limited`, `dependency_missing`, `schema_version_mismatch`, `partial_batch_failure`
- `failure_category`: One of `validation`, `corruption`, `transient`, `dependency`
- `retry_count`: How many times this message has already been retried
- `parent_message_id`: If this message depends on another message (must be recovered first); null if independent
- `idempotency_key`: Unique key to ensure reprocessed messages produce identical output
- `batch_info`: For CSV batch messages, contains `{"total_rows": N, "failed_rows": [list of 0-indexed row numbers], "error_per_row": {"row_num": "error description"}}`

### `/app/queue/schemas/`
Contains JSON schema files:
- `event_v1.json` -- Version 1 schema for JSON events
- `event_v2.json` -- Version 2 schema for JSON events (adds required `source_system` field, renames `timestamp` to `event_timestamp`, and changes `priority` from string to integer)
- `batch_v1.json` -- Version 1 schema for CSV batch column definitions
- `document_v1.json` -- Version 1 schema for XML documents

### `/app/queue/retry_policy.json`
Defines retry policies:
```json
{
  "max_retries": 5,
  "base_backoff_seconds": 30,
  "backoff_multiplier": 2.0,
  "max_backoff_seconds": 3600,
  "cooldown_window_seconds": 60,
  "transient_failure_reasons": ["timeout", "rate_limited"],
  "recoverable_failure_reasons": ["schema_version_mismatch", "dependency_missing", "partial_batch_failure"],
  "permanent_failure_reasons": ["corrupt_payload", "encoding_error"],
  "conditionally_recoverable": ["schema_violation"]
}
```

## Recovery Logic Requirements

### 1. Failure Classification
Classify each DLQ entry:
- **Transient**: `timeout`, `rate_limited` -- always retryable if under max_retries
- **Recoverable**: `schema_version_mismatch` (apply migration), `dependency_missing` (resolve after parent recovered), `partial_batch_failure` (recover individual rows)
- **Conditionally Recoverable**: `schema_violation` -- recoverable only if the violation is due to a v1-to-v2 schema change that can be auto-migrated; otherwise permanent
- **Permanent**: `corrupt_payload`, `encoding_error` -- never retryable

### 2. Retry Policy Enforcement
- Calculate next retry time using exponential backoff: `base_backoff * (multiplier ^ retry_count)`
- Cap at `max_backoff_seconds`
- If `last_retry_ts` plus the calculated backoff has NOT elapsed relative to the recovery run time of `2025-01-15T12:00:00Z`, skip with status `cooldown_active`
- Messages exceeding `max_retries` are marked permanent regardless of category

### 3. Schema Migration (v1 to v2)
For messages with `schema_version_mismatch`:
- Add `source_system` field with value `"legacy_ingest"`
- Rename `timestamp` to `event_timestamp`
- Convert `priority` from string (e.g., `"3"`) to integer (e.g., `3`)
- After migration, validate against v2 schema

### 4. Dependency Resolution
Some messages have `parent_message_id` set. Recovery must:
- Build a dependency graph
- Recover parent messages before children
- If a parent is permanently failed, mark all descendants as `dependency_unresolvable`
- Output recovered messages in topological (dependency) order

### 5. Partial Batch Recovery
For CSV batch messages with `partial_batch_failure`:
- Parse the original CSV file
- Extract only the rows listed in `batch_info.failed_rows`
- Attempt to fix each row individually (e.g., fill missing required fields with defaults, trim whitespace)
- Rows that cannot be fixed are recorded as permanent failures
- Successfully fixed rows are included in recovered output

### 6. Idempotency
Every recovered message must include the original `idempotency_key` in its output. If a message is reprocessed multiple times, the output must be identical given the same idempotency key.

## Output Files

All output files must be written to `/app/output/`.

### `/app/output/recovered_messages.jsonl`
One JSON object per line for each successfully recovered message, sorted by dependency order (parents before children), then by `message_id` for messages at the same dependency level:
```json
{
  "message_id": "MSG-0001",
  "idempotency_key": "idem-abc123",
  "original_format": "json",
  "recovery_action": "schema_migration_v1_to_v2",
  "recovered_payload": { ... },
  "recovery_timestamp": "2025-01-15T12:00:00Z"
}
```

For CSV batch partial recoveries, each fixed row becomes a separate entry with `message_id` set to `{original_msg_id}_row{row_number}` (e.g., `MSG-0045_row3`).

`recovery_action` must be one of:
- `transient_retry` -- for timeout/rate_limited
- `schema_migration_v1_to_v2` -- for schema version mismatch
- `dependency_resolved` -- for dependency_missing after parent recovered
- `partial_batch_row_fix` -- for individual CSV rows
- `schema_violation_auto_fix` -- for conditionally recoverable schema violations

### `/app/output/permanent_failures.csv`
CSV with columns: `message_id,original_format,failure_reason,failure_detail,classification`

Sorted by `message_id`. The `classification` must be one of:
- `corrupt_payload` -- unrecoverable corruption
- `encoding_error` -- unrecoverable encoding issue
- `max_retries_exceeded` -- transient failure but retry limit hit
- `schema_violation_unfixable` -- schema violation that cannot be auto-migrated
- `dependency_unresolvable` -- parent message permanently failed
- `batch_row_unfixable` -- individual CSV row that could not be repaired

### `/app/output/retry_audit.json`
A JSON object documenting every retry decision:
```json
{
  "recovery_run_timestamp": "2025-01-15T12:00:00Z",
  "policy_applied": { ... },
  "decisions": [
    {
      "message_id": "MSG-0001",
      "original_failure": "schema_version_mismatch",
      "retry_count_before": 2,
      "decision": "recover",
      "reason": "Schema migration v1->v2 applied successfully",
      "backoff_seconds": 120,
      "next_eligible_retry_ts": "2025-01-15T10:07:30Z",
      "cooldown_status": "elapsed"
    }
  ]
}
```

The `decisions` list must be sorted by `message_id`. Each entry must include:
- `decision`: one of `recover`, `permanent`, `cooldown_active`, `dependency_wait`, `dependency_unresolvable`
- `reason`: human-readable explanation
- `backoff_seconds`: calculated backoff for this retry
- `next_eligible_retry_ts`: when the message becomes eligible for retry
- `cooldown_status`: `elapsed` or `active`

### `/app/output/dlq_summary.json`
Summary statistics:
```json
{
  "total_dlq_entries": 15,
  "recovered_count": 8,
  "permanent_failure_count": 5,
  "cooldown_active_count": 2,
  "dependency_unresolvable_count": 1,
  "recovery_by_action": {
    "transient_retry": 3,
    "schema_migration_v1_to_v2": 2,
    "partial_batch_row_fix": 1,
    "dependency_resolved": 1,
    "schema_violation_auto_fix": 1
  },
  "permanent_by_classification": {
    "corrupt_payload": 2,
    "encoding_error": 1,
    "max_retries_exceeded": 1,
    "schema_violation_unfixable": 1
  },
  "messages_by_format": {
    "json": 8,
    "csv": 4,
    "xml": 3
  },
  "batch_rows_recovered": 3,
  "batch_rows_failed": 1
}
```

### `/app/output/recovery.log`
A plain text log file with timestamped entries showing the recovery process flow. Each line must start with `[2025-01-15T12:00:00Z]` and include the action taken. Must contain at minimum:
- A `RECOVERY START` line
- One line per message processed (including decision)
- A `RECOVERY COMPLETE` line with summary counts

## Constraints

- Use only Python 3 standard library (no external packages beyond what is in the Docker image)
- Recovery run time is fixed at `2025-01-15T12:00:00Z` for deterministic output
- All timestamps in output must be in UTC ISO 8601 format
- CSV output must use standard comma delimiter with proper quoting
- The solution must be a single Python script at `/app/dlq_recovery.py`
