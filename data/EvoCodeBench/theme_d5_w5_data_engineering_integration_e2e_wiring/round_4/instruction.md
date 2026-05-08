# Add a `dedup` stage, and correct the missing-key behaviour of `sort`

Add a `dedup` stage, and fix the existing `sort` behavior for missing
numeric keys. All other behavior remains unchanged.

## Correction to `sort` — missing key columns no longer abort

### Previous behavior

The previous rule was: *"A missing key column in a record is treated
as the empty string for `string` comparisons, and as a hard error for
`number` comparisons."*

### New behavior

- `string`-typed key: unchanged — a missing key column is treated as
  the empty string.
- `number`-typed key: **missing key columns are no longer a hard
  error.** A record that lacks the key column is sorted as if its
  value were the special sentinel "less than every finite number".
  In concrete terms:
  - With `order: asc`, records missing the key sort **before** all
    records that do have the key.
  - With `order: desc`, records missing the key sort **after** all
    records that do have the key.
  - Stable sort still applies: records that tie on every key
    (including tying on the "missing" state) preserve their relative
    input order.
- The existing rule for non-parseable (but *present*) numeric values is
  unchanged: a non-numeric, non-empty value in a `number`-typed sort
  column is still a hard error (abort the run, stderr line starting
  with `flowctl: sort: `). **Empty string** in a `number` key is
  treated like *missing* (sentinel below all finite numbers), not as
  a parsing error.
- `processed` / `emitted` / `dropped_nonnumeric` / `dropped_missing`
  counters are **unchanged**; a sort that no longer aborts on missing
  numeric keys simply emits what it would have emitted, without
  incrementing any counter.

This correction is retroactive in the sense that any test input that
previously would have aborted a pipeline due to a missing numeric sort
key must now succeed and sort those records per the new rule.

The correction does **not** affect `filter` (which still drops
non-numeric rows under numeric operators), nor `group` aggregate numeric
parsing (which still treats non-numeric aggregate inputs as hard errors).

## New stage: `dedup`

```yaml
- type: dedup
  by: [customer, region]    # one or more columns
  keep: first               # optional; see below
  on: amount                # required only for keep: min/max
  fallback: first           # optional; only meaningful with keep: min/max
  when:                     # optional; see "Conditional dedup" below
    column: status
    op: "=="
    value: open
```

### Shape

- `by` is required: a non-empty ordered list of column names. Records
  that agree on the string values of all `by` columns are considered
  duplicates (same "group").
- `keep` is optional and defaults to `first`. Must be one of:
  - `first`: emit the first record (in ingest order) for each distinct
    group, drop subsequent ones.
  - `last`: emit the **last** record (in ingest order) for each
    distinct group, drop earlier ones.
  - `min`: within each group, emit the record with the **smallest
    finite numeric value** on the column named by `on`. See "Numeric
    tie-breaker" below.
  - `max`: within each group, emit the record with the **largest
    finite numeric value** on the column named by `on`. See "Numeric
    tie-breaker" below.
  - `unique`: emit a record **only if its group has exactly one
    record**. Groups with two or more members are entirely dropped
    (all their records). This is qualitatively different from the
    other modes: there is no survivor selection — whole groups are
    retained or dropped based on group size. Output is emitted in
    ingest order (each surviving record appears at its own ingest
    position).
  Any other value is a config error (`flowctl: config: dedup: ...`).
- `on` is **required when `keep` is `min` or `max`** and is a **single
  column name** (not a list). For `keep: first`/`last`/`unique`, `on`
  must be absent (its presence is a config error). If `keep:
  min`/`max` is used without `on`, it is a config error (`flowctl:
  config: dedup: ...`). `on` may name a column that is **also** in
  `by`; that is legal but the comparison column is still required on
  each record.
- `fallback` is optional and only meaningful when `keep` is `min` or
  `max`. It must be `first` (the default) or `last`. It controls how
  the dedup resolves two cases:
  - **Tie among finite numeric values**: if two or more records in a
    group share the optimum finite `on` value, `fallback: first`
    keeps the earliest one in ingest order; `fallback: last` keeps
    the latest one.
  - **Group of only-sentinel records**: see "Numeric tie-breaker"
    below.
  Any other value is a config error (`flowctl: config: dedup: ...`).
  Providing `fallback` when `keep` is `first`, `last`, or `unique` is
  a config error.

### Semantics — grouping and emission

- Comparison of `by` values is plain string equality (no trimming, no
  case folding, no numeric coercion), just like `join.on`. Unlike
  `join.on`, **an empty-string value in a `by` column does NOT
  suppress grouping** — records with `""` in any or all `by` columns
  still form their own group (distinct from, say, `"0"` or `" "`),
  and each such group is deduped independently. Missing `by` column
  (key absent on the record, which in NDJSON means the key is not in
  the object; in CSV means the configured column name is not in the
  header at all — per-row absence is impossible for CSV) is a hard
  error (stderr line starting with `flowctl: dedup: `, abort).
- Empty `by` list is a config error (`flowctl: config: dedup: ...`).
- Output order depends on `keep`:
  - `keep: first` → the first record for each distinct group is
    emitted **in the order those first records were seen** in the
    input stream.
  - `keep: last` → the last record for each distinct group is
    emitted in the relative order those surviving last records
    appeared in the input stream.
  - `keep: min` / `keep: max` → after picking the survivor per group,
    the survivors are emitted in the order their **ingest positions**
    appear in the input stream. (Equivalently: collect one record
    per group in the input's relative order of the surviving
    records.)
  - `keep: unique` → records belonging to size-1 groups are emitted
    in their original ingest order. Records belonging to size-≥2
    groups are dropped entirely.

### Semantics — numeric tie-breaker (only `keep: min`/`max`)

Each record in a group has a value on `on`:

- **Finite**: the `on` column is present with a non-empty string that
  parses as a finite decimal number (same parsing rules as the current
  `sort` number-typed key — leading/trailing whitespace is NOT
  stripped; sign optional; exponent allowed; infinities/NaN are NOT
  accepted and count as non-parseable).
- **Sentinel**: the `on` column is absent on the record, or present
  but the value is exactly the empty string. Treated as the special
  sentinel "less than every finite number" (same convention as the
  sort correction above).
- **Non-parseable**: the `on` column is present with a non-empty,
  non-numeric string. **Hard error** (stderr line starting with
  `flowctl: dedup: `, abort) — regardless of whether this record
  would have won or lost. The check fires as soon as a non-parseable
  `on` value is encountered, even in groups that already have a
  clear winner.

Survivor selection within a group:

1. If the group contains at least one **finite** record, the survivor
   is chosen only from the finite records. For `keep: min` the
   survivor has the smallest finite value; for `keep: max` the
   largest. Sentinel records in the same group are discarded.
2. If **all** records in the group are sentinel (everyone is
   missing/empty), every record is tied. The survivor is chosen per
   `fallback`: `first` → earliest by ingest order, `last` → latest.
   This is the *only* way a sentinel record can be emitted by
   `keep: min`/`max`.
3. If multiple finite records tie on the optimum, the survivor is
   chosen per `fallback`: `first` → earliest by ingest order, `last`
   → latest.

Observation: `keep: min` does NOT systematically prefer sentinel records
over finite ones even though sentinel is "less than every finite
number". The dedup semantics treat sentinel as a lower-priority bucket
that only wins if nothing else is present in the group. This mirrors
how real data pipelines want "give me the row with the smallest non-
null value per group, ignoring nulls unless there are only nulls". (In
contrast, `sort` places sentinel first under `asc` because sort is a
total order, not a survivor-selection.) You should not conflate the
two rules.

### Conditional dedup (`when`)

`when` is an optional predicate with the same shape as the existing
`filter.where` clause (required `column`, `op`, `value`, with the
same set of supported `op` values: `==`, `!=`, `>`, `>=`, `<`, `<=`).
Any other `op` value inside `dedup.when` is a configuration error and
must fail before processing with a stderr line starting with
`flowctl: config: dedup: `.
It subsets which records participate in deduplication:

- Records **matching** `when` are deduplicated per the rules above:
  grouped by `by`, one survivor per group picked per `keep`/`on`/
  `fallback`.
- Records **not matching** `when` (including records whose `when.column`
  is missing or whose numeric comparison fails the same way a `filter`
  numeric comparison fails, see below) pass through **unchanged**, in
  their original ingest order, and are NOT grouped or deduped. They
  do not contribute to any group's "first"/"last"/"min"/"max"
  selection even if they would have shared a `by` key with a record
  that does participate.
- Numeric operators (`>`, `>=`, `<`, `<=`) on `when` follow the existing
  `filter` rules verbatim: a record whose `when.column` is missing or
  non-numeric under a numeric `op` is **NOT** considered matching and
  simply passes through unchanged (it does not abort, it does not
  increment `dropped_nonnumeric` or `dropped_missing` — those counters
  are reserved for `filter`). The string operators `==` / `!=` compare
  string values directly; a missing column for `==` / `!=` is NOT a
  match.
- After selection, the output stream interleaves **pass-through
  records** and **dedup-survivor records** in the original input's
  relative ingest order — i.e. each output record appears at the
  position of the input record it came from (for pass-through records
  that is the record itself; for survivors it is the ingest position
  of the surviving record). This preserves the read-order of the
  input as much as possible.
- `by` column absence checks still apply, but only to records that
  match `when`. A pass-through record may lack `by` columns without
  causing a hard error. An `on`-column non-parseable value is only a
  hard error if the offending record matches `when` (pass-through
  records are not inspected for `on`).

An absent `when` means "every record participates in dedup" (the
default behaviour described earlier).

For `keep: unique` under `when`, group membership is computed only
over participating records. A non-participating record never
contributes to group size, even if its `by` values would have matched
a participating group. Pass-through records are emitted unchanged at
their original positions, independent of whether the matching
participating group they share `by` values with happens to be
size-1 or size-≥2.

### Counting for the summary line

- `processed` still counts top-level input records (pre-dedup count).
- `emitted` reflects records actually written to the output.
- `dropped_nonnumeric` and `dropped_missing` are not touched by dedup;
  a `keep: min`/`max` that encounters a non-parseable value aborts
  rather than dropping. `when`-based pass-through does NOT touch any
  counter.

### Column order

The output record's column order is identical to the input record's
column order for each surviving record (dedup does not add, remove,
or reorder columns).

### Interactions

- `dedup` can appear before or after any existing stage (`filter`,
  `project`, `sort`, `limit`, `group`, `join`, another `dedup`).
- The existing filter rule still stands for `filter`: if a later `filter`
  reports `drop non-numeric row <n>`, `<n>` is the **top-level input**
  record number of the record that survived dedup, not a post-dedup
  index.
- When `keep: min`/`max` and `on` names a column that a later stage
  then drops via `project`, the comparison has already happened — the
  survivor is picked first, then projection applies.

## Compatibility

- Existing pipelines that do NOT use `dedup` and do NOT have a
  `sort` over a `number`-typed key with missing values continue to
  produce the same output.
- Pipelines that used to abort due to missing numeric sort keys will
  now succeed and emit the sorted records per the correction above.
- The build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` stays at module path `example.com/flowctl`, no third-party
  dependencies.

## Examples

### Dedup first/last example

Given `orders.csv`:

```
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,alice,5.00
1004,carol,1.00
1005,bob,99.00
```

With `- type: dedup\n  by: [customer]`, `out.jsonl`:

```
{"order_id":"1001","customer":"alice","amount":"42.50"}
{"order_id":"1002","customer":"bob","amount":"17.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
```

summary `flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0`.

With `keep: last`:

```
{"order_id":"1003","customer":"alice","amount":"5.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
{"order_id":"1005","customer":"bob","amount":"99.00"}
```

(surviving records emitted in the relative order those surviving
records appeared in the input: 1003, then 1004, then 1005.)

### Dedup min/max example

With the same input and pipeline:

```yaml
stages:
  - type: dedup
    by: [customer]
    keep: min
    on: amount
```

alice's group has finite values 42.50 and 5.00 → min is 5.00 (record
1003). bob's group has finite 17.00 and 99.00 → min is 17.00 (record
1002). carol has one record, 1.00. Survivors in input-relative order
are 1002, 1003, 1004:

```
{"order_id":"1002","customer":"bob","amount":"17.00"}
{"order_id":"1003","customer":"alice","amount":"5.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
```

With `keep: max`:

- alice: max finite 42.50 (record 1001).
- bob: max finite 99.00 (record 1005).
- carol: 1.00 (record 1004).

Survivors in input-relative order are 1001, 1004, 1005:

```
{"order_id":"1001","customer":"alice","amount":"42.50"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
{"order_id":"1005","customer":"bob","amount":"99.00"}
```

### Dedup min with sentinel example

Given `runs.csv`:

```
user,duration
alice,
alice,3.0
alice,
bob,
bob,
```

(Three alice rows and two bob rows; alice has one finite `3.0` and
two empty; bob has only empties.)

With `keep: min, on: duration, fallback: first`:

- alice's group contains at least one finite (3.0), so alice's
  survivor is the finite record (alice,3.0). The two empty alice rows
  are discarded because a finite record exists in the group.
- bob's group is all-sentinel (both empty). Both bob rows tie;
  `fallback: first` picks the earliest — the first bob row.

Output contains one alice row (3.0) and one bob row (first empty).

### Sort correction example

Given `data.csv`:

```
id,score
1,10
2,
3,7
4,20
```

and pipeline:

```yaml
input:
  path: data.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: score
        as: number
        order: asc
output:
  path: out.jsonl
  format: jsonl
```

Under the new rule this succeeds; the old behavior would have aborted.
`out.jsonl`:

```
{"id":"2","score":""}
{"id":"3","score":"7"}
{"id":"1","score":"10"}
{"id":"4","score":"20"}
```

with summary `flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0`.

With `order: desc`:

```
{"id":"4","score":"20"}
{"id":"1","score":"10"}
{"id":"3","score":"7"}
{"id":"2","score":""}
```
