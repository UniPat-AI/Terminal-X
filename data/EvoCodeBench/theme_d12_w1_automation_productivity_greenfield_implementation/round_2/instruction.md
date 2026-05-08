# flowr — incremental execution, resource reservations, and pipelines

Extend the existing `flowr` orchestrator with three feature families: a content-addressed build cache that lets repeat runs skip work, resource reservations so the scheduler can respect CPU and memory budgets, and a pipelined command form for steps that want to chain programs with shell pipes. All previously specified behavior continues to hold; the additions are layered on top and must not regress any existing guarantee.

## Step caching via declared inputs and outputs

Each step may now carry two optional lists:

```yaml
steps:
  - name: compile
    cmd: "gcc -c src/a.c -o build/a.o"
    inputs:  ["src/*.c", "include/**/*.h"]
    outputs: ["build/a.o"]
```

`inputs` is a list of file globs relative to the directory from which `flowr run` was invoked. Each pattern may use `*`, `**`, or be an exact path. Only regular files that match are considered; directories and symlinks that do not point at regular files are ignored. If a pattern is literal (no metacharacters) and no file exists at that path, the step is treated as failed with exit_code `null`, status `"failed"`, and a clear message that identifies the missing input. That failure is classified as a cache-key failure, not an execution failure: the step never launches a shell, but it still counts as a failed step for purposes of halt/continue and the global run status.

`outputs` is a list of exact file paths (no globs) that the step is expected to write.

Both fields default to empty. A step with neither `inputs` nor `outputs` is not cacheable and always executes, exactly as before.

### Cache key

For every cacheable step, before execution, the orchestrator computes a cache key as the SHA-256 of the JSON serialization of the following object:

```json
{
  "cmd":     "<fully interpolated cmd or JSON array of pipe stages>",
  "env":     [["KEY1","v1"], ["KEY2","v2"], ...],
  "matrix":  {"axis": "value", ...},
  "inputs":  [["path", "<sha256 of file content>"], ...],
  "outputs": ["output/path/1", "output/path/2"]
}
```

Rules for the fields:

* `cmd` is the final command after variable interpolation; for a pipelined step (see below) it is the JSON array of pipe stages after interpolation, encoded in place of a single string.
* `env` is the step's effective environment, sorted by key ascending, represented as an ordered list of `[key, value]` pairs. It is composed of: the workflow-level `env`, the step-level `env`, and the `flowr`-provided builtins available in this round (`FLOWR_RUN_ID`, `FLOWR_STEP`, and any `FLOWR_MATRIX_*` variables). Parent-process environment variables are **not** included in the cache key, and neither are any `FLOWR_*` builtins whose values depend on the current run (notably `FLOWR_RUN_ID`) — these are filtered out before hashing. The builtins are still exported to the running command; they are simply excluded from the cache-key hash so that two runs with identical workflow/step env and inputs hit the cache across different `--run-id` values.
* `matrix` is the map of the step's matrix axis values (empty object for non-matrix steps).
* `inputs` is the sorted (by path ascending) list of expanded matched file paths (relative to the invocation directory) with the SHA-256 hex digest of each file's current content. Glob results are sorted before hashing.
* `outputs` is the declared output path list, sorted ascending.

The JSON serialization is deterministic: keys appear in the order listed above, no extra whitespace between tokens, UTF-8.

### Cache lookup and skip

Cache entries live under `.flowr/cache/<key>.json` with the shape:

```json
{
  "key": "<the sha256 hex>",
  "created_at": "2026-04-17T12:34:56.789Z",
  "outputs": [
    {"path": "build/a.o", "sha256": "<hex>"}
  ]
}
```

Before running a cacheable step the orchestrator:

1. Computes the key.
2. Looks for `.flowr/cache/<key>.json`. If the file is present AND every declared output still exists on disk AND each output's current SHA-256 matches the stored `sha256`, the step is a cache hit.

A cache hit does not launch a shell. The step's status in the report is `"cached"`, a new status in addition to `ok`, `failed`, `skipped`, `cancelled`. A cached step records `attempts: 0`, `exit_code: null`, `duration_ms: 0`, and real RFC-3339 millisecond UTC `started_at` / `ended_at` timestamps captured when the cache check was performed (so downstream tooling can see that the step was observed during this run). No `stdout` or `stderr` files are written for cached steps. The step directory `steps/<name>/` is still created and still contains `meta.json`.

`order_attempted` in the report includes cached steps, placed in the order they were observed (i.e., the point at which the scheduler would otherwise have launched them).

The events log gains a new record for cache hits:

```
{"ts":"...","event":"step_cached","step":"<expanded_name>","cache_key":"<hex>"}
```

Cache hits do not produce `step_started` / `step_finished` pairs.

### Cache write and output verification

If the cache check misses, the step executes normally. After it finishes with exit code 0, the orchestrator verifies that every declared output file exists. If any is missing, the step's overall status in the report becomes `"failed"`, the exit code stored in the report remains the real exit code of the step (zero in this case), and a new field is emitted on the step entry in both `report.json` and `steps/<name>/meta.json`:

```json
"error": "missing_output"
```

Steps that fail for any other reason never carry an `error` field. When all declared outputs exist, the orchestrator writes `.flowr/cache/<key>.json` using the post-run SHA-256 of each declared output. A subsequent run with matching inputs and env will then hit the cache.

If the step exits non-zero, no cache entry is written even if outputs happen to be present. A cache-key failure due to a missing input is never written to the cache either.

### Per-step artifact additions

For every step that declares at least one input or one output (cacheable step), a single-line file `steps/<expanded_name>/cache_key` is written with the computed key, whether the step hit or missed. Non-cacheable steps do not get this file.

### Structured report upgrade

`report.json` gains three top-level fields:

* `cache_hits` — array of expanded step names that resolved from cache, in the order they were observed.
* `cache_misses` — array of expanded step names that executed (and so may have populated the cache), in the order they were first started.
* `resource_stats` — object `{"peak_cpu": N, "peak_memory_mb": N}` giving the peak concurrent sum of each resource reserved across the run. When no resource reservations are in play, both peaks are zero.

Each step entry in the `steps` map gains a `cache_key` field. Its value is the computed key string when the step is cacheable (has inputs or outputs declared), and `null` otherwise. The same field also appears in `steps/<name>/meta.json`.

### `--no-cache` flag on `flowr run`

When `--no-cache` is present, the orchestrator never reads or writes cache entries. Every cacheable step executes as if the cache were empty and no new cache file is produced. `cache_hits` is always `[]` when `--no-cache` is set. The `cache_key` field is still computed and emitted on the step entry (the key is a deterministic function of the inputs, env, and cmd and does not depend on whether caching is used for this run). The per-step `cache_key` file is still written.

### `flowr cache prune` subcommand

`flowr cache prune` scans `.flowr/cache/` in the current directory. For every `<key>.json` entry whose output list includes at least one output path that no longer exists on disk (relative to the current directory), the cache file is deleted. The command prints one line per deleted key to stdout, each line being exactly the key string followed by a newline, in ascending lexicographic order. Exit code is `0` on success. If `.flowr/cache/` does not exist, the command prints nothing and exits `0`.

## Resource slot reservations

`flowr` gains a notion of a global resource pool plus per-step reservations.

The workflow may declare a top-level block:

```yaml
resources:
  cpu: 4
  memory_mb: 8192
```

The only two allowed resource keys are `cpu` and `memory_mb`; both must be integers `>= 0`. A missing key defaults to `0`. An unknown key in `resources` is a validation error.

An optional CLI flag `--slots "cpu=4,memory_mb=8192"` overrides the YAML value entirely; the flag wins over any workflow-level declaration. Unknown keys in the flag are a CLI error (exit 4). Malformed values (non-integers, negative numbers) are a CLI error (exit 4).

A step may declare:

```yaml
steps:
  - name: heavy
    cmd: "./build.sh"
    uses:
      cpu: 2
      memory_mb: 1024
```

Rules:

* Unknown keys inside `uses` are a validation error (exit 4).
* Any requested value greater than the corresponding pool total is a validation error (exit 4). This check runs before scheduling starts, so a pathological step never wedges the scheduler.
* Missing keys inside `uses` default to `0`.
* A step that does not declare `uses` at all is treated as `{cpu: 0, memory_mb: 0}` and always fits.

### Scheduling with reservations

At every scheduling decision the orchestrator:

1. Computes the current free resource levels (pool minus the sum reserved by currently running steps).
2. From the set of ready pending steps, picks the lexicographically smallest one whose `uses` values are all `<= free`. That step is launched and its reservation is added to the in-flight total. The step can only be launched if `--max-parallel` has a free slot as well.
3. Repeats until no ready step fits or the parallelism cap is reached.

Ready steps that do not currently fit are left pending; they may be picked up on the next scheduling pass after a running step completes and releases its reservation. The scheduler does not head-of-line block: if step `a` is ready but does not fit and step `b` is ready and does fit, `b` is launched. The contract "lexicographically smallest among ready and fitting" is the precise ordering rule.

When a step is launched, its `step_started` event also includes a `slots_used` field whenever any resource key in the pool is nonzero, e.g.:

```
{"ts":"...","event":"step_started","step":"heavy","attempt":1,"slots_used":{"cpu":2,"memory_mb":1024}}
```

When no resources are declared (pool is zero on every key and no step declares `uses`), the `slots_used` field is omitted and `resource_stats` reports zero peaks.

## Pipelined command form

A step may replace `cmd` with a `pipe:` list:

```yaml
steps:
  - name: build_and_count
    pipe:
      - "find src -name '*.c'"
      - "wc -l"
```

Rules:

* `cmd` and `pipe` are mutually exclusive. Providing both on the same step is a validation error (exit 4).
* `pipe` must be a non-empty list of non-empty strings. An empty list or an empty element is a validation error (exit 4).
* Each element is subject to the same `${VAR}` interpolation rules as `cmd`, individually.
* The step is executed as a single shell invocation of the form `bash -lc "set -o pipefail; <stage1> | <stage2> | ... | <stageN>"`. The overall exit code is `0` when every stage succeeds and otherwise the exit code of the rightmost failing stage (standard pipefail semantics).
* Interpolation failures in any stage are reported before the step starts, exactly as they would be for a `cmd`.
* A pipelined step is cacheable under the same rules as a `cmd` step; its cache key uses the post-interpolation JSON array of stages in place of a single command string.

## Workflow snapshot and replay

Every `flowr run` now also writes a verbatim copy of the input YAML to `.flowr/runs/<run_id>/workflow.yaml.snapshot`. The bytes are the file's exact on-disk content at the moment the run started.

`flowr replay <run_id>` re-runs the workflow that was captured by a prior run. It reads `.flowr/runs/<run_id>/workflow.yaml.snapshot`, generates a fresh run id, and executes with the same default `--max-parallel` and resource pool as a fresh `flowr run` invocation would. Additional flags may be passed after the run id, following the same parsing rules as `flowr run`. The effective working directory for the replayed workflow is the current directory of the `flowr replay` invocation.

* If `.flowr/runs/<run_id>/` does not exist, exit `5`.
* If the directory exists but the snapshot file is missing or cannot be read, exit `4`.

## Recap of new artifacts

* `.flowr/cache/<key>.json` — content-addressed cache entries.
* `.flowr/runs/<run_id>/workflow.yaml.snapshot` — verbatim copy of the workflow YAML input.
* `.flowr/runs/<run_id>/steps/<name>/cache_key` — computed key for every cacheable step (hit or miss), single line.

## Recap of new step statuses and report fields

* Step status set is now `ok`, `failed`, `skipped`, `cancelled`, `cached`.
* Per-step entry: `cache_key` (string or null), optional `error` (only present when it equals `"missing_output"`).
* Top-level: `cache_hits`, `cache_misses`, `resource_stats`.
* New event kind: `step_cached`.
* `step_started` carries `slots_used` when resources are active.
