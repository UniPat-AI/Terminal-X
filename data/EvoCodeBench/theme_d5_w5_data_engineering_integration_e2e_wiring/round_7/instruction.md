# Add an `unpivot` stage (wide-to-long reshape)

Add an `unpivot` stage for wide-to-long reshaping. All existing
behavior remains unchanged.

## New stage: `unpivot`

```yaml
- type: unpivot
  id: [region, customer]               # required, non-empty
  measures: [q_Q1, q_Q2, q_Q3]         # mutually exclusive with measures_match
  measures_match:                      # mutually exclusive with measures
    prefix: q_                         # zero-or-more selectors below
    suffix: _amt
    regex: '^q_(Q[0-9]+)_(usd|eur)$'
  exclude: [bookkeeping_col]           # optional; only valid with measures_match
  variable: quarter                    # required UNLESS `axes` is supplied
  axes:                                # optional; mutually exclusive with variable
    - {name: period,   group: 1}       # each axis: name + regex capture group index
    - {name: currency, group: 2}
  value: amount                        # required, non-empty
  variable_strip_prefix: q_            # optional; default "" (ignored when axes is used)
  variable_strip_suffix: _amt          # optional; default "" (ignored when axes is used)
  drop_empty: false                    # optional; default false
  on_missing: keep_empty               # optional; keep_empty|skip|error; default keep_empty
  sort: input                          # optional; input|measure; default input
  value_type: number                   # optional; pass|number|string; default pass
```

The intent: take a record that has many "wide" measure columns (one
column per period or per metric) and emit one row **per measure** for
each input record, so a downstream stage can `group`, `sort`, or
`pivot` over the long form.

### Shape

- `id` is required: a non-empty ordered list of column names whose
  values are copied verbatim onto every emitted long-form record.
  Comparison rules and per-record-absence handling follow `dedup.by`
  from the existing `dedup.by` behavior (a record missing an `id` column is treated as having
  the empty string for that column; no abort). An empty or missing
  `id` is a config error (`flowctl: config: unpivot: id must be a
  non-empty list`). The `id` column names must be unique within the
  list (`flowctl: config: unpivot: id has duplicate column <name>`).

- Exactly one of `measures` and `measures_match` must be supplied.
  Supplying both, or neither, is a config error
  (`flowctl: config: unpivot: exactly one of measures or
  measures_match is required`).

  - `measures` is a non-empty ordered list of column names. The
    output preserves this declared order when `sort: measure` (see
    below) is in effect; for `sort: input` the per-record emission
    order is the order in which those columns appear on the
    incoming record (see "Per-record emission order" below). An
    empty `measures` list is a config error
    (`flowctl: config: unpivot: measures must be a non-empty
    list`). Duplicate names in `measures` are a config error
    (`flowctl: config: unpivot: measures has duplicate column
    <name>`). A name that also appears in `id` is a config error
    (`flowctl: config: unpivot: column <name> appears in both id
    and measures`).

  - `measures_match` is a mapping with three optional selectors —
    `prefix` (string), `suffix` (string), `regex` (Go RE2 string).
    At least one selector must be supplied. Empty-string selectors
    are config errors (`flowctl: config: unpivot: measures_match.<sel>
    must be non-empty`). Selectors compose with logical AND: a
    candidate column must satisfy every supplied selector to be
    treated as a measure. The candidate set is the input record's
    full key set, minus `id` columns and minus any `exclude`
    columns. A column whose name appears in `id` is never a measure
    even if it would match. The matched-measure list for **each
    record** is computed from that record's own keys (NDJSON-style
    inputs may differ across records); for CSV inputs the column
    set is constant per file so the matched-measure list is fixed
    once per stage execution. An invalid `regex` is a config error
    (`flowctl: config: unpivot: measures_match.regex invalid: <go
    error>`).

- `exclude` is optional, default `[]`. A list of column names to
  remove from the candidate set under `measures_match`. Has no
  effect under `measures`; supplying `exclude` together with
  `measures` is a config error (`flowctl: config: unpivot: exclude
  is only valid with measures_match`). Names that do not appear on
  any record are silently ignored.

- `variable` is **required unless `axes` is supplied** (see below).
  When supplied: the **new** column name into which the measure
  column's name is written on each emitted long-form record.
  Must be non-empty and must not collide with any `id` column or
  with `value` (`flowctl: config: unpivot: variable must differ from
  id and value`). It MAY collide with the name of an incoming
  measure column — that incoming column has been "unpivoted away"
  and will not appear on the output. Supplying both `variable` and
  `axes` is a config error (`flowctl: config: unpivot: variable and
  axes are mutually exclusive`). Supplying neither is a config error
  (`flowctl: config: unpivot: one of variable or axes is required`).

- `axes` is optional, mutually exclusive with `variable`. When
  supplied: a non-empty ordered list of axis specs that replace the
  single `variable` column with **multiple** named columns, each
  derived from a capture group of `measures_match.regex`. Each
  axis entry is a YAML mapping; the canonical syntax is flow-style
  (`{name: period, group: 1}`) but block-style
  (`- name: period\n      group: 1`) is equivalent. The existing
  YAML parser must accept both forms. Each
  axis spec is a mapping with two required keys:
  - `name`: the output column name. Must be non-empty, must not
    collide with any `id` column, must not equal `value`, and must
    be unique across axes (`flowctl: config: unpivot: axes has
    duplicate name <name>`; `flowctl: config: unpivot: axis name
    <name> must differ from id and value`).
  - `group`: a positive integer (>= 1), the 1-based capture group
    index in `measures_match.regex` whose text becomes this axis's
    cell value. Group `0` is not allowed (that would be the full
    match — use `variable` instead). A non-positive or zero group is
    a config error; any clear config error message matching
    `unpivot:.*ax(is|es).*group.*(positive|>= *1|must be at least 1)`,
    so either `axis <name> group must be positive` or
    `axes[<i>].group must be >= 1` is acceptable. `group` must be
    <= the number of capture groups in the compiled regex (error
    message must match `unpivot:.*ax(is|es).*group.*exceeds`,
    e.g. `axis <name> group <n> exceeds regex capture group count
    <k>` or `axes[<i>].group exceeds capture group count`). Two axes
    MAY reference the same group.
  `axes` REQUIRES `measures_match` with a non-empty `regex`
  selector (the regex is the sole source of capture groups).
  Supplying `axes` with `measures` is a config error
  (`flowctl: config: unpivot: axes requires measures_match with
  regex`). Supplying `axes` with `measures_match` but without
  `regex` is the same error. Empty `axes` list is a config error
  (`flowctl: config: unpivot: axes must be a non-empty list`).
  Under `axes`, every matched measure column name MUST match the
  regex (it did by construction — it was selected by the same
  regex). Any unknown key inside an axis spec is a config error
  (`flowctl: config: unpivot: unknown key <k> in axis <name>`).
  `variable_strip_prefix`/`variable_strip_suffix` are ignored when
  `axes` is supplied (they only govern the single `variable` column).

- `value` is required: the **new** column name into which the
  measure cell's value is written. Same uniqueness rule as
  `variable` (must differ from every `id` column, from `variable`
  if supplied, and from every axis name if `axes` is supplied).
  Same "may collide with an incoming measure column" exception
  applies.

- `variable_strip_prefix` is optional, default `""`. Applies only
  under `variable`. If non-empty, every value written into the
  `variable` column has this exact prefix removed when the original
  column name starts with it. If the original name does not start
  with the prefix, no transformation is applied for that record.
  Empty string disables stripping. Under `axes`, this key is silently
  ignored (axis cells come from regex capture groups, not raw names).

- `variable_strip_suffix` is optional, default `""`. Same as
  `variable_strip_prefix` but at the end of the name. Both may be
  set; both are applied (prefix first, then suffix) on the original
  raw name. Ignored under `axes`.

- `drop_empty` is optional, default `false`. When `true`, any emitted
  long-form record whose `value` cell is the empty string `""` is
  not emitted. Under `value_type: number` (see below) the post-format
  string is what is checked — a numeric `0` formats to `"0"` (not
  empty) and is **not** dropped, but an absent measure cell formats
  to `""` and IS dropped under `drop_empty: true`.

- `on_missing` is optional, default `keep_empty`. Governs what
  happens for a measure column listed in `measures` (or matched by
  `measures_match`) that is **absent** on a particular input record:
  - `keep_empty`: emit the long-form record with `value = ""`.
  - `skip`: do not emit a long-form record for that (input record,
    measure) pair. The other measures on the record still emit
    normally.
  - `error`: abort the run with `flowctl: unpivot: missing measure
    column <name> at row <n>`. `<n>` follows the existing input row
    numbering convention (top-level input record number, starting
    from 1, header row not counted for CSV).
  Any other value is a config error
  (`flowctl: config: unpivot: on_missing must be keep_empty, skip,
  or error`).

- `sort` is optional, default `input`. Controls the emission order
  of the per-record long-form rows for a given input record:
  - `input`: emit in the order the measure columns appeared on
    that input record. For CSV this matches the column header
    order. For NDJSON this matches the **first-seen-on-this-record**
    JSON key order — the unpivot stage must observe the per-record
    key order (the existing NDJSON parser preserves key order).
    Measures absent on the record under `on_missing: keep_empty`
    are emitted in the order they appear in the `measures` list
    (or, under `measures_match`, in the order they were first seen
    across the input stream so far).
  - `measure`: emit in the declared `measures` order (under
    `measures`) or in the **first-seen across the input stream**
    order (under `measures_match`). `measures_match` first-seen
    order is fixed once a column has been observed; later records
    observing it again do not re-order.
  Any other value is a config error.

- `value_type` is optional, default `pass`. Controls how the measure
  cell's value is rendered into the `value` column:
  - `pass`: the raw string value is written through unchanged.
    Empty string and absent are still distinguished only by
    `on_missing`.
  - `number`: the value is parsed per the current numeric parsing rules. A non-parseable present value aborts
    with `flowctl: unpivot: non-numeric value in measure <name> at
    row <n>`. An absent value is rendered per `on_missing`. An
    empty-string value (CSV blank cell) is rendered as `""` (no
    parse attempt; no abort) — same as the existing numeric-blank
    convention. A successfully parsed numeric value is rendered
    using the same group/pivot numeric-rendering rules: integer
    values drop `.0`, otherwise Go `%g`.
  - `string`: alias for `pass` — the value is taken verbatim. (The
    distinction is provided so a downstream `group` knows what to
    expect; `unpivot` itself treats `string` and `pass` identically
    on the output cell.)
  Any other value is a config error.

### Semantics — per-record emission

For each input record (in ingest order):

1. Compute the **id tuple**: the values of `id` columns (empty string
   for missing id columns), in declared order.
2. Compute the **measure list for this record**:
   - Under `measures`: the declared list verbatim, in declared order.
     Order under `sort: input` follows the per-record key order;
     order under `sort: measure` follows the declared list order.
   - Under `measures_match`: the columns of THIS record that satisfy
     every supplied selector and are not `id`/`exclude`. Order
     under `sort: input` is the per-record key order; order under
     `sort: measure` is the first-seen-across-input order (a stable
     set updated each record).
3. For each measure in that list:
   - If absent → handle per `on_missing`.
   - If present → render per `value_type`.
   - Construct the long-form record by copying the id columns
     (in declared order) and appending the output fields:
     - Under `variable`: one new field `variable` (with
       prefix/suffix stripped from the raw name) followed by
       `value` (rendered).
     - Under `axes`: one new field per axis (in declared `axes`
       order); each axis cell is the text of its regex capture
       group applied to the raw measure column name. If a capture
       group did not participate in the match for that name (Go RE2
       returns empty string), the axis cell is the empty string.
       Under `on_missing: keep_empty` the measure was absent on the
       record but is still listed because it was registered from an
       earlier record — the axis cells are still computed from the
       (known) raw name; only the `value` cell is empty. Then the
       `value` field is appended after all axis fields.
4. Emit (subject to `drop_empty`).

Records with no measures (after exclusion / matching) emit nothing.

### Semantics — output schema

- The output record schema is:
  - Under `variable`: every `id` column (in declared `id` order),
    then `variable`, then `value`. Total field count is
    `len(id) + 2`.
  - Under `axes`: every `id` column (in declared `id` order), then
    every axis `name` (in declared `axes` order), then `value`.
    Total field count is `len(id) + len(axes) + 1`. The output JSON
    key order (and CSV column header order) is exactly: id columns,
    then axis names, then `value`.
  No measure columns survive on the output record.

  Capture-group counting under `axes` uses Go's
  `regexp.Regexp.NumSubexp()`, which counts only **capturing**
  groups (`(...)`); non-capturing groups (`(?:...)`) and the
  whole-match group `0` are excluded. An axis `group: N` is in
  range iff `1 <= N <= NumSubexp()`. A capture group that did not
  participate in a particular match (e.g. an alternation branch
  not taken) yields the empty string for that axis cell.

  `variable_strip_prefix` and `variable_strip_suffix` MAY be
  supplied alongside `axes`; they are silently ignored (NOT a
  config error).
- `unpivot` is a **streaming stage**, not a barrier. It can emit
  long-form records as soon as each input record is consumed. (This
  contrasts with `pivot` and `group`, which are barriers.)
- Output record order is: in input order across input records, and
  per-input-record according to `sort` (see above).

### Counting for the summary line

- `processed` still counts top-level input records (one count per
  input record, regardless of how many long-form rows it produces).
- `emitted` counts long-form output records actually written
  (after `drop_empty` and any downstream stages).
- `dropped_nonnumeric` and `dropped_missing` are **not touched** by
  `unpivot`. A `unpivot` stage does not drop records into those
  buckets. A non-parseable numeric value under `value_type: number`
  aborts with `flowctl: unpivot: non-numeric value in measure
  <name> at row <n>` and no summary line is printed. An
  `on_missing: error` abort emits no summary line either.

### Interactions

- `unpivot` can appear anywhere a stage can appear. Notable patterns:
  - `pivot` followed by `unpivot` reverses the wide-to-long shape.
  - `unpivot` followed by `group` lets you aggregate across periods
    that were originally laid out as columns.
  - `unpivot` followed by `pivot` lets you re-pivot under a
    different shape.
- A later `project` may keep or drop `variable`/`value`/any `id`.
- The `value` column's downstream **string content** is exactly what
  `unpivot` wrote (after `value_type` formatting). A downstream
  `sort as: number` re-parses it as a number per the usual rules.

### Error prefix summary

- Config-level errors: `flowctl: config: unpivot: ...` (missing or
  empty `id`/`measures`/`value`; both or neither of `variable` and
  `axes`; both or neither of `measures` and `measures_match`; bad
  `on_missing`/`sort`/`value_type`; `exclude` with `measures`;
  duplicate names in `id` or `measures`; collisions among
  `id`/`variable`/`value`/`axes[*].name`; invalid
  `measures_match.regex`; empty selectors; `axes` without
  `measures_match.regex`; empty `axes` list; axis `group` out of
  range or non-positive; unknown key in axis; unknown field).
- Runtime errors: `flowctl: unpivot: ...` (`on_missing: error` on
  absent measure column; `value_type: number` on non-parseable
  present value).

## Compatibility

- Existing pipelines that do NOT use `unpivot` continue to
  produce identical output.
- Build command and CLI invocation are unchanged:

  ```
  go build -o /app/flowctl ./cmd/flowctl
  /app/flowctl run --config <path> [--strict]
  ```

- `go.mod` stays at module path `example.com/flowctl`, no
  third-party dependencies.

## Example

Given `wide.csv`:

```
region,customer,q_Q1,q_Q2,q_Q3
NA,alice,100,200,
NA,bob,50,,
EU,carol,75,25,10
```

and pipeline:

```yaml
input:
  path: wide.csv
  format: csv
stages:
  - type: unpivot
    id: [region, customer]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: quarter
    value: amount
    variable_strip_prefix: q_
    drop_empty: true
    value_type: number
output:
  path: out.jsonl
  format: jsonl
```

Output:

```
{"region":"NA","customer":"alice","quarter":"Q1","amount":"100"}
{"region":"NA","customer":"alice","quarter":"Q2","amount":"200"}
{"region":"NA","customer":"bob","quarter":"Q1","amount":"50"}
{"region":"EU","customer":"carol","quarter":"Q1","amount":"75"}
{"region":"EU","customer":"carol","quarter":"Q2","amount":"25"}
{"region":"EU","customer":"carol","quarter":"Q3","amount":"10"}
```

(`alice/Q3`, `bob/Q2`, `bob/Q3` were dropped under `drop_empty:
true` because their measure cells were empty.)

Summary: `flowctl: processed=3 emitted=6 dropped_nonnumeric=0 dropped_missing=0`.

## Example — multi-axis via `axes`

Given `fx.csv`:

```
region,q_Q1_usd,q_Q1_eur,q_Q2_usd,q_Q2_eur
NA,100,90,200,180
EU,75,70,25,22
```

and pipeline:

```yaml
input:
  path: fx.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^q_(Q[0-9]+)_(usd|eur)$'
    axes:
      - {name: period,   group: 1}
      - {name: currency, group: 2}
    value: amount
    value_type: number
output:
  path: out.jsonl
  format: jsonl
```

Output (CSV column header order for `sort: input` default):

```
{"region":"NA","period":"Q1","currency":"usd","amount":"100"}
{"region":"NA","period":"Q1","currency":"eur","amount":"90"}
{"region":"NA","period":"Q2","currency":"usd","amount":"200"}
{"region":"NA","period":"Q2","currency":"eur","amount":"180"}
{"region":"EU","period":"Q1","currency":"usd","amount":"75"}
{"region":"EU","period":"Q1","currency":"eur","amount":"70"}
{"region":"EU","period":"Q2","currency":"usd","amount":"25"}
{"region":"EU","period":"Q2","currency":"eur","amount":"22"}
```

Each output record has `len(id) + len(axes) + 1 = 4` fields. A
downstream `group by: [region, currency]` can now aggregate across
periods independently for each currency.
