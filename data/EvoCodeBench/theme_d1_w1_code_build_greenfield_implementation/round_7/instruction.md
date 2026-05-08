# jobforge critical path

Add a new subcommand `critical` that reports the critical path (longest
dependency chain by job count) of the DAG.

All existing behavior is unchanged.

## New subcommand: `jobforge critical --spec <path> [--format text|json]`

Validates the spec (same error contract as existing subcommands). On
success, computes the critical path and emits it.

### Definition of the critical path

Each job has unit weight `1`. For any job `j`, define
`length(j) = 1 + max(length(d) for d in deps(j))`, with `length(j) = 1`
when `deps(j)` is empty. The critical path is the longest
root-to-sink chain measured by the number of jobs on it, chosen with
the following deterministic tie-breaks:

1. **Sink selection**: among all jobs with the maximum `length`, pick
   the one whose name comes **first in byte order**. Call this the
   critical sink.
2. **Backtracking**: starting from the critical sink, walk backwards
   one step at a time. At each step, from the current job's deps,
   pick the dep with the **largest `length`**; if ties, the dep whose
   name comes **first in byte order** (note: byte-order, not
   spec-declared order). Stop when the current job has no deps.
3. **Reporting order**: emit the path from root to sink (the first
   emitted name is the root, the last is the sink).

The `length` of the critical path is the number of jobs on it.

### Output: `--format text` (default)

```
length=<L>
<root_name>
<next_name>
...
<sink_name>
```

- Always emit the `length=<L>` line, even for an empty spec
  (`length=0\n`).
- Do not emit any job-name lines for an empty spec.
- Each line ends with `\n`; no blank lines, no trailing whitespace.

### Output: `--format json`

Compact JSON with exact top-level key order `{"length":<L>,"path":[...]}`
followed by a single trailing `\n`. The `path` array contains the
job names as JSON strings in root-to-sink order. For an empty spec:
`{"length":0,"path":[]}\n`. No insignificant whitespace.

### Flags and errors

- `--spec` missing → exit `2`, non-empty `error: ...` on stderr,
  empty stdout.
- `--format` not in `{text, json}` → exit `2`, stderr-only
  `error: bad --format\n`, empty stdout.
- `critical` does NOT support `--only`. Passing `--only` is rejected
  as an unknown flag.
- Any other flag or positional argument → exit `2`, non-empty
  stderr, empty stdout.
- Invalid spec → exit `2`, stderr-only `error: <code>: <message>\n`
  using existing validation codes.

### Output guarantees

- On success, stdout always ends with exactly one `\n` and nothing is
  written to stderr.
- text: the `length=` line is always present; job names follow one
  per line in root-to-sink order.
- json: exactly one compact-JSON line followed by one `\n`; key order
  is strict.
- `critical` does not execute any command and does not touch any
  workdir on disk.

## Cross-cutting requirements

- `critical` uses the same validation path as the other subcommands.
- All existing subcommands continue to behave as before.
- Use only the Go standard library.
