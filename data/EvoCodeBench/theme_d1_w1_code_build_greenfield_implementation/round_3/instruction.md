# jobforge graph output

Add a new read-only subcommand, `graph`, that emits the DAG in two
textual graph formats (DOT and Mermaid). The binary is still built with
`go build -o /usr/local/bin/jobforge ./cmd/jobforge` and invoked as
`jobforge <subcommand> --spec <path>`.

All existing behavior — including `plan`, `run`, `validate`,
`list` (with `--only`), the 11-row validation precedence table, byte-level
results file format, globally lex-smallest multi-SCC cycle path,
case-sensitive byte-wise within-level ordering, and the `spec_path`+
`count` JSON wrapper from `list --format json` — must continue unchanged. No
existing error code is renamed, removed, or renumbered.

## New subcommand: `jobforge graph --spec <path> [--format dot|mermaid]`

Validates the spec (same error contract as `plan`/`list`: exit `2`,
stderr-only error, empty stdout on failure) and emits a representation
of the DAG. The default `--format` is `dot`.

`graph` does not execute any job's command and does not touch any
working directory on disk.

### Job walk order

In both formats, **nodes** are emitted in the same deterministic walk
order as `list`: level-major, then byte-wise lexicographic within a
level (case-sensitive, matching the existing walk order). **Edges** for a given node
are emitted in the job's spec-declared `deps` order (same as `list`'s
`deps` column), grouped by the destination (dependent) node in the same
walk order. In other words: iterate jobs in walk order, and for each
job `j` emit one edge per entry in `j.deps`, in `j.deps` spec-declared
order, where each edge points from the dependency to `j`.

### `--format dot` (default)

Exactly one line per token, with `\n` line endings. The full output is:

```
	digraph jobforge {
	<TAB>rankdir=LR;
	<TAB>"<name>" [level="<N>",workdir="<workdir>"];
	<TAB>...
	<TAB>"<dep>" -> "<name>";
	<TAB>...
}
```

where `<TAB>` is a literal tab (`0x09`, one per indented line) and:

- Line 1 is the literal `digraph jobforge {`.
- Line 2 is `\trankdir=LR;`.
- Then one `\t"<name>" [level="<N>",workdir="<workdir>"];` line per
  job, in walk order. The attributes appear in exactly this order:
  `level` first, then `workdir`, separated by a single comma (no
  spaces). `<N>` is the job's level number (integer, as in
  `plan`/`list`). `<workdir>` is the resolved workdir (the default
  `/app` applied if the spec omitted it), placed inside double quotes
  with the same DOT-string quoting rules as `<name>` (`"` → `\"`,
  `\` → `\\`, all other bytes verbatim).
- Then one `\t"<dep>" -> "<name>";` line per edge. Edges are grouped by
  the dependent node (`<name>`) in walk order; within a given dependent
  node, edges appear in `deps` spec-declared order.
- Final line is the literal `}`.
- The file ends with exactly one trailing `\n` after `}` (so the output
  byte count is `len(body) + 1` where `body` ends with `}`).

**Quoting inside DOT double-quoted IDs.** Each `<name>` and `<dep>` is
written between double quotes. Inside the quotes:

- `"` is escaped as `\"`.
- `\` is escaped as `\\`.
- All other bytes (including `<`, `>`, `&`, spaces, and non-ASCII UTF-8)
  are written verbatim. No other escaping is applied. Names are
  validated as `[A-Za-z_][A-Za-z0-9_-]*`, so in practice only
  `\"` and `\\` are needed for valid specs, but the implementation must
  not corrupt arbitrary bytes.

### `--format mermaid`

Exactly one line per token, with `\n` line endings. After the `graph LR`
header, the first body line is a `%%` comment listing the total node
count and edge count in the filtered output (this helps downstream
tooling validate the rendered graph):

```
graph LR
<TAB>%% nodes=<N> edges=<E>
<TAB><name_id>["<name>"]
<TAB>...
<TAB><dep_id> --> <name_id>
<TAB>...
```

The `<N>` and `<E>` values are plain integers (no leading zeros, no
grouping). The `%% nodes=... edges=...` line is ALWAYS emitted, even
for an empty spec (in which case it is `\t%% nodes=0 edges=0`).

where `<TAB>` is a literal tab and:

- Line 1 is the literal `graph LR`.
- Then one `\t<name_id>["<name>"]` line per job, in walk order.
- Then one `\t<dep_id> --> <name_id>` line per edge, grouped and ordered
  identically to the DOT edge rules above.
- The file ends with exactly one trailing `\n` after the last edge
  (or after the last node, if the spec has no edges). For an empty
  spec (`{"jobs":[]}`), the full output is exactly:

  ```
  graph LR
  <TAB>%% nodes=0 edges=0
  ```

  (two lines, each ending with `\n`).

**Node ids.** Mermaid does not allow arbitrary characters in node ids.
The `<name_id>` for a job is computed from the job's name by replacing
each byte that is **not** in `[A-Za-z0-9_]` with `_` (underscore).
Because names are validated against `[A-Za-z_][A-Za-z0-9_-]*`, this
maps only `-` to `_`; all other bytes are preserved. The **label**
inside `["..."]` is the original name, with the following escapes:

- `"` is escaped as `#quot;` (Mermaid's HTML-entity-style escape).
- All other bytes are written verbatim. In particular, `<`, `>`, `&`,
  and non-ASCII UTF-8 are NOT escaped.

Two distinct job names may collide to the same `<name_id>` only if they
differ in a position where one has `-` and the other has `_`. That is
legal spec content; in that case the ids collide in the mermaid
output — this is acceptable and the implementation must not error on
it. This fixes the mapping rule for all valid names.

### DOT for an empty spec

For `{"jobs":[]}`, `graph --format dot` emits exactly:

```
digraph jobforge {
<TAB>rankdir=LR;
}
```

with a trailing `\n` after `}` (3 lines total).

### The `--only` filter

`graph` also accepts an optional `--only <names>` flag with the same
semantics as `list --only`: comma-separated names, transitive-dep
closure, preserved full-spec `level` numbering, `unknown_dep` on an
undeclared name, silent dedup on duplicates, validation errors still
win. The set of edges emitted is the set of edges `(d -> j)` where
both `d` and `j` are in the filtered set (no dangling edges).

### Error handling

- `--spec` missing: exit `2`, non-empty `error: ...` line on stderr,
  empty stdout.
- Any `--format` value other than `dot` or `mermaid`: exit `2`,
  stderr-only `error: bad --format\n`, empty stdout.
- Any other flag (e.g. `--results`, `--on-failure`, bare positional
  arguments): exit `2`, non-empty `error: ...` on stderr, empty stdout.
- On an invalid spec: exit `2`, stderr-only `error: <code>: <message>\n`.
  Codes and messages are identical to the existing validation contract.

## Cross-cutting requirements

- `graph` must use the **same** validation path as `plan`, `run`,
  `validate`, and `list`.
- `graph` writes only the documented output on success. Nothing is
  written to stderr on success.
- All existing subcommands (`plan`, `run`, `validate`, `list`) must
  continue to behave identically to their established specs —
  no stdout/stderr changes, no new behavior, no new flags.
- Use only the Go standard library.
