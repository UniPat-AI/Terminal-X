# Add a `window` stage, and change `rank`'s `percent` formula

Add a `window` stage for time-based aggregation, and change the
`method: percent` formula used by the existing `rank` stage. All other
behavior remains unchanged.

## Change to `rank` — `method: percent` now uses `(r_i - 1) / n_part`

### Previous behavior

Under `method: percent`, the formula was
`p_i = (r_i - 1) / max(1, n_part - 1)` where `r_i` is the `rank`-style
integer rank and `n_part` is the partition size. A single-record
partition produced `"0.000000"`; the maximum record in a multi-record
partition produced `"1.000000"`.

### New behavior

The formula is now
`p_i = (r_i - 1) / n_part`
— the denominator is the partition size itself, not `n_part - 1`, and
the `max(1, ...)` clamp is removed. The largest record in a partition
of `n_part` records no longer hits `1.0`; instead it tops out at
`(n_part - 1) / n_part`. A single-record partition still produces
`"0.000000"` (because `(1 - 1) / 1 == 0`). The 6-digit fixed-width
rendering rule (half-to-even banker's rounding, leading single `0`,
no exponent, no trimming) is unchanged.

For a partition of 4 distinct-rank records:

| `r_i` | Previous `p_i` | New `p_i` |
|-------|------------------|---------------|
| 1 | `0.000000` | `0.000000` |
| 2 | `0.333333` | `0.250000` |
| 3 | `0.666667` | `0.500000` |
| 4 | `1.000000` | `0.750000` |

Ties still share `r_i` (via the `rank`-style gap rule), so the percent
values of tied records remain equal; only the denominator changes.

This change is retroactive for any pipeline using
`rank: {method: percent, ...}`. Pipelines using other rank methods
(`dense`, `rank`, `row`) are unchanged. The counters
`processed`/`emitted`/`dropped_*` are unchanged — the correction affects
the string value written into the `into` column only.

## New stage: `window`

```yaml
- type: window
  time_column: ts                      # required, non-empty
  time_format: unix_seconds            # required; unix_seconds|unix_millis|rfc3339
  window:                              # required; exactly one of tumble, slide, or session
    tumble:                            # mutually exclusive with slide and session
      size: 60                         # required positive number
      origin: 0                        # optional; default 0
    slide:                             # mutually exclusive with tumble and session
      size: 60                         # required positive number
      step: 15                         # required positive number, step <= size
      origin: 0                        # optional; default 0
    session:                           # mutually exclusive with tumble and slide
      gap: 30                          # required positive number (inactivity-closes-session)
      max_duration: 300                # optional cap; if set, must be >= gap
  partition_by: [region]               # optional; default [] (single global partition)
  aggregates:                          # required, non-empty
    - op: sum                          # sum|count|avg|min|max|first|last|p50|p95|stddev|distinct
      column: amount                   # required for all ops except count
      into: amt_sum                    # required, unique within aggregates
    - op: count
      into: n
  window_start_into: win_start         # required, non-empty; new column
  window_end_into: win_end             # required, non-empty; new column
  emit_time_format: unix_seconds       # optional; default same as time_format
  allowed_lateness: 0                  # optional; default 0 (non-negative number)
  on_late: drop                        # optional; drop|include|error; default drop
  on_missing_time: error               # optional; drop|error; default error
  on_non_parseable_time: error         # optional; drop|error; default error
  emit_empty_windows: false            # optional; default false
  emit_schema: wide                    # optional; wide|long; default wide
  metric_name_into: metric             # required when emit_schema: long, forbidden otherwise
  metric_value_into: value             # required when emit_schema: long, forbidden otherwise
  emit_mode: batched_at_end            # optional; batched_at_end|closed_on_advance; default batched_at_end
  out_order: metric-first              # optional; metric-first|aggregate-first (only valid under emit_schema: long)
```

The intent: bucket each input record into one or more time-windows
based on its event-time column, maintain per-window aggregates
incrementally, and emit one output row per `(partition, window)`
combination at end-of-input. This is the streaming data-warehouse
primitive — group-by-time rather than group-by-key.

### Shape — common fields

- `time_column` is required: the name of an existing column whose
  value is the event timestamp. Missing or empty is a config error
  (`flowctl: config: window: time_column must be a non-empty
  string`).

- `time_format` is required: one of `unix_seconds` (integer or float
  seconds since epoch), `unix_millis` (integer or float milliseconds
  since epoch), or `rfc3339` (a string parseable by Go's
  `time.RFC3339Nano`). Any other value is a config error
  (`flowctl: config: window: time_format must be unix_seconds,
  unix_millis, or rfc3339`). Missing is a config error with the same
  error suffix.

- `partition_by` is optional, default empty list: an ordered list of
  column names. Records with equal values on all `partition_by`
  columns share a window partition. Missing `partition_by` column on
  a participating record is treated as empty string (same rule as
  `dedup.by` from the existing `dedup.by` behavior). Duplicate column names in `partition_by`
  are a config error (`flowctl: config: window: partition_by has
  duplicate column <name>`).

- `aggregates` is required, a non-empty list. Each aggregate has:
  - `op` (required): one of `sum`, `count`, `avg`, `min`, `max`,
    `first`, `last`, `p50`, `p95`, `stddev`, `distinct`. Any other
    value is a config error (`flowctl: config: window:
    aggregates[<i>].op must be one of sum, count, avg, min, max,
    first, last, p50, p95, stddev, distinct`).
  - `column` (required EXCEPT when `op: count`): name of the
    column to aggregate. For `count`, `column` is a config error
    (`flowctl: config: window: aggregates[<i>] count does not accept
    column`). For all other ops, missing `column` is a config error
    (`flowctl: config: window: aggregates[<i>] op <op> requires
    column`).
  - `into` (required): the name of the new output column for this
    aggregate's result. Must be a non-empty string. Must be unique
    within the `aggregates` list
    (`flowctl: config: window: aggregates has duplicate into
    <name>`) AND must not collide with `window_start_into` /
    `window_end_into` / any `partition_by` column
    (`flowctl: config: window: aggregates[<i>].into <name> collides
    with <reason>`).
  - Empty list is a config error (`flowctl: config: window:
    aggregates must be a non-empty list`).

- `window_start_into` and `window_end_into` are required, both
  non-empty strings, and must differ from each other and from every
  `aggregates[].into` and every `partition_by` column
  (`flowctl: config: window: window_start_into collides with
  <reason>` / analog).

- `emit_time_format` is optional, default equals `time_format`.
  Controls how the start and end timestamps are rendered into
  `window_start_into` / `window_end_into`. Accepts the same three
  values as `time_format`. Any other value is a config error.

- `allowed_lateness` is optional, default 0. A non-negative finite
  number in the same unit as `time_format` (seconds for
  `unix_seconds` and `rfc3339`; milliseconds for `unix_millis`).
  Negative or non-finite is a config error
  (`flowctl: config: window: allowed_lateness must be a non-negative
  finite number`).

- `on_late` is optional, default `drop`. Applied when a record's
  event-time is strictly before `max_seen_event_time -
  allowed_lateness` as of the point the record is observed (the
  "watermark" is the running maximum of event-times seen so far):
  - `drop`: drop the record; increment `dropped_late` counter
    (new counter — see "Counters" below); emit stderr line
    `flowctl: window: drop late row <n>`. Under `--strict`, abort
    with `strict: late row <n>`.
  - `include`: include the record in its historical window as if
    on-time. Because `window` flushes at end-of-input, `include`
    simply folds the late record's contribution into the final
    emission.
  - `error`: abort with
    `flowctl: window: late row <n> beyond allowed_lateness`.
  Any other value is a config error
  (`flowctl: config: window: on_late must be drop, include, or
  error`).

- `on_missing_time` is optional, default `error`. What to do when
  `time_column` is absent on a record:
  - `drop`: drop; increment `dropped_missing`; stderr
    `flowctl: window: drop missing-time row <n>`. Under `--strict`,
    abort with `strict: missing column <time_column>`.
  - `error`: abort with `flowctl: window: missing column
    <time_column> at row <n>`.
  Any other value is a config error
  (`flowctl: config: window: on_missing_time must be drop or
  error`). Empty-string event-time is treated as missing (same
  convention as `bucket`).

- `on_non_parseable_time` is optional, default `error`. Applies when
  the value is present-but-non-empty yet fails parsing under
  `time_format`:
  - `drop`: drop; increment `dropped_nonnumeric`; stderr
    `flowctl: window: drop non-parseable-time row <n>`. Under
    `--strict`, abort with `strict: non-parseable-time row <n>`.
  - `error`: abort with `flowctl: window: non-parseable time
    value in column <time_column> at row <n>`.
  Any other value is a config error.

- `emit_empty_windows` is optional, default `false`. If `true`, for
  each partition the stage emits a row for every window in the
  closed range `[first_observed_window, last_observed_window]` even
  if no record fell into it (aggregates produce their identity:
  `sum` → `0`; `count` → `0`; `avg`/`min`/`max`/`first`/`last` →
  `""` (empty string)). Applies per partition, and only to windows
  strictly between the first and last non-empty windows of that
  partition — leading and trailing emptiness is NOT synthesized.

### Shape — `tumble` vs `slide` vs `session`

Exactly one of `window.tumble`, `window.slide`, and `window.session`
must be supplied. Supplying zero, two, or three of them is a config
error (`flowctl: config: window: exactly one of window.tumble,
window.slide, or window.session is required`).

- `tumble`:
  - `size` (required): positive finite number in the same unit as
    `time_format`. Zero, negative, or non-finite is a config error
    (`flowctl: config: window: tumble.size must be a positive
    finite number`).
  - `origin` (optional, default 0): finite number (same unit). The
    window boundaries are `origin + k*size` for integer `k`.
    Non-finite is a config error
    (`flowctl: config: window: tumble.origin must be a finite
    number`).
  - Windows are half-open `[start, end)`; an event at exactly
    `end` goes into the NEXT window.

- `slide`:
  - `size` (required): same rules as `tumble.size`.
  - `step` (required): positive finite number, must satisfy
    `step <= size`; `step > size` is a config error
    (`flowctl: config: window: slide.step must be <= slide.size`).
    Zero/negative/non-finite is a config error.
  - `origin` (optional, default 0): same rules as `tumble.origin`.
  - A record with event-time `t` belongs to every sliding window
    `[s, s + size)` where `s = origin + k*step` for some
    non-negative integer `k` (i.e. `s >= origin`) and
    `s <= t < s + size`. Each record contributes to at most
    `ceil(size / step)` windows.

- `session`:
  - `gap` (required): a positive finite number (same unit as
    `time_format`). It is the inactivity gap that closes an open
    session. Zero, negative, or non-finite is a config error
    (`flowctl: config: window: session.gap must be a positive
    finite number`).
  - `max_duration` (optional): a positive finite number; if set,
    must be >= `gap`. It is a hard cap on any single session's
    length. When exceeded, the session is force-closed at
    `start + max_duration` and a new session opens at the current
    record's event-time. Invalid values are config errors
    (`flowctl: config: window: session.max_duration must be a
    positive finite number` and `flowctl: config: window:
    session.max_duration must be >= session.gap`).
  - Semantics (per partition):
    - Maintain one open session = `[start, last_event_time]`.
    - On a new record with event-time `t`:
      - If `t - last_event_time > gap`, close the current open
        session (emit it with `end = last_event_time`, NOT
        `last_event_time + gap`) and open a fresh session at `t`.
      - Else, if `max_duration` is set AND
        `t - start >= max_duration`, force-close the current session at
        `start + max_duration` and open a fresh session at `t`. The
        current record belongs to this new session only; it is not
        counted in the just-closed session.
      - Else, extend the current session:
        `last_event_time = max(last_event_time, t)`.
    - At end-of-input, close all still-open sessions per partition
      (`end = last_event_time`, or the forced-close end).
  - Session windows are NOT aligned to an origin; their boundaries
    are data-driven.
  - Ordering at emission is the same as `tumble`/`slide`:
    `(win_start asc, win_end asc, partition byte-lex)`.
  - Lateness: `on_late: include` folds a late record into a
    dedicated **mini-session** of its own (start = end = the late
    record's event-time); late records never retroactively merge
    with older sessions. `on_late: drop` and `on_late: error`
    behave the same as in tumble/slide.

### Emission and ordering

`window` is a **streaming aggregation** stage. Under the default
`emit_mode: batched_at_end`, it consumes every input record
streaming-style (updating per-window aggregate state as records
arrive), then at end-of-input it flushes all windows in a single
deterministic pass. In that default mode, no partial output is
produced mid-stream. `emit_mode: closed_on_advance` is the explicit
exception and is specified later in this document.

At flush time, the output records are emitted in this strict order:

1. Sort by `window.start` ascending (ties broken below).
2. Among records sharing a `window.start`, sort by `window.end`
   ascending.
3. Among records sharing both window boundaries, sort by the
   `partition_by` columns in the declared order, each compared as
   a raw string (byte-level).

Within a single `window` stage this produces a stable
`(start, end, partition)` ordering independent of ingest order. The
the current `as: string` null-last rule does NOT apply here — `window`
compares partition keys as plain strings (empty string is just the
empty string, smaller than any non-empty string).

### Output record shape

Each emitted record has, in this exact column order:

1. Every `partition_by` column, in declared order, with the
   partition's value (empty string for missing partition inputs).
2. `window_start_into` column, with the window start rendered under
   `emit_time_format`.
3. `window_end_into` column, with the window end rendered under
   `emit_time_format`.
4. Every `aggregates[].into` column, in declared order.

All other input columns are **dropped** — `window` is an aggregating
stage (like existing `group`), not a row-preserving stage.

### Time rendering

- `unix_seconds`: an integer value is rendered with no decimal
  (`1700000000` not `1700000000.0`); a float with fractional seconds
  is rendered via the existing numeric-rendering rule (Go `%g` with
  integer-drops-`.0` elision).
- `unix_millis`: an integer millisecond value is rendered with no
  decimal. If a window boundary falls on a fractional millisecond,
  the boundary is truncated towards `-inf` to the nearest millisecond
  for rendering purposes; the aggregate state is not affected.
- `rfc3339`: rendered as `time.RFC3339Nano` format in UTC. Nanosecond
  trailing zeros are trimmed as `time.RFC3339Nano` normally does;
  exact whole seconds are rendered with no fractional part (e.g.
  `2026-01-01T00:00:00Z`).

### Aggregate semantics

- `sum`: Numeric sum over present, parseable records (per the
  current numeric parsing rule). A record with missing or
  empty `column` contributes nothing (`dropped_missing` is NOT
  incremented — this is a "skip the cell, keep the row" semantic).
  A non-parseable present value aborts with `flowctl: window:
  non-numeric value in aggregate column <column> at row <n>`.
  Rendered per the existing numeric-rendering rule. Empty partition produces
  `0`.
- `count`: Counts records that fell into the window (before cell
  missing/empty check — `count` counts rows, not non-null cells).
  Rendered as an integer.
- `avg`: Arithmetic mean of records whose `column` is present and
  parseable. Rendered per the existing numeric-rendering rule. A window with
  zero such records renders as the empty string `""`, not `0`.
- `min`, `max`: The minimum/maximum numeric value; missing/empty
  cells are skipped; non-parseable aborts as in `sum`. Empty
  partition → `""`.
- `first`, `last`: The FIRST or LAST value seen for `column` within
  this window in ingest order (the input-record order, NOT
  event-time order). Missing/empty cells are skipped. The value is
  emitted as a string (no numeric parsing — `first`/`last` work on
  any data type). Empty partition → `""`.
- `p50`, `p95`: Linear-interpolation percentiles over the sorted,
  parseable numeric values `v[0..n-1]` collected for this window.
  With `p = 0.5` (or `0.95`):
  - `n == 0` → `""` (empty).
  - `n == 1` -> `v[0]` rendered via the existing numeric-rendering rule.
  - else: `idx = (n-1) * p`; `lo = floor(idx)`, `hi = ceil(idx)`,
    `frac = idx - lo`; result `= v[lo] + frac * (v[hi] - v[lo])`
    rendered via the existing numeric-rendering rule.
  Missing/empty cells are skipped. A non-parseable present value
  aborts with `flowctl: window: non-numeric value in aggregate
  column <column> at row <n>`.
- `stddev`: Sample standard deviation (ddof = 1) of the parseable
  numeric values:
  - `n <= 1` → `""`.
  - else: `mean = sum/n`; `var = sum((x - mean)^2) / (n - 1)`;
    result `= sqrt(var)`. Rendering is defined by the dedicated
    `stddev` rule later in this document (6-significant-digit `'g'`
    formatting), not by the general numeric-rendering rule.
  Missing/empty cells are skipped. Non-parseable present aborts
  exactly as `sum` does.
- `distinct`: Count of distinct raw-string values (missing/empty
  cells are skipped; otherwise no parsing is done — `"1"` and
  `"1.0"` are different). Rendered as an integer. `distinct`
  NEVER errors on value content (so e.g. `"oops"` is simply one
  distinct string). Empty partition → `0`.

### emit_schema: wide vs long

`emit_schema` controls how a finished window's aggregates are
flattened into output records. Two modes:

- `wide` (default): one output row per `(partition, window)` with
  columns `partition_by ... | window_start_into | window_end_into
  | aggregates[0].into | aggregates[1].into | ...`. This is the
  the existing end-of-input output.
- `long`: one output row per `(partition, window, aggregate)`. The
  columns are `partition_by ... | window_start_into |
  window_end_into | metric_name_into | metric_value_into`. The
  `metric_name_into` cell holds the aggregate's `into` name; the
  `metric_value_into` cell holds the rendered aggregate value
  (identical to the value the same aggregate would have in wide
  mode).
  Ordering among the emitted rows is `(win_start asc, win_end asc,
  partition byte-lex, aggregates-declaration-order)`.

When `emit_schema: long`:
- `metric_name_into` and `metric_value_into` are BOTH required,
  both non-empty strings, and must differ from each other.
- They must NOT collide with `window_start_into`,
  `window_end_into`, any `partition_by` column, or any
  `aggregates[].into` (`flowctl: config: window:
  metric_name_into collides with <reason>` / analogue).
- Omitting either is a config error (`flowctl: config: window:
  emit_schema long requires metric_name_into and
  metric_value_into`).

When `emit_schema: wide` (the default):
- Supplying either `metric_name_into` or `metric_value_into` is a
  config error (`flowctl: config: window: metric_name_into/
  metric_value_into are only valid when emit_schema is long`).

An invalid `emit_schema` value is a config error
(`flowctl: config: window: emit_schema must be wide or long`).

### Interactions

- `window` may appear anywhere in the pipeline. A common pattern is
  `filter` → `window` → `sort` → `limit`, or `join` → `window` →
  `pivot`.
- `window` after `join`: both stages are barriers; `window` sees
  the fully joined stream.
- `window` before `rank`: the output of `window` is the input to
  `rank`; the new `percent` formula (above) applies.
- `window` before `sort`: the current `as: string` null-last rule applies
  normally on non-aggregate string keys.
- `window` before `bucket`: `bucket` can tag the aggregate
  columns since they are numeric strings.

### Counters and the summary line

The summary line gains one new counter, `dropped_late`:

```
flowctl: processed=<n_in> emitted=<n_out> dropped_nonnumeric=<x> dropped_missing=<y> dropped_late=<z>
```

The `dropped_late` counter appears on EVERY run (even if no
`window` stage is configured, in which case it is always `0`). This
is a **retroactive summary-line change**: any existing pipeline that
asserted the exact summary line will now see an additional
` dropped_late=0` suffix. The field order is fixed:
`processed emitted dropped_nonnumeric dropped_missing dropped_late`,
each separated by a single space, no trailing whitespace.

- `processed` counts top-level input records (unchanged).
- `emitted` counts top-level output records; for `window`, each
  `(partition, window)` emission is one record.
- `dropped_nonnumeric` is incremented ONLY by `on_non_parseable_time:
  drop` (not by aggregate-column non-numeric, which always aborts).
- `dropped_missing` is incremented by `on_missing_time: drop`.
- `dropped_late` is incremented by `on_late: drop`.

### Error prefix summary

- Config-level: `flowctl: config: window: ...` (bad
  `time_column`/`time_format`; bad or mutually-exclusive
  `tumble`/`slide`; bad `aggregates` list; bad
  `window_start_into`/`window_end_into`; bad
  `allowed_lateness`/`on_late`/`on_missing_time`/
  `on_non_parseable_time`/`emit_time_format`/`emit_empty_windows`;
  collisions between `into` columns).
- Runtime: `flowctl: window: ...` (`missing column` under
  `on_missing_time: error`; `non-parseable time value` under
  `on_non_parseable_time: error`; `late row beyond allowed_lateness`
  under `on_late: error`; `non-numeric value in aggregate column`).

### emit_mode: closed_on_advance — mid-stream emission

`emit_mode` controls when a window's aggregated row is emitted:

- `batched_at_end` (default): the existing end-of-input behavior.
  All windows are held until end-of-input and emitted in a single
  deterministic `(start asc, end asc, partition byte-lex)` pass.
- `closed_on_advance`: as records arrive and the watermark advances,
  any window whose `end < watermark - allowed_lateness` is CLOSED and
  emitted IMMEDIATELY into the output stream, in `(win_start asc,
  win_end asc, partition byte-lex)` order. When multiple windows are
  closed simultaneously by a single watermark advance, they are
  emitted together in that order. At end-of-input, any windows still
  open (i.e., whose `end` has not yet fallen behind the watermark)
  are flushed in the same order. Only `tumble` and `slide` support
  `closed_on_advance`; combining it with `session` is a config error
  (`flowctl: config: window: emit_mode closed_on_advance is not
  compatible with session windows`).

After a window is closed under `closed_on_advance`, any late record
targeting that window follows the `on_late` policy (`drop`/`include`/
`error`). Under `on_late: include`, the late record is folded into
the closed window's aggregate state and the window is re-emitted
("replay") immediately following the late record. Under `drop`/
`error`, the existing behaviour is unchanged.

Any other value of `emit_mode` is a config error
(`flowctl: config: window: emit_mode must be batched_at_end or
closed_on_advance`).

### out_order — long-mode row interleaving

`out_order` is only valid under `emit_schema: long`. Supplying it
under `emit_schema: wide` is a config error
(`flowctl: config: window: out_order is only valid when emit_schema
is long`). Under `emit_schema: long` it accepts two values:

- `metric-first` (default under long): rows are emitted with all
  aggregates for (window W1, partition P1) first (in declared
  aggregate order), then all for (W2, P1), etc. This matches the
  standard long-mode ordering.
- `aggregate-first`: rows are grouped by aggregate; all (window,
  partition) rows for aggregate `A[0]` are emitted first (in
  `(start, end, partition)` order), then all for `A[1]`, etc.

Any other value is a config error (`flowctl: config: window:
out_order must be metric-first or aggregate-first`).

### stddev — 6-significant-digit rendering

The `stddev` aggregate is rendered using Go's `strconv.FormatFloat(x,
'g', 6, 64)` (fixed-width 6-significant-digit `'g'` formatting), NOT
the standard existing numeric-rendering rule used by other aggregates.
Specifically:

- `n <= 1` → the empty string `""` (unchanged).
- Otherwise: compute the float stddev, then render via
  `FormatFloat(x, 'g', 6, 64)`. If the result contains an `e` or `E`
  (exponent form), it is preserved as-is. Otherwise the 6-sig-digit
  decimal string is emitted verbatim.

This differs from the general numeric-rendering rule (which uses `'g'` with
`-1` precision) and produces subtly different output for irrational
results (e.g. `sqrt(170)` renders as `13.0384`, not
`13.038404810405298`). All other aggregates (`sum`, `avg`, `min`,
`max`, `p50`, `p95`) continue to use the existing numeric-rendering rule.

## Compatibility

- Existing pipelines that do NOT use `window` AND do NOT use
  `rank: {method: percent, ...}` continue to behave identically
  EXCEPT for the summary-line suffix change (added ` dropped_late=0`).
- Any pipeline using `rank: {method: percent, ...}` will produce
  different output strings in the rank column.
- Build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` stays at module path `example.com/flowctl`, no
  third-party dependencies.

## Example — `tumble` mode

Given `events.csv`:

```
ts,region,amount
10,us,5
25,us,7
40,eu,3
70,us,9
```

and pipeline:

```yaml
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 30
        origin: 0
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    window_start_into: win_start
    window_end_into: win_end
output:
  path: out.jsonl
  format: jsonl
```

The two us records at `ts=10,25` fall in window `[0, 30)`; the eu
record at `ts=40` falls in window `[30, 60)`; the us record at
`ts=70` falls in window `[60, 90)`.

Output (sorted by `win_start` asc, then `win_end` asc, then
`region` asc):

```
{"region":"us","win_start":"0","win_end":"30","total":"12","n":"2"}
{"region":"eu","win_start":"30","win_end":"60","total":"3","n":"1"}
{"region":"us","win_start":"60","win_end":"90","total":"9","n":"1"}
```

Summary: `flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0`.

## Example — `slide` mode

Given the same `events.csv`, with:

```yaml
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      slide:
        size: 30
        step: 15
        origin: 0
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: win_start
    window_end_into: win_end
```

Valid window starts are `s = 0, 15, 30, 45, 60, 75, ...`.

- `ts=10` (us,5) → `s=0` only (`0 <= 10 < 30`).
- `ts=25` (us,7) → `s=0` (`0 <= 25 < 30`) and `s=15` (`15 <= 25 < 45`).
- `ts=40` (eu,3) → `s=15` (`15 <= 40 < 45`) and `s=30` (`30 <= 40 < 60`).
- `ts=70` (us,9) → `s=45` (`45 <= 70 < 75`) and `s=60`
  (`60 <= 70 < 90`).

Output (sorted by `win_start` asc, then `win_end` asc, then
`region` asc):

```
{"region":"us","win_start":"0","win_end":"30","total":"12"}
{"region":"eu","win_start":"15","win_end":"45","total":"3"}
{"region":"us","win_start":"15","win_end":"45","total":"7"}
{"region":"eu","win_start":"30","win_end":"60","total":"3"}
{"region":"us","win_start":"45","win_end":"75","total":"9"}
{"region":"us","win_start":"60","win_end":"90","total":"9"}
```

Summary: `flowctl: processed=4 emitted=6 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0`.

## Example — `rank percent` conflict

Given `in.csv`:

```
id,amount
a,10
b,20
c,30
d,40
```

and pipeline:

```yaml
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
```

Previous `pct` column values (in input order):
`0.000000, 0.333333, 0.666667, 1.000000`.

New `pct` values: `0.000000, 0.250000, 0.500000, 0.750000`.

Summary: `flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0`.
