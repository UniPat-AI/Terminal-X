# jobforge hash and DOT correction

Add a new subcommand `hash`, and make one targeted correction to
`graph --format dot` output.

The binary is still built with
`go build -o /usr/local/bin/jobforge ./cmd/jobforge` and invoked as
`jobforge <subcommand> --spec <path>`.

Existing `plan`, `run`, `validate`, and `list` behavior remains unchanged.
Existing `graph` behavior is kept, except for the one correction noted below.

## Correction to `graph --format dot`

The DOT emitter currently writes node attributes as
`[level="N",workdir="..."]`. The attribute list must now be written with
a single **space** between the two attributes (but still with NO space
around the `=`):

```
"<name>" [level="<N>" workdir="<workdir>"];
```

i.e. attributes are **space-separated** (not comma-separated). This is
the only DOT output change — the line still starts with a tab and ends
with `];`. All other graph rules (empty-spec 3-line form,
walk order, edge grouping, `--only`, mermaid format) are unchanged.

`graph --format mermaid` is unchanged, including the
`%% nodes=<N> edges=<E>` preamble line.

## New subcommand: `jobforge hash --spec <path> [--format short|long]`

Validates the spec (same error contract as `plan`/`list`: exit `2`,
stderr-only error, empty stdout on failure) and then prints a
deterministic SHA-256-based hash of a **canonicalized** representation
of the spec.

### Canonical form

The hash input is built as follows (this IS the canonical form — do
not use the raw spec bytes; the hash must be stable under whitespace
changes in the input JSON):

For each job, in the same deterministic walk order used by `list`
(level-major, then byte-wise within level), emit a line on an internal
string buffer ending with `\n`:

```
<name>\0<workdir>\0<command>\0deps=<d1>,<d2>,...\0env=<k1>=<v1>,<k2>=<v2>,...
```

where:

- `\0` is the NUL byte (`0x00`).
- `<deps>` entries preserve spec-declared order (as in `list`'s
  `deps` column).
- `<env>` entries are sorted by key in byte order. Keys and values
  are written verbatim (same "no escaping" rule as `list` text).
- Empty deps list → `deps=` with nothing after the `=`.
- Empty env → `env=` with nothing after the `=`.

Each job line is terminated by a single `\n` (outside the NUL-delimited
payload). The concatenated buffer (one such line per job, in walk
order) is then hashed with SHA-256.

For an empty spec (`{"jobs":[]}`) the canonical form is the empty
string, and its SHA-256 is the well-known
`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`.

### Output

- `--format short` (default): print the first 12 hex characters of the
  SHA-256, in lowercase, followed by a single `\n`. Total output is
  13 bytes.
- `--format long`: print the full 64-character lowercase hex SHA-256,
  followed by a single `\n`. Total output is 65 bytes.

Nothing is written to stderr on success.

### Error handling

- `--spec` missing: exit `2`, non-empty `error: ...` line on stderr,
  empty stdout.
- `--format` not in `{short, long}`: exit `2`, stderr-only
  `error: bad --format\n`, empty stdout.
- Any other flag or positional argument: exit `2`, non-empty
  `error: ...` on stderr, empty stdout.
- On an invalid spec: exit `2`, stderr-only `error: <code>: <message>\n`
  with the existing validation codes.

### The `--only` filter

`hash` does NOT support `--only`. Passing `--only` is rejected as an
unknown flag (exit 2, non-empty stderr).

## Cross-cutting requirements

- `hash` must use the same validation path as `plan`/`run`/`validate`/
  `list`/`graph`.
- `hash` does not execute any job's command and does not touch any
  working directory on disk.
- On success `hash` writes only the documented 13 or 65 bytes to
  stdout, nothing to stderr.
- All existing subcommands continue to behave as before,
  except for the single DOT attribute-separator change in `graph
  --format dot` noted above.
- Use only the Go standard library.
