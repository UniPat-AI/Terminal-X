# flowr — named locks, run comparison, and static linting

Extend the `flowr` orchestrator with three new feature families. Nothing specified in rounds 1 through 5 changes; this round is pure extension. In particular, all of the following continue to hold without regression:

* validation rules and exit codes (`0`/`1`/`2`/`3`/`4`/`5`) with their precise boundaries,
* matrix expansion, `${VAR}` four-tier interpolation, and deferred `${step.NAME.output.KEY}` resolution,
* scheduling with `--max-parallel`, lexicographic tie-breaking, and resource reservations,
* graceful cancellation (SIGTERM, 500 ms grace, SIGKILL),
* content-addressed caching (`--no-cache`, `flowr cache prune`) with cache-key computation that uses the *redacted* form of secret values,
* pipelined `pipe:` commands, workflow snapshot, and `flowr replay`,
* retry policies (F12), conditional `when:` (F13), workflow hooks (F14),
* `foreach:` dynamic fan-out (F15) with `step_foreach_expanded` / `step_skipped reason=empty_foreach`,
* structured step outputs `${step.NAME.output.KEY}` (F16) and the single-`output` producer file `.flowr/runs/<id>/steps/<name>/output.json`,
* `--resume <prior_run_id>` (F17) with the per-step `inherited` status and `original_status`,
* secrets (F18) with textual, cache-key-aware redaction,
* artifacts (F19) with the `missing_output` > `missing_step_output` > `missing_artifact` downgrade precedence, and the C2-tightened `path` normalization rules,
* `flowr run --dry-run` (F20) with its `plan.json` schema, including the F21 `timeout_ms` and F22 `params` additions,
* per-step deadlines `timeout_ms:` (F21) with the `step_timeout` event and the `error: "timeout"` classification slotted between `bad_output_json` and `<none>`,
* CLI parameter overrides `--param KEY=VAL` (F22) with the `run_params` event and the secret/builtin shadowing rules,
* the static `flowr graph <workflow.yaml>` subcommand (F23).

The R6 features layer on top. Workflows written against any earlier round keep running unchanged; reports produced by older workflows carry the new top-level fields with neutral values. Throughout this round the singular noun `output` continues to refer to the F16 per-step `output.json` mechanism.

## F24 — Named locks (`locks:` and `lock:`)

A workflow may declare, alongside `env:`, `resources:`, `hooks:`, and `secrets:`, an optional top-level block:

```yaml
locks:
  deploy_slot: {mode: exclusive}
  readonly_db: {mode: shared, capacity: 3}
```

Steps acquire declared locks via a new per-step field `lock:` (singular) or `locks:` (plural list). The scheduler must serialise conflicting acquisitions across the expanded graph.

### Declaration rules

* The top-level key is `locks` (plural). When present it must be a mapping from lock name to a lock spec. Lock names match `^[A-Za-z_][A-Za-z0-9_]*$`; invalid names are a validation error (exit 4) with message `invalid lock name: <NAME>`.
* Each lock spec must be a mapping with exactly the keys allowed below. Unknown keys → exit 4 with message `unknown lock spec key: <KEY>`.
  * `mode` is required. Must be the literal string `exclusive` or `shared`. Anything else → exit 4: `invalid lock mode: <VAL>`.
  * `capacity` is optional and only permitted when `mode: shared`. When present it must be an integer `>= 1`. Default when omitted is `1`. Declaring `capacity` on an `exclusive` lock → exit 4: `capacity not permitted on exclusive lock: <NAME>`. A `shared` lock with `capacity: 1` is legal (it just means the lock still serialises holders).
* Duplicate lock names within `locks:` → exit 4: `duplicate lock: <NAME>`.
* The `locks:` block is optional. Omitting it, or declaring it as `{}`, means no named locks exist.

### Per-step acquisition

```yaml
steps:
  - name: deploy
    cmd: "./deploy.sh"
    lock: deploy_slot          # singular — shorthand for a single exclusive acquisition

  - name: report
    cmd: "./report.sh"
    locks:
      - {name: readonly_db, mode: shared}
      - {name: deploy_slot, mode: exclusive}
```

* `lock:` (singular) and `locks:` (plural) are mutually exclusive on the same step. Declaring both → exit 4: `lock and locks are mutually exclusive on step: <step>`.
* Singular `lock:` must be a non-empty string naming a declared lock. It is shorthand for `locks: [{name: <that>, mode: exclusive}]`. If the declared lock's `mode` is `shared`, the shorthand still acquires the lock in `exclusive` mode (the shorthand is a promise about intent, not a mirror of declaration).
* Plural `locks:` must be a list of mappings with keys `name` and `mode` only. Each:
  * `name` must refer to a declared top-level lock. Unknown name → exit 4: `unknown lock reference: <NAME>`.
  * `mode` must be `exclusive` or `shared`. A step asking for `shared` access to a lock declared as `exclusive` is a validation error (exit 4): `cannot request shared mode on exclusive lock: <NAME>`. A step asking for `exclusive` access to a `shared` lock is *legal* — the acquisition simply takes the entire capacity for the duration of the attempt.
  * Duplicate names within one step's `locks:` → exit 4: `duplicate lock on step: <NAME>`.
* `lock:`/`locks:` compose unchanged with matrix and `foreach:` expansion: every expanded cell independently participates in lock acquisition using the cell's expanded name as the holder identity.

### Runtime semantics

When the scheduler is about to launch a step attempt (after its `needs:` are terminal and after the F16 second-pass interpolation but before the step process is spawned):

1. It computes the step's lock request set: for plural form, the declared list in order; for singular form, the one-element list described above; for no lock declaration, the empty set.
2. If the request set is empty the step launches immediately (subject only to `--max-parallel` and resource reservations).
3. Otherwise the scheduler attempts to acquire **all** requested locks atomically under a workflow-wide mutex. Requests within one step are sorted by lock name ascending before the acquisition attempt — so two steps that each request the pair `{A, B}` always acquire in the same order and cannot deadlock against each other.
4. An `exclusive` request conflicts with any other holder (exclusive or shared). A `shared` request conflicts with any held `exclusive` request and with any `shared` holder once total shared holders have reached the lock's `capacity`.
5. If any lock in the request set is currently unavailable, acquisition fails atomically (no partial holding). The step remains ready but unlaunched. The scheduler picks the next step that *is* launchable under current holdings (still respecting `--max-parallel`, resource reservations, and lexicographic tie-breaking among lexicographically equal candidates) and retries the blocked step the next time a lock is released.
6. Locks are released the instant the step process exits (or the pipeline's last stage exits, or the attempt is reaped by F21 timeout, or the attempt is cancelled by SIGKILL after hooks cancel the run). Release happens before the next-scheduling decision — two waiters can run back-to-back in the same decision tick.
7. Each *retry* attempt re-acquires locks from scratch: the attempt's locks are released between the attempt's `step_finished` and the backoff sleep; the next attempt must re-acquire before launching. Retry delay therefore never counts against lock ownership.
8. A `conditionally_skipped` step never attempts acquisition; neither do `inherited` (F17), `cached`, or `skipped` steps. Locks are a live-run concern.
9. A `foreach:` cell acquires locks per-cell. Two cells of the same `foreach:` step that both declare `lock: deploy_slot` serialise against each other the same way two unrelated steps would.
10. Locks are scoped to the current `flowr run` invocation only. There is no cross-process coordination, no filesystem lockfile, and no persistence across runs.

### Deadlock detection

The scheduler performs deadlock detection whenever *every* remaining runnable step is blocked waiting for at least one lock (i.e. the set of ready steps is non-empty but none can acquire its full request set, and there is at least one lock currently held). When this state is reached:

* The run transitions to global `status: "failed"` with exit code `1` and emits a new event:

  ```
  {"ts":"...","event":"lock_deadlock","blocked":["<step>",...],"holders":{"<lockname>":{"mode":"exclusive","holder":"<step>"}}}
  ```

  * `blocked` is the lexicographically sorted list of expanded-step names that are ready-but-stuck. It is never empty when this event fires.
  * `holders` is a mapping from lock name to a descriptor. For `exclusive` locks the descriptor is `{mode: "exclusive", holder: "<step>"}` with a single `holder` string. For `shared` locks with one or more holders the descriptor is `{mode: "shared", holders: ["<step>", ...]}` (note `holders` plural key instead of `holder`). Only locks currently held *and* blocking at least one member of `blocked` appear.
* Every blocked step is marked `failed` with `error: "lock_deadlock"` (new literal); `attempts: 0`, `exit_code: null`, `duration_ms: 0`, `started_at: null`, `ended_at: null`. Its `retry_attempts` is `[]`. Its `timed_out` is `false`.
* Every currently-running step is left to finish normally. The `on_failure` hook runs as usual after the live set drains.
* `lock_deadlock` is the only way a deadlock manifests — the scheduler never silently hangs. The check is performed after every scheduling decision where at least one ready step has a non-empty lock request.

The error-precedence chain now reads:

```
missing_output > missing_step_output > missing_artifact > bad_output_json > timeout > lock_deadlock > <none>
```

`lock_deadlock` therefore *loses* to any produced-output error on a step that reached its post-execution path — but in practice a deadlocked step never runs, so those errors cannot co-occur.

### Per-step report additions

Every step entry in `report.json` and `steps/<name>/meta.json` gains two new fields, always present:

* `locks_requested` — list of objects `[{name, mode}, ...]` in the lexicographic order described above. `[]` when the step declared no locks or was inherited/cached/skipped/conditionally_skipped.
* `locks_wait_ms` — integer milliseconds this step spent blocked on lock acquisition across all its attempts (the wait time between being "ready" and being "spawned"). `0` when the step held zero locks or never had to wait. On a matrix/foreach cell the counter is per-cell.

### Run-level report addition

```json
"locks_summary": {
  "declared": ["deploy_slot", "readonly_db"],
  "acquisitions": 7,
  "total_wait_ms": 1240,
  "deadlocked": false
}
```

* `declared` is the sorted list of top-level declared lock names. `[]` when no `locks:` block.
* `acquisitions` counts the number of successful full-set acquisitions across the run (one per attempt that actually launched, regardless of how many locks in the set).
* `total_wait_ms` is the sum of every step's `locks_wait_ms`.
* `deadlocked` is `true` iff a `lock_deadlock` event fired during this run.

On a `--resume` run, the counters reflect live-run activity only; `inherited` steps contribute `0`.

### Events recap for F24

```
{"ts":"...","event":"lock_acquired","step":"<expanded_name>","locks":[{"name":"A","mode":"exclusive"},{"name":"B","mode":"shared"}],"wait_ms":123}
{"ts":"...","event":"lock_released","step":"<expanded_name>","locks":[{"name":"A","mode":"exclusive"},{"name":"B","mode":"shared"}]}
```

* `lock_acquired` is emitted immediately before the corresponding `step_started` when the step actually held at least one lock. Steps with empty request sets emit no lock events.
* `lock_released` is emitted immediately after `step_finished` of the owning attempt (for retry attempts, a release/acquire pair brackets each attempt independently).
* Both events' `locks` array is in the same lexicographic-by-name order used for acquisition.
* `lock_deadlock` is emitted at most once per run.

### Dry-run and graph integration

* In `--dry-run` (F20), each `plan.steps[*]` entry gains `locks_requested`, with the same shape as the report field. `plan.json` gains a top-level field `"locks_declared": [sorted names]` mirroring `locks_summary.declared`.
* In `flowr graph` (F23), node label and shape are unchanged, but each pair of steps whose lock request sets conflict (at least one lock requested by both steps in incompatible modes — `exclusive` vs anything, or `shared` vs `shared` when the lock's capacity is exceeded by the pair) gains an extra *implicit* edge drawn with `style="dotted"`. The direction of an implicit edge is from the lexicographically smaller step name to the lexicographically larger one. Implicit edges are emitted after the `needs:`-derived edges, sorted lexicographically by `(from, to)`. When two steps already have a direct `needs:` edge in either direction, no additional dotted edge is drawn for the same pair.

## F25 — `flowr diff <runA> <runB>`

A new top-level subcommand `flowr diff <runA_run_id> <runB_run_id>` compares two existing run directories and emits a structured JSON diff to stdout. The subcommand is additive: it does not execute any step, does not consult the cache, does not create a new run directory, and does not write anywhere under `.flowr/runs/`.

### Invocation

```
flowr diff <runA_run_id> <runB_run_id> [--only-step NAME]... [--skip-step NAME]...
```

* Exactly two positional arguments are required. Missing or extra positional args → exit 4: `flowr diff requires exactly two run ids`.
* Each id must correspond to an existing directory `.flowr/runs/<id>/` that contains both `report.json` and `workflow.yaml.snapshot`. A missing directory, or a directory missing either file, → exit 5: `cannot read run: <id>`.
* `<runA_run_id>` and `<runB_run_id>` must be distinct. Passing the same id twice → exit 4: `flowr diff requires two distinct run ids`.
* `--only-step` / `--skip-step` use the same validation rules as `flowr run`: an unknown expanded/base-name value → exit 3. Closure is computed independently against each run's report — a step that exists in only one of the runs is still included in the diff under the *asymmetric* sections below when it survives the closure in the run it lives in.
* Unsupported flags in this subcommand (`--no-cache`, `--max-parallel`, `--slots`, `--resume`, `--dry-run`, `--param`) → exit 4: `unsupported flag for diff: <flag>`.

### Output schema

`flowr diff` prints a single JSON object (two-space indent, trailing newline) to stdout and exits:

* `0` when both runs loaded successfully and the diff was emitted (regardless of whether any differences were found).
* `3` for unknown `--only-step`/`--skip-step`.
* `4` for other validation errors.
* `5` when a run directory or required file is unreadable.

Exact shape:

```json
{
  "run_a": "run-abc",
  "run_b": "run-def",
  "status": {"a": "ok", "b": "failed"},
  "total_duration_ms": {"a": 1234, "b": 2345, "delta_ms": 1111},
  "steps": {
    "common": {
      "build[os=linux]": {
        "status":      {"a": "ok",     "b": "cached"},
        "exit_code":   {"a": 0,        "b": null},
        "duration_ms": {"a": 800,      "b": 0,   "delta_ms": -800},
        "attempts":    {"a": 1,        "b": 0},
        "cache_key":   {"a": "abc...", "b": "abc...", "changed": false},
        "timed_out":   {"a": false,    "b": false},
        "error":       {"a": null,     "b": null}
      }
    },
    "only_in_a": ["deploy[os=linux]"],
    "only_in_b": ["lint"]
  },
  "artifacts": {
    "common": {
      "build[os=linux]::binary": {
        "size":   {"a": 2048, "b": 2048, "changed": false},
        "sha256": {"a": "<hex>", "b": "<hex>", "changed": false}
      }
    },
    "only_in_a": ["build[os=linux]::extra.txt"],
    "only_in_b": []
  },
  "params":         {"only_in_a": {"REGION": "us-east-1"}, "only_in_b": {}, "changed": {"DEPLOY_TARGET": {"a": "prod", "b": "staging"}}},
  "secrets":        {"declared": {"a": ["API_KEY"], "b": ["API_KEY", "GITHUB_TOKEN"]}},
  "cache_summary":  {"hits": {"a": 3, "b": 1, "delta": -2}, "misses": {"a": 0, "b": 2, "delta": 2}},
  "timeouts_summary": {"total": {"a": 0, "b": 1, "delta": 1}},
  "artifacts_summary": {"collected": {"a": 4, "b": 4, "delta": 0}, "missing_required": {"a": 0, "b": 0, "delta": 0}},
  "locks_summary":  {"acquisitions": {"a": 2, "b": 3, "delta": 1}, "total_wait_ms": {"a": 0, "b": 250, "delta": 250}, "deadlocked": {"a": false, "b": false}}
}
```

Rules:

* Every top-level key in the schema above is always present, even when both runs are otherwise identical. Missing fields become `{}` or neutral values (e.g. `"steps.common": {}`, `"artifacts.only_in_a": []`).
* `steps.common` contains one entry per expanded step name that appears in *both* runs' `report.steps`. Keys are sorted lexicographically in the emitted JSON. The inner object lists every field the diff compares; each field's inner object always contains `a` and `b` keys. `delta_ms`/`delta`/`changed` are included exactly on the fields shown above — no extras. `error` is compared as strings; `null` in one and a string in the other is a difference but is not flagged with a `changed` key (the two differing values speak for themselves).
* `steps.only_in_a` / `only_in_b` are the sorted lists of expanded step names present in one report but not the other.
* `artifacts.common` is keyed by the composite string `"<step>::<artifact_name>"` covering every artifact entry that exists in *both* runs' per-step `artifacts` lists with the same `name` under the same expanded step. `only_in_a`/`only_in_b` catch the asymmetric set.
* `params.only_in_a` is a map `KEY -> VAL` for params declared in run A but not run B. `changed` covers keys present in both with differing values.
* `secrets.declared` reports each run's sorted declared set; no value comparison happens (values are not persisted in reports).
* Summary sections (`cache_summary`, `timeouts_summary`, `artifacts_summary`, `locks_summary`) each always carry all three derived deltas. When the corresponding R-feature's top-level field is absent from an older report (a report produced by a workflow that ran before the feature existed), the missing side is treated as the feature's neutral value (`0`, `[]`, `false`) for the purpose of the delta. This guarantees `flowr diff` can compare an R4-era run against an R6-era run without failing.
* A report that fails to parse as JSON → exit 5 with `cannot read run: <id>`.

`flowr diff` never writes `events.ndjson` or a `report.json`. The stdout emission and the exit code are the only side effects.

### Interaction with `--only-step` / `--skip-step`

* Closures are computed per run. A step appearing in only one run's surviving closure lands in that run's `only_in_*` list; it never appears in `common`.
* `--skip-step` applied to a name that does not exist in either run is still an exit-3 error. Step closures reuse the same unknown-reference rule as `flowr run`.

## F26 — `flowr lint <workflow.yaml>`

A new top-level subcommand performs *static* analysis and emits non-fatal warnings as JSON. Unlike `flowr run`'s validation path (which uses exit 4 for anything short of a valid workflow), `flowr lint` is a strictly additive surface: it never replaces or weakens validation.

### Invocation

```
flowr lint <workflow.yaml> [--format json|text] [--strict-warnings] [--param KEY=VAL]...
```

* `<workflow.yaml>` is mandatory. Missing or unreadable → exit 5 with message `cannot read workflow: <path>`.
* Every validation error that `flowr run` would raise at exit `2`/`3`/`4` is *also* raised by `flowr lint` with the same exit codes and messages — a workflow that does not validate cannot be linted. The new exit-7 behavior below only applies to validly-parsing workflows.
* `--format` defaults to `json`. Accepted values are `json` and `text`. Other values → exit 4: `invalid --format: <value>`.
* `--strict-warnings` is a boolean flag. When supplied, and the lint run produces at least one warning, the process exits `7` instead of `0`. When absent, warnings never change the exit code.
* `--param KEY=VAL` is accepted with the same validation rules as `flowr run` / `flowr graph`. Params are threaded through interpolation so that warnings that depend on resolved values (rule `LINT008` below) reflect the intended run-time environment.
* Unsupported flags (`--no-cache`, `--max-parallel`, `--slots`, `--resume`, `--dry-run`, `--only-step`, `--skip-step`) → exit 4: `unsupported flag for lint: <flag>`.

### Exit codes

| Code | Meaning |
|------|---------|
| `0`  | Workflow parses, validates, and lint completes. Warnings may or may not be present. |
| `2`  | Cycle in the expanded graph (identical to `flowr run`). |
| `4`  | Validation error or CLI-parse error. |
| `5`  | Workflow file unreadable. |
| `7`  | `--strict-warnings` was passed and at least one warning fired. *New in F26.* |

### Warning rules

The analyzer emits zero or more *warnings*, each identified by a stable rule id matching `^LINT\d{3}$`. The minimal rule set for R6 is:

| Rule   | Severity | Fires when |
|--------|----------|-----------|
| `LINT001` | `warning` | A step declares `retries: N` (scalar form from R1) with `N >= 1`. Suggests migrating to structured `retry:` (F12). |
| `LINT002` | `warning` | A step declares `inputs:`/`outputs:` (R2 caching) but has no `needs:` and its `cmd`/`pipe` strings contain no `${VAR}` / `${secret.NAME}` / `${step.NAME.output.KEY}` interpolation. Its cache key depends only on literal cmd bytes — highlights cache entries that will never meaningfully change across runs. |
| `LINT003` | `warning` | A step declares `timeout_ms:` with an integer in the open range `(0, 100)`. Such deadlines almost always race process spawn. `timeout_ms: 0` (the "disabled" sentinel) does not fire this rule. |
| `LINT004` | `warning` | A `foreach:` step declares `items: "${VAR}"` where `VAR` is not set in workflow `env:`, any `--param` supplied to lint, or the parent process env at lint time. The step will fail at run time; lint surfaces it earlier. |
| `LINT005` | `warning` | A step requests a lock in `shared` mode against a lock whose `capacity` is `1`. Suggests declaring it `exclusive` or raising capacity. |
| `LINT006` | `warning` | A step declares `artifacts:` with `required: true` for a `path` that is also declared under the same step's `outputs:` (R2 caching). The artifact check duplicates the output check. |
| `LINT007` | `warning` | A workflow declares `secrets:` with a name that does not appear in any interpolated `${secret.NAME}` token across all cmd/pipe/env/when strings after first-pass interpolation. The secret is declared but unused. |
| `LINT008` | `warning` | A step's fully-interpolated `cmd` (after `--param` resolution; `${step.NAME.output.KEY}` tokens left verbatim) contains the substring of a declared secret's non-empty raw value. Indicates a likely accidental leak of the secret into the *declared* cmd — which then gets redacted, but the workflow author probably did not intend it. |
| `LINT009` | `warning` | A `matrix:` axis has exactly one value. Collapses to a plain step and reduces readability. |
| `LINT010` | `warning` | A workflow declares a top-level lock that is not referenced by any step's `lock:` or `locks:`. The lock is declared but unused. |

Rules fire deterministically. Two invocations on the same file with the same `--param` set must emit the same warnings in the same order.

### JSON output shape

With `--format json` (default):

```json
{
  "workflow_file": "<absolute path>",
  "rules_checked": ["LINT001","LINT002","LINT003","LINT004","LINT005","LINT006","LINT007","LINT008","LINT009","LINT010"],
  "warnings": [
    {"rule":"LINT001","severity":"warning","step":"flaky","message":"scalar retries: 3 should migrate to retry: { count: 3 }"},
    {"rule":"LINT007","severity":"warning","step":null,"message":"declared secret unused: API_KEY"}
  ],
  "summary": {"warnings": 2, "errors": 0}
}
```

* `rules_checked` is the sorted list of every rule id the analyzer considered this run — this is *always* the complete ten-item list above, regardless of how many warnings fired. A future round may extend the list; older tooling must accept unknown rule ids.
* `warnings` is ordered: (1) by rule id ascending, (2) within a rule, by step expanded name (lexicographic), with `step: null` warnings (workflow-level) listed first within their rule group. One entry per rule-firing — the same rule on two different steps produces two entries.
* `step` is the expanded step name the warning applies to, or `null` for workflow-level warnings.
* `summary.errors` is always `0` in a successful `flowr lint`; lint only emits warnings. Hard errors exit the process without producing the JSON envelope.
* The JSON document is printed with two-space indentation and a single trailing newline.

### Text output shape

With `--format text`:

* One line per warning: `<rule>:<step|-> <message>`, where `<step|->` is the expanded step name or the literal single character `-` for workflow-level warnings. The separator between rule/step and message is a single space.
* After all warning lines, a blank line, then a trailer line `summary: warnings=<N>`.
* No trailing extra whitespace.

### Composition with other subcommands

* `flowr lint` never writes to `.flowr/`. It does not create a run directory, snapshot, or any log.
* A workflow that passes `flowr lint` with zero warnings is **not** guaranteed to run successfully — lint is static. Runtime concerns (lock deadlock, timeouts firing, missing artifacts on disk, etc.) remain the province of `flowr run`.
* A workflow that fails `flowr lint` with an exit-4 validation error is guaranteed to fail `flowr run` with the same exit code and message — the two paths share the same validator.
* `flowr lint` with `--strict-warnings` and exit `7` is intended for CI/pre-commit integration. Because exit `7` is a new code, existing CI that treated any non-zero as failure still works by default; existing CI that dispatched on specific exit codes continues to see `4` for validation errors.

## Recap of new fields, events, and CLI surface

Top-level `report.json` additions:

* `locks_summary` — `{declared: [sorted], acquisitions: int, total_wait_ms: int, deadlocked: bool}`.

Per-step `report.json` additions (always present, neutral values on non-executed entries):

* `locks_requested` — list of `{name, mode}` in the lex-sorted acquisition order.
* `locks_wait_ms` — integer milliseconds waited before acquiring locks across all attempts of this step.
* `error: "lock_deadlock"` — new literal, placed at the documented rank in the precedence chain.

New `events.ndjson` record kinds:

* `lock_acquired` — per step-attempt that held at least one lock.
* `lock_released` — paired with the above.
* `lock_deadlock` — at most once per run.

New CLI subcommands and flags:

* `flowr run` steps may declare `lock:` (singular) or `locks:` (plural).
* Workflows may declare a top-level `locks:` block.
* `flowr diff <runA> <runB> [--only-step] [--skip-step]` — structured diff of two existing run dirs. Exit 0/3/4/5 per the schema.
* `flowr lint <workflow.yaml> [--format json|text] [--strict-warnings] [--param KEY=VAL]...` — static analyzer. Exit 0/2/4/5/7.

`plan.json` additions in `flowr run --dry-run`:

* Each `plan.steps[*]` entry gains `locks_requested`.
* Top-level `"locks_declared": [sorted names]`.

`flowr graph` additions:

* Dotted edges between steps whose lock requests conflict (as specified in F24).

All previously documented R1–R5 fields, events, statuses, exit codes, precedence chains, and cache semantics retain their earlier meanings. Matrix, foreach, `when:`, resume, secret redaction, artifact collection, timeouts, `--param`, and graph emission compose with F24/F25/F26 exactly as their round documented them. In particular: a deadlocked step never executes and therefore never produces an `output.json` or collects an artifact; a diff between two resumed runs compares `inherited` steps field-by-field just as it does live steps; and a lint warning never causes `flowr run` to fail unless the invoker separately ran `flowr lint --strict-warnings` in their pipeline.
