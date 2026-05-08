# Streaming Aggregation State Checkpoint & Restore

You have a streaming event processing system that computes windowed aggregations over 5 event streams. It crashed during execution, leaving behind checkpoint snapshots and a corrupted state file. Your task is to write the recovery logic that restores the aggregation state and resumes processing from where the system left off.

## System Architecture

The streaming processor reads events from 5 JSONL stream files in `/app/streams/`:
- `web_clicks.jsonl` -- Web page click events with duration metrics
- `api_calls.jsonl` -- API call events with latency metrics
- `payments.jsonl` -- Payment transaction events with amount metrics
- `user_signups.jsonl` -- User registration events (count-based)
- `error_logs.jsonl` -- Error log events with stack trace line counts

Each event looks like this:
```json
{
  "event_id": "evt_web_000042",
  "timestamp": "2025-11-15T10:03:27",
  "stream": "web_clicks",
  "data": { ... stream-specific fields ... }
}
```

### Window Configuration

The processor uses **5-minute tumbling windows** (non-overlapping, 300-second aligned):
- Window boundaries are aligned to Unix epoch (i.e., `window_start = timestamp - (timestamp % 300)`)
- Each window tracks: `count`, `sum`, `min`, `max`, `avg` of the stream's primary metric
- Primary metrics per stream:
  - `web_clicks`: `data.duration_ms`
  - `api_calls`: `data.latency_ms`
  - `payments`: `data.amount`
  - `user_signups`: count (value = 1 per event)
  - `error_logs`: `data.stack_trace_lines`

### Cross-Stream Correlation

Payment events contain an `api_call_ref` field referencing the `event_id` of the API call that triggered the payment. This correlation must be preserved in the recovery output.

## Crash State

The processor crashed at approximately `2025-11-15T10:17:00`. Here's what you have to work with:

### Checkpoint Files (`/app/checkpoints/`)

Three checkpoint snapshots were written before the crash:
- `checkpoint_001.json` -- taken at 10:05:00 (5 minutes into processing)
- `checkpoint_002.json` -- taken at 10:10:00 (10 minutes into processing)
- `checkpoint_003.json` -- taken at 10:15:00 (15 minutes into processing)

Each checkpoint contains:
```json
{
  "checkpoint_id": "checkpoint_003",
  "timestamp": "2025-11-15T10:15:00",
  "version": "2.1",
  "per_stream_state": {
    "web_clicks": {
      "stream": "web_clicks",
      "window_states": { ... },
      "processed_event_ids": ["evt_web_000000", ...],
      "last_event_timestamp": "...",
      "event_count": 137,
      "checksum": "sha256_hex_string"
    },
    ...
  },
  "metadata": {
    "processor_id": "stream-proc-01",
    "total_events_processed": 515,
    "window_size_seconds": 300,
    "window_type": "tumbling"
  },
  "overall_checksum": "sha256_hex_string"
}
```

**Important:** The `checksum` field in each stream's state is a SHA-256 hash of that stream's state object (with the `checksum` field itself removed before hashing). The state is serialized with `json.dumps(state, sort_keys=True)`. You must validate these checksums to detect corruption.

### Corrupted State File

`current_state.json` -- The in-progress state file that was being written when the crash occurred. This file contains **truncated JSON** (the write was interrupted mid-stream). Your recovery logic must detect this corruption and skip this file entirely.

### Configuration

`/app/config.json` contains the processor configuration including window settings and recovery strategy.

## Recovery Requirements

### 1. Checkpoint Validation
- Load all three checkpoints and validate each stream's checksum
- The checksum is computed by: removing the `checksum` field from the stream state dict, serializing with `json.dumps(state, sort_keys=True)`, and computing SHA-256
- **checkpoint_002 has a subtle corruption**: the `payments` stream's `event_count` was modified after the checksum was computed, causing a mismatch
- Detect that `current_state.json` is corrupted (invalid JSON)
- Select the **latest valid checkpoint** as the recovery base (this should be `checkpoint_003`)

### 2. Event Replay
- Read all events from the 5 stream files
- **Deduplication**: Events whose `event_id` appears in the checkpoint's `processed_event_ids` set must NOT be counted again (exactly-once semantics)
- **Late events**: Events whose timestamp falls in a window that has already closed (window_end <= checkpoint_timestamp) AND whose event_id is NOT in the checkpoint's processed set are "late-arriving events" -- route these to `late_events.csv` instead of processing them
- **Normal replay**: All remaining events (not deduped, not late) are processed into their respective windows

### 3. Window Aggregation
- For windows that exist in the checkpoint (closed windows), keep the checkpoint values unchanged
- For windows that receive replayed events, compute aggregations from **all events** in that window (both those in the checkpoint's processed set and newly replayed ones)
- Aggregation values: `count`, `sum`, `min`, `max`, `avg`
- `avg` should be computed as `sum / count` and rounded to 4 decimal places
- `sum` should be rounded to 2 decimal places

### 4. Stream Health Analysis
- For each stream, compute health metrics:
  - Total event count (excluding late events)
  - Events replayed (not in checkpoint)
  - Late event count
  - Average inter-event gap (seconds)
  - Maximum inter-event gap (seconds)
  - Gap anomaly count: number of inter-event gaps exceeding 3x the average gap
  - Event rate: events per minute

### 5. Cross-Stream Correlation
- For payment events, verify the `api_call_ref` exists in the api_calls stream
- Track correlation status (found/missing) in the recovery report

## Output Files

Write the following 6 files to `/app/output/`:

### 1. `recovery_report.json`
```json
{
  "recovery_timestamp": "ISO timestamp of when recovery ran",
  "checkpoint_analysis": {
    "checkpoint_001": {"valid": true, "timestamp": "...", "events_processed": 164},
    "checkpoint_002": {"valid": false, "timestamp": "...", "events_processed": 326, "corruption_details": "Stream payments: checksum mismatch (event_count modified)"},
    "checkpoint_003": {"valid": true, "timestamp": "...", "events_processed": 512}
  },
  "current_state_corrupted": true,
  "selected_checkpoint": "checkpoint_003",
  "replay_summary": {
    "events_replayed": 168,
    "events_deduplicated": 512,
    "late_events": 17,
    "streams_affected": ["web_clicks", "api_calls", "payments", "user_signups", "error_logs"]
  },
  "correlation_summary": {
    "total_payments": <int>,
    "correlated_payments": <int>,
    "missing_correlations": <int>
  }
}
```

### 2. `window_aggregations.json`
```json
{
  "window_size_seconds": 300,
  "window_type": "tumbling",
  "windows": [
    {
      "stream": "web_clicks",
      "window_start": "2025-11-15T10:00:00",
      "window_end": "2025-11-15T10:05:00",
      "count": 39,
      "sum": 253514.0,
      "min": 690,
      "max": 14596,
      "avg": 6500.359
    },
    ...
  ]
}
```

Windows should be sorted by stream name, then by window_start.

### 3. `late_events.csv`
```
event_id,timestamp,stream,window_start,window_end,reason
evt_web_000180,2025-11-15T10:00:33,web_clicks,2025-11-15T10:00:00,2025-11-15T10:05:00,window_closed
...
```

One row per late event, sorted by stream then timestamp.

### 4. `stream_health.json`
```json
{
  "streams": {
    "web_clicks": {
      "total_events": <int>,
      "events_in_checkpoint": <int>,
      "events_replayed": <int>,
      "late_events": <int>,
      "avg_gap_seconds": <float>,
      "max_gap_seconds": <float>,
      "gap_anomalies": <int>,
      "event_rate_per_minute": <float>
    },
    ...
  }
}
```

### 5. `event_dedup_log.csv`
```
event_id,stream,action
evt_web_000000,web_clicks,deduplicated
evt_web_000001,web_clicks,deduplicated
...
```

List all events that were skipped due to deduplication (already in checkpoint), sorted by stream then event_id.

### 6. `final_checkpoint.json`
A new checkpoint in the same format as the input checkpoints, representing the complete state after recovery. Must include:
- All processed event IDs (checkpoint + replayed, NOT late events)
- Updated window states with correct aggregations
- Valid checksums for each stream state
- Updated metadata with total event count

## Important Details

- All timestamps are in ISO 8601 format without timezone
- Event IDs are globally unique across all streams
- The window key for aggregation purposes is `"{stream}:{window_start}"`
- When computing avg, use `round(sum/count, 4)`
- When computing sum for float values (payments.amount), use `round(sum, 2)`
- The dedup log must include ALL events from the checkpoint's processed_event_ids that appear in the stream files
- Gap anomalies are computed using the sorted timestamps of non-late events only
- Event rate is calculated as total_events / total_time_minutes where total_time is from first to last event timestamp in the stream
