# Microservice Crash Cascade Forensic Analyzer

## Background

A distributed system composed of multiple microservices experienced a cascading failure. Each service produced structured log entries during the incident window. Your task is to build a forensic analysis tool that processes these log files to reconstruct the failure timeline, identify the root cause, derive the service dependency graph, and produce a structured report.

## Task

Create a command-line tool at `/app/repo/analyzer.py` that analyzes multi-service crash log data and produces a forensic report.

### Input

The tool reads a single JSON file (path provided as the first command-line argument). This file contains an array of log entries, where each entry has the following fields:

- `timestamp`: ISO 8601 timestamp (e.g., `"2024-01-15T10:05:32.451Z"`)
- `service`: the name of the microservice that produced the entry (e.g., `"auth-service"`)
- `level`: log severity — one of `"DEBUG"`, `"INFO"`, `"WARN"`, `"ERROR"`, `"FATAL"`
- `message`: free-text log message
- `trace_id`: (optional) a request trace ID linking related events across services (e.g., `"trace-abc123"`)
- `error_code`: (optional) a structured error code (e.g., `"CONN_REFUSED"`, `"TIMEOUT"`, `"OOM"`, `"NULL_PTR"`)
- `downstream`: (optional) name of the downstream service this entry relates to (present when a service reports an issue communicating with another service)

Log entries may arrive in any order (not necessarily sorted by timestamp).

### Output

The tool must write a JSON report to the path specified as the second command-line argument. The report must contain the following top-level fields:

1. **`timeline`**: An array of event objects sorted by timestamp (earliest first). Each event object must include:
   - `timestamp`: the original ISO 8601 timestamp
   - `service`: the service name
   - `level`: the log level
   - `message`: the original message
   - `error_code`: the error code if present, otherwise `null`

   Only include entries with level `"WARN"`, `"ERROR"`, or `"FATAL"`. When two entries have the same timestamp, sort them by service name (lexicographic, ascending).

2. **`root_cause`**: An object identifying the initial failure:
   - `service`: the name of the service where the cascade originated
   - `timestamp`: the timestamp of the first `"ERROR"` or `"FATAL"` entry in that service
   - `error_code`: the error code of that first error entry (or `null`)
   - `message`: the message of that first error entry

   The root cause service is determined by: among all services that have at least one `"ERROR"` or `"FATAL"` entry, find the service whose **earliest** `"ERROR"` or `"FATAL"` entry has the smallest timestamp. That service is the root cause, and the identified entry is the triggering event. If multiple services share the same earliest error timestamp, choose the one whose service name comes first in lexicographic order.

   If there are no `"ERROR"` or `"FATAL"` entries at all, `root_cause` must be `null`.

3. **`impact_summary`**: An object mapping each service name to an object with:
   - `total_events`: total number of log entries for this service (all levels)
   - `error_count`: number of entries with level `"ERROR"` or `"FATAL"`
   - `warn_count`: number of entries with level `"WARN"`
   - `first_error_time`: ISO 8601 timestamp of the first `"ERROR"` or `"FATAL"` entry for this service, or `null` if none
   - `error_codes`: a sorted list of distinct `error_code` values seen in `"ERROR"` or `"FATAL"` entries for this service (exclude `null`)

4. **`propagation_chain`**: An array of service names representing the order in which services were affected. Order is determined by each service's first `"ERROR"` or `"FATAL"` timestamp (earliest first). Ties are broken by lexicographic order of service name. Only include services that have at least one `"ERROR"` or `"FATAL"` entry. If there are no such entries, this must be an empty array `[]`.

5. **`dependency_graph`**: An object representing the inferred service dependency graph. Each key is a service name (the **caller**), and the value is a sorted array of distinct downstream service names that the caller depends on. A dependency edge `A -> B` is inferred when any log entry has `service` = `A` and `downstream` = `B`. Only include services that appear as callers (have at least one `downstream` reference). If no dependency edges exist, this must be an empty object `{}`.

6. **`cascade_paths`**: An object mapping each service in `propagation_chain` (except the root cause) to the shortest path from the root cause service to that service through the `dependency_graph`. Each path is an array of service names starting with the root cause and ending with the target service. Use **breadth-first search** on the dependency graph (treating edges as directed: caller → callee). If no path exists from the root cause to a given service, the path for that service must be `null`. If there are multiple shortest paths of the same length, prefer the path whose intermediate nodes come first lexicographically (at each BFS level, process neighbors in sorted order). If `propagation_chain` is empty, this must be an empty object `{}`.

7. **`trace_analysis`**: An object mapping each `trace_id` to an array of objects (sorted by timestamp, with ties broken by service name lexicographically) representing the cross-service journey of that trace. Each object includes:
   - `timestamp`: the timestamp
   - `service`: the service name
   - `level`: the log level
   - `message`: the message

   Only include trace IDs that appear in entries from **two or more distinct services**. Omit entries that have no `trace_id`. Include entries of **all** log levels (not just WARN/ERROR/FATAL) within qualifying traces. If no qualifying traces exist, this must be an empty object `{}`.

8. **`error_windows`**: An array of time-window objects representing error density over time. Windows use **floor-aligned 5-second UTC boundaries**: convert the earliest timestamp to UTC, then floor it to the nearest 5-second mark (i.e., set the seconds to the largest multiple of 5 that is ≤ the original seconds, and zero out sub-second parts). For example, `T10:05:32.451Z` floors to `T10:05:30.000Z`, and `T10:05:30.000Z` stays `T10:05:30.000Z`. Generate consecutive 5-second windows from this floored start until the window end exceeds the latest entry timestamp (converted to UTC). Each window object includes:
   - `window_start`: ISO 8601 timestamp of the window start in UTC with `Z` suffix (e.g., `"2024-01-15T10:05:30.000Z"`)
   - `window_end`: ISO 8601 timestamp of the window end (start + 5 seconds) in UTC with `Z` suffix
   - `error_count`: number of `"ERROR"` or `"FATAL"` entries with UTC timestamps `>= window_start` and `< window_end`
   - `services_affected`: a sorted list of distinct service names that have at least one `"ERROR"` or `"FATAL"` entry in this window

   Only include windows that have `error_count > 0`. The windows must be sorted by `window_start`. If there are no log entries at all, this must be an empty array `[]`.

9. **`service_health_scores`**: An object mapping each service name to a numeric health score. The score is computed as:

   ```
   score = 100 * (1 - (2 * fatal_count + 1.5 * error_count + 0.5 * warn_count) / (total_events * 2))
   ```

   Where `fatal_count`, `error_count`, and `warn_count` are the counts of entries at each level for that service, and `total_events` is the total number of entries for that service. Clamp the result to the range `[0.0, 100.0]` (if the formula yields a negative value, use `0.0`; if above 100, use `100.0`). Round to exactly 2 decimal places. If there are no log entries, this must be an empty object `{}`.

10. **`error_burst_detection`**: An array of burst objects detecting periods of concentrated errors. A **burst** is a maximal contiguous time interval where at least 3 `"ERROR"` or `"FATAL"` entries occur within any 2-second sliding window. To detect bursts:
    - Sort all `"ERROR"` and `"FATAL"` entries by their UTC timestamp (ties broken by service name lexicographically).
    - Use a sliding window approach: for each error entry, look ahead to find all error entries within 2 seconds (inclusive: entry timestamp ≤ first entry timestamp + 2 seconds).
    - If 3 or more entries fall within such a 2-second window, those entries form (or extend) a burst.
    - Merge overlapping or adjacent burst windows into a single burst.
    - Each burst object includes:
      - `burst_start`: ISO 8601 UTC timestamp (`Z` suffix) of the first error entry in the burst
      - `burst_end`: ISO 8601 UTC timestamp (`Z` suffix) of the last error entry in the burst
      - `error_count`: number of `"ERROR"` or `"FATAL"` entries in the burst
      - `services_involved`: sorted list of distinct service names with errors in this burst

    Bursts must be sorted by `burst_start`. If no bursts are detected, this must be an empty array `[]`.

### Edge Cases

- If the input array is empty, all output fields must be their empty defaults: `timeline` = `[]`, `root_cause` = `null`, `impact_summary` = `{}`, `propagation_chain` = `[]`, `dependency_graph` = `{}`, `cascade_paths` = `{}`, `trace_analysis` = `{}`, `error_windows` = `[]`, `service_health_scores` = `{}`, `error_burst_detection` = `[]`.
- If all entries are `"DEBUG"` or `"INFO"` level (no WARN/ERROR/FATAL), `timeline` must be `[]`, `root_cause` must be `null`, `propagation_chain` must be `[]`, `error_windows` must be `[]`, and `error_burst_detection` must be `[]`.
- Services that appear only in `downstream` fields but never as a `service` field value should **not** appear as keys in `impact_summary`, but **may** appear as values in `dependency_graph`.

### Usage

```
python3 /app/repo/analyzer.py <input_json_path> <output_json_path>
```

### Constraints

- Use only the Python 3 standard library (no third-party packages).
- The tool must handle input files with up to 100,000 log entries efficiently.
- All timestamp comparisons and sorting must handle ISO 8601 with timezone offsets correctly.
- The output JSON must be valid and pretty-printed with 2-space indentation.
