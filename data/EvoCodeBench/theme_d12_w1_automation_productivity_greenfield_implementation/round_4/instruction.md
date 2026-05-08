# flowr — secrets, artifacts, and dry-run planning

Extend the `flowr` orchestrator with three new feature families that harden it for production-grade workflow observability. All behavior from rounds 1, 2, and 3 continues to hold without regression:

* validation rules and exit codes,
* matrix expansion and `${VAR}` interpolation,
* scheduling with `--max-parallel`, lexicographic tie-breaking, and resource reservations,
* graceful cancellation (SIGTERM, 500 ms grace, SIGKILL),
* content-addressed caching (`--no-cache`, `flowr cache prune`),
* pipelined `pipe:` commands, workflow snapshot, and `flowr replay`,
* retry policies (F12), conditional `when:` (F13), workflow hooks (F14),
* `foreach:` dynamic fan-out (F15), structured step outputs `${step.NAME.output.KEY}` (F16), checkpoint/resume `--resume` (F17), and the C1 clarification.

All new features layer on top. Workflows written against prior rounds keep running unchanged, and their reports gain the new fields with neutral values.

## F18 — Secrets

A workflow may declare a top-level block:

```yaml
secrets:
  keys: [GITHUB_TOKEN, API_KEY]
```

Rules:

* `secrets` is optional. The only permitted key inside it is `keys`. Unknown keys are a validation error (exit 4).
* `keys` must be a list of unique, non-empty strings each matching `^[A-Za-z_][A-Za-z0-9_]*$`. Duplicates or invalid names are a validation error (exit 4).
* For every declared key `NAME`, the orchestrator reads the value from the parent process environment variable of the same name at the beginning of `flowr run`. If the environment variable is unset, the value is treated as the empty string. An empty-string secret value is legal but is never redacted (redaction only applies to non-empty values).
* The only way to reference a secret inside `cmd`, `pipe`, step `env`, workflow `env`, or `when:` is through the dedicated interpolation token `${secret.NAME}`. This token is a separate namespace from `${NAME}`: the bare form `${NAME}` never resolves to a secret value even when `NAME` is a declared secret key.
* Referencing `${secret.NAME}` for an undeclared secret key is a validation error (exit 4) with message `undefined secret: <NAME>`. The four-tier `${NAME}` resolution chain from R1 does not fall through to secrets.
* `${secret.NAME}` tokens are part of the first interpolation pass (alongside `${VAR}`). They are **not** deferred: a `${step.NAME.output.KEY}` value that itself contains the literal substring of a raw secret is still subject to textual redaction on its way to every sink (see below), but secret tokens are never re-evaluated against step outputs.

### Redaction

After every declared secret with a non-empty value is read into memory, the orchestrator builds a redaction table mapping each raw value to the literal string `***`. Before any byte is written to:

* `.flowr/runs/<id>/events.ndjson`,
* `.flowr/runs/<id>/report.json`,
* `.flowr/runs/<id>/steps/<name>/meta.json`,
* `.flowr/runs/<id>/steps/<name>/stdout`, `.flowr/runs/<id>/steps/<name>/stderr`,
* `.flowr/runs/<id>/steps/<name>/output.json` (the F16 structured outputs file is subject to the same textual redaction on read-back into the run before downstream consumers resolve `${step.NAME.output.KEY}`),
* `.flowr/runs/<id>/hooks/<name>.stdout`, `.flowr/runs/<id>/hooks/<name>.stderr`,
* `.flowr/runs/<id>/plan.json` (see F20 below),
* the orchestrator's own stdout and stderr,

every occurrence of every raw secret value is replaced byte-for-byte with `***` (three ASCII asterisks). Replacement is greedy and non-overlapping; the orchestrator processes longer secret values before shorter ones so that a secret which is a substring of another is replaced as a whole first.

Redaction is textual and unconditional: cmd strings, step statuses, retry delays, hook names, resolved `${step.NAME.output.KEY}` substitutions — any appearance of a raw value in any produced artifact is rewritten. Cache-key computation uses the *redacted* form of secret values so that cache keys do not depend on the current runtime secret. Specifically, before the cache key's canonical JSON object is hashed, every secret raw value in the effective env, in the cmd string, and in any resolved `${step.NAME.output.KEY}` value that has been captured into the cmd/env is replaced with `***`.

Redaction applies equally to freshly-executed steps and to the `inherited` steps carried forward by `--resume` (F17): a resumed run's `events.ndjson` contains a redacted snapshot derived from the prior run dir, not a raw copy.

### Report field

`report.json` gains a top-level `secrets` field:

```json
"secrets": {
  "declared": ["API_KEY", "GITHUB_TOKEN"],
  "redactions_applied": 4
}
```

* `declared` is the sorted list of declared secret key names.
* `redactions_applied` is the total count of raw-value replacements the orchestrator performed across all redaction sinks during this run. It is `0` when no secret is declared or when no declared secret has a non-empty value.
* When no `secrets:` block is declared, `declared` is `[]` and `redactions_applied` is `0`.

## F19 — Artifacts

A step may now declare:

```yaml
steps:
  - name: build
    cmd: "mkdir -p out && echo hi > out/binary"
    artifacts:
      - {name: binary,  path: out/binary, required: true}
      - {name: report,  path: out/report.txt, required: false}
```

Rules:

* `artifacts` is optional on a step. Its value must be a list of mappings.
* Every entry must have exactly the keys `name`, `path`, and `required`. Unknown keys are a validation error (exit 4). Missing keys are a validation error (exit 4).
* `name` must match `^[A-Za-z0-9_][A-Za-z0-9_.-]*$` and must be unique within the step. Invalid or duplicate names are a validation error (exit 4).
* `path` must be a non-empty string with no NUL byte and must not begin with `/`. It is interpreted relative to the directory `flowr run` was invoked from. Interpolation does not apply to `path`.
* `required` must be a boolean. Any other type is a validation error (exit 4).
* `artifacts` may be declared on matrix-expanded and `foreach:`-expanded cells: each expanded cell is evaluated independently against its own expanded name. `artifacts:` on a base `foreach:` declaration applies to every resolved cell.

### Collection

After a step finishes with status `ok`, the orchestrator iterates its declared artifacts in the order they appear in the YAML and, for each:

1. Checks whether a regular file exists at `path`. Symlinks that do not resolve to a regular file are treated as missing.
2. If the file exists, copies its contents verbatim to `.flowr/runs/<id>/artifacts/<step_name>/<artifact_name>`. The destination parent directory is created as needed.
3. If the file is missing and `required: true`, the step's final status in the report is *downgraded* to `failed`, a new per-step field is emitted: `"error": "missing_artifact"`. The F19 downgrade takes priority over every other error condition except `missing_output` from R2 and `missing_step_output` from F16, which still win when both are applicable (order of precedence: `missing_output` > `missing_step_output` > `missing_artifact`).
4. If the file is missing and `required: false`, no artifact file is copied; the step still reports the entry in its per-step `artifacts` list with `present: false`, `size: 0`, `sha256: null`.

For every declared artifact (whether collected or not), the orchestrator emits an entry in the per-step `artifacts` list in the report:

```json
"artifacts": [
  {"name": "binary", "path": "out/binary", "required": true,  "present": true,  "size": 3, "sha256": "<hex>"},
  {"name": "report", "path": "out/report.txt", "required": false, "present": false, "size": 0, "sha256": null}
]
```

Cached, skipped, cancelled, conditionally-skipped, and `inherited` (F17 resume) steps record `artifacts: []` even when the step declaration contained artifact entries — artifact collection is a live-run side effect and is never replayed from a prior run.

### Events

A new event kind is appended for every *collected* artifact, in the order collection happens within a step:

```
{"ts":"...","event":"step_artifact","step":"<expanded_name>","name":"<artifact_name>","path":"<original_path>","size":<int>,"sha256":"<hex>"}
```

The event is emitted after `step_finished` for that step and before any subsequent step's `step_started`. Missing required artifacts do not emit this event (they produce the `missing_artifact` downgrade instead); missing optional artifacts do not emit this event either.

### Run-level recap

`report.json` gains a top-level `artifacts_summary` field:

```json
"artifacts_summary": {
  "collected": 5,
  "missing_optional": 1,
  "missing_required": 0
}
```

All three integers are `0` when no step declares any artifact. On a `--resume` run the counters reflect only live-run collections in this resumed run — inherited steps contribute `0` to every counter.

## F20 — `flowr run --dry-run`

`flowr run` gains a boolean flag `--dry-run`. When supplied:

* The orchestrator parses and validates the workflow exactly as if `--dry-run` were absent (all validation and structural errors still apply with the same exit codes `2`, `3`, `4`).
* If validation succeeds, the orchestrator prints a single JSON object (two-space indent, trailing newline) to stdout and exits `0`. No step command is executed. No hook runs. No cache entry is read or written. No artifacts are collected. The run directory `.flowr/runs/<run_id>/` is still created and contains exactly two files: `plan.json` (verbatim bytes of what was printed on stdout) and `workflow.yaml.snapshot`. No `events.ndjson`, no `report.json`, no `steps/` tree.

The JSON plan schema:

```json
{
  "run_id": "run-...",
  "workflow_file": "<absolute path>",
  "max_parallel": 4,
  "resources": {"cpu": 0, "memory_mb": 0},
  "steps": [
    {
      "name": "build[arch=amd64,os=linux]",
      "cmd":  "echo ok",
      "pipe": null,
      "needs": [],
      "uses": {"cpu": 0, "memory_mb": 0},
      "cacheable": false,
      "cache_key": null,
      "cache_hit_projected": false,
      "when": null,
      "when_result": null,
      "retry_policy": {"count": 0, "backoff": "fixed", "initial_ms": 100, "max_ms": 0, "jitter": false},
      "artifacts": []
    }
  ],
  "layers": [["a"], ["b", "c"]],
  "hooks": {
    "on_start":   {"declared": true,  "cmd": "mkdir -p .flowr/logs"},
    "on_success": {"declared": false, "cmd": null},
    "on_failure": {"declared": false, "cmd": null}
  },
  "secrets": {"declared": ["API_KEY"]}
}
```

Notes on the plan:

* `steps` is in the same order as `inspect.steps`: base step positions, cells in lex order within each base. Every expanded matrix cell has exactly one entry. `foreach:` steps that have not yet been resolved (no prior run dir seeding them) appear as a single entry under their base name with `cmd` left in its pre-foreach form and `needs` from the base declaration — `--dry-run` does not execute the base step to resolve the list.
* `cmd` is the fully-interpolated final string (after `${VAR}` and `${secret.NAME}` substitution and secret redaction). `${step.NAME.output.KEY}` references are left verbatim in the plan when the producing step has not actually run (i.e. `--dry-run` never launches anything), so consumers that reference producer outputs print the raw `${step.NAME.output.KEY}` token in their `cmd`. For a pipelined step, `cmd` is `null` and `pipe` is the list of interpolated pipe stages (post-redaction).
* `needs` lists the step's expanded `needs` set after matrix expansion, sorted lex ascending.
* `cacheable` is `true` iff the step declared at least one input or output; `cache_key` is the full key hex when cacheable and `null` otherwise.
* `cache_hit_projected` is `true` iff a current cache entry for this key exists AND every declared output's sha256 matches the stored record — i.e. a fresh `flowr run` with caching enabled would treat this step as `cached`. Steps whose cache key depends on an unresolved `${step.NAME.output.KEY}` reference project `cache_hit_projected: false`.
* `when` is the original pre-interpolation expression string (or `null`); `when_result` is the boolean the expression evaluates to after interpolation (or `null` when the step has no `when`). An invalid `when` (after interpolation) still raises the same validation error as normal runs and aborts `--dry-run` with exit 4. `when:` expressions that reference `${step.NAME.output.KEY}` report `when_result: null` because the producer's output is unresolvable.
* `retry_policy` is the effective normalised policy: for a step with neither `retry:` nor `retries:` it reports `count=0, backoff=fixed, initial_ms=100, max_ms=0, jitter=false`; for a scalar `retries: N` it reports `count=N, backoff=fixed, initial_ms=100, max_ms=0, jitter=false`; for a structured `retry:` block it reports the block verbatim with defaults filled in.
* `artifacts` echoes the step's declared artifact list (`name`, `path`, `required`).
* `layers` is the Kahn-style layered execution order over the expanded graph, exactly as `inspect.order` would report it.
* `hooks` always has all three hook keys; `cmd` is the post-interpolation string when declared, `null` otherwise.
* `secrets.declared` is the sorted list of declared secret names (same as in the live report).

Plan validation errors:

* `--dry-run` combined with `--no-cache` is legal; `cache_hit_projected` is then always reported as `false`.
* `--dry-run` combined with `--resume` is a validation error (exit 4) — a resumed run is about replaying a prior outcome, not projecting a future one.
* Cycles still exit `2`; unknown `--only-step`/`--skip-step` still exit `3`; every other validation error still exits `4`. A plan is only printed when the workflow validates cleanly.
* `--dry-run` combined with `--only-step`/`--skip-step` narrows the `steps` list in the plan to the surviving expanded steps only (the same closure computation as a live run). Steps removed by `--only-step`/`--skip-step` do not appear in `plan.steps` nor in `plan.layers`.

## Recap of new fields and events

Top-level report additions:

* `secrets` — `{declared: [names], redactions_applied: int}`.
* `artifacts_summary` — `{collected, missing_optional, missing_required}`.

Per-step additions:

* `artifacts` — list of `{name, path, required, present, size, sha256}`.
* `error: "missing_artifact"` — appears when a required artifact was missing (mutually exclusive with `missing_output` and `missing_step_output`; `missing_output` wins, then `missing_step_output`, then `missing_artifact`).

New event kind:

* `step_artifact`.

New CLI flag:

* `flowr run --dry-run` — emits `plan.json`, exits 0 on success.

New files:

* `.flowr/runs/<run_id>/plan.json` — only produced by `--dry-run`.
* `.flowr/runs/<run_id>/artifacts/<step_name>/<artifact_name>` — artifact copies.

All prior top-level and per-step fields (including R3's `retry_attempts`, `conditionally_skipped`, hooks records, `foreach` cell entries, per-step `outputs` map populated from `output.json`, `resumed_from`, and the `inherited` status) retain their round-1/2/3 meanings. Secret redaction applies to the bytes written to any of the listed sinks regardless of which round originally specified them, and the new artifacts/dry-run features compose cleanly with foreach, structured outputs, and resume.
