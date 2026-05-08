# jobforge impact

Add a new subcommand `impact` that reports the transitive **descendants**
of a given job — i.e., the set of jobs that transitively depend on the
target through `deps`.

All existing behavior is unchanged.

## New subcommand: `jobforge impact --spec <path> --job <name> [--format text|json]`

Validates the spec (same error contract as the other subcommands).
Reports the **transitive descendants** of the target job `--job <name>`
— i.e., the set of jobs `y` for which there is a non-empty path of
dependency edges from `y` back to the target through `deps`. The
target itself is NOT included.

### Definition

Let `D(j)` be the set of jobs `y` such that there is a non-empty path
of dependency edges from `y` back to `j` through `deps`. Equivalently,
`D(j)` is the set of jobs whose transitive ancestors include `j`.
`D(j)` does not include `j` itself. For an isolated sink, `D(j) = ∅`.

### Output: `--format text` (default)

Emit descendants in level-major byte-wise order (same walk order as
`list` and `ancestors`), one per line, each `\n`-terminated. For a
job with no descendants, emit exactly zero bytes on stdout (not even
a newline).

### Output: `--format json`

Compact JSON array of strings (descendant names) in level-major
byte-wise order, followed by a single trailing `\n`. For no
descendants: `[]\n`. No insignificant whitespace.

### Flags and errors

- `--spec` missing → exit `2`, stderr non-empty `error: ...`, stdout
  empty.
- `--job` missing → exit `2`, stderr `error: --job required\n`,
  stdout empty.
- `--job` value not a job in the spec → exit `2`, stderr
  `error: unknown_job: <name>\n`, stdout empty.
- `--format` not in `{text, json}` → exit `2`, stderr
  `error: bad --format\n`, stdout empty.
- `impact` does NOT support `--only`. Any other flag or positional
  argument → exit `2`, non-empty stderr, stdout empty.
- Invalid spec → exit `2`, stderr `error: <code>: <message>\n` using
  existing validation codes.

### Output guarantees

- On success with descendants, stdout ends in exactly one `\n`;
  nothing is written to stderr.
- `impact` does not execute any command and does not touch any
  workdir on disk.

## Cross-cutting requirements

- All existing subcommands continue to behave as before. `plan --format
  text` still uses the `L<N> [...]` format.
- Use only the Go standard library.
