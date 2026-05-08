Our Java web application has been having intermittent slowdowns in production over the past few hours. The SRE team pulled a bunch of diagnostic artifacts before they had to restart the service. Everything is in `/app/trace_data/` and I need you to build tools that can make sense of it all.

Here's what we collected:

**`request_traces.jsonl`** — About 500 distributed trace spans in JSONL format. Each line is a JSON object with fields:
- `trace_id` (string): unique trace identifier
- `span_id` (string): unique span identifier
- `parent_span_id` (string or null): parent span's ID, null for root spans
- `service_name` (string): which microservice handled this (e.g., "api-gateway", "user-service", "db-proxy", "cache-layer")
- `operation` (string): operation name (e.g., "GET /users", "SELECT users", "cache.get")
- `start_us` (integer): start timestamp in microseconds since Unix epoch
- `duration_us` (integer): span duration in microseconds
- `status_code` (integer): HTTP-like status code (200, 500, etc.)
- `tags` (object): key-value metadata

Heads up: some spans reference a `parent_span_id` that doesn't exist in the data (orphan spans from log loss). Don't crash on these.

**`gc_events.log`** — Garbage collector event log. Each line looks like:
```
[TIMESTAMP] GC type=MINOR|MAJOR heap_before=NNNmb heap_after=NNNmb pause_ms=NNN cause=REASON
```
Watch out for mixed timezones. Some timestamps have `+08:00` (UTC+8), others are plain UTC (no suffix or `Z`). Everything needs to be normalized to UTC in the output.

**`thread_contention.csv`** — CSV with columns:
```
timestamp,thread_name,lock_name,wait_time_ms,hold_time_ms,stack_hash
```
Timestamps are ISO 8601 UTC. Some rows have **negative `wait_time_ms`** due to clock skew — clamp these to 0 (don't throw them out). There are also some malformed rows with missing columns or non-numeric values that need to be skipped gracefully.

**`heap_snapshots.bin`** — Binary heap histogram snapshots. Format:
- **File header**: 4-byte magic `HEAP` (ASCII), 4-byte version (uint32 little-endian, must be 1), 4-byte snapshot_count (uint32 little-endian)
- **Per snapshot**: 8-byte timestamp (uint64 little-endian, milliseconds since epoch), 4-byte entry_count (uint32 little-endian), then `entry_count` entries of:
  - 32-byte class_name (UTF-8, right-padded with null bytes `\x00`)
  - 8-byte instance_count (uint64 little-endian)
  - 8-byte total_bytes (uint64 little-endian)

**`slow_queries.log`** — Slow query log. Each entry starts with:
```
YYYY-MM-DD HH:MM:SS.mmm [SLOW_QUERY] duration=NNNms query=QUERY_TEXT params=[PARAM_LIST]
```
Some queries span multiple lines because the SQL has embedded newlines. A new entry always starts with a timestamp at the beginning of a line. Everything until the next timestamp-prefixed line belongs to the current entry.

## What I need you to build

### 1. Trace Reconstructor (`/app/tools/trace_reconstructor.py`)

- Parse `request_traces.jsonl` and rebuild trace trees (group by `trace_id`, build parent-child relationships)
- Handle orphan spans: if a span's `parent_span_id` doesn't match any `span_id` in the data, attach it as a root or to a synthetic root for its trace
- Compute per-service latency: for each `service_name`, calculate total time, average duration, and span count
- Find the top 5 slowest traces by root span duration
- Flag bottleneck services: any service whose average span duration exceeds the overall average by more than 2x
- Output to `/app/output/trace_analysis.json`:
  ```json
  {
    "total_traces": N,
    "total_spans": N,
    "orphan_spans": N,
    "service_breakdown": {
      "service_name": {
        "span_count": N,
        "total_duration_us": N,
        "avg_duration_us": N
      }
    },
    "slowest_traces": [
      {
        "trace_id": "...",
        "root_duration_us": N,
        "span_count": N,
        "services_involved": ["..."]
      }
    ],
    "bottleneck_services": ["..."]
  }
  ```

### 2. GC Analyzer (`/app/tools/gc_analyzer.py`)

- Parse `gc_events.log` and normalize all timestamps to UTC
- Compute pause stats: total pause, average, max, p95, count by type (MINOR/MAJOR)
- Detect GC storms: 3 or more events within any 10-second window
- Output to `/app/output/gc_analysis.json`:
  ```json
  {
    "total_events": N,
    "minor_count": N,
    "major_count": N,
    "total_pause_ms": N,
    "avg_pause_ms": N,
    "max_pause_ms": N,
    "p95_pause_ms": N,
    "gc_storms": [
      {
        "start_time": "ISO8601",
        "end_time": "ISO8601",
        "event_count": N,
        "total_pause_ms": N
      }
    ],
    "heap_trend": {
      "initial_mb": N,
      "final_mb": N,
      "peak_mb": N
    }
  }
  ```

### 3. Contention Analyzer (`/app/tools/contention_analyzer.py`)

- Parse `thread_contention.csv`, skipping malformed rows and counting them
- Clamp negative `wait_time_ms` to 0
- Find top 5 most contended locks by total cumulative wait time
- Detect potential deadlock patterns: cases where thread A holds lock X and waits for lock Y while thread B holds lock Y and waits for lock X. Look for pairs of events where the same two locks show up with different threads in opposite holding/waiting patterns within a short time window.
- Output to `/app/output/contention_analysis.json`:
  ```json
  {
    "total_events": N,
    "malformed_rows": N,
    "negative_wait_clamped": N,
    "most_contended_locks": [
      {
        "lock_name": "...",
        "total_wait_ms": N,
        "max_wait_ms": N,
        "event_count": N
      }
    ],
    "deadlock_suspects": [
      {
        "thread_a": "...",
        "thread_b": "...",
        "lock_x": "...",
        "lock_y": "..."
      }
    ]
  }
  ```

### 4. Heap Analyzer (`/app/tools/heap_analyzer.py`)

- Parse the binary `heap_snapshots.bin` file per the format above
- Validate magic bytes (`HEAP`) and version (must be 1); exit with error if invalid
- Track per-class memory growth across snapshots
- Identify memory leaks: classes whose `total_bytes` is strictly monotonically increasing across all consecutive snapshots (minimum 3 snapshots to qualify)
- Output to `/app/output/heap_analysis.json`:
  ```json
  {
    "snapshot_count": N,
    "total_classes_seen": N,
    "snapshots": [
      {
        "timestamp": "ISO8601",
        "entry_count": N,
        "total_heap_bytes": N
      }
    ],
    "memory_leaks": [
      {
        "class_name": "...",
        "growth_bytes": N,
        "growth_rate_bytes_per_sec": N,
        "snapshots_observed": N
      }
    ],
    "top_consumers": [
      {
        "class_name": "...",
        "latest_bytes": N,
        "latest_instances": N
      }
    ]
  }
  ```

### 5. Slow Query Parser (`/app/tools/slow_query_parser.py`)

- Parse `slow_queries.log` with proper multi-line handling. A new entry starts when a line begins with a timestamp matching `\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}`. Everything until the next such line belongs to the current entry.
- Normalize query patterns: replace quoted strings `'...'` with `?`, numeric literals with `?`, parameter lists `[...]` with `[?]`
- Compute per-pattern stats: count, avg, min, max, p95 duration
- Output to `/app/output/slow_query_analysis.json`:
  ```json
  {
    "total_queries": N,
    "unique_patterns": N,
    "patterns": [
      {
        "pattern": "...",
        "count": N,
        "avg_duration_ms": N,
        "min_duration_ms": N,
        "max_duration_ms": N,
        "p95_duration_ms": N
      }
    ],
    "slowest_queries": [
      {
        "timestamp": "ISO8601",
        "duration_ms": N,
        "query": "..."
      }
    ]
  }
  ```

### 6. Correlation Engine (`/app/tools/correlate.py`)

- Load all 5 analysis outputs from `/app/output/`
- Build a unified anomaly timeline from all sources, sorted chronologically
- Identify temporal correlations (GC storms coinciding with slow traces, memory growth with contention spikes, etc.)
- Determine the most likely root cause
- Output to `/app/output/performance_report.json`:
  ```json
  {
    "anomaly_timeline": [
      {
        "timestamp": "ISO8601",
        "event_type": "...",
        "source": "...",
        "description": "...",
        "severity": "low|medium|high|critical"
      }
    ],
    "correlations": [
      {
        "source_a": "...",
        "source_b": "...",
        "description": "..."
      }
    ],
    "root_cause": "...",
    "contributing_factors": ["..."],
    "recommendations": ["..."]
  }
  ```

### 7. Orchestrator (`/app/diagnose.sh`)

- Run all 6 Python tools in order (individual analyzers first, then correlate.py)
- Exit 0 if all succeed, non-zero otherwise
- Print status for each tool

## Constraints

- **Python 3 only, standard library only** (no pip install, no external packages)
- All output files must be valid JSON with `indent=2`
- All timestamps in output must be ISO 8601 UTC (with `Z` suffix or `+00:00`)
- Handle corrupted/malformed data gracefully — never crash, skip bad data and count it
- Binary parsing must use correct endianness (little-endian as specified)
- Each .py file must be independently runnable (no cross-imports)
- The heap analyzer must validate magic bytes and version before parsing
- The slow query parser must correctly handle multi-line queries
