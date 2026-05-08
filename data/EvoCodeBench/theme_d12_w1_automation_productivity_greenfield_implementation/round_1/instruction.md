# flowr — workflow orchestrator

Build a command-line workflow orchestrator called `flowr`. It reads a YAML workflow file that describes a DAG of shell commands and runs those commands in dependency order with bounded parallelism, matrix-based step fan-out, variable interpolation, retries, timeouts, graceful cancellation, selective execution filters, and a structured run report plus an append-only event log.

The Go toolchain and a Go module named `flowr` requiring `gopkg.in/yaml.v3 v3.0.1` are already prepared inside the container. The layout of packages inside that module is entirely up to the implementer. When the implementation is ready, the compiled `flowr` executable must be available on `PATH` so that its subcommands can be invoked from any working directory.

## Workflow file

The workflow is a YAML mapping with the following shape:

```yaml
version: 1
env:                      # optional, string-to-string map of workflow-wide environment variables
  FOO: bar
steps:
  - name: build           # required; unique within the file
    cmd: "echo ${FOO}"    # required; executed through a POSIX shell
    needs: []             # optional; list of step names this step depends on
    env:                  # optional; string-to-string map merged over the workflow env for this step
      X: "1"
    retries: 0            # optional non-negative integer; additional attempts after the first try
    timeout_ms: 0         # optional non-negative integer; 0 disables the timeout
    on_failure: halt      # optional; one of "halt" (default) or "continue"
    matrix:               # optional; ordered mapping of axes to lists of values
      os: [linux, darwin]
      arch: [amd64, arm64]
```

### Naming and validation rules

* Step names as written in the source YAML must match the pattern `^[A-Za-z0-9_][A-Za-z0-9_.-]*$`. The characters `[` and `]` are reserved for expanded matrix cell identifiers and must never appear in a source step name.
* `env` keys — whether in the workflow-level `env:` or a step-level `env:` — must match `^[A-Za-z_][A-Za-z0-9_]*$`. Invalid keys are a validation error.
* `cmd` must be a non-empty string and must not contain a NUL byte (`\x00`).
* `matrix` must be a mapping of axis-name to list-of-scalar-values. Axis names must match `^[A-Za-z_][A-Za-z0-9_]*$`. Each axis value is coerced to its YAML scalar representation as a string. A matrix with any axis having zero values is a validation error.
* `retries` and `timeout_ms` must be integers `>= 0`. Negative values are a validation error.
* `on_failure` must be exactly `halt` or `continue`.
* Any unknown top-level key in the workflow mapping is a validation error.
* Any unknown key inside a step mapping is a validation error.
* Duplicate step names (as written in the source) are a structural error.

## Matrix expansion

A step that declares a `matrix:` block expands, before any other graph processing, into one *virtual step* per element of the Cartesian product of the axes. The expansion procedure is:

1. Sort the axis names alphabetically. Call these `a_1 < a_2 < ... < a_k`.
2. Form the Cartesian product of the axis value lists, iterating in the order that makes the tuple compare lexicographically on `(value_of_a_1, value_of_a_2, ..., value_of_a_k)` ascending.
3. For each tuple, the expanded step name is `<base>[<a_1>=<v_1>,<a_2>=<v_2>,...,<a_k>=<v_k>]` — axis-value pairs separated by `,` with no spaces, in alphabetical axis order.
4. Each expanded step inherits its base step's `cmd`, `env`, `needs`, `retries`, `timeout_ms`, and `on_failure` values. Its effective environment receives, in addition to the inherited keys, one synthetic variable per axis named `FLOWR_MATRIX_<axis>` whose value is the string form of that cell's axis value.
5. The base name no longer exists as an executable step after expansion. It survives only as a *dependency alias*: wherever another step has `needs: [base]`, the alias fans out to every expanded cell of the base. The resulting dependency edges always reference expanded step names.
6. A `needs` entry may also target a specific cell with the exact expanded-name syntax (`base[axis=val,...]`, with axes alphabetized and commas matching the expansion). Such an entry establishes a dependency on that single cell; if the cell does not exist, it is an unknown-dependency error.
7. Step names, whether base names or cells, must be unique across the expanded graph.

All subsequent processing — dependency analysis, scheduling, artifacts, the event log, and the report — sees only the *expanded* step names.

## Subcommands

### `flowr run <workflow.yaml> [--max-parallel N] [--run-id ID] [--only-step a,b,...] [--skip-step x,y,...]`

Executes the workflow. Defaults: `--max-parallel 4`; when `--run-id` is not supplied, the implementation generates a fresh id of the form `run-YYYYmmddTHHMMSSZ-<6hex>` where the hex suffix is lowercase and derived from a random source.

Execution rules:

1. Read and parse the workflow file. Apply all validation rules. Build the expanded graph. Validate dependencies.
2. If `--only-step` is set, compute the transitive-dependency closure of the listed expanded step names (themselves plus everything they transitively require). Only these steps are executed; all other steps are forcibly marked `skipped` and their artifacts follow the skipped shape described below. The closure is computed over the expanded graph, so specifying a base name is shorthand for all of its cells.
3. If `--skip-step` is set, each listed expanded step name, plus every expanded step that transitively depends on one of them, is forcibly marked `skipped` before execution begins. `--skip-step` applies after `--only-step`; the intersection rules still hold.
4. Any name passed to `--only-step` or `--skip-step` that does not resolve to an expanded step in the graph is an unknown-reference error.
5. At any moment, at most `--max-parallel` steps are actually running. A step becomes ready when every expanded step in its `needs` set is `ok`; among multiple ready steps the orchestrator must pick them in strict lexicographic order of their expanded names.
6. Each step runs through a POSIX shell (`bash -lc "<expanded_cmd>"`). The child's working directory is the directory from which `flowr run` was invoked. The child's environment is the parent process's environment, overlaid with the workflow `env`, overlaid with the step `env`, and finally augmented with the following *builtin* variables (which a user cannot override via any `env:` block):
   * `FLOWR_STEP` — the expanded step name.
   * `FLOWR_RUN_ID` — the run id.
   * `FLOWR_MATRIX_<axis>` — one per axis of the expanded step, if applicable.
7. Retries: when a step attempt exits non-zero (including a timed-out attempt), rerun it up to `retries` more times. Between attempts sleep exactly 100 ms. Each attempt's stdout and stderr *overwrite* the previous attempt's files.
8. Timeouts: when `timeout_ms > 0` and the step process has not exited within that budget, the orchestrator must send `SIGTERM` to the step's process group, wait up to 500 ms, and then send `SIGKILL` if the process is still alive. A timed-out attempt is a *failure* for the purposes of retry and final status.
9. Halting: when a step finally fails with `on_failure: halt`, the orchestrator must *stop starting new steps* and deliver `SIGTERM` to the process groups of every currently-running step, waiting up to 500 ms per group before escalating to `SIGKILL`. Every step that is still `pending` at that moment becomes `cancelled`. Every step whose start is preempted by cancellation becomes `cancelled`. Running steps that receive the signal and terminate become `failed` with whatever exit code they report.
10. Continue: when a step finally fails with `on_failure: continue`, only the steps that transitively depend on it become `skipped`; every unrelated step keeps running.
11. Global run status: `ok` if every executed step finished `ok` and no step was `cancelled`; `failed` otherwise. `cancelled` is never the global status — a halting failure yields `failed`.
12. The run exits with code `0` on global `ok`, code `1` on global `failed`, and the appropriate structural code (see below) if validation fails.

### `flowr inspect <workflow.yaml>`

Performs static analysis only. Prints exactly one JSON object to stdout with this top-level shape:

```json
{
  "steps": ["a", "b[c=1,d=x]", "b[c=1,d=y]"],
  "order": [["a"], ["b[c=1,d=x]", "b[c=1,d=y]"]],
  "cycles": [],
  "issues": []
}
```

* `steps` lists the *expanded* step names. Base steps that fanned out contribute their cells, in the lexicographically ascending order described above, *at the position the base step occupied* in the source YAML.
* `order` is a Kahn-style layered topological order over the expanded graph. Each inner array lists the steps that become runnable once every previous layer has completed. Within each layer, step names are sorted lexicographically ascending.
* `cycles` is a list of cycles. Each cycle is a list of expanded step names starting at the lexicographically smallest member and continuing along `needs` edges. When no cycles exist the value is `[]`.
* `issues` is a list of `{"kind": "unknown_dep", "step": "<s>", "ref": "<r>"}` objects, one per unresolved `needs` reference. The list is sorted first by `step`, then by `ref`. When no issues exist the value is `[]`.

If the workflow has any cycle or unknown reference, `inspect` still prints the JSON object and then exits with the appropriate error code. It must never execute any step.

## Exit codes

* `0` — `run` completed with global status `ok`, or `inspect` produced no issues and no cycles.
* `1` — `run` completed with global status `failed`, or any runtime error occurred while steps were executing that is not covered by a more specific code.
* `2` — workflow contains a cycle.
* `3` — workflow has an unknown `needs` reference, a duplicate step name, or a `--only-step` / `--skip-step` name that is not present in the expanded graph.
* `4` — YAML cannot be parsed, or the workflow violates any validation rule: unknown keys, wrong types, invalid step or axis or env-key name, negative retries or timeout, invalid `on_failure`, empty matrix axis, missing or empty `cmd`, `cmd` containing a NUL byte, undefined variable referenced during interpolation, invalid `${...}` interpolation syntax, unknown CLI flag, or malformed CLI argument.
* `5` — the workflow file does not exist or cannot be read.

Structural errors take precedence over `run` execution: when both structural and cycle errors exist, prefer `3`. Invalid CLI arguments (`4`) take precedence over anything that would require reading the workflow file.

## Variable interpolation

Before a step's `cmd` is handed to the shell, and before every value in the step's effective `env:` is committed, the implementation must perform `${VAR}` interpolation over the raw text. Rules:

* The token `${NAME}` where `NAME` matches `^[A-Za-z_][A-Za-z0-9_]*$` is replaced by the resolved value of `NAME`.
* Resolution order, highest priority first:
  1. The step's own `env` map (post-interpolation of earlier entries in the same map — see below).
  2. The workflow-wide `env` map.
  3. The parent process environment (`os.Environ`).
  4. The builtin variables (`FLOWR_STEP`, `FLOWR_RUN_ID`, `FLOWR_MATRIX_<axis>`).
* When interpolating the step `env` map, the entries are processed in alphabetical order of their keys; an entry may reference an earlier-resolved entry of the same map. Cyclic references across same-scope keys are a validation error.
* A token `${NAME}` whose `NAME` does not resolve in any of the four tiers is a validation error with the message `undefined variable: <NAME>` (exit 4). This check is performed *before* the step is started.
* `${` not followed by a well-formed name and closing `}` is an invalid-syntax error (exit 4). So is a `${NAME` without a closing `}` before end-of-string.
* The two-character sequence `$$` is an escape for a single literal `$`; no interpolation is performed on the result. A bare `$` (not followed by `$` or `{`) is a literal `$`.
* Interpolation is textual: the replacement value is substituted verbatim. The shell then receives the resulting string as the command; quoting inside `cmd` is the author's responsibility.
* Interpolation applies only to `cmd` and `env:` values. It never applies to step names, `needs`, matrix axes or values, or flag values.
* This interpolation resolution order only controls textual substitution. The final child process environment is still composed as described in the execution rules: builtin `FLOWR_*` variables are exported last and cannot be overridden by workflow or step `env:` entries.

The resulting fully-interpolated string becomes the `cmd` that is actually executed (and logged in per-step metadata as attempts/stdout/stderr produced by that command).

## Concurrency and scheduling contract

* The orchestrator must never exceed `--max-parallel` concurrently running steps.
* Scheduling is strictly dependency-driven with lexicographic tie-breaking on expanded names. Implementations must not reorder ready steps for efficiency.
* Independent steps with `--max-parallel >= N` must actually run in parallel: the wall-clock time of `N` pure-sleep steps of duration `T` must approach `T`, not `N·T`.
* Graceful cancellation (SIGTERM, 500 ms, SIGKILL) applies to every situation in which the orchestrator decides to stop a running step: timeout, a halting failure from another step, and signals received by the orchestrator itself (which propagate as halting cancellation).
* The 100-ms inter-attempt backoff is a hard value; retries must not fire faster and must not add unrequested jitter.

## Run artifacts

For every `flowr run` invocation, the orchestrator must create the directory `.flowr/runs/<run_id>/` and populate it with the following artifacts. Different `run_id`s create sibling directories; a fresh run must never clobber a previous one.

### `report.json`

Written at the end of the run, even on failure or cancellation. Exact top-level schema:

```json
{
  "run_id": "run-...",
  "workflow_file": "<absolute path of the YAML input>",
  "started_at": "2026-04-17T12:34:56.789Z",
  "ended_at":   "2026-04-17T12:34:56.889Z",
  "total_duration_ms": 100,
  "max_parallel": 4,
  "status": "ok",
  "steps": {
    "build[arch=amd64,os=linux]": {
      "status": "ok",
      "attempts": 1,
      "exit_code": 0,
      "duration_ms": 42,
      "started_at": "2026-04-17T12:34:56.789Z",
      "ended_at":   "2026-04-17T12:34:56.831Z"
    }
  },
  "order_attempted": ["build[arch=amd64,os=linux]", "test"]
}
```

* Every expanded step has exactly one entry in `steps`.
* Per-step `status` is one of `ok`, `failed`, `skipped`, `cancelled`.
* For every `skipped` or `cancelled` step the implementation must emit exactly: `attempts: 0`, `exit_code: null`, `duration_ms: 0`, `started_at: null`, `ended_at: null`. No step artifact files (stdout, stderr) exist for such steps.
* For every `ok` or `failed` step the implementation must emit the real attempt count (`>= 1`), the integer exit code of the final attempt, the wall-clock duration in milliseconds between that step's own `started_at` and `ended_at`, and the RFC-3339 UTC millisecond-precision timestamps of the step's first attempt start and last attempt end. Attempts count up from 1 for the first try.
* `order_attempted` lists the expanded names of every step that was actually started, in the order they were *first started* (not finished). `skipped` and `cancelled` steps never appear here.
* `started_at`, `ended_at`, and every other timestamp in the report use the exact format `2006-01-02T15:04:05.000Z` (RFC-3339 in UTC with millisecond precision, zero-padded to three fractional digits, `Z` literal).
* `total_duration_ms` is the integer millisecond difference between `ended_at` and `started_at` of the whole run.
* `workflow_file` is the absolute path to the YAML input as resolved at the time of the run.

### `steps/<expanded_name>/stdout` and `steps/<expanded_name>/stderr`

Raw bytes written to stdout and stderr by the *final* attempt of that step. Each file is created empty if that stream produced nothing during the final attempt. These files must not exist for `skipped` or `cancelled` steps.

### `steps/<expanded_name>/meta.json`

Identical to what `report.json` records for that step, plus a `"name"` field whose value is the expanded step name. Skipped and cancelled steps still get a `meta.json` with the null/zero shape described above. (They do not get `stdout` or `stderr` files.)

### `events.ndjson`

An append-only newline-delimited-JSON log under `.flowr/runs/<run_id>/events.ndjson`, one JSON object per line, in strict chronological order (earlier `ts` never appears below a later `ts`). Every record has a `ts` string in the same RFC-3339 millisecond-UTC format and a string `event` field. The allowed records are:

```
{"ts":"...","event":"run_started","run_id":"<id>","max_parallel":<N>}
{"ts":"...","event":"step_started","step":"<expanded_name>","attempt":<int>}
{"ts":"...","event":"step_finished","step":"<expanded_name>","attempt":<int>,"status":"ok|failed|timeout","exit_code":<int>,"duration_ms":<int>}
{"ts":"...","event":"step_skipped","step":"<expanded_name>","reason":"dependency_failed|cancelled"}
{"ts":"...","event":"run_finished","status":"ok|failed","total_duration_ms":<int>}
```

Rules for events:

* Exactly one `run_started` as the first record; exactly one `run_finished` as the last record.
* Every `step_started` has a matching `step_finished` with the same `step` and `attempt`. Attempts count from 1. Retried steps emit paired `step_started`/`step_finished` records for each attempt.
* `step_finished.status` is:
  * `ok` when the attempt exited zero and did not time out,
  * `timeout` when the attempt was killed because its timeout budget expired,
  * `failed` when the attempt exited non-zero for any other reason.
* `step_skipped.reason` is `dependency_failed` when a `continue`-failed dependency (transitively) caused the skip, and `cancelled` when a halting failure, `--only-step` exclusion, or `--skip-step` pre-mark caused it.
* Every non-skipped/non-cancelled step must produce at least one `step_started` / `step_finished` pair. No `step_started` without a matching `step_finished` may exist in a terminated file.
* Lines must be well-formed JSON and must not contain embedded newlines.

## Edge cases an implementation must handle

* A step with `matrix: {}` (zero axes) expands to a single virtual step whose name is exactly the base name with a trailing `[]`. This is a structural validity error — reject it at parse time.
* Two different base steps whose matrix expansions would collide on a cell name are a duplicate-name error (exit 3).
* A `needs:` entry that contains `[` must parse as a literal expanded-cell reference — no substring matching.
* `--only-step` with an empty comma-separated list (e.g. `--only-step ""`) is a CLI error (exit 4). The same applies to `--skip-step`.
* `--only-step` and `--skip-step` may be combined; the effective execution set is `(closure(only) \ closure(skip))`.
* A step whose `cmd` evaluates to the empty string after interpolation is a validation error (exit 4).
* Two env entries that reference each other in a cycle within the same `env:` scope (e.g. `{A: "${B}", B: "${A}"}`) are a validation error (exit 4). The cycle is detected before any step starts.
* Cancellation must be *idempotent*: receiving a halting failure while the orchestrator is already halting must not produce duplicate `run_finished` records nor corrupt `events.ndjson`.
* Event ordering must remain strict when two finishes race; ties are broken by the expanded step name.
* Skipped steps caused by `--only-step` exclusion emit `step_skipped` with reason `cancelled`.
* Artifact directories for steps whose name contains `[` or `]` must still be created under `steps/<expanded_name>/` using those characters verbatim in the directory name.

## Summary of behavioral invariants

1. Exit codes follow the table above with no exceptions.
2. Every run writes `report.json`, every run writes `events.ndjson`, and every non-skipped/non-cancelled step writes `stdout`, `stderr`, and `meta.json`.
3. Every skipped or cancelled step writes `meta.json` with the null/zero shape and no `stdout` or `stderr` files.
4. Timestamps use RFC-3339 UTC with exactly three fractional digits.
5. Interpolation is deterministic, error-first, and occurs before process launch.
6. Scheduling is deterministic: lexicographic tie-breaking on expanded names.
7. Cancellation is graceful: SIGTERM, 500 ms grace, SIGKILL.
8. Matrix expansion happens before dependency analysis; downstream code sees only expanded steps.
9. The orchestrator must not exceed `--max-parallel` concurrent running children.
10. No background threads or goroutines may outlive the process after `run` returns.
