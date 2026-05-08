# jobforge validate and list

Add two new read-only subcommands: `validate` and `list`. Execution
semantics for the existing `plan` and `run` commands are unchanged. The
binary is still built with
`go build -o /usr/local/bin/jobforge ./cmd/jobforge` and invoked as
`jobforge <subcommand> --spec <path>`.

Existing behavior — including the validation precedence table, byte-level
results file format, globally-lex-smallest multi-SCC cycle path, and
case-sensitive byte-wise within-level ordering — must continue unchanged.
No existing error code is renamed, removed, or renumbered.

## New subcommand: `jobforge validate --spec <path>`

Runs the exact same validation pipeline as `plan` and `run` but prints
nothing on success.

- On a valid spec: exit status `0`. **Nothing** is written to stdout or
  stderr (zero bytes on each).
- On an invalid spec: exit status `2`. Nothing on stdout; a single line
  `error: <code>: <message>\n` on stderr. The code, message format, and
  precedence are identical to the existing validation contract.
- `validate` takes no flags other than `--spec`. Passing any other flag
  (including `--format`, `--on-failure`, `--results`, bare positional
  arguments) must exit `2` with a non-empty stderr line starting with
  `error: ` and write nothing to stdout.

## New subcommand: `jobforge list --spec <path> [--format json|text]`

Validates the spec (same error contract as `plan`: exit `2`, stderr-only
error, empty stdout on failure) and then lists all jobs in the same
deterministic order that `run` would walk them — level order first, then
byte-wise lexicographic within a level (case-sensitive, matching the
existing `plan`/`run` ordering).

### `--format text` (default)

One line per job, each ending with a single `\n`. For each job the line is
exactly:

```
<name>\tlevel=<N>\tworkdir=<workdir>\tdeps=<deps>\tenv=<env>
```

where `\t` is a literal tab (`0x09`) and:

- `<N>` is the job's level number (integer, starting at 0). This is the
  same level that `plan` would assign to this job.
- `<workdir>` is the resolved workdir (with the existing default `/app`
  applied if the spec omitted it).
- `<deps>` is the job's `deps` array joined by `,` (comma, no spaces), in
  **spec-declared order** (i.e., the order they appear in the JSON array —
  not sorted). If `deps` is empty or absent, the literal string is
  `deps=` with nothing after the `=`.
- `<env>` is the job's `env` entries rendered as `k=v` pairs joined by `,`
  (comma, no spaces), with the keys in **byte-sorted order**. Both keys
  and values are written **verbatim** — no escaping of any kind, even if
  a value contains a space, comma, `=`, tab, or any other character. This
  is a diagnostic format, not one meant to be parsed back into a spec. If `env` is empty
  or absent, the literal string is `env=` with nothing after the `=`. The
  two built-in env vars `JOBFORGE_JOB_NAME` and `JOBFORGE_JOB_WORKDIR`
  are **not** included (they are synthesized at run time, not part of the
  spec).

For an empty spec (`{"jobs":[]}`) `list --format text` prints zero bytes
on stdout.

### `--format json`

Exactly one line followed by one `\n`:

```
{"spec_path":"<path>","count":<N>,"jobs":[<obj>,<obj>,...]}
```

with no indentation, no spaces between tokens (compact JSON). The
top-level object's keys appear in **exactly** this order: `spec_path`
(the `--spec` argument, passed through verbatim as given on the command
line — not canonicalized, not resolved to an absolute path), `count` (a
JSON integer equal to the number of jobs in the output, i.e. respecting
`--only` filtering), then `jobs`.

Each `<obj>` in `jobs` has its keys in **exactly** this order: `name`,
`level`, `workdir`, `deps`, `env`, `command`, where `level` is a JSON
integer (unquoted) equal to the job's level number (same numbering as
`plan` and as the text output). The `env` object's keys appear in
byte-sorted order. The `deps` array preserves spec-declared order.
String escaping inside the JSON follows the same rules as the results
file (minimum RFC-8259 escapes: `"`, `\`, C0 controls; non-ASCII
UTF-8 verbatim; no escaping of `/`, `<`, `>`, `&`, DEL). Jobs appear in
the same deterministic walk order as `list --format text`.

For an empty spec, `list --format json` prints exactly
`{"spec_path":"<path>","count":0,"jobs":[]}\n`.

### The `--only` filter

`list` also accepts an optional `--only <names>` flag, where `<names>` is
a comma-separated (no spaces) list of job names. When set, the output
includes **only** those jobs and their transitive dependencies (so that
the shown subgraph is still closed under `deps`), in the same
deterministic walk order and with the same level numbering as the
un-filtered listing — i.e., `level` values are the ones that job would
have in the full spec, **not** re-numbered for the filtered subset. If
`--only` is empty or omitted, the full listing is produced.

If any name in `--only` is not a declared job, `list` exits `2` with
`error: unknown_dep: unknown dep in --only: <name>\n` on stderr (reusing
the existing `unknown_dep` code, message format differs only in the
"`in <name>`" slot). If a name appears more than once in `--only`, the
duplicate is silently ignored (the effective set is deduplicated).

The `--only` filter is applied **after** validation, so an invalid spec
still produces the normal validation error — never the `unknown_dep` in
`--only`.

### List error handling

If `--format` is given any value other than `text` or `json`, `list` exits
`2` with `error: bad --format\n` on stderr and prints nothing on stdout.
If `--spec` is missing, `list` exits `2` with a non-empty `error: ...`
line on stderr.

## Cross-cutting requirements

- Both new subcommands must use the **same** validation function/path as
  `plan` and `run`, so that any valid/invalid spec classification is
  consistent across all four subcommands.
- Neither `validate` nor `list` executes any job's command. In particular,
  neither reads, writes, nor consults a working directory on disk; they
  only inspect the spec text.
- On success, `validate` writes nothing at all (no trailing newline, no
  empty line). `list` writes only the documented output. Neither command
  writes anything to stderr on success.
- Existing subcommands (`plan`, `run`) must continue to behave
  identically to their established specification. No stdout/stderr changes.
- Use only the Go standard library.
