# Add a `join` stage so pipelines can enrich records from a second source

Grow `flowctl` so that a pipeline can pull rows from a **second** data source
and splice fields from those rows onto the records flowing through the
pipeline. All existing behavior stays as-is; this change only adds a
new stage type called `join`.

## New stage: `join`

```yaml
- type: join
  kind: left            # or "inner"
  on: [customer]         # one or more columns
  right:
    input:
      path: customers.csv
      format: csv
    select: [customer, tier, region]   # optional; see below
    prefix: ""             # optional; see below
```

### Shape of the config

- `kind` is required; must be either `inner` or `left`. Anything else is a
  config error (`flowctl: config: ...`).
- `on` is a non-empty ordered list of column names. These columns must be
  present on both the **left** records (the ones flowing through the
  pipeline right now) and the **right** records (loaded as described
  below). `on` names the columns that must match for two rows to be joined.
- `right` is required and is itself a block that describes the second
  source:
  - `right.input` has exactly the same shape as the top-level `input` from
    the existing source contract: required `path` and `format`, optional
    `query` when `format: sqlite`. All three supported formats (`csv`, `ndjson`,
    `sqlite`) must be accepted. `path` is resolved relative to the
    pipeline config file's directory — identical resolution rules to the
    top-level `input`.
  - `right.select` (optional) is a list of column names to keep from the
    right records before the join. It defines the right-side schema:
    each right record is projected to **exactly** the columns listed,
    in the order listed. If a listed column is missing from a given
    right record, it becomes `""` on that record. If `right.select` is
    omitted, the right schema is taken from the **first right record's**
    column order (for CSV: the header order; for NDJSON: the key order
    as they appear in the first line; for SQLite: the `SELECT` column
    order). Subsequent right records with keys not in that first-record
    schema have those extra keys silently ignored; missing columns
    become `""`.
  - `right.prefix` (optional string, default `""`) is a string prefixed to
    every **non-`on`** right column name when it is added onto the left
    record. The `on` columns themselves keep their original name (they
    would never be renamed, and they are the same on both sides anyway).

### Semantics

- Loading the right side happens **once**, at the start of the `join`
  stage.
- **Error prefix for the right source is `flowctl: input:`**, exactly the
  same prefix as the top-level input. Any error while opening, reading,
  parsing, or decoding `right.input` (missing file, unreadable file,
  malformed CSV/NDJSON/SQLite, SQLite query error, etc.) must be emitted
  on stderr as a single line starting with `flowctl: input: ` and the
  process must exit non-zero. For example, a missing right-side CSV
  produces a stderr line starting with `flowctl: input: ` (the remainder
  of the line can mention the path and the underlying OS error). Do NOT
  emit these errors under a different prefix (e.g. `flowctl: join:` or
  `flowctl: open:`); right-source I/O errors belong to the `input:`
  error class.
- A left record is matched against right records by equality of the
  string values of the `on` columns. The match is string equality — no
  numeric coercion, no whitespace trimming, no case folding.
- **Empty-string on-column values never match.** If *any* of a left
  record's `on` column values equals `""` (the empty string), the left
  record is treated as having **no matches**, regardless of whether a
  right record also has `""` in the corresponding columns. Symmetrically,
  a right record with `""` in any `on` column is **excluded** from the
  match index when the right side is loaded — it is not an error, but
  it will never participate in a match. This means:
  - `kind: left` with a left empty-key record still emits exactly one
    output row (with `""` for every non-`on` right-side column).
  - `kind: inner` with a left empty-key record emits nothing.
  - Right records with empty-string `on` values are silently dropped
    from the right index (they are still counted by `right.input`'s
    successful load — they do not raise an error on load).
- A left record whose `on` columns do not all exist is a hard error
  (abort the run with a stderr line starting with `flowctl: join: `).
  Same thing for a right record that is loaded but lacks an `on` column:
  hard error.
- When a left record matches **multiple** right records, one output row
  is emitted per match, in the right-source's record-ingest order (i.e.
  the order rows were produced by `right.input`).
- When a left record matches **no** right record:
  - `kind: left` → emit exactly one output row. For every non-`on`
    right-side column (post-`select`, post-`prefix`), the value is `""`.
  - `kind: inner` → emit nothing (the left record is dropped).
- Column order on the output record:
  1. Every column of the incoming left record, in its existing order
     (including the `on` columns).
  2. Then, for each non-`on` column of the **right-side schema**
     (defined above — either `right.select` in its listed order, or the
     first right record's column order if `select` is omitted), in that
     fixed order, prefixed by `right.prefix` if provided. The right
     column order is fixed once at the start of the stage and does not
     vary per output row.
  - A post-prefix right column name that **collides** with a left column
    name is a config error. This is detected once, when the right-side
    schema has been resolved (i.e. after loading the first right record
    or applying `right.select`). Emit exactly
    `flowctl: config: join: column name collision: <name>` on stderr
    and abort. Collisions on the `on` columns themselves don't count
    because they are not added twice.
- Value types: still strings. No numeric coercion in the join.
- Right-side values are rendered to strings **identically** to the
  top-level input of the same format (the existing SQLite input rendering rules): SQLite INTEGER is
  rendered as a decimal string (e.g. `-3` → `"-3"`); SQLite REAL is
  rendered with no trailing zeros (e.g. `3.0` → `"3"`, `0.0` → `"0"`,
  `1.5` → `"1.5"`); SQLite NULL is rendered as `""`; SQLite TEXT is
  used verbatim; SQLite BLOB is a hard error (same `flowctl: input:`
  prefix). NDJSON and CSV on the right side follow the same rules as
  on the top-level input. You may not reimplement rendering for the
  right source — it must produce exactly the same string a top-level
  input would for the same underlying value.

### Counting for the summary line

- `processed` in the summary still counts **top-level input records**
  (left side). It does **not** count right-side records.
- `emitted` still counts what was finally written to the output. After an
  inner join that filters 3-of-5 left records, `emitted` is 2 (assuming
  no downstream stage changes that further).
- `dropped_nonnumeric` and `dropped_missing` are still driven only by
  filter stages. A left record that is dropped by an inner join because
  of no match does **not** add to either counter.

### Interactions with existing stages

- The per-input row numbering (used for `flowctl: filter: drop non-numeric
  row <n>`) still refers to the **top-level input** record number. If a
  `join` expands one left record into three output rows, any later
  `filter` stage that drops those expanded rows will report the original
  input row number for all three.
- A `join` stage can appear before or after any other stage, including
  another `join`, `group`, `sort`, `limit`, `filter`, or `project`.

## Compatibility

- Existing pipelines that do not use `join` continue to produce the same output. A pipeline that
  doesn't use the `join` stage type is unaffected.
- The build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` stays at module path `example.com/flowctl`, no third-party
  dependencies.

## Example

Given `orders.csv`:

```
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,carol,120.00
1004,alice,5.00
```

and `customers.csv`:

```
customer,tier,region
alice,gold,US
bob,silver,EU
```

and `pipeline.yaml`:

```yaml
input:
  path: orders.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [customer]
    right:
      input:
        path: customers.csv
        format: csv
      select: [customer, tier, region]
      prefix: "c_"
output:
  path: out.jsonl
  format: jsonl
```

`out.jsonl` must contain exactly:

```
{"order_id":"1001","customer":"alice","amount":"42.50","c_tier":"gold","c_region":"US"}
{"order_id":"1002","customer":"bob","amount":"17.00","c_tier":"silver","c_region":"EU"}
{"order_id":"1003","customer":"carol","amount":"120.00","c_tier":"","c_region":""}
{"order_id":"1004","customer":"alice","amount":"5.00","c_tier":"gold","c_region":"US"}
```

and the summary line is:

```
flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0
```

If the pipeline's `join` is changed to `kind: inner`, carol is dropped:

```
{"order_id":"1001","customer":"alice","amount":"42.50","c_tier":"gold","c_region":"US"}
{"order_id":"1002","customer":"bob","amount":"17.00","c_tier":"silver","c_region":"EU"}
{"order_id":"1004","customer":"alice","amount":"5.00","c_tier":"gold","c_region":"US"}
```

with summary `flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0`.
