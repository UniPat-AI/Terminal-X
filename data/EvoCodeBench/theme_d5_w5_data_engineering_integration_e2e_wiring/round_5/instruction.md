# Add a `rank` stage for per-group ordered row-numbering

Add a `rank` stage for ordered row-numbering within each group. All
existing behavior remains unchanged.

## New stage: `rank`

```yaml
- type: rank
  partition_by: [region, customer]   # optional; defaults to []
  order_by:                          # required, non-empty
    - column: amount
      as: number
      order: desc
      null_position: last            # required per key (first|last)
    - column: order_id
      as: string
      order: asc
      null_position: last            # required per key
  method: dense                      # optional; see below
  into: rnk                          # required
  start: 1                           # optional; default 1 (not accepted for method: percent)
  skip_nulls: false                  # optional; default false
  emit_peers: peers                  # optional; write peer-count column
  reset_on: category                 # optional; restart rank on value change
  bounds:                            # optional; abort on out-of-range rank
    min: 1
    max: 100
```

### Shape

- `partition_by` is optional: an ordered list of column names (may be
  empty, in which case all records form one partition). Records that
  agree on the string values of all `partition_by` columns form one
  partition. Comparison rules follow the existing `dedup.by` behavior
  (plain string equality; empty-string value does NOT suppress
  grouping; a missing `partition_by` column on a record that
  **participates in ranking** is a hard error: stderr line starting
  with `flowctl: rank: `, abort). "Per-row absence" has the same
  NDJSON-vs-CSV meaning as in the existing per-row absence convention.
- `order_by` is required: a non-empty ordered list of sort keys.
  Each entry has `column` (string, required), `as` (`string` or
  `number`, required — no default), `order` (`asc` or `desc`,
  required — no default), and `null_position` (`first` or `last`,
  **required** — no default; any missing or other value is a
  config error `flowctl: config: rank: null_position must be first
  or last`). `null_position` overrides the existing sentinel
  placement rule for THIS stage only (the normal `sort` stage is
  unchanged): a record whose value for this key is
  "sentinel"-equivalent (missing/empty for `as: number`; empty
  string for `as: string`) is placed **first** in the sorted
  partition (ahead of every non-sentinel record) when
  `null_position: first`, and **last** (behind every non-sentinel
  record) when `null_position: last`, regardless of `order` on
  that key. Among sentinel-equivalent records, relative order on
  that key is broken by subsequent keys in `order_by` and finally
  by ingest order. Non-sentinel records continue to compare by
  `order`. Non-parseable present numeric value is a hard error
  (`flowctl: rank: `). An empty `order_by` list is a config error
  (`flowctl: config: rank: ...`).
- `method` is optional, default `dense`. Must be one of:
  - `dense`: within each partition, records tied on the full
    `order_by` tuple receive the same rank; the next distinct tuple
    gets the next integer (no gaps). Classic SQL `DENSE_RANK()`.
  - `rank`: records tied on the full `order_by` tuple share a rank;
    the next distinct tuple skips the count of ties. Classic SQL
    `RANK()` (gaps).
  - `row`: every record gets a distinct consecutive integer within
    its partition. Tied records are broken by original ingest order.
    Classic SQL `ROW_NUMBER()`.
  - `percent`: within each partition, produces a **percent rank** —
    the relative position of each record as a fixed-precision
    decimal string. Computed in two steps: first compute the
    `rank`-style integer rank `r_i` for each participating record
    (same semantics as `method: rank`, always starting at 1
    regardless of `start`). Then write
    `p_i = (r_i - 1) / max(1, n_part - 1)` where `n_part` is the
    number of participating records in that partition. Format
    `p_i` as a **decimal string with exactly 6 digits after the
    decimal point**, using half-to-even (banker's) rounding,
    written with a single leading `0` for values in `[0, 1)`, no
    exponent, no leading `+`, and no trailing-zero trimming (e.g.
    `0` → `"0.000000"`, `1` → `"1.000000"`, `1/3` → `"0.333333"`,
    `5/12` → `"0.416667"`). A partition with exactly one
    participating record produces `"0.000000"` for that record.
    When `method: percent` is used the `start` option is a config
    error (`flowctl: config: rank: percent does not accept start`).
  Any other value is a config error (`flowctl: config: rank: ...`).
- `into` is required: a non-empty string naming the **new column**
  the rank integer will be written into. The name must NOT already
  exist on any input record that participates in ranking (presence
  on such a record is a hard error: stderr line starting with
  `flowctl: rank: `, abort, even if the agent would otherwise have
  ranked the record). "Already exist" means the key is present on
  the input record, irrespective of its value (even if empty
  string). For records that do not participate in ranking (see
  `skip_nulls` below), the column is NOT written; the record passes
  through unchanged.
- `start` is optional: an integer, default 1. The rank of the first
  distinct `order_by` tuple per partition is `start`. Must be a
  non-negative integer literal (no leading `+`, no decimals, no
  exponent). Any other shape is a config error (`flowctl: config:
  rank: ...`).
- `skip_nulls` is optional, default `false`. When `true`, records
  whose **full** `order_by` tuple is "all-sentinel" (every
  `order_by` key is numeric-sentinel OR is a string-typed key whose
  value is the empty string) do NOT participate in ranking:
  - They are emitted unchanged at their original ingest positions.
  - They do NOT contribute to the tie count for `rank` method.
  - They do NOT advance the counter for `dense`/`row` methods.
  - They do NOT participate in the `into`-column-already-present
    check and do NOT receive the `into` column in output.
  - They are NOT considered for the missing-`partition_by` hard
    error (a non-participating record may lack partition columns
    without aborting).
  When `false` (default), every record participates and sentinel
  rows are ranked according to normal sentinel/order semantics
  (placement controlled by `null_position` per key).
- `reset_on` is optional: a non-empty string naming a column.
  When set, the rank counter within a partition is **reset** every
  time the value of that column changes from one record to the
  next in **sorted order** (not ingest order). Concretely: within
  each partition's sorted list of participating records, split
  the list into **runs** of consecutive records sharing the same
  `reset_on` value; each run is ranked independently starting
  from `start`, using the selected `method`, as if the run were
  its own partition for the purposes of counter state. Peer
  counts under `emit_peers` are computed within the enclosing
  partition, not within the run. Records that lack the `reset_on`
  column are treated as having an empty-string value for grouping
  purposes (i.e. contiguous absentees form one run together).
  `reset_on` is a config error when `method: percent` is in use
  (`flowctl: config: rank: reset_on not allowed with percent`),
  when the column equals `into`, or when the column equals
  `emit_peers`. An empty string for `reset_on` is a config error.
- `bounds` is optional: a mapping with keys `min` (non-negative
  integer, required when `bounds` is present) and `max`
  (non-negative integer, required when `bounds` is present; must
  be `>= min`). Any rank-integer value computed under `method` in
  {`dense`, `rank`, `row`} that falls outside `[min, max]` is a
  hard error (`flowctl: rank: rank X out of bounds [min, max]`).
  `bounds` is a config error with `method: percent` (`flowctl:
  config: rank: bounds not allowed with percent`). Both keys must
  be supplied; missing `min` or `max` is a config error.
- `emit_peers` is optional; when present it must be a non-empty
  string naming a **second new column** to append to each
  participating record. The value written is the **peer count** for
  that record within its partition, formatted as a decimal string
  with no padding (e.g. `"1"`, `"3"`). Peer count is defined as the
  number of records in the partition (excluding records excluded
  by `skip_nulls: true`) whose **full `order_by` tuple** equals
  this record's tuple — so a record tied with two others has peer
  count `3`; a uniquely-valued record has peer count `1`. Under
  `method: row`, every participating record is its own peer group
  (peer count is always `1`), since `row` ignores ties. The same
  presence rules as `into` apply: `emit_peers` must NOT already be
  a key on any participating input record (hard error `flowctl:
  rank: ...`); it may coincide with `into` only if explicitly the
  same name (this latter case is a config error `flowctl: config:
  rank: emit_peers must differ from into`). `emit_peers` is NOT
  written for non-participating records (same as `into`). An empty
  string for `emit_peers` is a config error.

### Semantics — ordering and ranking

Within each partition:

1. Take the list of participating records (all records in the
   partition if `skip_nulls: false`; only records whose `order_by`
   tuple is not all-sentinel if `skip_nulls: true`).
2. Perform a **stable** sort using `order_by`: the same total-order
   semantics as the current `sort.keys` behavior. Ties on
   the full `order_by` tuple preserve original ingest order.
3. Assign ranks per `method`:
   - `dense`: walk the sorted list; the first record gets `start`;
     each subsequent record whose `order_by` tuple equals the
     previous keeps the same rank; each record whose tuple differs
     from the previous gets `previous_rank + 1`.
   - `rank`: first record gets `start`; ties keep the same rank;
     when the tuple changes, the new rank is `start + (number of
     records seen so far including the current one) - 1`. Concretely:
     if three records tie at rank r, the next distinct tuple gets
     rank `r + 3`.
   - `row`: every participating record in the sorted list gets the
     next integer — `start`, `start+1`, `start+2`, …, with ties
     broken by ingest order (i.e. `row` ignores ties entirely).
4. Write the computed integer into the `into` column of each
   participating record (as a **decimal string**, e.g. `"1"`, `"2"`,
   `"10"`). Do not emit `-0`, leading zeros, `+`, or whitespace.
5. Leave non-participating records unchanged.

### Semantics — output order

- The output preserves **original input ingest order**, not sort
  order. The rank integer is computed using the sort from step 2
  above, but the records are emitted in the same position they
  appeared in the input stream.
- Non-participating records (under `skip_nulls: true`) are emitted
  at their original positions, unchanged, interleaved with the
  ranked records.

### Column placement

- The `into` column is **appended to the end** of each participating
  record's column list, maintaining the original relative order of
  all pre-existing columns. For NDJSON output this simply means the
  new key is written after all pre-existing keys.
- For a participating record that has fewer pre-existing columns
  than its partition peers, the `into` column is still appended to
  that record's own column list; no padding is inserted.

### Counting for the summary line

- `processed` still counts top-level input records.
- `emitted` is the count of records actually written to output
  (ranked + non-participating pass-through records).
- `dropped_nonnumeric` and `dropped_missing` are **not touched** by
  `rank`. A `rank` stage does not drop records for any reason —
  non-parseable numeric values under an `as: number` key abort with
  `flowctl: rank: `; sentinels are handled via `skip_nulls` rather
  than dropping.

### Interactions

- `rank` can appear anywhere a stage can appear (before or after
  `filter`, `project`, `sort`, `limit`, `group`, `join`, `dedup`, or
  another `rank`).
- If a later `project` drops the column named by `into`, the rank
  computation has still happened — projection applies after
  ranking.
- If a later `sort` sorts by the `into` column, the sort key is the
  string value of that column ("10" < "2" as strings unless `as:
  number` is used; numeric-typed sort over the rank column behaves
  per the current numeric parsing rules).
- Two `rank` stages in the same pipeline must use distinct `into`
  column names unless an intermediate `project` drops the first
  one. The "into column must not already exist on input" rule is
  checked against the record as it enters the `rank` stage, so a
  second `rank` after a `project drop` is legal.

### Error prefix summary

- Config-level errors: `flowctl: config: rank: ...` (invalid
  `method`, missing `order_by`, empty `order_by`, missing `into`,
  empty `into`, bad `start`, bad `skip_nulls`, missing or
  non-`first|last` `null_position` on any order_by key, `start`
  supplied with `method: percent`, empty `emit_peers`, `emit_peers
  == into`, empty `reset_on`, `reset_on == into`, `reset_on ==
  emit_peers`, `reset_on` with `method: percent`, `bounds` with
  `method: percent`, `bounds` missing `min` or `max`, `bounds.max
  < bounds.min`, unknown field).
- Runtime errors: `flowctl: rank: ...` (missing `partition_by`
  column on a participating record, non-parseable numeric
  `order_by` value on a participating record, `into` or
  `emit_peers` column already present on a participating record,
  rank value outside `bounds`).

## Compatibility

- Existing pipelines that do NOT use `rank` continue to
  produce the same output.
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
region,customer,amount,order_id
NA,alice,100,A1
NA,bob,250,A2
NA,alice,250,A3
EU,carol,50,B1
EU,dave,,B2
EU,dave,75,B3
```

and pipeline:

```yaml
input:
  path: sales.csv
  format: csv
stages:
  - type: rank
    partition_by: [region]
    order_by:
      - column: amount
        as: number
        order: desc
        null_position: last
      - column: order_id
        as: string
        order: asc
        null_position: last
    method: dense
    into: rnk
output:
  path: out.jsonl
  format: jsonl
```

Walk-through:
- NA partition, sorted by amount desc then order_id asc:
  - (250, A2) → dense rank 1
  - (250, A3) → tied with previous on full tuple? No — `order_id`
    differs. So dense rank 2.
  - (100, A1) → rank 3.
- EU partition, sorted by amount desc then order_id asc:
  - (75, B3) → rank 1 (75 is finite; 50 is also finite; sentinel for
    empty B2 is below both finites under desc, so sentinel sorts last).
  - (50, B1) → rank 2.
  - (sentinel, B2) → rank 3.

Emitted in **input order** with `rnk` appended:

```
{"region":"NA","customer":"alice","amount":"100","order_id":"A1","rnk":"3"}
{"region":"NA","customer":"bob","amount":"250","order_id":"A2","rnk":"1"}
{"region":"NA","customer":"alice","amount":"250","order_id":"A3","rnk":"2"}
{"region":"EU","customer":"carol","amount":"50","order_id":"B1","rnk":"2"}
{"region":"EU","customer":"dave","amount":"","order_id":"B2","rnk":"3"}
{"region":"EU","customer":"dave","amount":"75","order_id":"B3","rnk":"1"}
```

Summary: `flowctl: processed=6 emitted=6 dropped_nonnumeric=0 dropped_missing=0`.
