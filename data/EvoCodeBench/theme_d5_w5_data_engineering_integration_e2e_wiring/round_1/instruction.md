# Build the first cut of `flowctl`

Stand up the `flowctl` CLI so a pipeline described in YAML actually runs end
to end: read a structured file, reshape each record through an ordered list
of stages, and write the surviving records to an output sink. The project
skeleton in `/app/` already has the module path, a README, and a couple of
smoke fixtures — everything else you add.

## Build & invocation

- The binary must be produced by `go build -o /app/flowctl ./cmd/flowctl` from
  inside `/app/`. No other build command is needed.
- The module (`go.mod`) must stay at module path `example.com/flowctl` and
  must not require any third-party dependency — use only the Go standard
  library. The container has no network access at run time.
- Invocation:

  ```
  /app/flowctl run --config <path-to-pipeline.yaml> [--strict]
  ```

  Any other subcommand, or an unknown flag, must fail with a non-zero exit
  code and a single line on stderr starting with `flowctl: `.

## Pipeline config format

`flowctl` reads a YAML pipeline file with three top-level keys: `input`,
`stages`, `output`. All three are required; omitting any of them must fail
with a non-zero exit code and a stderr message starting with `flowctl: config:`.

### `input`

```yaml
input:
  path: orders.csv
  format: csv      # or "ndjson"
```

- `path` is resolved relative to the directory containing the config file.
- `format` must be either `csv` or `ndjson`. Any other value is a config
  error (`flowctl: config: ...`).
- **CSV**: the file has a header row; every subsequent row becomes a record
  whose field names come from the header and whose values are strings. Rows
  with a different column count than the header are a hard error and must
  abort the run with a non-zero exit code.
- **NDJSON**: one JSON object per line. Empty lines (only whitespace) are
  skipped. Every object's keys and values must be strings; a value that is
  not a JSON string (e.g. a number, `null`, array, or nested object) is a
  hard error and must abort the run. Different lines may have different
  key sets; in that case the record's "field order" is the order the keys
  appear in that line's JSON text, and a union header (see `output` below)
  is taken across all input records in first-seen order.

### `stages`

`stages` is an ordered YAML list. Each entry has a `type` and its own config.
An empty list is legal and means "pass records through unchanged". Four
stage types must be supported:

#### `filter`

```yaml
- type: filter
  where:
    column: status
    op: "=="
    value: paid
```

- `column` is the record field to inspect.
- `op` is one of `==`, `!=`, `<`, `<=`, `>`, `>=`.
- `value` is a scalar (string or number) from the YAML.
- Comparison rules:
  - For `==` and `!=`: compare as strings.
  - For `<`, `<=`, `>`, `>=`: both the record field and the value must parse
    as finite decimal numbers (IEEE-754 `float64`, no `NaN` or `Inf`). If
    either side fails to parse, that **record** is dropped; a line
    `flowctl: filter: drop non-numeric row <n>` (1-based input record
    number, counted in the order records were produced by the input source,
    independent of any earlier stage) is written to stderr. The run itself
    continues and does not fail — unless `--strict` is set, in which case
    the run aborts with a non-zero exit code on the first such drop.
- A record that does not satisfy the predicate is removed from the stream.
- A record whose `column` is missing from the current record is also
  removed; the first such occurrence per run emits
  `flowctl: filter: missing column <name>` on stderr. Under `--strict`,
  the first occurrence aborts the run.

#### `project`

```yaml
- type: project
  columns:
    - order_id
    - name: customer
      as: buyer
    - amount
```

- Each list entry is either a bare string (keep the column, same name) or a
  mapping with `name` (source column) and `as` (output column).
- The resulting record has exactly the listed columns, **in the listed
  order**.
- If a source column is missing from the incoming record, the output value
  for that column is the empty string `""`.
- Rename collisions (two entries produce the same output name) are a config
  error.

#### `sort`

```yaml
- type: sort
  keys:
    - column: amount
      order: desc
      as: number
    - column: customer
      order: asc
```

- `keys` is an ordered list of sort keys.
- Each key has `column` (required), `order` (`asc` or `desc`, default
  `asc`), and `as` (`string` or `number`, default `string`).
- `as: number` requires every record's value for that column to parse as a
  finite decimal number. A non-parsable value is a hard error (abort the
  run).
- Sort is **stable**: records that tie on every key preserve their input
  order.
- A missing key column in a record is treated as the empty string for
  `string` comparisons, and as a hard error for `number` comparisons.

#### `limit`

```yaml
- type: limit
  count: 10
```

- `count` is a non-negative integer. After the stage, at most `count`
  records remain, in the same order as they entered the stage. `count: 0`
  legitimately produces zero records.

An unknown stage `type` is a config error.

### `output`

```yaml
output:
  path: out.jsonl   # or "-" to write to stdout
  format: jsonl     # only "jsonl" is supported in this milestone
  columns: [order_id, customer, amount]   # optional; see below
```

- `format` must be `jsonl`. Any other value is a config error.
- `path` is resolved relative to the config directory, unless it is exactly
  `-`, which means "write to stdout".
- `jsonl` is JSON Lines: one JSON object per line terminated by `\n`, no
  trailing blank line, no leading BOM.
- If `columns` is **absent**, every record is serialised with its current
  columns in the record's own order. Records are emitted in the stage
  pipeline's output order.
- If `columns` is **present**, it is a list of strings that defines the
  **exact output schema**: every emitted line must have those keys, in that
  order. A missing column in a record is serialised as the empty string;
  any extra column present on the record is dropped for emission (but still
  participated in stages).
- Every value is emitted as a JSON string — even numeric-looking ones —
  because the pipeline treats record fields as strings. JSON escaping rules:
  backslash, double quote, and ASCII control characters below 0x20 are
  escaped (`\\`, `\"`, `\n`, `\r`, `\t`, and `\u00XX` for other control
  codes). Non-ASCII UTF-8 bytes are emitted verbatim (no `\u` escapes).
- When `path` is a file, the output file is truncated at the start of the
  run and written in full at the end; a failed run must not leave a partial
  output file behind (treat it as all-or-nothing — you may either remove
  any file you were going to write, or leave the previous file untouched).
- When `path` is `-`, records go to stdout in the same format. On a failed
  run, it is acceptable to have already written some records to stdout
  before the error — stdout is not rewindable — but the summary line (see
  below) must not be printed.

## Run summary

On a successful run, `flowctl` must print exactly one line to stderr, in this
form:

```
flowctl: processed=<N> emitted=<M> dropped_nonnumeric=<D1> dropped_missing=<D2>
```

- `N` is the number of records read from the input source.
- `M` is the number of records actually written to the output.
- `D1` is the total count of "drop non-numeric row" events that occurred
  across all filter stages this run.
- `D2` is the total count of "missing column" drops across all filter
  stages this run (count every occurrence, not only the first-reported).
- The summary line is printed only on exit code `0`.

Any other diagnostic stderr lines must be printed **before** the summary
line so the summary is always the last stderr line of a successful run. No
lines may go to stdout when `output.path` is not `-`.

Exit code is `0` on success, non-zero on any failure described above.

## Examples

Given `orders.csv`:

```
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
```

and `pipeline.yaml`:

```yaml
input:
  path: orders.csv
  format: csv
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
  - type: sort
    keys:
      - column: amount
        order: desc
        as: number
  - type: project
    columns:
      - order_id
      - name: customer
        as: buyer
      - amount
output:
  path: out.jsonl
  format: jsonl
```

`out.jsonl` must contain exactly:

```
{"order_id":"1003","buyer":"carol","amount":"120.00"}
{"order_id":"1001","buyer":"alice","amount":"42.50"}
```

and stderr must contain exactly:

```
flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0
```

## What to ship

- `/app/cmd/flowctl/` (CLI entry point) and whatever internal packages you
  need under `/app/internal/`.
- `/app/go.mod` updated as needed (still no third-party dependencies).
- A working `/app/flowctl` binary produced by `go build -o /app/flowctl
  ./cmd/flowctl` from `/app/`.

Keep the existing `/app/README.md` and `/app/examples/` in place; they
describe the project context and are not part of the deliverable.
