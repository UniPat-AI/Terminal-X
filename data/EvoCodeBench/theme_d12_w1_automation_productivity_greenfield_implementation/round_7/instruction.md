# flowr — step tags, run-level budgets, and a targeted override of the R1 run-id validator

Extend the `flowr` orchestrator with two new feature families (F27, F28) and one deliberate, narrowly-scoped **conflict** (C3) that overrides a single rule first specified in R1. **Nothing specified in rounds 1 through 6 changes EXCEPT the single C3 override documented below.** In particular, all of the following continue to hold without regression:

* validation rules and exit codes (`0`/`1`/`2`/`3`/`4`/`5`/`7`) with their precise boundaries,
* matrix expansion, `${VAR}` four-tier interpolation, and deferred `${step.NAME.output.KEY}` resolution (F16),
* scheduling with `--max-parallel`, lexicographic tie-breaking, and resource reservations,
* graceful cancellation (SIGTERM, 500 ms grace, SIGKILL),
* content-addressed caching (`--no-cache`, `flowr cache prune`) with cache keys computed over *redacted* secret values,
* pipelined `pipe:` commands, workflow snapshot, and `flowr replay`,
* retry policies (F12), conditional `when:` (F13), workflow hooks (F14),
* `foreach:` dynamic fan-out (F15) with `step_foreach_expanded` / `step_skipped reason=empty_foreach`,
* structured step outputs `${step.NAME.output.KEY}` (F16) and the producer file `.flowr/runs/<id>/steps/<name>/output.json`,
* `--resume <prior_run_id>` (F17) with the per-step `inherited` status and `original_status`,
* secrets (F18) with cache-key-aware textual redaction,
* artifacts (F19) with the `missing_output` > `missing_step_output` > `missing_artifact` downgrade precedence and C2 path normalization (leading `./` stripped, no `..` segments, no trailing `/`, no empty segments),
* `flowr run --dry-run` (F20) with `plan.json` including the F21 `timeout_ms` field and the F22 `params` field,
* per-step deadlines `timeout_ms:` (F21) with the `step_timeout` event and `error: "timeout"`,
* CLI parameter overrides `--param KEY=VAL` (F22) with `run_params` event and secret/builtin shadow rules,
* the static `flowr graph <workflow.yaml>` subcommand (F23),
* named `locks:`/`lock:` (F24) with `lock_acquired` / `lock_released` / `lock_deadlock` and the `missing_output` > `missing_step_output` > `missing_artifact` > `bad_output_json` > `timeout` > `lock_deadlock` > `<none>` precedence chain,
* `flowr diff <runA> <runB>` (F25) with its JSON diff schema, including summary-side neutral-value coercion for older runs,
* `flowr lint <workflow.yaml>` (F26) with `--format json|text`, `--strict-warnings`, exit `7`, and rules `LINT001`–`LINT010`.

The R7 features layer on top. Reports produced by older workflows carry the new top-level fields with neutral values. The singular noun `output` continues to refer to the F16 per-step `output.json` mechanism.

## C3 (conflict) — loud, precise, and deliberate: `--run-id` now accepts `.`

**C3 overrides the `--run-id` validator announced in R1.** This is the only rule from R1–R6 that R7 changes; everything else is preserved verbatim.

### The rule, before and after

| | Before (R1 through R6) | After (R7) |
|---|---|---|
| `--run-id` validator regex | `^[A-Za-z0-9_\-]+$` | `^[A-Za-z0-9_.\-]+$` |
| `flowr run --run-id dA.1` | exit `4` with `invalid --run-id: dA.1` | exit `0` (legal) |
| `flowr run --run-id ..` | exit `4` (still invalid — see additional rules below) | exit `4` (still invalid) |

### Exact new regex and edge rules

1. The validator regex for `--run-id` becomes **`^[A-Za-z0-9_.\-]+$`**. The value must be non-empty; at least one byte is required. An empty value → exit `4` with `invalid --run-id: <raw>`.
2. A `--run-id` value consisting of the single literal character `.` or the two-character string `..` → exit `4` with `invalid --run-id: <raw>`. These would be path-traversal hazards when composed into `.flowr/runs/<id>/`. Values that merely *contain* `.` at non-edge positions (`dA.1`, `release.2026.04`, `v1.2.3-rc.0`) are legal.
3. A `--run-id` value beginning with `.` or ending with `.` → exit `4` with `invalid --run-id: <raw>`. This is stricter than "anywhere". Concretely: the regex admits the characters but two extra checks reject a leading or trailing dot. So `.foo` is invalid, `foo.` is invalid, `foo.bar` is valid.
4. Two or more consecutive `.` anywhere in the value → exit `4` with `invalid --run-id: <raw>`. So `a..b` is invalid, `a.b.c` is valid.
5. All other R1 rules on `--run-id` are preserved: the implementation-generated default id still has the shape `run-YYYYmmddTHHMMSSZ-<6hex>`; generated ids do not contain `.`. A user-supplied id that *is* legal under the new regex is used verbatim (no normalization); two runs with different legal ids create sibling directories under `.flowr/runs/`.
6. The new regex applies everywhere `--run-id` is accepted: `flowr run`, `flowr replay <prior_run_id>` with `--run-id <new>`, `flowr run --resume <prior_run_id> --run-id <new>` (F17), and any future subcommand that accepts a run-id argument. `flowr diff` and `flowr replay` continue to accept *existing* prior run-ids using the same regex — so a run directory created under R1–R6 rules (which by definition contains no `.`) is still readable, and a run directory created under R7 rules that does contain `.` is readable by the very same `flowr` binary.
7. The `<prior_run_id>` positional argument of `flowr replay` and `flowr diff` (which references an *existing* directory) uses the same regex and the same leading/trailing/consecutive-dot checks. A malformed prior-run-id at either subcommand → exit `4` with `invalid --run-id: <raw>`. For `flowr diff`, the malformed-value message wins over `flowr diff requires exactly two run ids` when the count is correct but a value is malformed.
8. Tests that previously required exit `4` on `--run-id foo.bar` **now require exit `0`**. This is what makes C3 a conflict: any R1/R2/R3 regression test that asserted rejection of dotted ids must be retired for R7. R7 test.sh MUST NOT re-assert the old rejection; it MUST assert the new acceptance at least for one representative dotted value.
9. `FLOWR_RUN_ID` (the builtin variable injected into every step's environment — R1) echoes the final run id verbatim. Steps that interpolate `${FLOWR_RUN_ID}` inside a `cmd` or `env:` value therefore see dots in the value when the caller passed a dotted id. No escaping or quoting is performed by the interpolator. Authors relying on `FLOWR_RUN_ID` as a safe shell token were already responsible for quoting; C3 does not change that.
10. A resumed run (F17) requires `--run-id <new>` to differ from the prior run id (R3 rule preserved). Under C3, both the prior and the new id may contain `.`; the distinctness check remains byte-for-byte.

### Interaction recap for C3

* **Cache**: unchanged. Cache keys never incorporated `--run-id` and still do not.
* **Report**: `report.run_id` is a raw string. C3 does not add a validation step for the string inside a report — a report produced under C3 simply carries a run id that may contain dots.
* **`flowr diff`** (F25): `run_a` and `run_b` echo their positional argument bytes; a dotted id diffed against a non-dotted id is legal. `flowr diff requires two distinct run ids` still fires only on exact byte-equality.
* **`flowr graph`** and **`flowr lint`**: neither consumes a run id, so C3 does not affect them.
* **`flowr replay <run_id>`**: the prior run id validator adopts the same regex + edge checks. A directory named `.flowr/runs/<legal-dotted>/` that exists on disk is readable.
* **Event streams**: `run_started`, `run_resumed`, and `run_finished` all carry `run_id` verbatim. Consumers of `events.ndjson` that parse JSON strings need no change.

C3 has a narrow blast radius: the only observable surface that flips polarity is the exit code of `flowr run --run-id foo.bar`. Announce this loudly in any wrapper that previously treated exit `4` from a dotted id as "validator caught a typo" — under R7 it is a successful run.

## F27 — Step tags and CLI tag-filtering

A step may carry a list of free-form tag strings. At the CLI, `flowr run` gains a repeatable `--tag` flag that narrows execution to steps whose tag set intersects the selected set, transitively including their `needs:` closure.

### Declaration syntax

```yaml
version: 1
steps:
  - name: build
    cmd: "./build.sh"
    tags: [ci, core]
  - name: lint
    cmd: "./lint.sh"
    tags: [ci]
  - name: deploy
    cmd: "./deploy.sh"
    needs: [build]
    tags: [release]
```

Rules:

1. `tags` is optional on any step. When absent or declared as `[]`, the step has the empty tag set. When present it must be a YAML sequence of non-empty string scalars. Any other type → exit `4` with `tags must be a list of strings on step: <step>`.
2. Each tag string must match `^[A-Za-z0-9_][A-Za-z0-9_.\-]*$`. Invalid tags → exit `4` with `invalid tag: <tag>`. The allowed character set deliberately includes `.` and `-` (but not `/`, not spaces, not `:`).
3. Duplicates within one step's `tags:` → exit `4` with `duplicate tag on step <step>: <tag>`.
4. `tags` applies to the *base* step declaration. Matrix cells and foreach cells inherit the base tag set: every expanded cell of a matrix step carries the same tag set, and every resolved foreach cell carries the same tag set as its base.
5. `tags` on a `foreach:` base step participates in filtering at *base-step* granularity (see runtime semantics below) — tag filtering decisions are made before cells are resolved, because a foreach base whose tag set is filtered out never runs and therefore never resolves items.
6. `tags` composes with all other per-step fields (`cmd`, `pipe`, `needs`, `env`, `retry`/`retries`, `timeout_ms`, `on_failure`, `matrix`, `foreach`, `when`, `inputs`/`outputs`, `uses`, `artifacts`, `lock`/`locks`). There is no interaction with secrets (tags are never secret values) and no interaction with `${VAR}` interpolation (tags are never interpolated).

### CLI syntax: `--tag`

`flowr run` (and, where noted, `flowr graph`) gain:

```
flowr run <workflow.yaml> [--tag T]... [--tag T]...
flowr graph <workflow.yaml> [--tag T]...
```

Rules:

1. `--tag` takes exactly one argument. An empty value (`--tag ""`) → exit `4` with `invalid --tag: <raw>`. The argument must match the same tag regex (`^[A-Za-z0-9_][A-Za-z0-9_.\-]*$`); otherwise → exit `4` with `invalid --tag: <raw>`.
2. `--tag` is repeatable. Two `--tag X` and `--tag Y` occurrences mean "include any step whose tag set contains X *or* Y" (set-union semantics at the selector level).
3. Supplying the same tag value twice on one command line → exit `4` with `duplicate --tag: <tag>`. This check is case-sensitive and happens before the workflow is parsed.
4. A `--tag` value that does not appear anywhere in the workflow's declared tag universe (the union of every step's tag set) → exit `3` with `unknown tag: <tag>`. Exit `3` is deliberate: it parallels the R1 treatment of unknown `--only-step`/`--skip-step` names.
5. `--tag` composes with `--only-step` and `--skip-step`: the three filters are applied in the order **`--tag` closure first, then `--only-step` intersection, then `--skip-step` subtraction**. The final executed set is `(tag_closure ∩ only_closure) \ skip_closure`. If any of the three computations yields the empty set, the run still starts — the scheduler simply marks every step `filter_skipped` (see below) and the global status is `ok` with exit `0`.
6. `--tag` is rejected by `flowr replay`; `flowr replay` with `--tag` → exit `4` with `unsupported flag for replay: --tag`.
7. `--tag` is accepted by `flowr graph` (see "Graph interaction" below) with the same validation rules, exit codes `0`/`3`/`4` identical to the `--only-step`/`--skip-step` case.
8. `--tag` is rejected by `flowr diff` and by `flowr lint`. Either → exit `4` with `unsupported flag for diff: --tag` or `unsupported flag for lint: --tag` respectively.
9. `--tag` composes with `--dry-run` (F20): the plan's `plan.steps[*]` list is narrowed to the tag-closure-surviving set in the same way `--only-step` narrows it. See "Dry-run integration" below.
10. `--tag` composes with `--resume` (F17): tag filtering applies to the new run's executable closure; `inherited` steps that are outside the tag closure are still marked `inherited` (the prior-run outcome is preserved) — the tag filter never *demotes* an inherited step to `filter_skipped`. A step that was `failed`/`cancelled` in the prior run but is outside the tag closure in this resumed run is marked `filter_skipped` (it is not inherited, because `inherited` applies only to the four non-failure prior statuses — R3 F17).

### Runtime semantics: tag closure and `filter_skipped`

Let `T = {t_1, ..., t_k}` be the deduplicated set of `--tag` values supplied on the command line. If `T` is empty (no `--tag` flag supplied), tag filtering is a no-op — every step is in the closure.

When `T` is non-empty:

1. Compute the **selected set** `S = { step | step.tags ∩ T ≠ ∅ }` over the expanded graph. For matrix cells and resolved-at-graph-time foreach cells, each cell participates in `S` independently using its inherited base tag set. Foreach bases whose items are not resolvable at run-plan time (dynamic `step.NAME.output.KEY` items) participate at the base-step granularity: if the base's tag set intersects `T`, the base is in `S` and its cells, once resolved, all inherit that membership.
2. Compute the **tag closure** `C = S ∪ needs_closure(S)` where `needs_closure(X)` is the set of every expanded step transitively reachable from `X` by following `needs:` edges *backwards* (i.e. every step an `X` member transitively depends on). This is the same closure semantics `--only-step` uses in R1. The tag closure is a *superset* of `S` — every selected step plus everything it needs.
3. Any expanded step that is NOT in `C` is forcibly marked with the new per-step status string `"filter_skipped"` (see "New status" below) with `reason: "tag_filter"`. No `stdout`, no `stderr`, no `cache_key` file, no artifacts, no `output.json` are produced for such steps. Their per-step shape matches other non-executed statuses: `attempts: 0`, `exit_code: null`, `duration_ms: 0`, `started_at: null`, `ended_at: null`, `retry_attempts: []`, `cache_key: null`, `error` field absent, `timed_out: false`, `locks_requested: []`, `locks_wait_ms: 0`, `artifacts: []`.
4. Steps inside `C` proceed through every other existing filter and runtime path unchanged (resource fit, lock acquisition, `when:` evaluation, cache lookup, execution, retry, artifact collection).
5. Filter decisions are *final* for this run: a step marked `filter_skipped` at scheduler start cannot become `ok`/`failed`/`cached` later. Re-running with a different `--tag` set produces a different closure; the content-addressed cache still caches successful executions, so a prior uncached execution is re-used when the narrowed second run happens to launch the same step.
6. Tag filtering does NOT interact with `when:`: a step whose `when:` evaluates to false is `conditionally_skipped` (F13) *after* tag-closure membership is determined. A step outside the tag closure never gets to evaluate `when:` — it is `filter_skipped`, not `conditionally_skipped`.
7. Tag filtering is *orthogonal* to `on_failure: halt`: a `filter_skipped` step does not cause halting. It is neither a failure nor a cancellation; it is simply not in scope.
8. Global run `status` is `ok` iff every step in the tag closure that was actually scheduled finished in `ok`/`cached`/`conditionally_skipped`/`inherited`/`skipped` (the existing success-like statuses from R1–R6) and no step in the closure was `cancelled`. `filter_skipped` steps outside the closure are ignored by this check.

### New status: `filter_skipped`

* Per-step only. Never the global run status.
* Emitted in `report.steps[*].status` when the step was excluded by `--tag` filtering (with `reason: "tag_filter"`) or by the compound filter `(tag_closure ∩ only_closure) \ skip_closure` when the exclusion comes specifically from the *tag* contribution.
* A step excluded purely by `--only-step` or `--skip-step` (with no `--tag` involvement) retains its existing R1 treatment: `status: "skipped"` with `step_skipped reason: "cancelled"` (R1) or R3's `reason: "dependency_failed"` when the skip is transitive. The new `filter_skipped` status is reserved for the tag-path and its derivative.
* When a step is eligible for both the tag-filter exclusion AND the only/skip exclusion simultaneously, `filter_skipped` wins — tag filtering runs first in the composition order above.
* `order_attempted` does NOT include `filter_skipped` steps.
* `cache_hits`/`cache_misses` do NOT include them.
* `locks_requested: []` and `locks_wait_ms: 0` — locks are never acquired for a filter-skipped step.

### New event: `step_filter_skipped`

`events.ndjson` gains a new record, emitted exactly once per filter-skipped step, at the scheduler-startup moment (after `run_started`/`run_resumed` and `run_params`, before the first `step_started`):

```
{"ts":"...","event":"step_filter_skipped","step":"<expanded_name>","reason":"tag_filter"}
```

* `step` is the expanded step name (matrix or foreach cell names included).
* `reason` is the literal string `"tag_filter"`. The field is always present and always that value for F27; the enum is left open for future reasons (the scheduler reserves the record kind for future exclusion paths).
* The emission order across multiple `step_filter_skipped` records is lexicographic on `step`. All `step_filter_skipped` records appear before the first `step_started`, and before any `hook_started` for `on_start` (so an `on_start` hook can observe the complete filter-skipped set via the events file if it reads it mid-run).
* On a `--resume` run, `step_filter_skipped` is emitted for steps that would have re-run but are outside the new tag closure. It is NOT emitted for inherited steps (those carry their prior `inherited` status).

### Run-level report additions for F27

`report.json` gains two top-level fields, always present:

```json
"tags_filter": {
  "selected": ["ci", "release"],
  "closure":  ["build[os=linux]", "build[os=darwin]", "lint", "deploy"]
},
"tags_summary": {
  "declared_tags": ["ci", "core", "release"],
  "filter_skipped_count": 3,
  "filter_skipped_steps": ["assemble", "smoke_test", "report"]
}
```

Rules:

1. `tags_filter.selected` is the sorted deduplicated list of `--tag` values supplied on the command line. `[]` when none.
2. `tags_filter.closure` is the sorted list of expanded step names in the tag closure `C` defined above. When `--tag` is empty (no filtering), `closure` lists *every* expanded step in the graph (the trivial closure). When the workflow has no tags anywhere and no `--tag` flag is supplied, `closure` is the full expanded-step list.
3. `tags_summary.declared_tags` is the sorted deduplicated union of every step's declared tag set, across the full expanded graph. `[]` when no step declares a tag.
4. `tags_summary.filter_skipped_count` is the integer number of steps whose final status is `filter_skipped` in this run.
5. `tags_summary.filter_skipped_steps` is the sorted list of expanded step names with `status: "filter_skipped"`.
6. On a `--resume` run, the counters reflect the new run's filtering outcome; inherited steps contribute `0` to `filter_skipped_count`.
7. Older reports (R1–R6) that did not carry these fields are treated by `flowr diff` (F25) with neutral values: `tags_filter: {selected: [], closure: <full step list>}`, `tags_summary: {declared_tags: [], filter_skipped_count: 0, filter_skipped_steps: []}`. This preserves the F25 "can compare old vs new" guarantee.

### Per-step report additions for F27

Every step entry in `report.json` and `steps/<name>/meta.json` gains one new field, always present:

* `tags` — the sorted list of the step's declared tag strings. `[]` when the step declared no tags. For matrix/foreach cells the list mirrors the base declaration.

No new `error` value is introduced by F27; `filter_skipped` is a *status*, not an error. `error` remains absent on `filter_skipped` entries (same rule as `skipped` / `cancelled` / `conditionally_skipped`).

### Dry-run integration (F20 + F27)

* `plan.json` gains a top-level field `"tags_filter"` with identical shape to the report field: `{selected: [...], closure: [...]}`. Same neutral-value semantics when no `--tag` was supplied.
* `plan.steps[*]` gains a field `"tags": [...]` with the sorted step tag list.
* `plan.steps[*]` is narrowed to the closure: steps that would be `filter_skipped` at runtime do NOT appear in `plan.steps`, do NOT appear in `plan.layers`. This mirrors the `--only-step` narrowing rule from F20.
* `--dry-run` combined with `--tag` is legal. The plan reflects the filtered projection.
* `--dry-run --resume` is still exit `4` (F20 unchanged); adding `--tag` on top does not salvage it.

### Graph integration (F23 + F27)

* `flowr graph <workflow.yaml> --tag T ...` renders the *closure* `C` only. Nodes outside `C` are omitted entirely (no `style="dashed"` representation — they simply do not appear, because tag filtering is a scoping choice rather than a soft skip). Edges whose endpoints are both inside `C` are drawn normally; edges with an endpoint outside `C` are omitted.
* Unknown `--tag` value on `flowr graph` → exit `3` with `unknown tag: <tag>`.
* Duplicate `--tag` on `flowr graph` → exit `4` with `duplicate --tag: <tag>`.
* Empty `--tag` closure (every step is outside the closure) renders an empty graph body per F23's empty-graph rule: only the two header lines plus the closing `}` (no node, no edge lines).
* `--tag` and the F24 dotted-lock-edge rule compose: dotted conflict edges are drawn only between pairs of steps that *both* survive the closure.

### Lock interaction (F24 + F27)

* A `filter_skipped` step does not acquire any lock. It contributes `0` to `locks_summary.acquisitions` and `locks_summary.total_wait_ms`.
* If every step holding a lock request set is outside `C`, the deadlock detector has nothing to detect; `deadlocked: false`.
* `locks_requested` is always `[]` on `filter_skipped` entries (the declared request was never materialized).

### Diff interaction (F25 + F27)

* `flowr diff` now compares the new `tags_filter` and `tags_summary` fields. Diff schema gains two new summary sections:
  * `tags_summary` at the top level mirrors the existing summary sections: `{declared_tags: {a: [...], b: [...]}, filter_skipped_count: {a: N, b: M, delta: M-N}}`. The `declared_tags` inner object has no `delta` or `changed` field (it is two lists compared by value).
  * `tags_filter` at the top level: `{selected: {a: [...], b: [...]}, closure: {a: [...], b: [...]}}`. No deltas.
* Per-step `steps.common[*]` gains `tags: {a: [...], b: [...], changed: <bool>}`. `changed` is `true` iff the two sorted tag lists differ element-by-element.
* Older reports without `tags_filter`/`tags_summary` are treated with neutral values as specified in F27's report-addition rules; `tags` on an older per-step entry is treated as `[]` for the diff.

### Lint interaction (F26 + F27)

Two new lint rules are added. They extend the `rules_checked` list of `flowr lint`:

| Rule   | Severity | Fires when |
|--------|----------|-----------|
| `LINT011` | `warning` | A step declares a `tags:` entry that does not appear on any OTHER step in the workflow. A tag that is unique to one step is almost certainly a typo or a selector that will never group. Fires once per offending `(step, tag)` pair. |
| `LINT012` | `warning` | A workflow declares at least one step with `tags:` AND the tag sets across all tag-declaring steps are pairwise disjoint — no `--tag T` selection would ever include more than one step. Suggests the author intended group-by-tag but accidentally gave every step a unique tag. Fires once at workflow level (`step: null`). |

Both rules adopt the existing F26 severity, deterministic ordering (by rule id, then by step name within a rule, with `step: null` sorted first), and JSON/text output shapes. `--strict-warnings` causes exit `7` when either fires.

### Replay interaction (R2 `flowr replay`)

`flowr replay <run_id>` rejects `--tag` outright (exit `4`). The rationale: `flowr replay` exists to re-run the exact snapshot of a prior workflow; tag filtering is a *different* subsetting concept. Authors that want "replay, but only tagged steps" compose `flowr run --resume <id> --run-id <new> --tag T`.

### F27 examples

Example 1 — basic tag narrowing:

```yaml
version: 1
steps:
  - name: build
    cmd: "./build.sh"
    tags: [ci, core]
  - name: lint
    cmd: "./lint.sh"
    tags: [ci]
  - name: deploy
    cmd: "./deploy.sh"
    needs: [build]
    tags: [release]
```

`flowr run wf.yaml --tag ci` → closure `{build, lint}`; `deploy` is `filter_skipped` with `reason: "tag_filter"`. Exit `0` when `build` and `lint` succeed.

`flowr run wf.yaml --tag release` → selected `{deploy}`, closure `{deploy, build}` (build is deploy's `needs`). `lint` is `filter_skipped`. Exit `0` when `build` and `deploy` succeed.

Example 2 — unknown tag:

```
flowr run wf.yaml --tag nonexistent
# → exit 3
# → stderr: unknown tag: nonexistent
```

Example 3 — duplicate `--tag`:

```
flowr run wf.yaml --tag ci --tag ci
# → exit 4
# → stderr: duplicate --tag: ci
```

Example 4 — tag with matrix expansion:

```yaml
version: 1
steps:
  - name: build
    cmd: "./build.sh"
    tags: [ci]
    matrix:
      os: [linux, darwin]
```

`flowr run wf.yaml --tag ci` — both `build[os=linux]` and `build[os=darwin]` are in `C`. Neither is `filter_skipped`.

Example 5 — tag narrowing with unresolved foreach:

```yaml
version: 1
steps:
  - name: probe
    cmd: "./probe.sh"
    outputs: ["probe.json"]
    tags: [ci]
  - name: fan
    cmd: "./consume ${FLOWR_FOREACH_ITEM}"
    foreach: {items: "step.probe.output.hosts"}
    needs: [probe]
    tags: [deploy]
```

`flowr run wf.yaml --tag deploy` — `fan` is selected; `probe` is pulled in via `needs`. Closure `{probe, fan}` (base). At run time, `fan` resolves items and each cell inherits the `deploy` tag set.

`flowr run wf.yaml --tag ci` — only `probe` is in `C`. `fan` (base) is `filter_skipped` and never resolves items. `step_filter_skipped` fires for `fan` at scheduler start.

Example 6 — invalid tag string:

```yaml
steps:
  - name: build
    cmd: "./build.sh"
    tags: ["has space"]
# → exit 4: invalid tag: has space
```

## F28 — Run-level budgets (`budget:` top-level block)

A workflow may declare a top-level budget block that caps the run's total wall-clock duration and total number of retry attempts across all steps.

### Declaration syntax

```yaml
version: 1
budget:
  wall_ms:     60000
  max_retries: 20
steps:
  - name: build
    cmd: "./build.sh"
```

Rules:

1. `budget:` is optional. When present it must be a mapping. Unknown keys → exit `4` with `unknown budget key: <KEY>`. The only permitted keys are `wall_ms` and `max_retries`.
2. `wall_ms` is optional. When present it must be an integer `>= 0`. A value of `0` means "unbounded" (no wall-clock budget). Any other type or a negative value → exit `4` with `invalid budget.wall_ms: <value>`.
3. `max_retries` is optional. When present it must be an integer `>= 0`. A value of `0` means "unbounded" (no run-wide retry budget). Any other type or a negative value → exit `4` with `invalid budget.max_retries: <value>`.
4. When `budget:` is absent, the run has unbounded budgets: no `budget_exceeded` event will fire. The fields `budget_summary.wall_ms_limit` and `budget_summary.retries_limit` are both `0` in that case. When `budget:` is declared but only one of the two keys is present, the missing key defaults to `0` ("unbounded") and only the declared key is enforced.
5. `budget:` cannot be declared inside a step. The key `budget` inside a step mapping → exit `4` with `unknown step key: budget`. Budgets are per-*run*, never per-step (per-step budgets already exist as `timeout_ms` from F21 and `retry.count` from F12).

### Runtime semantics: wall-clock budget

When `wall_ms > 0`:

1. The wall-clock timer starts at the instant `run_started` (or `run_resumed` on a resumed run) is emitted to `events.ndjson`. Time spent inside `on_start` counts toward the budget.
2. Every time the scheduler considers launching a new step, it checks `elapsed_ms >= wall_ms`. If true, the scheduler stops launching new steps and initiates the existing R1 halting protocol: SIGTERM to every running step, 500 ms grace, SIGKILL. The scheduler also polls this condition on every completion event of a running step so that a single very-long-running step cannot defer the check forever — in practice the check is evaluated at least once per scheduler tick.
3. Every *running* step is allowed to be reaped by the graceful-cancellation protocol; each reaped step's `step_finished.status` is `failed` with whatever exit code the OS reports (typically `-15`/`143`), exactly as it would be under an R1 halting failure.
4. Every *pending* step (a step in the tag closure that has not yet started, i.e. not `filter_skipped`, not `inherited`) becomes `cancelled` with the existing R1 cancellation shape.
5. `on_failure` fires (if declared) once the live set drains — `budget_exceeded` is a global `status: "failed"`. Time spent inside `on_failure` does NOT count toward `wall_ms` (the budget closes when the scheduler first decides to abort).
6. The global run `status` becomes `failed` with exit code `1`. The budget-exceeded condition is reported via the new event and report fields below, not via a new exit code.

### Runtime semantics: retry budget

When `max_retries > 0`:

1. A shared counter `retries_used` is initialised to `0` at run start.
2. Every time any step is about to begin attempt `n >= 2` (i.e. a retry, counted across all steps and matrix/foreach cells), `retries_used` is incremented by `1` *after* the attempt's delay has been slept and *before* the attempt's `step_started` is emitted.
3. When incrementing would make `retries_used > max_retries`, the retry is NOT started. Instead:
   * The step that was about to retry is finalised with status `failed`, `error: "budget_exceeded"`, and `attempts` equal to the prior attempt count (the retry attempt that was blocked is not counted).
   * `step_finished` for the *prior* attempt has already been emitted at its normal time, so no additional `step_finished` is emitted for the blocked retry. The `event: "step_finished"` for the prior attempt carries whatever exit status it actually had.
   * The budget-exceeded event (below) is emitted, the run transitions to halting, and the rest proceeds as with the wall-clock path.
4. `max_retries = 0` means unbounded (not "zero retries"). To disallow any retries run-wide, set `max_retries: 1` and arrange steps to succeed on try 1; or use `retry: {count: 0}` per step. This mirrors the "0 = unbounded" convention used for `wall_ms` and keeps the two budget keys symmetric.
5. On a `--resume` run, `retries_used` starts at `0` — the counter is per-run, not cumulative across the resume chain.
6. Filter-skipped, conditionally-skipped, cached, inherited, and `--only-step`-excluded steps never touch the counter (they never retry).

### Error classification: `"budget_exceeded"`

A new per-step `error` literal is introduced: `"budget_exceeded"`. Its position in the precedence chain **extends** the R6 chain at the low-priority end:

```
missing_output > missing_step_output > missing_artifact > bad_output_json > timeout > lock_deadlock > budget_exceeded > <none>
```

* A step that times out on an attempt AND would have retried but cannot (retry budget exhausted) records `error: "timeout"` (timeout wins — timeout was observed at the step level on the actual terminated attempt; `budget_exceeded` is the runtime's reason for refusing a subsequent retry, but the step's last observed terminated attempt was a timeout).
* A step whose retry was pre-empted by the retry budget and whose prior attempt did NOT time out records `error: "budget_exceeded"`.
* A pending step that was cancelled because the wall-clock budget fired records `status: "cancelled"` with no `error` field (cancellation is not an error, same as R1).
* A running step that was reaped by SIGTERM/SIGKILL from the wall-clock budget records `status: "failed"` with `error: "budget_exceeded"`. If that same step had also already hit a per-attempt `timeout_ms` on the current attempt (rare but possible), `error: "timeout"` wins per the chain above.

### New event: `budget_exceeded`

Emitted exactly once per run, immediately after the scheduler decides to halt due to a budget violation (whichever budget fired first) and immediately before the first cancellation-triggered `step_finished` in the halting drain:

```
{"ts":"...","event":"budget_exceeded","reason":"wall_ms","wall_ms_used":60123,"wall_ms_limit":60000,"retries_used":4,"retries_limit":20}
```

* `reason` is one of the literal strings `"wall_ms"` or `"max_retries"`. It identifies which budget fired first.
* `wall_ms_used`, `wall_ms_limit`, `retries_used`, `retries_limit` are always present on this event (non-null integers). For a `reason: "wall_ms"` event, `wall_ms_used` is the observed elapsed at the moment the budget fired; for a `reason: "max_retries"` event, `retries_used` equals `retries_limit + 1` at emission (the increment that would have crossed the limit is what triggered the event — the counter reported is what `retries_used` *would* have become, clamped to `limit + 1` for visibility).
* The event fires at most once per run.

### Run-level report addition: `budget_summary`

`report.json` gains a top-level field, always present:

```json
"budget_summary": {
  "wall_ms_used":     60123,
  "wall_ms_limit":    60000,
  "retries_used":     4,
  "retries_limit":    20,
  "exceeded":         true,
  "exceeded_reason":  "wall_ms"
}
```

Rules:

1. All six keys are always present.
2. `wall_ms_used` is the total elapsed milliseconds from `run_started`/`run_resumed` to `run_finished`. It is the same integer as the existing `total_duration_ms` top-level field — F28 duplicates it inside `budget_summary` for convenience; consumers may rely on the two being equal.
3. `wall_ms_limit` echoes the declared `budget.wall_ms`. `0` when the budget block is absent or the key is omitted (same as "unbounded").
4. `retries_used` is the integer count of retry attempts (attempts with `attempt >= 2`) across every step in the run that actually launched. If the retry budget fires, `retries_used` reports the same clamped visibility value as the `budget_exceeded` event: `retries_limit + 1`. The pre-empted retry is still not launched and is not included in the step's `attempts` or `retry_count`.
5. `retries_limit` echoes the declared `budget.max_retries`. `0` when absent (unbounded).
6. `exceeded` is `true` iff a `budget_exceeded` event fired during this run.
7. `exceeded_reason` is `"wall_ms"`, `"max_retries"`, or `null`. Non-null iff `exceeded: true`.

On a `--resume` run, `wall_ms_used` and `retries_used` reflect only this resumed run's live activity; inherited steps contribute nothing. Declared limits are taken from the *snapshot*, exactly as any other workflow field.

### Per-step report addition for F28

Every step entry in `report.json` and `steps/<name>/meta.json` gains one new field, always present:

* `retry_count` — the integer number of retry attempts (i.e. `max(0, attempts - 1)`) that this step actually executed in the current run. Matches the length of `retry_attempts` (F12), and so is equal to `len(retry_attempts)`. Added for fast auditability without re-parsing the delay array.

For steps with `status ∈ {cached, skipped, cancelled, conditionally_skipped, inherited, filter_skipped}`, `retry_count` is always `0`.

### Dry-run integration (F20 + F28)

* `plan.json` gains a top-level `"budget"` field that echoes the declared block, always present with a neutral default when not declared:

  ```json
  "budget": {"wall_ms": 0, "max_retries": 0}
  ```

* `--dry-run` never executes, so `budget_summary` does not appear in `plan.json`. The projected effect of the budget is not computed.

### Graph, lint, diff, replay integration (F28)

* `flowr graph`: unaffected. Budgets do not change graph topology.
* `flowr lint` (F26): gains one new rule:

  | Rule   | Severity | Fires when |
  |--------|----------|-----------|
  | `LINT013` | `warning` | `budget.wall_ms > 0` AND the sum of declared `timeout_ms` (F21) across every step whose `timeout_ms > 0` is greater than `budget.wall_ms`. Suggests the per-step deadlines alone cannot fit the run-level wall budget. Fires once at workflow level (`step: null`). |

  Together with F27's LINT011/LINT012, `flowr lint`'s full `rules_checked` list becomes `["LINT001","LINT002","LINT003","LINT004","LINT005","LINT006","LINT007","LINT008","LINT009","LINT010","LINT011","LINT012","LINT013"]` — thirteen entries in sorted order.
* `flowr diff` (F25): gains a top-level section `budget_summary` mirroring other summary sections:

  ```json
  "budget_summary": {
    "wall_ms_used":     {"a": 60123, "b": 42000,  "delta": -18123},
    "wall_ms_limit":    {"a": 60000, "b": 90000,  "delta":  30000},
    "retries_used":     {"a": 4,     "b": 0,      "delta":     -4},
    "retries_limit":    {"a": 20,    "b": 20,     "delta":      0},
    "exceeded":         {"a": true,  "b": false},
    "exceeded_reason":  {"a": "wall_ms", "b": null}
  }
  ```

  `exceeded` carries no `delta` (bool). `exceeded_reason` carries no `delta`. All integer fields carry a `delta` = `b - a` (following F25's convention). Older reports without `budget_summary` are treated with neutral values: `{wall_ms_used: <total_duration_ms from old report>, wall_ms_limit: 0, retries_used: 0, retries_limit: 0, exceeded: false, exceeded_reason: null}`.
* `flowr replay <run_id>`: budgets are re-applied on the replay run (the snapshot carries the `budget:` block). The replay run's `budget_summary.wall_ms_used` is measured afresh.
* `--resume` (F17): budgets apply to the new run's live activity only, as specified above.

### Lock interaction (F24 + F28)

* A step that was blocked on lock acquisition when the wall-clock budget fires is `cancelled` (pending) — not `failed`. `locks_wait_ms` reflects the actual wait up to the cancellation instant.
* `lock_deadlock` and `budget_exceeded` are mutually exclusive as global-halt causes: whichever event fires first determines the halt reason. If deadlock detection fires inside the wall-clock window, `lock_deadlock` wins (it is the more specific diagnosis). Precedence chain for the *error* field on a specific step remains `lock_deadlock > budget_exceeded > <none>`.

### F28 examples

Example 7 — wall budget trips:

```yaml
version: 1
budget: {wall_ms: 500}
steps:
  - name: slow
    cmd: "sleep 2"
```

`flowr run wf.yaml` → at ~500 ms the scheduler halts, SIGTERMs `slow`, and emits `budget_exceeded` with `reason: "wall_ms"`. `slow.status == "failed"`, `slow.error == "budget_exceeded"`. Global status `failed`, exit `1`. `budget_summary.exceeded == true`, `budget_summary.exceeded_reason == "wall_ms"`.

Example 8 — retry budget trips:

```yaml
version: 1
budget: {max_retries: 2}
steps:
  - name: flaky
    cmd: "exit 1"
    retry: {count: 5, backoff: fixed, initial_ms: 10}
```

`flowr run wf.yaml` → attempts 1, 2, 3 execute (`retries_used` increments to 1 then 2); attempt 4 would push `retries_used` to 3 > 2, so it is pre-empted. `flaky.attempts == 3`, `flaky.status == "failed"`, `flaky.error == "budget_exceeded"`. `budget_summary.retries_used == 3` (counter at emission is `limit + 1 = 3`). Event `budget_exceeded` with `reason: "max_retries"`, `retries_used: 3`, `retries_limit: 2`.

## Recap of new fields, events, and CLI surface

Top-level `report.json` additions:

* `tags_filter` — `{selected: [sorted], closure: [sorted expanded names]}`.
* `tags_summary` — `{declared_tags: [sorted], filter_skipped_count: int, filter_skipped_steps: [sorted]}`.
* `budget_summary` — `{wall_ms_used, wall_ms_limit, retries_used, retries_limit, exceeded, exceeded_reason}`.

Per-step `report.json` additions (always present, neutral values on non-executed entries):

* `tags` — sorted list of the step's declared tag strings. `[]` when undeclared.
* `retry_count` — integer, `0` on non-executed statuses.
* `error: "budget_exceeded"` — new literal, placed at the documented rank in the precedence chain.

New statuses:

* `filter_skipped` — per-step only, never global. Reason is always `"tag_filter"` for F27.

New `events.ndjson` record kinds:

* `step_filter_skipped` — one per filter-skipped step; emitted before first `step_started`.
* `budget_exceeded` — at most once per run.

New CLI flags:

* `flowr run --tag T` (repeatable).
* `flowr graph --tag T` (repeatable).

New `plan.json` additions in `flowr run --dry-run`:

* Top-level `"tags_filter": {selected, closure}`.
* `plan.steps[*].tags: [...]`.
* Top-level `"budget": {wall_ms, max_retries}`.

New `flowr diff` sections:

* Top-level `tags_filter`, `tags_summary`, `budget_summary`.
* `steps.common[*].tags`.

New `flowr lint` rules:

* `LINT011`, `LINT012` (from F27).
* `LINT013` (from F28).

CLI conflict (C3):

* `--run-id` validator regex widens from `^[A-Za-z0-9_\-]+$` to `^[A-Za-z0-9_.\-]+$`, with added edge constraints on leading/trailing/consecutive dots and the two reserved values `.` and `..`. Tests asserting exit `4` on `--run-id foo.bar` from R1/R2 must be retired.

All previously documented R1–R6 fields, events, statuses, exit codes, precedence chains, and cache semantics retain their earlier meanings EXCEPT for the C3 override. Matrix, foreach, `when:`, resume, secret redaction, artifact collection, timeouts, `--param`, graph emission, named locks, diff, and lint compose with F27/F28 exactly as this round documents. In particular: a filter-skipped step never executes, never acquires a lock, and never produces an `output.json` or collects an artifact; a budget-exceeded halt drains the live set via the existing SIGTERM/SIGKILL protocol; and `flowr diff` against an R6-era report treats the new R7 top-level fields with neutral values so cross-round comparison continues to work without exit `5`.
