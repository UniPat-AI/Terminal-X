# jobforge schedule

Add a new subcommand `schedule` that assigns every job to a worker lane
so the DAG can be executed in parallel, and emits the schedule as a
byte-exact text plan.

All existing behavior is unchanged.

## New subcommand: `jobforge schedule --spec <path> --workers <N> [--format text|json]`

Validates the spec (same error contract as `plan`/`list`/`hash`/
`diff`). `N` must be a positive integer `>= 1`. On success, computes
a deterministic assignment of jobs to workers and emits the schedule.

### Assignment algorithm (the contract)

The schedule is computed level-by-level in Kahn level order (the same
level numbering used by `list`). For each level, process jobs in byte
order. For each job in turn:

1. Compute `earliest`: the smallest integer timestep `t` such that
   **every dependency of this job has already been assigned an end
   time `<= t`**. If the job has no deps, `earliest = 0`.
2. Pick `worker`: iterate worker indices `0, 1, 2, ..., N-1` in order
   and pick the **first** worker `w` whose current `busy_until[w] <= earliest`.
   If no such worker exists (all workers are busy past `earliest`),
   pick the worker with the **smallest** `busy_until[w]`; if ties,
   the smallest index. Then set `earliest = busy_until[w]`.
3. The job starts at `start = earliest` and ends at `end = start + 1`
   (every job has unit duration). Set `busy_until[w] = end`.
4. Record the tuple `(name, worker, start, end)`.

### Output: `--format text` (default)

Print the `makespan` first (the maximum `end` over all jobs; `0` for
an empty spec), then one line per assigned job, in the order jobs
were processed (level-major, byte-wise within level). Each line is
a tab-separated 4-tuple terminated by `\n`:

```
makespan=<M>
<name>\tworker=<w>\tstart=<s>\tend=<e>
```

- The `makespan=` line is always emitted, even for an empty spec.
- For an empty spec: emit exactly `makespan=0\n` and nothing else.
- Fields use decimal integers, no zero-padding.

### Output: `--format json`

Emit a compact JSON object with this exact top-level key order,
followed by a single trailing `\n`:

```json
{"workers":<N>,"makespan":<M>,"assignments":[...]}
```

Each entry of `assignments` is a compact object with this exact key
order: `{"name":"<name>","worker":<w>,"start":<s>,"end":<e>}`. The
array preserves the level-major byte-wise assignment order. Integers
must not be quoted. The JSON has no insignificant whitespace — no
spaces after `:` or `,`, no trailing newline inside the object, no
indentation. For an empty spec: `{"workers":<N>,"makespan":0,"assignments":[]}\n`.

### Flags and errors

- `--spec` missing → exit `2`, non-empty `error: ...` on stderr, empty stdout.
- `--workers` missing → exit `2`, stderr-only `error: --workers required\n`,
  empty stdout.
- `--workers` not a decimal integer `>= 1` (zero, negative, non-numeric,
  leading `+`, leading zeros like `01`, leading/trailing whitespace) →
  exit `2`, stderr-only `error: bad --workers\n`, empty stdout.
- `--format` not in `{text, json}` → exit `2`, stderr-only
  `error: bad --format\n`, empty stdout.
- `schedule` does NOT support `--only`. Passing `--only` is rejected
  as an unknown flag.
- Any other flag or positional argument → exit `2`, non-empty stderr,
  empty stdout.
- Invalid spec → exit `2`, stderr-only `error: <code>: <message>\n`
  with the existing validation codes.

### Exact output constraints

- On success, stdout ends with exactly one `\n`.
- `text` format: one `makespan=` line then one line per job, each
  `\n`-terminated; no blank lines.
- `json` format: a single line containing the JSON object, followed
  by one `\n`. The object is compact with keys in the specified
  order; no extra whitespace or indentation.
- Nothing is written to stderr on success.

### `schedule` does not execute jobs

`schedule` does not run any `command`, does not touch any workdir on
disk, and does not write to any file other than stdout.

## Cross-cutting requirements

- `schedule` uses the same validation path as the other subcommands.
- All existing subcommands continue to behave as before.
- Use only the Go standard library.
