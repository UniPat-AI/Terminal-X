# flowr — retry policies, conditional steps, workflow hooks, foreach expansion, structured outputs, and resume

Extend the `flowr` orchestrator with six new feature families and a targeted clarification of an existing rule. All behavior specified in rounds 1 and 2 continues to hold without regression:

* validation and exit codes,
* matrix expansion rules,
* `${VAR}` interpolation,
* scheduling with `--max-parallel`, lexicographic tie-breaking, and resource reservations,
* graceful cancellation (SIGTERM, 500 ms grace, SIGKILL),
* the structured `report.json` and `events.ndjson`,
* content-addressed caching with `--no-cache` and `flowr cache prune`,
* pipelined commands,
* workflow snapshot and `flowr replay`.

The new features layer on top. Pre-existing YAML is still accepted unchanged, and reports produced by older workflows carry the new top-level fields with neutral values.

## F12 — Retry policies with backoff

Round 1's `retries: N` is preserved exactly. Round 3 introduces a richer structured form on a step:

```yaml
steps:
  - name: flaky
    cmd: "./maybe.sh"
    retry:
      count: 4                 # required integer >= 0. Max additional attempts after the first.
      backoff: exponential     # optional. One of "fixed", "linear", "exponential". Default "fixed".
      initial_ms: 200          # optional integer >= 0. Default 100.
      max_ms: 3000             # optional integer >= 0. Default 0, meaning "unbounded".
      jitter: false            # optional bool. Default false.
```

Rules:

* `retry` and `retries` are mutually exclusive on the same step. Declaring both is a validation error (exit 4).
* `retry` must be a mapping. Unknown keys inside it are a validation error (exit 4).
* `retry.count` is required when `retry:` is declared; missing is a validation error (exit 4). It plays the same role as the scalar `retries:` used to: it is the number of additional attempts after the first try.
* `retry.count`, `retry.initial_ms`, and `retry.max_ms` must be integers `>= 0`. Negatives are a validation error (exit 4).
* `retry.backoff` must be exactly one of the three allowed strings. Any other value is a validation error (exit 4).
* `retry.jitter` must be a boolean. Anything else is a validation error (exit 4).

Delay between attempt `n` and attempt `n+1` (attempts counted from 1) is computed as:

* `fixed`: `delay = initial_ms`.
* `linear`: `delay = initial_ms * n` (so before attempt 2 it waits `initial_ms * 1`, before attempt 3 it waits `initial_ms * 2`, and so on).
* `exponential`: `delay = initial_ms * 2^(n-1)` (so before attempt 2 it waits `initial_ms`, before attempt 3 it waits `initial_ms * 2`, before attempt 4 it waits `initial_ms * 4`, and so on).

The delay is then clamped to `[0, max_ms]` when `max_ms > 0`; when `max_ms` is `0` no upper bound applies. If `jitter` is `true`, the implementation subtracts a pseudo-random integer in `[0, delay/4]` from `delay` and uses the result (never below zero). Jitter must never push delays outside the `[0, max_ms]` clamp.

For steps that still use the scalar `retries:` form, the effective delay is `fixed` with `initial_ms = 100` — exactly matching R1 behavior. Steps that declare neither `retry` nor `retries` run once with no retry.

### Observable surface

Each retried attempt still appears in `events.ndjson` as a matching `step_started` / `step_finished` pair (R1 contract). Round 3 adds on every `step_started` event (only when this was a retry — i.e. `attempt >= 2`) the integer field `retry_delay_ms`, the actual delay (after jitter and clamping) the orchestrator slept before launching that attempt:

```
{"ts":"...","event":"step_started","step":"flaky","attempt":3,"retry_delay_ms":400}
```

The field is omitted on `attempt=1` events. The `step_started` event on attempt 1 never carries `retry_delay_ms`.

`report.json` gains one new entry per step: `retry_attempts`. Its value is the array of delay values (integer milliseconds) that were actually slept between attempts for that step. For a step that ran once successfully it is `[]`. For a step that ran three attempts it is a list of two integers. For cached, skipped, cancelled, or conditionally-skipped steps it is `[]`. The field is always present on every step entry in `report.json` and in `steps/<name>/meta.json`.

## F13 — Conditional steps (`when:`)

A step may now declare:

```yaml
steps:
  - name: deploy
    cmd: "./deploy.sh"
    when: "${ENV} == 'prod'"
```

`when` is a string expression evaluated after `${VAR}` interpolation but before the step launches. When the expression evaluates to a falsy value the step is *not* executed and its final status is the new `conditionally_skipped`. Its dependents still run — a conditional skip is not a failure and does not trigger `on_failure: halt` nor `on_failure: continue`. A conditional skip is not treated as a cache miss; caching is bypassed entirely for a conditionally-skipped step.

### Syntax

After interpolation, the expression must match exactly one of the following forms (whitespace around tokens is permitted and ignored; embedded NUL bytes are a validation error):

1. A bare literal: `true` or `false`. Evaluates to the obvious boolean.
2. An equality comparison: `<lhs> == <rhs>` or `<lhs> != <rhs>` where each side is either a bare identifier (`^[A-Za-z_][A-Za-z0-9_]*$`, treated as a string literal) or a single-quoted string (`'...'`, inner `'` is not supported — no escapes). String comparison is case-sensitive and byte-wise.
3. A numeric comparison: `<lhs> <op> <rhs>` where `<op>` is one of `<`, `<=`, `>`, `>=` and each side is a decimal integer literal. The values are compared as signed 64-bit integers.

Any other form is a validation error (exit 4) with the message `invalid when expression: <expr>`. Validation of the syntactic shape happens after interpolation; a missing variable in the expression is still the standard `undefined variable: <NAME>` error (exit 4) and halts validation before anything runs.

### Semantics

A conditionally-skipped step's report entry has `status: "conditionally_skipped"`, `attempts: 0`, `exit_code: null`, `duration_ms: 0`, `started_at: null`, `ended_at: null`, and `retry_attempts: []`. It has no `stdout`, `stderr`, or `cache_key` file on disk (not even when `inputs`/`outputs` are declared). Its directory `steps/<name>/` still exists and still contains `meta.json` with the same shape as in the report.

`order_attempted` does *not* include conditionally-skipped steps — they were never started. `cache_hits`/`cache_misses` do not include them either. The top-level run status is unaffected by conditionally-skipped steps: a run where every executed step succeeded but one step was conditionally skipped is still `status: "ok"` with exit `0`.

`events.ndjson` gains one record per conditionally-skipped step:

```
{"ts":"...","event":"step_conditionally_skipped","step":"<expanded_name>","when":"<post-interpolation expression>"}
```

This record is emitted at the point the scheduler would otherwise have considered the step for launch. It is emitted exactly once per conditionally-skipped expanded step and does not produce a paired `step_started`/`step_finished`.

A conditionally-skipped step does NOT cause its transitive dependents to become `skipped`. Its dependents treat it as if it had completed with `ok`, i.e. they are eligible to run once their remaining `needs` are satisfied.

The `when` string is also subject to `${VAR}` interpolation exactly like `cmd`, with the same resolution priority tiers: step env, workflow env, parent env, builtins. Matrix axes (`FLOWR_MATRIX_<axis>`) are therefore usable inside `when`.

## F14 — Workflow-level hooks

A workflow may declare a top-level mapping:

```yaml
hooks:
  on_start:   "mkdir -p .flowr/logs"
  on_success: "echo OK >> .flowr/logs/outcomes"
  on_failure: "echo FAILED >> .flowr/logs/outcomes"
```

Rules:

* `hooks` is optional. Unknown keys inside it are a validation error (exit 4). The only permitted keys are `on_start`, `on_success`, `on_failure`.
* Each hook value, if present, must be a non-empty string with no NUL byte.
* Hook commands are subject to `${VAR}` interpolation at parse time with only the workflow `env:`, parent process env, and the two builtins `FLOWR_RUN_ID` and `FLOWR_WORKFLOW` available. `FLOWR_WORKFLOW` is the absolute path of the workflow file (or of the temporary file produced by `flowr replay`). Matrix and step-specific builtins are not in scope. An undefined variable or invalid `${...}` syntax in any hook is a validation error (exit 4).
* Each hook is executed through `bash -lc "<cmd>"` exactly once per run.
* `on_start` runs after the run directory and snapshot have been created, after `run_started` has been written to `events.ndjson`, and before any step is considered for scheduling or cache lookup. If `on_start` exits non-zero, the run is aborted with global `status: "failed"`, exit code `1`. No steps execute. Every step in the graph is marked `cancelled` (zero/null shape). `report.json` is still written and carries the `hooks` field described below.
* `on_success` runs after all steps have finalized and only when the global run status is `"ok"`. Its exit code is recorded but does not change the run's global status.
* `on_failure` runs after all steps have finalized and only when the global run status is `"failed"`. Its exit code is recorded but does not change the run's global status.
* `on_success` and `on_failure` are mutually exclusive per run — exactly one of them runs (or neither, if the applicable one is not declared).
* Hook stdout and stderr are captured into `.flowr/runs/<run_id>/hooks/<name>.stdout` and `.flowr/runs/<run_id>/hooks/<name>.stderr` (where `<name>` is `on_start`, `on_success`, or `on_failure`). A hook that is not declared in the workflow produces no files.

### Report fields

`report.json` gains one new top-level field:

```json
"hooks": {
  "on_start":   {"executed": true,  "exit_code": 0, "duration_ms": 12},
  "on_success": {"executed": false, "exit_code": null, "duration_ms": 0},
  "on_failure": {"executed": true,  "exit_code": 0, "duration_ms": 4}
}
```

* The `hooks` object always has all three keys (`on_start`, `on_success`, `on_failure`).
* `executed` is `true` if and only if the hook was declared in the workflow AND was invoked during this run. It is `false` otherwise. When `executed` is `false`, `exit_code` is `null` and `duration_ms` is `0`.
* When `executed` is `true`, `exit_code` is the integer exit code of the hook's process, and `duration_ms` is the integer wall-clock duration in milliseconds.

`events.ndjson` gains two new record kinds, each appearing at most once per run per hook:

```
{"ts":"...","event":"hook_started","hook":"on_start"}
{"ts":"...","event":"hook_finished","hook":"on_start","exit_code":0,"duration_ms":12}
```

They appear in order: `on_start` pair immediately after `run_started`; `on_success`/`on_failure` pair immediately before `run_finished`.

## F15 — `foreach:` dynamic fan-out

A step may declare `foreach:` as an alternative fan-out mechanism that, unlike `matrix:`, is resolved **at run time** from the interpolated env, a literal list, or the structured outputs of a previously-executed step. The source of items is one of three shapes; exactly one must be used.

```yaml
steps:
  - name: probe
    cmd: "./probe.sh"
    outputs: ["probe.json"]

  - name: fan_env
    cmd: "echo ${FLOWR_FOREACH_ITEM} > out_${FLOWR_FOREACH_IDX}.txt"
    foreach: {items: "${TARGETS}"}         # from env CSV

  - name: fan_lit
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
    foreach: {items: ["alpha", "beta", "gamma"]}   # YAML list of string scalars

  - name: fan_out
    cmd: "./consume.sh ${FLOWR_FOREACH_ITEM}"
    foreach: {items: "step.probe.output.hosts"}   # dynamic: from structured output
    needs: [probe]
```

### Validation rules

* `foreach:` must be a mapping with exactly one key, `items`. Unknown keys inside `foreach:` are a validation error (exit 4). Missing `items` is a validation error (exit 4).
* `foreach:` and `matrix:` are mutually exclusive on the same step — declaring both is a validation error (exit 4).
* `items` must be one of:
  1. a **scalar string** whose value is either (a) a single `${VAR}` reference, where `VAR` is interpolated using the step env chain at run time and its result is split on commas (outer whitespace per element trimmed; empty elements after trim are a run-time error, exit 1), or (b) the dotted form `step.NAME.output.KEY` (see F16) that resolves against the dynamic `output.json` produced by step `NAME` after it has finished; the referenced key's value must be a JSON array of strings, which becomes the items directly;
  2. a **YAML sequence** of non-empty string scalars, each of which is subject to `${VAR}` interpolation at run time using the step env chain.
* When `items` is the `step.NAME.output.KEY` dotted form, `NAME` must be an existing non-matrix, non-foreach step in the same workflow **and** the declaring step must list `NAME` in its `needs:`. Violating either constraint is a validation error at load time (exit 4).
* If the resolved list is empty (zero items after interpolation and splitting), the step is marked `status: "skipped"` with `reason: "empty_foreach"` — no cells are created and no command is executed. The per-step shape matches a regular `skipped` entry (zero/null fields, `retry_attempts: []`). Any step that directly or transitively depends on that empty `foreach` base step is also marked `status: "skipped"` with `reason: "parent_empty_foreach"` and is not executed, because the dependency produced no materialized cells to satisfy.

### Expansion semantics

* A `foreach:` step has no matrix axes — `inspect` shows only the base name `step` in `inspect.steps`, never individual cells. The `inspect.order` layer for a `foreach` step contains just the base name; cells do not appear until a run actually resolves items.
* At run time, once the step is ready (its `needs:` have completed), the orchestrator resolves `items` exactly once and expands the step into cells named `step[idx=0]`, `step[idx=1]`, ... — one cell per item, in order (index 0 is the first item). Indexes start at 0 and are serialized without padding.
* Each expanded cell exposes two builtins: `FLOWR_FOREACH_IDX` (decimal integer, 0-based) and `FLOWR_FOREACH_ITEM` (the item string). These behave exactly like `FLOWR_MATRIX_*` for interpolation into `cmd`, `pipe`, step `env:`, and `when:`. Matrix builtins remain empty on a foreach cell.
* After expansion, all normal scheduling semantics apply: cells run in lexicographic order subject to `--max-parallel` and resources; retries, `when:`, timeouts, `on_failure`, and caching all work per-cell exactly as with matrix cells. `order_attempted` lists each cell by its expanded name.
* In the `report.json`, every resolved cell appears in `steps` under its expanded name. The base name does not appear as its own entry in `steps`. The field `cache_hits`, `cache_misses`, and `order_attempted` use expanded names.
* When the resolved `items` is non-empty, the orchestrator emits an event `step_foreach_expanded` at the moment expansion completes (once per run per base step):

  ```
  {"ts":"...","event":"step_foreach_expanded","step":"<base>","count":N,"cells":["<base>[idx=0]",...]}
  ```

  When the list is empty, instead of `step_foreach_expanded` the orchestrator emits `step_skipped` with `"reason":"empty_foreach"` and the base name.
* `--only-step` and `--skip-step` accept both the base name (shorthand for all resolved cells, resolved at run time when the step is reached) and any expanded `step[idx=N]` cell name. When a specific `idx=N` is requested but fewer items are produced at run time, that cell never materializes and is not an error; the other requested cells still run.

### Interaction with dependents

Dependents that declare `needs: [foreach_step]` wait for **all** expanded cells of that base step to terminate (in `ok`, `cached`, `conditionally_skipped`, `skipped`, `failed`, or `cancelled` statuses) before they become eligible. If the base step resolved to an empty item list, those dependents are skipped as described above. If any materialized cell is `failed` or `cancelled`, normal halt/continue semantics apply (the dependents become `skipped` or `cancelled` under `halt`; a `continue` step causes the dependents' transitive skip with reason `dependency_failed`).

## F16 — Structured step outputs (`${step.NAME.output.KEY}`)

Any executed step — whether plain, matrix-expanded, or foreach-expanded — may write a JSON object to a conventional path that the orchestrator then consumes and makes available to downstream steps. This is a post-hoc mechanism layered on top of the existing file `outputs:` caching.

### Producer contract

* If, when a step finishes with exit 0, the file `.flowr/runs/<run_id>/steps/<expanded_name>/output.json` exists, the orchestrator reads it. The file must be a JSON **object** (mapping) with string keys; values must be JSON strings, numbers, booleans, or arrays of strings. Any other shape — including a top-level array, a non-object, duplicate keys at the top level, or values that are nested objects — is a validation error on read: the step is re-classified from `ok` to `failed` with `error: "bad_output_json"`, and `on_failure` semantics apply as if it had exited non-zero on its final attempt (scalar exit_code stays as the actual process exit code 0 for the record).
* The step must write this file itself; the orchestrator never creates it implicitly. A cached step re-uses its prior run's `output.json` (see "Cache and resume interaction" below).
* For matrix and foreach cells, the file path uses the expanded cell name (e.g., `.flowr/runs/.../steps/build[os=linux]/output.json`).
* `output.json` is never required. A step that doesn't write it is still `ok`; downstream references to that step's outputs that were declared via `${step.NAME.output.KEY}` fail at the downstream step's launch time with exit 1 and `error: "missing_step_output"`.

### Consumer contract: `${step.NAME.output.KEY}` references

Any `cmd`, `pipe` stage, step `env:` value, or `when:` expression may reference a producer's structured outputs with the literal form `${step.NAME.output.KEY}`, where `NAME` is the producer's **base name** (not an expanded cell name) and `KEY` matches `^[A-Za-z_][A-Za-z0-9_]*$`.

* If the producer is a plain non-matrix, non-foreach step, the reference resolves to the single value under `KEY` in that step's `output.json`.
* If the producer is a matrix step, references to it are a validation error unless the consumer is itself a matrix step on the **same** matrix axes (same axis names and values); in that case `${step.NAME.output.KEY}` resolves to the producer **cell** that shares the consumer's `FLOWR_MATRIX_*` coordinates.
* If the producer is a foreach step, references to it without a specific cell suffix are a validation error (exit 4 at load time). The orchestrator does not attempt to "broadcast" across foreach cells.
* Strings, numbers, and booleans are interpolated as their JSON lexical form (numbers without trailing zeros, `true`/`false`, strings without surrounding quotes). Arrays are interpolated by joining elements with commas and no spaces.

### Validation rules

* `KEY` must match `^[A-Za-z_][A-Za-z0-9_]*$`. Anything else is a validation error (exit 4): `invalid step output key: <KEY>`.
* `NAME` must be a declared step in the same workflow. Unknown name → validation error exit 4: `unknown step reference: <NAME>`.
* The consumer must transitively depend on the producer through its `needs:` closure. Missing `needs:` edge → validation error exit 4: `step output reference requires needs: <NAME>`.
* Cycles introduced via `step.NAME.output.KEY` references are impossible by construction since the `needs:` requirement is enforced, and the normal cycle detector already runs before scheduling.

### Runtime semantics (second-pass interpolation)

* `${step.NAME.output.KEY}` references are **not** resolved at parse time. During the first interpolation pass (the existing one used for plain `${VAR}` substitution), `step.` references are **deferred** — the raw `${step.NAME.output.KEY}` token is preserved verbatim in the cmd, env, and when buffers.
* When the scheduler is about to launch a step — specifically, after all its `needs:` are terminal but before it starts running or cache lookup — the orchestrator performs a **second pass** that resolves every `${step.NAME.output.KEY}` against the producer's `output.json` (already loaded into memory for this run). Re-interpolation applies to `cmd`, every `pipe` stage, every step `env:` value, and the `when:` expression.
* A `when:` expression may use `${step.NAME.output.KEY}` — the second pass substitutes before the boolean evaluator runs.
* If the producer was `conditionally_skipped`, `skipped`, `cancelled`, or produced no `output.json`, downstream references fail at the consumer's launch point with `error: "missing_step_output"` and the consumer is marked `failed` (with `started_at`/`ended_at` set to the same instant, `duration_ms: 0`, `attempts: 0`, `exit_code: null`). Halt/continue propagate per the consumer's `on_failure`.
* Cache keys include every `${step.NAME.output.KEY}` reference's **resolved string** — the same value the process sees — so identical inputs at different runs produce identical keys.

### Report field

`report.json` gains one new top-level field:

```json
"step_outputs": {
  "probe": {"hosts": ["a","b","c"], "token": "xyz"},
  "deploy[os=linux]": {"port": 8080}
}
```

* Keys are the expanded cell names of every step that actually produced an `output.json` in this run (whether by running or by inheritance in `--resume`/cache-hit).
* Values are the parsed JSON object exactly as written by the step.
* The field is always present; when no step wrote structured outputs, its value is `{}`.

### Events

* `step_output_loaded` — emitted once per producer step that wrote a valid `output.json`, immediately after the step's `step_finished` event:

  ```
  {"ts":"...","event":"step_output_loaded","step":"<expanded_name>","keys":["hosts","token"]}
  ```

  `keys` is a sorted list of the top-level keys. The event is omitted for steps that did not write `output.json`.

## F17 — Checkpoint and resume (`flowr run --resume <run_id>`)

A completed or partial prior run can be **resumed**: the orchestrator re-uses the prior run's per-step outcomes where safe and re-runs only the steps that need retrying. Exactly one new flag is added to `flowr run`:

```
flowr run --resume <prior_run_id>
```

### Invocation and loading

* `--resume <run_id>` is mutually exclusive with `<workflow.yaml>` as a positional argument — when `--resume` is passed, no workflow path is accepted and extra positional args are a validation error (exit 4).
* `--resume` requires `--run-id <new_id>` (they must be different IDs). If the new `--run-id` equals the prior one, it is a validation error (exit 4).
* The prior run directory `.flowr/runs/<prior_run_id>/` must exist and contain both `workflow.yaml.snapshot` and `report.json`. Missing prior directory → exit 5. Missing either file within it → exit 5 with message `cannot resume: <path>`.
* The orchestrator parses and runs the snapshot from the prior run exactly as `flowr replay` does — the prior snapshot is authoritative and is copied into the new run's `workflow.yaml.snapshot`. Any change to the workflow on disk since the prior run is ignored (the snapshot is what's executed).
* All `--max-parallel`, `--only-step`, `--skip-step`, `--no-cache`, and `--slots` flags are accepted alongside `--resume` with the same semantics as a fresh `run`.

### Inheritance rules

For every step (expanded name) that appeared in the prior `report.json.steps`:

* If its prior `status` was `ok`, `cached`, `conditionally_skipped`, or `skipped`, it is carried forward into the new run as a new status `inherited`. Its meta in the new report is:
  - `status: "inherited"`,
  - `attempts: 0`, `exit_code: null`, `duration_ms: 0`,
  - `started_at: null`, `ended_at: null`,
  - `cache_key: <prior cache_key or null>` (preserved from prior report),
  - `retry_attempts: []`,
  - a new per-step field `original_status` that carries the prior status string (one of `"ok"`, `"cached"`, `"conditionally_skipped"`, `"skipped"`).
  - Its prior `output.json` (if present on disk under the prior run dir) is copied into the new run's step dir and parsed as if the step had produced it this run, so downstream `${step.NAME.output.KEY}` references still resolve. If the prior directory is missing the file, the step is inherited without structured outputs.
* If its prior `status` was `failed` or `cancelled`, the step is re-scheduled exactly as if it were a fresh run — including re-running its `needs:` closure when those dependencies were also `failed`/`cancelled`. Retry and `when:` semantics apply normally.

Steps present in the expanded graph but absent from the prior report (e.g., newly resolved foreach cells) are run as if in a fresh run; steps present in the prior report but absent from the current expansion are silently ignored.

### New status: `inherited`

* Per-step only. Never the global run status.
* Treated the same as `ok` / `cached` / `conditionally_skipped` when evaluating dependent readiness: a dependent whose `needs:` are all terminal including `inherited` is eligible to run.
* Not included in `order_attempted` (the step was not started this run).
* Not included in `cache_hits` or `cache_misses`.

### Events and report fields

* Upon load, before any step considers scheduling (and before `on_start`), the orchestrator emits `run_resumed`:

  ```
  {"ts":"...","event":"run_resumed","run_id":"<new>","resumed_from":"<prior>","inherited_steps":[...],"rerun_steps":[...]}
  ```

  where `inherited_steps` is the lexicographically sorted array of expanded step names that will be carried forward with `status: "inherited"`, and `rerun_steps` is the lexicographically sorted array of expanded step names that will be re-executed in this run. This event replaces the usual `run_started` in the `events.ndjson` stream — a resumed run emits only `run_resumed`, not `run_started`.

* `report.json` gains one new top-level field, `resumed_from`, which is the string prior-run-id when the run was started via `--resume`, and `null` otherwise. The field is always present.

### Hooks and cache on resume

* `on_start` fires on a resumed run (same contract as a fresh run). An `on_start` failure aborts the run exactly as before; inherited entries in the report are preserved with their `inherited` status (not cancelled), but every non-inherited pending step is marked `cancelled`.
* `on_success` / `on_failure` fire on the resumed run's global status as usual.
* Cache lookup continues to work for re-run steps; a step that was `failed` in the prior run may legitimately become `cached` in the resume run if its cache entry exists.

## Correction C1 — clarification: `--only-step` / `--skip-step` accept expanded cell names (previously ambiguous)

Round 1 showed `--only-step build` for base steps and said "a base name is shorthand for all of its cells". It did not explicitly state the inverse: that an expanded cell name such as `build[os=linux]` is *also* a valid value for `--only-step` and `--skip-step`. Round 3 makes this explicit:

* Every name that appears in the *expanded* graph — whether it is the original non-matrix step name, the base name of a matrix step (used as a cell-group shorthand), or a specific expanded cell name like `build[arch=amd64,os=linux]` — is a legal value for `--only-step` and `--skip-step`.
* When the passed value exactly matches an expanded cell name it resolves to that single cell (not the base-name shorthand).
* The closure computation and subsequent scheduling then proceed exactly as before.
* A value that does not match either an expanded name or a base-group name is an unknown-reference error (exit 3).

Combined with the existing rule that expanded cell axis-value pairs are emitted in alphabetical axis order separated by commas with no spaces, the precise string a caller must pass to refer to one cell is unambiguous: it is the exact string reported in `inspect.steps` / `report.steps`.

## Recap of new fields and events

Report top-level additions:

* `hooks` — object with three keys as described above.
* `step_outputs` — object mapping expanded step names to their parsed `output.json`. Always present; `{}` when nothing was produced.
* `resumed_from` — prior run id when this run was started via `--resume`, else `null`. Always present.

Per-step additions:

* `retry_attempts` — list of integer delays used between attempts (possibly empty, always present).
* `original_status` — only on entries where `status: "inherited"`; the prior run's terminal status for the step.

Events:

* `step_started` now carries `retry_delay_ms` on retry attempts (attempt >= 2 only).
* `step_conditionally_skipped` — new record kind for F13.
* `hook_started`, `hook_finished` — new record kinds for F14.
* `step_foreach_expanded` — new record kind for F15.
* `step_output_loaded` — new record kind for F16.
* `run_resumed` — new record kind for F17 (replaces `run_started` on resumed runs).

New statuses:

* `conditionally_skipped` — per-step only. Never the global run status. (F13)
* `inherited` — per-step only. Never the global run status. (F17)
* `skipped` with `reason: "empty_foreach"` for the empty base step, or `reason: "parent_empty_foreach"` for its downstream dependents — per-step only. (F15)

All pre-existing per-step fields (`status`, `attempts`, `exit_code`, `duration_ms`, `started_at`, `ended_at`, `cache_key`, `error`) and top-level fields (`run_id`, `workflow_file`, `started_at`, `ended_at`, `total_duration_ms`, `max_parallel`, `status`, `steps`, `order_attempted`, `cache_hits`, `cache_misses`, `resource_stats`) retain their round-1/round-2 meaning.

## Edge cases

* A step with `retry: {count: 0}` is legal; it means one attempt with no retry. It is equivalent to `retries: 0`.
* A step with `retry.count > 0` but an attempt that succeeds on try 1 records `retry_attempts: []` — no delay was slept.
* `when` evaluated on a matrix-expanded step uses *that cell's* `FLOWR_MATRIX_*` builtins, so `when: "${FLOWR_MATRIX_os} == 'linux'"` conditionally skips only the non-linux cells.
* A conditionally-skipped step that declared `inputs`/`outputs` has no `cache_key` file on disk. Cache is not consulted for it.
* A hook exit code of 0 always means success. A hook that triggers an interpolation error at parse time is exit 4 before the run begins; the run directory is not created.
* If `on_start` fails the run, `on_failure` is NOT executed afterward. Only one of the two completion hooks runs per run, and `on_start` aborting short-circuits both.
* Hooks obey the same timestamp format (RFC-3339 UTC, three fractional digits) for their event records.
* `retry_delay_ms` inside the events log is always a non-negative integer. Zero is a legal value (e.g. `retry.backoff: fixed, initial_ms: 0`).
* A `foreach:` step whose `items` resolves to a single item still expands into one cell named `<base>[idx=0]`. There is no optimization that collapses single-item `foreach` into a plain step.
* A `foreach:` step that references `step.NAME.output.KEY` where the producer did not write `output.json`, or where `KEY` is absent from the object, fails at expansion time with `error: "missing_step_output"`; its halt/continue semantics follow the consumer's `on_failure`.
* `${step.NAME.output.KEY}` inside a foreach cell that also uses `FLOWR_FOREACH_ITEM` is resolved before the command launches. Both kinds of builtin substitution can coexist in the same string.
* On `--resume`, an inherited step's `output.json` is copied byte-for-byte from the prior run dir if present; otherwise the inherited step appears without structured outputs, and any downstream reference fails with `missing_step_output` at launch.
* `run_resumed` is emitted exactly once per resumed run and never coexists with `run_started` in the same `events.ndjson` file.
