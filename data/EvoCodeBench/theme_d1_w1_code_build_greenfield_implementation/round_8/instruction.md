# jobforge plan text and ancestors

Change `jobforge plan`'s text output and add a new subcommand
`ancestors`.

## Breaking change to `plan --format text`

The current `plan` text output (default format, or `--format text`) is:

```
level 0: <names joined by ", ">
level 1: <names joined by ", ">
...
```

The text output must now use the new format:

```
L0 [<names joined by ", ">]
L1 [<names joined by ", ">]
...
```

Specifically:

- The literal prefix changes from `level <N>: ` to `L<N> [`, with no
  space between `L` and the level number.
- Each line ends with a literal `]` followed by `\n`.
- Job names inside the brackets are still joined by `, ` (comma
  followed by a single space), in level-major byte-wise order.
- Empty levels are not emitted (they weren't before either).
- An empty spec still produces zero output bytes on stdout.

`plan --format json` is **unchanged**.

All other plan-related error handling is unchanged.

## New subcommand: `jobforge ancestors --spec <path> --job <name> [--format text|json]`

Validates the spec (same error contract). Reports the **transitive
ancestors** of the target job `--job <name>` — i.e., the set of jobs
on which the target transitively depends (NOT including the job
itself).

### Definition

Let `A(j)` be the set of jobs `x` such that there is a non-empty path
of dependency edges from `j` back to `x` through `deps`. `A(j)` does
not include `j` itself. For an isolated root, `A(j) = ∅`.

### Output: `--format text` (default)

Emit ancestors in level-major byte-wise order (same walk order as
`list`), one per line, each `\n`-terminated. For a job with no
ancestors, emit exactly zero bytes on stdout (not even a newline).

### Output: `--format json`

Compact JSON array of strings (ancestor names) in level-major byte-
wise order, followed by a single trailing `\n`. For no ancestors:
`[]\n`. No insignificant whitespace.

### Flags and errors

- `--spec` missing → exit `2`, stderr non-empty `error: ...`, stdout
  empty.
- `--job` missing → exit `2`, stderr `error: --job required\n`,
  stdout empty.
- `--job` value not a job in the spec → exit `2`, stderr
  `error: unknown_job: <name>\n`, stdout empty.
- `--format` not in `{text, json}` → exit `2`, stderr
  `error: bad --format\n`, stdout empty.
- `ancestors` does NOT support `--only`. Any other flag or positional
  argument → exit `2`, non-empty stderr, stdout empty.
- Invalid spec → exit `2`, stderr `error: <code>: <message>\n` using
  existing validation codes.

### Output guarantees

- On success with ancestors, stdout ends in exactly one `\n`; nothing
  is written to stderr.
- `ancestors` does not execute any command and does not touch any
  workdir on disk.

## Cross-cutting requirements

- All other subcommands continue to behave as before. Only
  `plan --format text` changes.
- `plan --format json` is unchanged.
- Use only the Go standard library.
