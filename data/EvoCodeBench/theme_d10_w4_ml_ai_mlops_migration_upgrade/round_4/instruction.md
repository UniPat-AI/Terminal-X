The platform is expanding its operational observability and governance features. This round adds four new capabilities across different subsystems.

---

## Experiment Comparison

Add an endpoint to compare a specific metric across multiple experiments, enabling cross-experiment benchmarking:

- **GET /api/v1/experiments/compare?experiments=exp1,exp2,exp3&metric=accuracy**
- The `experiments` query parameter is a comma-separated list of experiment names.
- Response structure:
  ```json
  {
    "metric": "accuracy",
    "experiments": [
      {"name": "exp1", "mean": 85.0, "min": 80.0, "max": 90.0, "count": 3},
      {"name": "exp2", "mean": 78.0, "min": 70.0, "max": 86.0, "count": 2}
    ],
    "best": "exp1",
    "summary": {
      "spread": 7.0,
      "experiment_count": 2,
      "total_runs": 5
    }
  }
  ```
- The `experiments` array contains one entry per experiment, with `mean`, `min`, `max` across runs that have the metric, and `count` (number of runs with that metric).
- `best`: the name of the experiment with the highest mean value for the metric.
- `summary.spread`: the difference between the highest and lowest experiment means.
- `summary.experiment_count`: number of experiments that had at least one run with the metric.
- `summary.total_runs`: total number of runs across all experiments that had the metric.
- Experiments where no runs have the specified metric are excluded from the `experiments` array (but the request still succeeds if at least one experiment has data).
- Return **400** if fewer than 2 experiment names are specified, or if the `metric` parameter is missing.
- Return **404** if any named experiment does not exist.
- Return **400** with a message containing "no data" if none of the specified experiments have any runs with the metric.

---

## Model Version Annotations

Add the ability to attach key-value annotations to model versions for governance tracking (deployment notes, review status, etc.):

- **POST /api/v1/models/{name}/versions/{num}/annotations** — Add a new annotation.
  - Request body: `{"key": "review_status", "value": "approved"}`.
  - Returns the created annotation with a `created_at` timestamp.
  - Return **409** if an annotation with the same key already exists on this version.
  - Return **400** if the key is empty or contains characters other than letters, digits, and underscores.

- **GET /api/v1/models/{name}/versions/{num}/annotations** — List all annotations on a version.
  - Response: `{"annotations": [{"key": "...", "value": "...", "created_at": "..."}], "count": N}`.
  - Annotations are returned sorted alphabetically by key.

- **DELETE /api/v1/models/{name}/versions/{num}/annotations/{key}** — Remove a specific annotation.
  - Returns **200** with `{"status": "deleted"}` on success.
  - Returns **404** if the annotation key does not exist on this version.

- Return **404** for all annotation endpoints if the model or version does not exist.
- Annotations are stored in memory and do not need to persist across restarts.
- Annotations must be included in the version object returned by the get-version endpoint, under an `"annotations"` field (a map of key→value strings). If a version has no annotations, this field is an empty object `{}`.

---

## Pipeline Validation

Add a dry-run validation endpoint that checks a pipeline definition for structural correctness without executing any steps:

- **POST /api/v1/pipelines/validate** — Validate a pipeline definition.
- Request body has the same format as the execute endpoint: `{"pipeline": {...}, "input": {...}}`.
- Response structure:
  ```json
  {
    "valid": true,
    "execution_order": ["step1", "step2", "step3"],
    "step_count": 3,
    "steps": [
      {"name": "step1", "type": "transform", "dependencies": []},
      {"name": "step2", "type": "filter", "dependencies": ["step1"]},
      {"name": "step3", "type": "aggregate", "dependencies": ["step2"]}
    ],
    "errors": []
  }
  ```
- `execution_order`: the step names in topological execution order.
- `steps`: per-step details including name, type, and declared dependencies.
- `valid` is `true` only when there are no errors.
- Validation checks (each detected issue adds an entry to the `errors` array):
  - Dependency cycles (same cycle detection as the execute endpoint).
  - References to unknown dependency names (a step depends on a step name that doesn't exist in the pipeline).
  - Unknown step types (a step type that is not one of the registered step executors).
  - Duplicate step names (two or more steps share the same name).
- When errors are detected, `valid` is `false` and `execution_order` is an empty array `[]`.
- Variable reference validation is NOT performed — only structural checks.

---

## Serving Statistics

Add automatic tracking of inference statistics and a query endpoint:

- **GET /api/v1/serving/stats** — Retrieve accumulated serving statistics.
  - Response structure:
    ```json
    {
      "total_requests": 10,
      "successful": 8,
      "failed": 2,
      "avg_latency_ms": 1.5,
      "models": {
        "model_a": {"requests": 6, "successful": 5, "failed": 1, "avg_latency_ms": 1.2},
        "model_b": {"requests": 4, "successful": 3, "failed": 1, "avg_latency_ms": 1.9}
      }
    }
    ```
  - All counters start at zero. Average latency is computed only from successful requests. If there are no successful requests, `avg_latency_ms` is `0`.
  - The `models` map includes entries only for models that have received at least one request.

- **POST /api/v1/serving/stats/reset** — Reset all statistics to zero.
  - Returns `{"status": "reset"}`.

- Every inference request (both single and batch) must contribute to the statistics:
  - Single inference (`POST /api/v1/serving/infer`): counts as one request toward the inferred model.
  - Batch inference (`POST /api/v1/serving/batch`): each request in the batch counts individually toward its respective model. Skipped requests (from `stop_on_error` strategy) do not count.
  - A request is "successful" if it produces predictions without error; "failed" if it results in an error (e.g., model not loaded).
  - Latency for statistics is taken from the per-request `latency_ms` value.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. Pipeline execution, templates, skip conditions, variable context, output transforms, model registry, experiment tracking, and model serving retain their existing functionality.
