Now add structured access logging to meshrouter.

Every completed or rejected connection must write a JSON line to `/app/logs/access.log`. Each entry has these fields:
- `ts`: ISO 8601 timestamp
- `service`: service name
- `client`: client address
- `endpoint`: selected endpoint address, or `""` if none was chosen
- `bytes_in`, `bytes_out`: byte counts for the connection
- `duration_ms`: milliseconds from accept to close
- `result`: one of `"success"`, `"rejected_no_endpoint"`, `"rejected_rate_limit"`, `"rejected_conn_limit"`, `"retry_exhausted"`, `"idle_timeout"`

The log file and its parent directory must be auto-created if they don't exist.

Add log rotation: when `access.log` exceeds 1 MB, rename it to `access.log.1` (overwriting any existing `.1`) and start a fresh `access.log`. Keep only one backup.

Access logging must not block connection handling — use a buffered channel or an async writer goroutine.

Add a new IPC command `get_access_log` with args `{"service": "<name>", "last_n": <int>, "result": "<type>", "min_duration_ms": <int>}`. All args are optional. It returns the last N log entries as a JSON array, filtered by the given criteria. Apply `service`, `result`, and `min_duration_ms` filters first, then take the last `last_n` from the filtered set. `last_n` defaults to 20. If `last_n` is 0, return all matching entries (no limit). Parse the log file (and backup if it exists) on each call; no need to cache in memory.

Add a new IPC command `get_access_stats` with args `{"service": "<name>"}` (optional — omit for all services). It returns aggregated statistics from the access log:

```json
{
  "total_requests": 150,
  "by_result": {
    "success": {"count": 120, "avg_duration_ms": 45, "total_bytes_in": 5000, "total_bytes_out": 8000},
    "rejected_rate_limit": {"count": 20, "avg_duration_ms": 0, "total_bytes_in": 0, "total_bytes_out": 0}
  }
}
```

`avg_duration_ms` is an integer (truncate, not round). Only result types with count > 0 appear in `by_result`. `total_requests` must equal the sum of all per-result `count` values. Parse log file plus backup if it exists.

Add CLI subcommands:

```
meshctl access-log [service] [--last N] [--result TYPE]
```

Calls `get_access_log` and prints the result as a JSON array. `N` defaults to 20. `service` and `--result` are optional.

```
meshctl access-stats [service]
```

Calls `get_access_stats` and prints a table with rows sorted alphabetically by result type:

```
RESULT              COUNT  AVG_DURATION_MS  TOTAL_BYTES_IN  TOTAL_BYTES_OUT
rejected_rate_limit 20     0                0               0
success             120    45               5000            8000
```

The access log buffer must be fully flushed before the graceful shutdown sequence completes. No log entries may be lost during shutdown.
