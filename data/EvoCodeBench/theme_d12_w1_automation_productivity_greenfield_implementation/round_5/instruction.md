# flowr — per-step deadlines, CLI parameter overrides, and graph emission

Extend the `flowr` orchestrator with three new feature families and one targeted correction of a previously ambiguous rule. All behavior from rounds 1 through 4 continues to hold without regression:

* validation rules, exit codes (`0`/`1`/`2`/`3`/`4`/`5`), and their precise boundaries,
* matrix expansion, `${VAR}` four-tier interpolation, and deferred `${step.NAME.output.KEY}` resolution (F16),
* scheduling with `--max-parallel`, lexicographic tie-breaking, and resource reservations,
* graceful cancellation (SIGTERM, 500 ms grace, SIGKILL),
* content-addressed caching (`--no-cache`, `flowr cache prune`) with secret redaction applied to cache-key computation,
* pipelined `pipe:` commands, workflow snapshot, and `flowr replay`,
* retry policies (F12), conditional `when:` (F13), workflow hooks (F14),
* `foreach:` dynamic fan-out (F15) with the F15 `step_foreach_expanded` event and the `skipped`/`empty_foreach` form,
* structured step output references `${step.NAME.output.KEY}` (F16) and the single-`output` producer file `.flowr/runs/<id>/steps/<name>/output.json`,
* checkpoint/resume `--resume <prior_run_id>` (F17) with the `inherited` per-step status,
* secrets (F18) with textual redaction that is cache-key-aware,
* artifacts (F19) with the `missing_output` > `missing_step_output` > `missing_artifact` downgrade precedence,
* `flowr run --dry-run` (F20) with its `plan.json` schema.

The R5 features layer on top. Workflows written against any earlier round keep running unchanged; reports produced by older workflows carry the new top-level fields with neutral values. Throughout this round the singular noun `output` refers to the F16 per-step `output.json` mechanism.

## F21 — Per-step deadlines (`timeout_ms:`)

A step may now declare a scalar deadline measured from the instant the step process is spawned:

```yaml
steps:
  - name: slow
    cmd: "./maybe_hangs.sh"
    timeout_ms: 2000
    retry:
      count: 2
      backoff: fixed
      initial_ms: 100
```

### Validation rules

* `timeout_ms` is optional on a step. When present it must be an integer `>= 0`. Any other type, or a negative value, is a validation error (exit 4) with the message `invalid timeout_ms: <value>`.
* A value of `0` is legal and means "no deadline" — behavior identical to the field being absent.
* `timeout_ms` and `retry` compose: the deadline applies to **each attempt independently**, starting at that attempt's spawn. Retry delays (including jitter) are never counted against `timeout_ms`.
* `timeout_ms` applies to plain steps, matrix-expanded cells, foreach-expanded cells, and pipelined `pipe:` steps. When applied to a `pipe:` step, the deadline spans the entire pipeline (from spawn of the first stage to exit of the last).
* `timeout_ms` does not apply to workflow hooks (`on_start`, `on_success`, `on_failure`). Declaring a top-level `timeout_ms` outside a step is a validation error (exit 4): `timeout_ms is only permitted on steps`.
* `timeout_ms` interacts with `when:` exactly like `cmd` does: a conditionally-skipped step never spawns, so its deadline never starts.
* For `--dry-run` (F20), the `steps[*]` entry of `plan.json` gains a new field `timeout_ms` reporting the effective deadline (echoing the declared value, or `0` when unspecified).

### Runtime semantics

When the wall-clock duration of a running attempt reaches `timeout_ms` (while the step process, or its pipeline, is still alive), the orchestrator initiates the existing R1 graceful-cancellation protocol targeting that step: SIGTERM, a 500 ms grace window, then SIGKILL if still running. The attempt's record in `events.ndjson` and `report.json` is as follows:

* The attempt's `step_finished` carries `exit_code` equal to the OS-reported exit code of the process (typically `-15`/`143` or `-9`/`137` depending on which signal reaped it). The orchestrator does not rewrite that field.
* The step record in `report.json` gains a new per-step field `timed_out` (boolean). `true` iff the step's *last* attempt (after retries, if any) was terminated by the timeout path. `false` in every other case.
* The step's `error` field is set to the new literal string `"timeout"`. This error classification is mutually exclusive with every other `error` value. Its position in the error-precedence chain is:

  ```
  missing_output > missing_step_output > missing_artifact > bad_output_json > timeout > <none>
  ```

  i.e. if a step would have been downgraded for any earlier-listed reason, that reason wins and `timed_out` remains `false`. In practice this matters when a step both times out *and* fails to write a required artifact: the step records `error: "timeout"` (the process never reached artifact collection, so `missing_artifact` is not evaluated); but if a step completes successfully with exit 0 within the deadline and then fails the post-run artifact check, `missing_artifact` wins and `timed_out` is `false`.
* `timed_out` is always present on every per-step entry in `report.json` and `steps/<name>/meta.json`. Its value on cached, conditionally-skipped, skipped, inherited, and cancelled entries is always `false`.
* Retries consume attempts normally: a timeout counts as a failure of that attempt. If more retry budget remains, the next attempt starts after the usual retry delay. If the retry budget is exhausted, the step is `failed` with `error: "timeout"`.
* On a foreach or matrix step, `timeout_ms` applies per-cell independently.
* A step terminated by the timeout path must still flush its already-written `stdout`/`stderr` to `.flowr/runs/<id>/steps/<name>/stdout`/`stderr`. Partial writes are not truncated.
* Timeouts are subject to secret redaction like any other sink: nothing new is exempt.

### Events

`events.ndjson` gains a new record kind appended immediately after the attempt's `step_finished` whenever that attempt was terminated by the timeout path:

```
{"ts":"...","event":"step_timeout","step":"<expanded_name>","attempt":<int>,"timeout_ms":<int>,"elapsed_ms":<int>}
```

* `attempt` matches the `attempt` field of the preceding `step_finished`.
* `timeout_ms` echoes the declared deadline that fired.
* `elapsed_ms` is the wall-clock time from the attempt's spawn to the point the orchestrator issued SIGTERM (never less than `timeout_ms`, may be slightly greater due to scheduler granularity).

The event is emitted once per timed-out attempt. A step that times out on every retry therefore emits one `step_timeout` record per attempt.

### Report recap

Top-level `report.json` gains:

```json
"timeouts_summary": {"total": 2, "steps": ["slow", "flaky[os=linux]"]}
```

* `total` is the count of `step_timeout` events emitted during this run (across all steps and attempts).
* `steps` is the lexicographically-sorted list of expanded step names that experienced at least one timeout. The list is deduplicated.
* Both fields are `0`/`[]` when no timeout fires.
* On a `--resume` run, `timeouts_summary` counts only live-run timeouts — `inherited` steps contribute nothing.

## F22 — CLI parameter overrides (`--param KEY=VAL`)

`flowr run` gains a repeatable flag `--param KEY=VAL` that injects named values into the interpolation env used by the run. The flag composes with `--dry-run` (F20) and `--resume` (F17).

### CLI syntax

* `--param` takes exactly one argument of the form `KEY=VAL`. `KEY` must match `^[A-Za-z_][A-Za-z0-9_]*$`; `VAL` is every byte after the first `=`. An empty `VAL` (i.e. `--param FOO=`) is legal and resolves to the empty string. A missing `=` or an empty `KEY` is a CLI-parse error with exit `4` and the message `invalid --param: <raw>`.
* `--param` may be supplied any number of times in one invocation. Duplicated `KEY`s on the same command line are a validation error (exit 4): `duplicate --param key: <KEY>`. The check is case-sensitive and happens before any other validation.
* A `KEY` that collides with a declared secret name (`secrets.keys`) is a validation error (exit 4): `--param shadows declared secret: <KEY>`. This check runs after the workflow is parsed.
* A `VAL` that contains a NUL byte is a validation error (exit 4): `--param value contains NUL: <KEY>`.

### Precedence

Params slot into the existing four-tier `${VAR}` resolution. The full tier order, highest precedence first, becomes:

1. Step env (`steps[*].env:` for the step currently interpolating),
2. **CLI params supplied via `--param KEY=VAL`** (new in F21/F22),
3. Workflow env (top-level `env:`),
4. Parent process env,
5. Builtins (`FLOWR_RUN_ID`, `FLOWR_WORKFLOW`, `FLOWR_MATRIX_<axis>`, `FLOWR_FOREACH_IDX`, `FLOWR_FOREACH_ITEM`).

A `--param` value wins over a same-named workflow `env:` binding and over a same-named parent-process env var, but loses to a same-named step-local `env:` binding. Builtins remain lowest precedence and cannot be shadowed by `--param` (an attempt to pass `--param FLOWR_RUN_ID=...` is a validation error exit 4: `--param shadows builtin: <KEY>`).

`--param` values are visible through the secret-token namespace only to the extent that a `--param` key matches a secret name — and since that case is a validation error (above), the secret namespace is fully isolated from params. `${secret.NAME}` never resolves to a `--param` value.

`--param` values are subject to normal interpolation into `cmd`, `pipe`, step `env`, `when:`, and hook strings. They are *not* subject to secret redaction (they are not secrets). They are, however, included in every applicable cache key exactly like any other resolved `${VAR}`: the redacted, resolved cmd+env bytes feed the cache-key canonicalization, so two runs with different `--param` values that actually change an interpolated cmd or env produce different cache keys. A `--param` whose value is never referenced does not perturb any cache key.

### Report and events

`report.json` gains a top-level field `params`:

```json
"params": {
  "DEPLOY_TARGET": "prod",
  "REGION": "us-east-1"
}
```

* Keys are the declared `KEY`s; values are their `VAL` strings.
* When no `--param` is supplied, `params` is `{}`.
* On a `--resume` run, the new run's `params` is the one used **for this resumed run**, not the prior run's. Inherited steps do not re-evaluate their resolved cmd/env.
* In `--dry-run`, `plan.json` gains a top-level `"params": {...}` field with identical contents.

`events.ndjson` gains one new record, emitted immediately after `run_started` (or `run_resumed`) and before any `hook_started`:

```
{"ts":"...","event":"run_params","params":{"DEPLOY_TARGET":"prod","REGION":"us-east-1"}}
```

The event is emitted exactly once per run, even if `params` is `{}`.

## F23 — `flowr graph` DOT emission

A new top-level subcommand `flowr graph <workflow.yaml>` renders the expanded step dependency graph to Graphviz DOT on stdout. The command is additive: it does not execute any step, does not consult the cache, does not create a run directory, and does not write to `.flowr/` at all.

### Invocation

```
flowr graph <workflow.yaml> [--only-step NAME]... [--skip-step NAME]... [--param KEY=VAL]...
```

* The positional `<workflow.yaml>` is mandatory. Missing or unreadable → exit `5` with message `cannot read workflow: <path>`.
* `--only-step`, `--skip-step`, and `--param` accept the same forms as `flowr run` and apply the same validation and closure rules. The graph reflects the surviving expanded node set after closure.
* `--no-cache`, `--max-parallel`, `--slots`, `--resume`, and `--dry-run` are rejected by `flowr graph` with exit `4`: `unsupported flag for graph: <flag>`.
* `secrets:` is consulted only so that `${secret.NAME}` tokens inside edges or node labels redact to `***`; no secret values are read from the environment if no `${secret.NAME}` appears in the expanded workflow.

### Expansion semantics

* Matrix steps are fully expanded: one node per cell with the same naming convention used in `report.steps` (`base[axis=val,axis=val]`, axes in alphabetical order).
* `foreach:` steps that cannot be resolved statically (i.e. their `items` resolves to a `step.NAME.output.KEY` reference, or to a `${VAR}` not known at graph time) appear as a **single** node under the base name with a special edge attribute (see below). Literal-list and resolved-`${VAR}` `foreach:` steps are fully expanded into cell nodes `base[idx=0]`, `base[idx=1]`, …
* `needs:` edges are drawn from the dependency to the dependent. When a dependent declares `needs: [foreach_step]` and the producer is an unresolved foreach, a single edge is drawn from the base foreach node to the dependent, with `style="dashed"`. When the producer is a resolved-at-graph-time foreach, an edge is drawn from each cell to the dependent.
* Nodes for conditionally-skipped steps (those whose interpolated `when:` already evaluates to the constant `false` with all required variables known at graph time) are drawn with `style="dashed"`. When `when:` cannot be statically evaluated (e.g. depends on `${step.NAME.output.KEY}`), the node is drawn normally.

### DOT output schema

The output is a strict-DOT digraph. Exact format:

```
digraph flowr {
  rankdir="LR";
  node [shape="box"];
  "build[os=linux]" [label="build[os=linux]"];
  "test" [label="test"];
  "build[os=linux]" -> "test";
}
```

Rules:

* The opening line is exactly `digraph flowr {` (no extra whitespace), followed by a newline.
* The next two lines are exactly `  rankdir="LR";` and `  node [shape="box"];`.
* Node declarations follow, one per expanded step, in lexicographic order of expanded name. Each line is indented by two spaces: `  "<name>" [label="<name>"];`. Names containing `[`, `]`, or `=` are emitted inside double quotes verbatim (no escaping needed for these characters; ASCII double quote inside a name is impossible because the name regex forbids it).
* Unresolved foreach nodes gain `shape="box3d"` instead of the default: `  "<base>" [label="<base>",shape="box3d"];`.
* Conditionally-skipped-at-graph-time nodes gain `style="dashed"`: `  "<name>" [label="<name>",style="dashed"];`.
* Edge declarations follow, one per `needs:` edge, in lexicographic order of `(from, to)`. Each line is `  "<from>" -> "<to>";`, or `  "<from>" -> "<to>" [style="dashed"];` when the `from` is an unresolved foreach base.
* The closing line is exactly `}` followed by a single trailing newline.

When the expanded graph is empty (every step filtered out by `--only-step`/`--skip-step`), the body contains only the two header lines followed by the closing `}` — no node or edge lines.

### Exit codes

* `0` on successful emission.
* `2` on a graph cycle (same as `flowr run`).
* `3` on unknown `--only-step`/`--skip-step`/unresolved name references.
* `4` on all other validation errors (bad YAML, shape errors, unsupported flag).
* `5` when the workflow file itself cannot be read.

`flowr graph` never writes to `events.ndjson` or `report.json` and never creates a run directory. The stdout emission is the only side effect.

## C2 — Artifacts path normalization (clarification and tightening)

Round 4 specified that an artifact `path` must be a non-empty string with no NUL byte and must not begin with `/`. It did not specify how a leading `./` or a trailing `/` should be treated. Some R4 workflows happen to write paths like `./out/binary` or `out/binary/` — and the spec was silent on whether these are equivalent to `out/binary`. R5 makes the rule explicit and tightens the validation:

* A leading `./` in `path` is **stripped** before normalization. `./out/binary` and `out/binary` are now guaranteed equivalent. This change is backward-compatible — every R4 workflow that used a path without `./` continues to behave identically. Workflows that used `./` now have defined (identical) behavior.
* Any `path` that contains the literal substring `..` as a path segment (i.e. a segment whose bytes are exactly `..`) is a validation error (exit 4): `invalid artifact path: <path>`. Previously such paths had implementation-defined behavior; R5 forbids them outright. This is a narrow backward-incompatible tightening. A workflow that relied on `..` in an artifact path must be updated to reference the file directly.
* A **trailing `/`** in `path` is a validation error (exit 4): `invalid artifact path: <path>`. Artifacts are files, not directories; the trailing slash ambiguously suggests a directory and is now rejected explicitly. This too is narrowly backward-incompatible.
* Empty segments (two consecutive `/` in a path) are a validation error (exit 4): `invalid artifact path: <path>`.
* The *normalized* path (with `./` stripped) is what appears in the `path` field of every per-step `artifacts` report entry, every `step_artifact` event, and every `plan.steps[*].artifacts[*].path` field in `--dry-run`. The raw declared form never surfaces elsewhere.
* The destination of the copied artifact bytes is `.flowr/runs/<id>/artifacts/<step_name>/<artifact_name>` exactly as before — this path never depended on the source `path` value.

C2 does not change the rest of F19: `required`, `name`, presence, `size`, `sha256`, the `artifacts_summary` counters, and the downgrade precedence (`missing_output` > `missing_step_output` > `missing_artifact`) are all unchanged. It does not affect matrix or foreach semantics. It does not change the cache key (artifact paths never participated in cache keys in the first place).

## Recap of new fields, events, and CLI surface

Top-level `report.json` additions:

* `timeouts_summary` — `{total: int, steps: [sorted expanded names]}`.
* `params` — `{KEY: VAL, ...}` mirroring the `--param` overrides supplied to this run (`{}` when none).

Per-step `report.json` additions:

* `timed_out` — boolean, always present.
* `error: "timeout"` — new literal, placed at its documented rank in the precedence chain.

New `events.ndjson` record kinds:

* `step_timeout` — emitted after `step_finished` on every attempt terminated by the deadline path.
* `run_params` — emitted once per run, immediately after `run_started` or `run_resumed` and before any `hook_started`.

New CLI flags:

* `flowr run --param KEY=VAL` (repeatable).
* `flowr graph <workflow.yaml>` subcommand with `--only-step`, `--skip-step`, and `--param` support.

New `plan.json` fields in `flowr run --dry-run`:

* `steps[*].timeout_ms` — int, `0` when unspecified.
* Top-level `"params": {...}` — mirrors the report field.

New status/error strings:

* `error: "timeout"` — per-step only.

Artifact-path normalization tightened per C2. All previously documented R1–R4 fields, events, statuses, exit codes, precedence chains, and cache semantics retain their earlier meanings. Matrix, foreach, `when:`, resume, secret redaction, and artifact collection compose with F21/F22/F23 exactly as their round documented them. In particular: a timeout that fires mid-pipeline reaps the whole pipeline; `--param` values participate in cache keys only through their interpolated effect; `flowr graph` is a pure static emission and never perturbs any other subsystem.
