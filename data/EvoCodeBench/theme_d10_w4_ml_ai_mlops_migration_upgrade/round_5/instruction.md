This round adds new capabilities and fixes issues discovered in the existing platform.

---

## New Features (Extensions)

### 1. Experiment Cloning

Add an endpoint to clone an experiment, creating a deep copy with all its runs under a new name:

- **POST /api/v1/experiments/{name}/clone** — Clone an experiment.
- Request body: `{"new_name": "experiment_v2"}`.
- Creates a new experiment with all runs from the source experiment copied over (deep copy of parameters, metrics, and tags for each run). The deep copy must produce independent maps — modifications to the clone's run tags/metrics/parameters must never affect the source experiment's runs, and vice versa.
- The cloned runs get new sequential run IDs (continuing from the global run counter), not the original IDs.
- Returns the newly created experiment object (with all its cloned runs).
- **Edge case — empty experiment**: If the source experiment has 0 runs, the cloned experiment must have `"runs": []` (an empty JSON array, never `null`).
- Return **404** if the source experiment does not exist.
- Return **409** if an experiment with `new_name` already exists.
- Return **400** if `new_name` is empty.

### 2. Model Version Filtering

Add a dedicated endpoint to list and filter versions of a specific model:

- **GET /api/v1/models/{name}/versions?stage=staging&min_metric=accuracy:80**
- `stage` (optional): Filter to only versions in the specified stage (e.g., "development", "staging", "production", "archived").
- `min_metric` (optional): Filter to versions where a specific metric meets a minimum threshold. Format: `metric_name:value` (e.g., `accuracy:80`). Only versions that have the specified metric AND whose value is >= the threshold are included.
- Both filters can be combined (AND logic).
- Response:
  ```json
  {
    "model": "my_model",
    "versions": [...filtered version objects...],
    "count": N
  }
  ```
- Versions in the response are sorted by version number **descending** (highest version number first).
- When no versions match the filters, the response must be `"versions": []` (empty JSON array, never `null`) and `"count": 0`.
- Return **404** if the model does not exist.
- Return **400** if the `min_metric` format is invalid (not in `name:value` format or value is not a number).

### 3. Model Lineage Tracking

Track which model version was derived from (promoted from) which stage. When a version is promoted, record the promotion action in a lineage trail. Add an endpoint to query lineage:

- **GET /api/v1/models/{name}/lineage** — Returns the promotion lineage for all versions of a model.
- Each version entry in the response includes:
  - `version`: the version number
  - `current_stage`: the version's current stage
  - `promotions`: an array of promotion records in **chronological order** (oldest first), each containing **exactly three fields**:
    - `from_stage`: the stage the version was promoted from
    - `to_stage`: the stage the version was promoted to
    - `timestamp`: when the promotion occurred (RFC3339 format, e.g. `"2024-01-15T10:30:00Z"`)
  - `demoted_by`: (optional, only present if the version was automatically demoted) the version number that caused the demotion. This field must be **omitted entirely** (not set to 0 or null) when the version has not been demoted.
- When a version has no promotions, `promotions` must be an empty JSON array `[]`, never `null`.
- The response format is:
  ```json
  {
    "model": "my_model",
    "versions": [
      {
        "version": 1,
        "current_stage": "staging",
        "promotions": [
          {"from_stage": "development", "to_stage": "staging", "timestamp": "..."},
          {"from_stage": "staging", "to_stage": "production", "timestamp": "..."},
          {"from_stage": "production", "to_stage": "staging", "timestamp": "..."}
        ],
        "demoted_by": 2
      }
    ]
  }
  ```
- **Versions** in the response are sorted by version number **ascending** (lowest version number first).
- **Auto-demotion lineage**: When promoting version N to production causes version M to be automatically demoted from production to staging, the demotion must be recorded as a promotion record in version M's lineage (with `from_stage: "production"`, `to_stage: "staging"`), AND `demoted_by` must be set to N on version M. In a chain of demotions (v1->prod, v2->prod demotes v1, v3->prod demotes v2), each demoted version's `demoted_by` reflects the version that *directly* replaced it (v1's `demoted_by` is 2, v2's `demoted_by` is 3).
- Return **404** if the model does not exist.
- **Implementation detail**: To track lineage, add a `Lineage` field (slice of promotion records) to the `Version` struct. Each time `PromoteVersion` is called, append a record with `from_stage`, `to_stage`, and `timestamp`. When a version is automatically demoted (e.g., from production to staging when another version takes over production), also record the demotion in the demoted version's lineage AND store the version number that caused the demotion.

### 4. Experiment Run Bulk Tagging

Add an endpoint to update tags on multiple runs at once:

- **POST /api/v1/experiments/{name}/runs/bulk-tag** — Bulk update tags.
- Request body:
  ```json
  {
    "run_ids": ["run_1", "run_2"],
    "tags": {"environment": "production", "approved": "true"}
  }
  ```
- For each run in `run_ids`, merge the provided tags into the run's existing tags (overwrite if key exists, add if new).
- Returns:
  ```json
  {
    "updated": 2,
    "not_found": ["run_99"],
    "tags_applied": {"environment": "production", "approved": "true"}
  }
  ```
- `updated` is the count of runs that were successfully updated.
- `not_found` is an array of run IDs that were not found in the experiment. When all runs are found, this must be `[]` (empty JSON array, never `null`). When no runs are found (every ID is invalid), `updated` must be `0` and `not_found` must list all the invalid IDs.
- Return **404** if the experiment does not exist.
- Return **400** if `run_ids` is empty or `tags` is empty.

---

## Corrections

### 5. Pipeline Validation: Empty Step Names

The pipeline validation endpoint (`POST /api/v1/pipelines/validate`) does not detect steps with empty names. Steps with an empty `name` field should be rejected as invalid:

- Add a validation check: any step with an empty `name` field adds an error `"step at index N has empty name"` (where N is the 0-based index of the step in the pipeline's steps array).
- When empty name errors are detected, `valid` is `false` and `execution_order` is `[]`.
- This check should run before the dependency and cycle checks (since empty names would make those checks meaningless).

### 6. Batch Inference: Strategy Echo

The batch inference response (`POST /api/v1/serving/batch`) currently omits the strategy that was applied. Add the `strategy` field to the response so clients can confirm which strategy was used:

- The response should include `"strategy": "independent"` or `"strategy": "stop_on_error"` at the top level alongside `results`, `total_latency_ms`, and `summary`.
- If the client did not specify a strategy, the default `"independent"` should still appear in the response.

### 7. Serving Stats: Zero-Division Safety and Success Rate

The serving statistics endpoint (`GET /api/v1/serving/stats`) has two issues:

**a) Zero-division on avg_latency_ms**: When there are failures but no successes for a model (or globally), `avg_latency_ms` could become `NaN` or `Infinity` due to division by zero. Fix: when `successful == 0`, `avg_latency_ms` must be exactly `0` (integer zero in JSON, not `0.0` with trailing decimals, not `NaN`, not `null`).

**b) Per-model success_rate**: The per-model stats in `models` should include a `success_rate` field computed as `successful / requests` (a float between 0.0 and 1.0). When `requests == 0`, `success_rate` should be `0`. When there are only failures (successful == 0, requests > 0), `success_rate` must be exactly `0` (not `NaN`, not `null`). When all requests succeed, `success_rate` must be exactly `1`.

### 8. Pipeline Step Retry

Pipeline steps can now have an optional `retry` field (integer, default 0). When a step fails and `retry > 0`, the engine should re-execute the step up to that many additional times. If a retry eventually succeeds, the step result should show `"status": "success"` with the successful output. If all retries are exhausted and the step still fails, the step result should show the final error.

The `StepResult` struct must include a `retries` field (integer, **always present in JSON even when zero** -- do NOT use `omitempty`). This field shows how many retry attempts were made:

- The `retry` field is part of the `Step` struct: `Retry int \`json:"retry,omitempty"\``
- The `retries` field is part of the `StepResult` struct: `Retries int \`json:"retries"\`` (NO omitempty -- always serialized)
- Example: If `retry` is 2 and the step fails on first attempt, retry up to 2 more times. If it succeeds on the 2nd retry, `"retries": 2` appears in the step result. If all 2 retries also fail, `"retries": 2` still appears.
- If `retry` is 0 or not specified, no retries occur and `"retries": 0` **must** appear in the step result.
- **Critical**: Even when a step has no `retry` field configured at all (omitted from the step definition), the `retries` field must still appear in the step result JSON as `"retries": 0`. It is never omitted.
- The retry mechanism applies after skip condition checks (if a step is skipped, no retry is needed).
- Retries use the same input and config each time.

### 9. Pipeline Step Timeout + Sleep Step

Each pipeline step can have an optional `"timeout_ms"` field (integer, default 0 meaning no timeout). If a step's execution takes longer than `timeout_ms` milliseconds, it is killed and marked with `"status": "timed_out"`:

- The `timeout_ms` field is part of the `Step` struct: `TimeoutMs int \`json:"timeout_ms,omitempty"\``
- When a step times out, the `StepResult` has `"status": "timed_out"` and `"error": "step timed out after Nms"` (where N is the timeout value).
- When `timeout_ms` is 0 or not specified, no timeout is applied (the step runs to completion normally).
- The timeout wraps the entire execution of the step (including any retries). If the step has both `retry` and `timeout_ms`, the timeout applies to the total execution including all retry attempts.
- When a step times out, the pipeline status becomes `"failed"` and no further steps execute.

Additionally, add a new step type `"sleep"`:

- `StepSleep StepType = "sleep"` — registered in `NewEngine`.
- The sleep step reads `"duration_ms"` from its config (a float64 value in milliseconds) and sleeps for that duration.
- After sleeping, it returns `{"data": input["data"]}` (passes through the input data unchanged).
- If `duration_ms` is missing or not a number, the step fails with an error.
- The sleep step is primarily useful for testing timeouts.

**Implementation detail**: Wrap the executor call in a goroutine. Use a channel or `context.WithTimeout` to enforce the deadline. If the deadline is exceeded, set the step result to timed_out.

### 10. Model Dependency Graph

Models can declare dependencies on other models. This tracks which models rely on which other models for ensemble inference, feature pipelines, or chained predictions:

- **POST /api/v1/models/{name}/dependencies** — Declare dependencies.
  - Request body: `{"depends_on": ["model_a", "model_b"]}`
  - Each model name in `depends_on` must exist in the registry; return **400** if any does not exist.
  - A model cannot depend on itself; return **400** with error `"model cannot depend on itself"`.
  - Circular dependencies must be detected; return **400** with error `"circular dependency detected"`. For example, if A depends on B, then B cannot be made to depend on A.
  - If a dependency already exists, it is silently ignored (idempotent).
  - Returns: `{"model": "name", "dependencies": ["model_a", "model_b"]}` with all current direct dependencies.
  - Return **404** if the model does not exist.

- **GET /api/v1/models/{name}/dependencies** — Get the dependency graph.
  - Returns:
    ```json
    {
      "model": "name",
      "direct": ["model_a", "model_b"],
      "transitive": ["model_a", "model_b", "model_c"]
    }
    ```
  - `direct`: The model's immediately declared dependencies (sorted alphabetically).
  - `transitive`: All dependencies reachable through the graph (including direct ones), sorted alphabetically. If model_a depends on model_c, then model_c appears in the transitive list even though it was not declared directly.
  - When no dependencies exist, `direct` and `transitive` must be `[]` (empty arrays, never null).
  - Return **404** if the model does not exist.

- **DELETE /api/v1/models/{name}/dependencies/{dep}** — Remove a specific dependency.
  - Removes the direct dependency from `name` to `dep`.
  - Returns `{"status": "deleted"}`.
  - Return **404** if the model does not exist or the dependency does not exist.

**Implementation detail**: Store dependencies as a map of model name to slice of dependency names in the Registry struct. The circular dependency check should use depth-first search on the proposed new graph (including the new edges) before committing.

### 11. Experiment Comparison: Single Experiment Support

The experiment comparison endpoint (`GET /api/v1/experiments/compare`) currently requires at least 2 experiments. Change the behavior to also handle a single experiment gracefully:

- When exactly 1 experiment is provided AND that experiment has data for the specified metric:
  - Return a normal comparison response with one entry in `experiments`.
  - `best` is set to that experiment's name.
  - `summary.spread` is `0` (since there is only one experiment, there is no spread).
  - `summary.experiment_count` is `1`.
  - `summary.total_runs` is the count of runs with the metric.
- When 0 experiments are provided, continue to return **400** with `"experiments query parameter is required"`.
- When 1 experiment is provided but it has no data for the metric, return **400** with the existing `"no data for metric"` error.
- All other behavior with 2+ experiments remains unchanged.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. Experiment comparison (now with single-experiment support), model annotations, pipeline templates, skip conditions, variable context, output transforms, serving statistics, and all other features retain their existing functionality.

Annotations continue to be returned sorted alphabetically by key. Model version promotion continues to auto-demote existing production versions to staging. All empty collection fields in JSON responses must be empty arrays `[]` or empty objects `{}`, never `null`.
