# jobforge

I want to start building a CLI called `jobforge` that runs a set of named
shell-command jobs declared in a single JSON spec file. The skeleton in
`/app` only has a stub; this is where the real behavior lands.

Build the binary with `go build -o /usr/local/bin/jobforge ./cmd/jobforge`
and let it be invoked as `jobforge <subcommand> --spec <path>`.

## Spec file format

The spec is a single JSON object with the field `jobs`, a list of job objects.
Each job object has these fields:

- `name` (string, required): unique identifier, non-empty, matching
  `^[A-Za-z_][A-Za-z0-9_-]*$`.
- `command` (string, required): a command line, executed via `bash -c`.
- `deps` (array of strings, optional, default `[]`): names of jobs that must
  finish successfully before this one may start.
- `workdir` (string, optional, default `/app`): working directory for the
  command.
- `env` (object mapping string to string, optional, default `{}`): extra
  environment variables that override any inherited ones with the same key.

Top-level unknown fields and unknown fields inside a job object must cause
the spec to be rejected. Duplicate job names must be rejected.

## Subcommands

Exactly two subcommands must exist:

### `jobforge plan --spec <path> [--format json|text]`

Validates the spec and prints an execution plan. The plan groups jobs into
*levels* using Kahn-style layering: level 0 contains every job with no
dependencies; level k (k > 0) contains every job whose dependencies all
belong to levels 0..k-1 and that is not itself already placed earlier.
Within a level, names must be sorted lexicographically (byte-wise, i.e.
strict byte comparison — uppercase ASCII letters sort before lowercase,
e.g. `Apple` < `Zebra` < `apple`). Do **not** apply a locale or
case-insensitive collation.

- `--format text` (default): print one line per level, in the form
  `level N: a, b, c` (names comma-space separated), each line ending with
  a single `\n`. Nothing else is printed to stdout. For an empty spec,
  print nothing (zero bytes) on stdout.
- `--format json`: print a single line `{"levels":[["a"],["b","c"],...]}`
  followed by one `\n`. For an empty spec, print `{"levels":[]}\n`.

If the spec is invalid (see "Validation errors"), `plan` exits with status
2, writes nothing to stdout, and writes a single line
`error: <code>: <message>\n` to stderr. Otherwise it exits 0.

### `jobforge run --spec <path> [--on-failure stop|continue] [--results <path>]`

Validates the spec, computes the same level layering as `plan`, then
executes the jobs. Jobs are executed one at a time, in level order and
lexicographic order within a level (so the total order is deterministic
given the spec). For each job:

- Build the command environment as the current process environment plus the
  per-job `env` entries (per-job entries overwrite inherited ones).
  Additionally set `JOBFORGE_JOB_NAME` to the job's name and
  `JOBFORGE_JOB_WORKDIR` to the resolved workdir.
- Run `bash -c <command>` in the specified workdir. Capture stdout and
  stderr independently (no merging). Wait for it to finish and record the
  exit code.
- A job is **successful** (`status = "ok"`) iff it exited with status 0.
- A job is **failed** (`status = "failed"`) iff it ran and exited non-zero.
- A job is **skipped** (`status = "skipped"`) iff at least one of its
  transitive dependencies has status `"failed"` or `"skipped"`, **or** a
  prior failure under `--on-failure stop` has short-circuited execution.
  Skipped jobs do not run.

`--on-failure stop` (default): the first time a job fails, every remaining
not-yet-run job is marked skipped.
`--on-failure continue`: keep going; only jobs that transitively depend on
a failed job are skipped, independent jobs still run.

The `run` command's own exit status is:

- `0` iff every job has status `"ok"` (including the empty-spec case).
- `1` if the spec is valid but at least one job is `"failed"` or `"skipped"`.
- `2` if the spec is invalid (same conditions and stderr format as `plan`).

When `--results <path>` is given, on exit (including the failure case) write
a JSON file to that path with the schema below, indented with two spaces and
ending with a single `\n`. If `--results` is omitted, no file is written.

```
{
  "on_failure": "stop" | "continue",
  "jobs": [
    {
      "name": "<name>",
      "status": "ok" | "failed" | "skipped",
      "exit_code": <int>,
      "stdout": "<captured stdout, verbatim as UTF-8>",
      "stderr": "<captured stderr, verbatim as UTF-8>"
    },
    ...
  ]
}
```

- `exit_code` for `ok` or normally-exited `failed` jobs is the real process
  exit code (0..255). For a job killed by a signal with number N,
  `exit_code` is `128 + N` (so SIGTERM → 143, SIGKILL → 137) and `status`
  is `"failed"`. For `skipped`, `exit_code` is `-1`.
- The `jobs` array lists every declared job exactly once, in the same
  deterministic order that `run` would have walked them (level order, then
  lexicographic within a level). Skipped jobs appear at the position they
  would have been visited.
- `stdout` / `stderr` for a skipped job are the empty string `""`.
- **Byte-level format of the results file.** Per-object key order must be
  exactly `on_failure`, `jobs` at the top level and `name`, `status`,
  `exit_code`, `stdout`, `stderr` per job. Indentation is two spaces and
  the file ends with exactly one trailing `\n`. The file is UTF-8 with no
  BOM. Captured stdout/stderr are written **verbatim modulo the minimum
  JSON escaping required by RFC 8259**: only `"`, `\`, and the C0 control
  bytes `0x00`..`0x1F` are escaped. The escape forms are exactly `\"`,
  `\\`, `\b`, `\t`, `\n`, `\f`, `\r` for the named controls, and
  `\u00XX` (lowercase hex) for any other byte in `0x00..0x1F`. No other
  characters are escaped. In particular: a job whose command is `echo x`
  yields `"x\n"`, not `"x"`; a command that prints no newline yields a
  string with no trailing newline; non-ASCII characters from job output
  are emitted as their raw UTF-8 bytes in the JSON string (e.g. the emoji
  `😀` must appear as the literal four UTF-8 bytes, **not** as
  `\ud83d\ude00`); HTML-like characters `<`, `>`, `&` and the forward
  slash `/` must appear as themselves (no `\u003c`/`\u003e`/`\u0026`/`\/`
  escaping); bytes `0x7F` (DEL) and the `0x80..0xFF` range appear
  unescaped (the latter as part of valid UTF-8 sequences). If captured
  bytes are not valid UTF-8, invalid bytes are replaced with the Unicode
  replacement character U+FFFD (encoded as its three-byte UTF-8) before
  JSON escaping.

## Validation errors

Every validation problem maps to one of the codes below. When multiple
problems exist in a spec, the **row number** in this table is the *global*
precedence: a row-4 problem is always reported before a row-7 problem even
if the row-7 problem belongs to an earlier job in file order. Within a
single row that iterates over jobs, use file order to pick the first
offending job.

| #  | code             | message format                                                  |
|----|------------------|-----------------------------------------------------------------|
| 1  | spec_not_found   | `cannot read spec: <path>`                                      |
| 2  | spec_parse       | `<free-form non-empty detail>`                                  |
| 3  | unknown_field    | `unknown field: <field-path>` e.g. `unknown field: jobs[0].foo` |
| 4  | invalid_name     | `invalid name: <raw value or '<missing>'>`                      |
| 5  | duplicate_name   | `duplicate name: <name>`                                        |
| 6  | invalid_command  | `invalid command for <name>`                                    |
| 7  | invalid_env_key  | `invalid env key in <name>: <key>`                              |
| 8  | unknown_dep      | `unknown dep in <name>: <dep>`                                  |
| 9  | duplicate_dep    | `duplicate dep in <name>: <dep>`                                |
| 10 | self_dep         | `self dep: <name>`                                              |
| 11 | cycle            | `a -> b -> ... -> a`                                            |

For the `cycle` code the message is the cycle path itself (no extra prefix),
starting from the lexicographically smallest job name that participates in
**any** cycle in the graph (when multiple disjoint strongly-connected
components with |SCC|>1 exist, the globally lex-smallest participating
name across all of them is chosen — not the first-discovered one), listing
one concrete cycle following dependency edges. At each step, among the
out-edges whose target is in the same cyclic SCC as the starting node and
is not already on the current walk (except the starting node itself, which
closes the cycle), pick the target with the lex-smallest name; if that
choice cannot be extended to a cycle back to the start, backtrack to the
next-smallest option (depth-first search with tie-breaking by name). The
walk is guaranteed to terminate at the starting name. So a cycle over `{a,b,c}` where each node
depends on the next yields `error: cycle: a -> c -> b -> a` (or whichever
concrete cycle the deterministic walk produces). For a graph containing
two disjoint cycles `{m,n}` and `{a,b}`, the reported cycle starts at `a`,
not `m`.

- `spec_parse` includes any structural mismatch: top level not an object,
  `jobs` missing or wrong type, a job entry not an object, any field of the
  wrong JSON type, `deps` / `env` / `workdir` wrong shape.
- `unknown_field` only applies when the JSON is structurally well-formed
  and every required field has the right type but an *extra* field appears.
- `invalid_env_key`: every key in a job's `env` object must match
  `^[A-Za-z_][A-Za-z0-9_]*$`. The first offending key (iterating env keys
  in sorted byte order, jobs in file order) is reported.
- `duplicate_dep`: within a single job's `deps` array, the same dep name
  must not appear more than once. The reported dep is the first repeated
  entry (the *second* occurrence) using file order within that job's deps.
  This check runs strictly after `unknown_dep` for the same job, so if a
  repeated dep is also unknown, `unknown_dep` wins.

## Other behavior

- On success `jobforge` is quiet: only the documented stdout of each
  subcommand appears. `run` itself writes nothing to stdout/stderr; job
  output goes only to the results JSON.
- The `jobs` array in the spec is read in file order.
- Use only the Go standard library. No third-party modules.
