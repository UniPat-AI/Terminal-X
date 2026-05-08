# Add a SQLite input source and a grouping stage

Grow `flowctl` so the pipeline can pull records out of a SQLite database and
collapse many input rows into aggregated summary rows. Keep every existing behavior exactly as it is; this change only adds
features. Nothing in the CLI invocation changes.

## New input format: `sqlite`

```yaml
input:
  path: orders.db
  format: sqlite
  query: "SELECT order_id, customer, amount, status FROM orders ORDER BY order_id"
```

- `path` is a path to a SQLite database file, resolved relative to the
  directory containing the config file.
- `query` is a required non-empty string. It is an arbitrary `SELECT`
  statement that must be executed exactly as written — `flowctl` must not
  rewrite it. The column order of the record is the column order of the
  result set (i.e. the order of the `SELECT`'s output columns).
- Missing `query` is a config error (`flowctl: config: ...`).
- Every result-set value must be convertible to a string by these rules:
  - `TEXT` -> its string value
  - `INTEGER` -> its decimal representation with no leading zeros, no
    thousands separators, and a leading `-` for negatives (e.g. `42`,
    `-7`, `0`)
  - `REAL` -> a lossless decimal rendering. Integer-valued reals like
    `3.0` are rendered as `3`; others use Go's default `%g` rendering
    (e.g. `3.14`, `1.5e-07`). Only values with an unambiguous decimal form need stable handling here;
    platform-specific `%g` edge cases for irrational values are out of scope.
  - `NULL` -> the empty string `""`
  - `BLOB` is a hard error (abort the run with `flowctl: input: ...`).
- If the SQLite file does not exist, is unreadable, or the query errors out
  at execution time, abort the run with a non-zero exit code and a single
  stderr line starting with `flowctl: input: `.
- The container has no network access. The `sqlite3` CLI is available at
  `/usr/bin/sqlite3`; you may shell out to it if you prefer, or parse the
  database file yourself — either is fine as long as the behaviour above
  is met.

Records produced by `sqlite` count toward `processed` in the summary line
exactly like CSV / NDJSON records do.

## New stage: `group`

```yaml
- type: group
  by: [status, currency]
  aggregates:
    - as: n
      op: count
    - as: total
      op: sum
      column: amount
    - as: min_amount
      op: min
      column: amount
    - as: max_amount
      op: max
      column: amount
    - as: avg_amount
      op: avg
      column: amount
```

Semantics:

- `by` is an ordered non-empty list of column names. An empty or missing
  `by` is a config error.
- Each incoming record is assigned a group key: the tuple of the record's
  values for the columns named in `by`, in that order. A record missing
  one of the `by` columns is a hard error (abort the run with
  `flowctl: group: ...`). There is no implicit "null group".
- `aggregates` is a non-empty list. Each aggregate has:
  - `as`: the output column name (required, non-empty, unique within the
    stage).
  - `op`: one of `count`, `sum`, `min`, `max`, `avg`.
  - `column`: required for every op except `count`. Missing for `count`.
- Semantics of each `op`:
  - `count` counts records in the group; its value is a non-negative
    integer rendered in the output as its decimal representation.
  - `sum`, `min`, `max`, `avg` operate on the numeric parse of
    `record[column]`. A value that does not parse as a finite decimal
    number is a hard error (abort the run with
    `flowctl: group: non-numeric value in column <col> at row <n>`, where
    `<n>` is the 1-based input record number).
  - `sum` of an empty group is `0`. `avg` of an empty group is undefined,
    but empty groups do not occur in practice (groups only exist if at
    least one record landed in them). `min` / `max` of a group with one
    or more records return the smallest / largest numeric value.
  - Output rendering: numeric aggregate values are rendered by the same
    rules as SQLite `REAL` above: integer-valued results drop the
    trailing `.0` (e.g. `42`, `-7`, `0`); others use Go `%g`.
- **Output row schema after a `group` stage**: the output record has
  exactly `len(by) + len(aggregates)` columns, in the order
  `by[0], by[1], ..., aggregates[0].as, aggregates[1].as, ...`. Any
  other columns from the incoming records are dropped at this stage.
- **Emission order**: groups are emitted in **first-seen order**. That is,
  the first record whose `by` tuple establishes a new group defines that
  group's position in the output. Groups emitted in this stage count
  toward `emitted` in the summary only after any downstream stages
  consume them.

A `group` stage is a full barrier: it consumes all records before producing
any output record. Downstream stages (including another `group`, a `sort`,
a `limit`, etc.) see the group's output rows, not the original input rows.

## Interactions with existing stages

- `filter`, `project`, `sort`, `limit` continue to work on whatever record
  stream they see. After a `group`, the record stream has exactly the
  schema the `group` stage produced — earlier columns are gone.
- The input record numbering (used for `flowctl: filter: drop non-numeric
  row <n>` and the new `flowctl: group: non-numeric value ... at row <n>`
  diagnostic) always refers to the 1-based input record number counted in
  the order the input source produced records — it is **not** reset by
  `group` or any other stage.
- Under `--strict`, a non-numeric aggregate value is already a hard error
  independent of `--strict`; `--strict` does not change `group` behaviour.
  But filter-drop behaviour under `--strict` continues exactly as in
  the existing CSV and NDJSON sources.

## Summary line

Unchanged in format:

```
flowctl: processed=<N> emitted=<M> dropped_nonnumeric=<D1> dropped_missing=<D2>
```

- `N` still counts input-source records.
- `M` still counts records actually emitted to the output (which, after a
  `group`, is the number of groups that survived any downstream filter /
  limit).
- `D1`, `D2` still count filter-stage drops only. `group`-stage aborts are
  not "drops"; they are hard errors and terminate the run before any
  summary line is printed.

## Compatibility

- Existing CSV and NDJSON pipelines continue to produce exactly the same
  output and summary line. Adding a SQLite input or a `group` stage is always opt-in
  via the YAML config — pipelines that don't use them are unchanged.
- The build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` module path stays at `example.com/flowctl`. You may add one
  Go standard-library-only package internally; you still must not pull in
  any third-party Go dependency.

## Example

Given `orders.db` with table `orders(order_id INTEGER, customer TEXT, amount REAL, currency TEXT, status TEXT)` holding:

```
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
1004,dave,5.00,USD,paid
1005,eve,9.00,EUR,pending
```

and `pipeline.yaml`:

```yaml
input:
  path: orders.db
  format: sqlite
  query: "SELECT order_id, customer, amount, currency, status FROM orders ORDER BY order_id"
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
  - type: group
    by: [currency]
    aggregates:
      - as: n
        op: count
      - as: total
        op: sum
        column: amount
      - as: avg_amount
        op: avg
        column: amount
  - type: sort
    keys:
      - column: total
        order: desc
        as: number
output:
  path: out.jsonl
  format: jsonl
```

`out.jsonl` must contain exactly:

```
{"currency":"EUR","n":"1","total":"120","avg_amount":"120"}
{"currency":"USD","n":"2","total":"47.5","avg_amount":"23.75"}
```

and stderr (summary) must be:

```
flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0
```
