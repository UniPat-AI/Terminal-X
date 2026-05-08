# Add a `pivot` stage, and relax `group`'s missing-`by` rule

Add a `pivot` stage, and relax the existing `group` handling for
missing `by` columns. All other behavior remains unchanged.

## Relaxation to `group` — missing `by` columns are no longer a hard error

### Previous behavior

Previously: *"A record missing one of the `by` columns is a hard
error (abort the run with `flowctl: group: ...`)."*

### New behavior

- A record that lacks a `by` column is **no longer a hard error**. The
  missing value is treated as the empty string `""` for the purpose of
  forming the group key tuple — matching the way `dedup.by`
  and `rank.partition_by` already handle absent partition
  columns on participating records, except that `group`'s rule now
  NEVER aborts on missing `by` columns (where `rank.partition_by`
  still aborts, under the current `rank` behavior).
- The existing "non-parseable aggregate numeric value" rule is
  unchanged: a present-but-non-numeric value under an `op`-that-requires-
  a-number still aborts with `flowctl: group: non-numeric value in
  column <col> at row <n>`.
- A record that lacks the `column` referenced by a numeric aggregate
  (`sum`, `min`, `max`, `avg`) is treated as contributing **no value**
  to that aggregate: it is counted by `count` but skipped by numeric
  aggregates. If every record in a group lacks that column, the
  aggregate value is rendered as the empty string `""` (for `sum` this
  overrides the previous "sum of empty group is 0" rule ONLY when every
  contributing record lacked the column; if any record contributed a
  numeric value, the usual sum applies). `avg` of a group where every
  record lacks the column is `""` too; `min`/`max` likewise.
- All other existing `group` semantics (emission order, output row
  schema, barrier behaviour, row numbering for diagnostics) are
  unchanged.

Existing `group` pipelines that do not rely on missing-`by`-column
aborts continue to behave identically.

## New stage: `pivot`

```yaml
- type: pivot
  index: [region, customer]          # required, non-empty
  columns: quarter                   # required, single column
  values: amount                     # required, single column
  as: number                         # required: "string" or "number"
  agg: sum                           # required: sum|min|max|first|last|count
  fill: "0"                          # optional; default ""
  sort_columns: asc                  # optional; asc|desc|ingest; default asc
  column_prefix: q_                  # optional; default ""
  strict_schema: false               # optional; default false
  drop_empty: false                  # optional; default false
  on_conflict: error                 # optional; error|keep_first|keep_last; default error
```

### Shape

- `index` is required: a non-empty ordered list of column names that
  identify the **output row**. Comparison rules for the index tuple
  follow the current `dedup.by` behavior (plain string equality; empty-string
  value does NOT suppress grouping; a record missing an `index` column
  is treated as having an empty string for that index position — no
  abort). An empty or missing `index` is a config error
  (`flowctl: config: pivot: index must be a non-empty list`).
- `columns` is required: the name of a **single** column whose string
  values become output column names. A record missing the `columns`
  column is treated as having the empty string for that purpose;
  empty-string pivot values ARE allowed and produce an output column
  whose pivoted name (after `column_prefix` and type formatting, see
  below) comes from the empty string. An empty or missing `columns`
  setting is a config error.
- `values` is required: the name of a **single** column whose values
  will be aggregated into each cell of the pivot. An empty or missing
  `values` setting is a config error.
- `as` is required, either `string` or `number`:
  - `string`: the raw string value of `values` for each record is fed
    into the aggregator. `agg: sum|min|max|avg` are config errors
    under `as: string` (`flowctl: config: pivot: agg <x> requires as:
    number`).
  - `number`: the value of `values` is parsed per the current numeric
    parsing rules. A non-parseable present value is a
    hard error (`flowctl: pivot: non-numeric value in column <col> at
    row <n>`). A missing value (absent `values` key on the record) is
    treated as **no contribution**: the record is still counted by
    `agg: count` but contributes nothing to numeric aggregates — this
    matches the relaxed `group`-stage rule above. Empty-string value
    on a CSV record is also treated as **no contribution**.
- `agg` is required, one of:
  - `sum`: numeric only — sum of contributing values, rendered per the
    existing group numeric-rendering rules (integer values drop `.0`,
    otherwise Go `%g`).
  - `min`, `max`: numeric only — smallest/largest contributing value.
  - `avg`: numeric only — arithmetic mean of contributing values; a
    cell whose contributors all lacked the value becomes `fill`.
  - `count`: integer count of contributing records (including records
    whose `values` key is missing or empty-string, because `count`
    counts records not values); allowed under both `as: string` and
    `as: number`. Rendered as a plain decimal integer string (`"0"`,
    `"1"`, `"7"`, no leading zeros, no sign).
  - `first`, `last`: string only under `as: string` (config error
    under `as: number`: `flowctl: config: pivot: agg <x> requires as:
    string`). `first` keeps the **first-seen** value for that (index,
    column) cell in ingest order; `last` keeps the last-seen. Missing
    or empty-string `values` DO count for `first`/`last` (the
    empty-string or absent value is the contributed value, and — like
    for numeric aggregators — an absent value produces no contribution
    only for the purposes of deciding whether a cell is "empty"; for
    `first`/`last`, absent is treated as an empty string that IS a
    value).
  - Any other `agg` is a config error.
- `fill` is optional, default `""`. The string written into a cell
  that has **zero contributors** (i.e. no record contributed for that
  (index, column) combination — including no record at all landing in
  the cell). `fill` is written as-is with no further formatting.
- `sort_columns` is optional, default `asc`:
  - `asc`: output columns are sorted by their underlying pivot value
    (the raw string from the `columns` column on input, BEFORE
    `column_prefix` is applied) using plain byte-wise string
    comparison.
  - `desc`: reverse of `asc`.
  - `ingest`: output columns appear in the order the first record
    establishing that pivot value was ingested.
  - Any other value is a config error.
- `column_prefix` is optional, default `""`. A literal string prefixed
  to every pivoted output column name. The final column name is
  `column_prefix + raw_pivot_value` (no escaping, no normalisation).
  Empty prefix is allowed and equivalent to omitting the key.
- `strict_schema` is optional, default `false`:
  - `false`: if an output row has no contributing record for a
    particular pivoted column that other rows have, that cell takes
    `fill`.
  - `true`: every output row must have had at least one contributing
    record for every pivoted column that appears in the output. If
    any cell would be `fill`-because-no-contributors, abort with
    `flowctl: pivot: row <idx-tuple> missing pivot value <col>`,
    where `<idx-tuple>` is the pipe-joined index tuple (e.g.
    `NA|alice`) and `<col>` is the **raw** pivot value (no prefix).
- `drop_empty` is optional, default `false`:
  - `false`: every distinct `index` tuple seen in the input produces
    an output row.
  - `true`: an index tuple whose **every** pivoted cell ended up as
    `fill` (zero contributors across all pivot values, so the entire
    row would be `fill`-padding) is dropped from the output. This
    cannot happen under default `agg: count` (count always contributes
    because every record counts); it is meaningful mainly for numeric
    aggregators under `as: number` when every record for that index
    tuple lacked the `values` column.
- `on_conflict` is optional, default `error`. It governs only
  `agg: first` and `agg: last` (config error otherwise — `flowctl:
  config: pivot: on_conflict only valid with agg: first or agg:
  last`):
  - `error`: if more than one record would contribute to the same
    (index, column) cell under `agg: first`, abort with `flowctl:
    pivot: duplicate contributor for cell <idx-tuple>/<col>`.
    Analogous for `agg: last`.
  - `keep_first` / `keep_last`: accept multiple contributors; the
    cell's value is the first/last contributor in ingest order,
    independent of the `agg` name. Under `agg: first` the only
    `on_conflict` values that make semantic sense are `error` and
    `keep_first`; `keep_last` with `agg: first` is a config error.
    Symmetrically, `keep_first` with `agg: last` is a config error.
  - Any other value is a config error.

### Semantics — row construction

1. **Scan**: iterate the input records in ingest order. For each
   record, form the index tuple (empty string for any missing index
   column), the column key (empty string for missing `columns` key),
   and extract the `values` cell (missing / empty-string handled as
   per `as` above).
2. **Register output row**: the first time a new index tuple is seen,
   that tuple defines a new output row; the row's position in the
   output reflects the order index tuples were first seen.
3. **Register output column**: the first time a new raw pivot value
   is seen (from the `columns` column on any record), that value
   defines a new pivoted output column. Column ordering is determined
   by `sort_columns`.
4. **Accumulate**: for each (index tuple, raw pivot value) cell,
   accumulate the record's contribution per `agg`.
5. **Finalize**: after all input is consumed, build each output row
   with exactly `len(index) + (number of pivoted columns)` fields:
   first the index values in `index`-declared order, then the
   pivoted cells in the order determined by `sort_columns`.
   Column names for the pivoted cells are
   `column_prefix + raw_pivot_value`.
6. **Drop empty rows** per `drop_empty`.
7. **Strict-schema check** per `strict_schema` (on rows not dropped).

### Semantics — output format

- `pivot` is a **full barrier**, same as `group`: it consumes all
  records before producing any output record.
- Output records, when serialized as CSV, use the column order
  described above; header row names are the declared `index` column
  names followed by the pivoted column names.
- Output records, when serialized as NDJSON, are JSON objects with
  those same keys in the same order.
- Downstream stages (including another `pivot`, `sort`, `filter`,
  `project`, `limit`, `group`, `join`, `dedup`, `rank`) see only
  the pivot's output rows; the original incoming columns other than
  those in `index`, `columns`, and `values` are gone.

### Counting for the summary line

- `processed` still counts top-level input records (records scanned
  during step 1 above).
- `emitted` counts output rows actually written (after `drop_empty`
  and any downstream stages).
- `dropped_nonnumeric` and `dropped_missing` are **not touched** by
  `pivot`. A `pivot` stage does not drop records for those reasons.
  A non-parseable numeric value under `as: number` aborts with
  `flowctl: pivot: non-numeric value in column <col> at row <n>` and
  no summary line is printed.

### Interactions

- `pivot` can appear anywhere a stage can appear. A `rank` stage
  followed by a `pivot` is allowed; the `rank`-written `into` column
  can be used as `values` (under `as: string` or `as: number`) or as
  `columns` in the `pivot`.
- A later `sort`, `filter`, `project`, or `limit` operates on the
  pivoted output schema.
- Two `pivot` stages in sequence are legal; the second sees the
  first's output schema.

### Error prefix summary

- Config-level errors: `flowctl: config: pivot: ...` (missing/empty
  `index` / `columns` / `values` / `as` / `agg`; unknown `agg`;
  `agg` incompatible with `as`; unknown `sort_columns`;
  `on_conflict` with incompatible `agg`; unknown `on_conflict`;
  `strict_schema` / `drop_empty` not a boolean; unknown field).
- Runtime errors: `flowctl: pivot: ...` (non-numeric value in
  `values` under `as: number`; duplicate contributor under
  `on_conflict: error` with `agg: first|last`; strict-schema
  violation).

## Compatibility

- Existing pipelines that do NOT use `pivot` and do NOT rely
  on `group` aborting on missing-`by`-column records continue to
  produce the same output.
- Pipelines that PREVIOUSLY depended on `group` aborting on missing
  `by` columns now silently treat those records as contributing to
  an empty-string bucket. This is the intended relaxation.
- Build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` stays at module path `example.com/flowctl`, no
  third-party dependencies.

## Example

Given `sales.csv`:

```
region,customer,quarter,amount
NA,alice,Q1,100
NA,alice,Q2,200
NA,bob,Q1,50
EU,carol,Q1,75
EU,carol,Q2,25
NA,alice,Q3,
```

and pipeline:

```yaml
input:
  path: sales.csv
  format: csv
stages:
  - type: pivot
    index: [region, customer]
    columns: quarter
    values: amount
    as: number
    agg: sum
    fill: "0"
    sort_columns: asc
    column_prefix: q_
output:
  path: out.csv
  format: csv
```

Walk-through:

- Three index tuples seen in order: `(NA,alice)`, `(NA,bob)`,
  `(EU,carol)`.
- Three pivot columns seen: `Q1`, `Q2`, `Q3` (asc → `Q1`, `Q2`,
  `Q3`; prefixed to `q_Q1`, `q_Q2`, `q_Q3`).
- Contributions:
  - `(NA,alice,Q1)` = 100, `(NA,alice,Q2)` = 200, `(NA,alice,Q3)`
    has an empty value → no contribution → cell = `fill` = `"0"`.
  - `(NA,bob,Q1)` = 50; Q2, Q3 have no contributors → `"0"`.
  - `(EU,carol,Q1)` = 75, `(EU,carol,Q2)` = 25; Q3 → `"0"`.

Output CSV:

```
region,customer,q_Q1,q_Q2,q_Q3
NA,alice,100,200,0
NA,bob,50,0,0
EU,carol,75,25,0
```

Summary: `flowctl: processed=6 emitted=3 dropped_nonnumeric=0 dropped_missing=0`.
