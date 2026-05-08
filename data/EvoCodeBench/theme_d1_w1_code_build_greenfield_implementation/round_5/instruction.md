# jobforge diff

Add a new subcommand `diff` that compares two job specs and reports the
user-observable changes.

All existing behavior is unchanged.

## New subcommand: `jobforge diff --old <path> --new <path>`

Validates both specs with the existing validation path (same error
codes as `plan`/`list`/`hash`). On success, prints a deterministic
line-oriented diff of the two specs to stdout and exits with:

- `0` if the two specs are equivalent (no lines printed, exactly 0
  bytes on stdout)
- `1` if they differ (one or more lines printed, each ending in `\n`)
- `2` on validation or flag error (stderr-only error, empty stdout,
  same error contract as other subcommands)

### What "equivalent" means

Two specs are equivalent iff their `hash` canonical forms (the SHA-256
input string, before hashing) are byte-identical. Equivalently,
the ordered list of `(name, workdir, command, deps-in-spec-order,
env-in-byte-sorted-order, level)` tuples — taken in the deterministic
walk order used by `list` — is identical.

### Diff output

When the two specs differ, `diff` emits one line per user-observable
change, in the following fixed order:

1. **Added jobs**: jobs that exist in `--new` but not in `--old`, in
   walk order of the new spec:
   ```
   + <name>
   ```
2. **Removed jobs**: jobs that exist in `--old` but not in `--new`, in
   walk order of the old spec:
   ```
   - <name>
   ```
3. **Changed jobs**: jobs present in both whose per-job tuple differs,
   in walk order of the new spec. For each such job, emit one line
   per changed field, in this fixed field order: `workdir`, `command`,
   `deps`, `env`, `level`. Each line is:
   ```
   ~ <name> <field>: <old_repr> -> <new_repr>
   ```

Within a single changed job, emit only the lines for fields that
actually differ — skip unchanged fields. If a job's tuple is identical
except for its level (because of structural changes around it), emit
only the `level` line for that job.

### Field representations

- `workdir`: the string verbatim (no quoting).
- `command`: the string verbatim (no quoting).
- `deps`: `[d1,d2,...]` in spec-declared order, joined by `,` with no
  spaces. Empty deps renders as `[]`.
- `env`: `{k1=v1,k2=v2,...}` sorted by key in byte order, joined by
  `,` with no spaces. Empty env renders as `{}`.
- `level`: decimal integer (e.g. `0`, `1`, ...).

### Walk order

Walk order for both specs is the same level-major-then-byte-wise order
used by `list`/`hash`. Level numbering is computed from each spec
independently.

### Flags and errors

- `--old` and `--new` are both required; either missing → exit `2`,
  non-empty `error: ...` on stderr, empty stdout.
- Either spec failing validation → exit `2`, stderr-only
  `error: <code>: <message>\n` using the existing validation codes. The
  error reports the first failing spec with
  prefix `old: ` or `new: ` prepended to the normal error payload,
  e.g. `error: old: cycle: a -> b -> a\n`. If both are invalid, `old`
  is reported first.
- Any other flag or a positional argument → exit `2`, non-empty
  stderr, empty stdout.
- `--only` is not accepted by `diff`.

### Output guarantees

- On exit `0`, stdout is exactly empty (0 bytes).
- On exit `1`, stdout contains one or more `\n`-terminated lines in
  the order defined above; no other text, no trailing blank line.
- On exit `2`, stdout is empty and stderr has exactly one
  `error: ...\n` line.
- `diff` does not execute any command, does not touch any working
  directory on disk, and does not emit anything to stderr on success.

## Cross-cutting requirements

- `diff` uses the same validation path as the other subcommands.
- All existing subcommands continue to behave as before.
- Use only the Go standard library.
