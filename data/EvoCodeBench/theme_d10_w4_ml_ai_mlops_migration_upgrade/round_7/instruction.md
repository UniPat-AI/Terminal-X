This final round adds polishing features and fixes remaining issues.

---

## New Features (Extensions)

### Experiment Leaderboard

Add an endpoint to retrieve the top runs in an experiment, ranked by a specific metric:

- **GET /api/v1/experiments/{name}/leaderboard?metric=accuracy&order=desc&limit=5**
- Returns runs sorted by the specified metric.
- `metric` (required): The metric name to rank by.
- `order` (optional, default `"desc"`): Sort order. `"desc"` for highest first, `"asc"` for lowest first.
- `limit` (optional, default 10): Maximum number of runs to return.
- Response:
  ```json
  {
    "experiment": "exp1",
    "metric": "accuracy",
    "order": "desc",
    "entries": [
      {"rank": 1, "run_id": "run_3", "value": 95.0, "parameters": {...}, "metrics": {...}},
      {"rank": 2, "run_id": "run_1", "value": 90.0, "parameters": {...}, "metrics": {...}}
    ],
    "total_runs": 5
  }
  ```
- `entries` contains at most `limit` items. Each entry includes `rank` (1-based), `run_id`, `value` (the metric value), and the full `parameters` and `metrics` maps of that run.
- `total_runs` is the number of runs that have the specified metric (not the total runs in the experiment).
- Runs that do not have the specified metric are excluded from the leaderboard.
- Return **404** if the experiment does not exist.
- Return **400** if the `metric` query parameter is missing.
- Return **400** if `order` is provided but not `"asc"` or `"desc"`.

### Serving Model Reload

Add an endpoint to reload a currently-loaded model from the registry, picking up any version/stage changes:

- **POST /api/v1/serving/models/{name}/reload**
- Reloads the model by re-fetching the same version number from the registry. This updates the loaded model's stage and config to match the current registry state.
- Response:
  ```json
  {
    "status": "reloaded",
    "model_name": "my_model",
    "version_num": 2,
    "stage": "production"
  }
  ```
- Return **404** if the model is not currently loaded for serving.
- Return **400** if the version no longer exists in the registry (e.g., model was re-created without that version).

### Experiment Run Deletion: Return Deleted Run Data

The existing `DELETE /api/v1/experiments/{name}/runs/{id}` endpoint currently returns only a status message. Modify it to return the full deleted run data:

- Response: the deleted run object including `id`, `parameters`, `metrics`, `tags`, `created_at`.
- The status code remains 200 on success and 404 when the experiment or run is not found.
- This correction enables clients to confirm which run was deleted and preserve its data before it is removed.

### Experiment Summary Statistics

Add an endpoint to compute summary statistics for a specific metric across all runs in an experiment:

- **GET /api/v1/experiments/{name}/summary?metric=accuracy**
- Computes basic statistics for the named metric across all runs.
- `metric` (required): The metric name to summarize.
- Response:
  ```json
  {
    "experiment": "exp1",
    "metric": "accuracy",
    "count": 5,
    "min": 70.0,
    "max": 95.0,
    "mean": 84.0,
    "median": 85.0
  }
  ```
- `count` is the number of runs that have the specified metric.
- `min`, `max`, `mean` are the minimum, maximum, and arithmetic mean of the metric values.
- `median` is computed as follows: sort the values in ascending order. If the count is odd, the median is the middle value. If the count is even, the median is the average of the two middle values.
- Runs that do not have the specified metric are excluded.
- Return **404** if the experiment does not exist.
- Return **400** if the `metric` query parameter is missing.
- Return **400** if no runs have the specified metric (i.e., count is 0), with message `"no runs have metric \"<name>\""`.

### Serving Model Warmup

Add an endpoint to warm up a loaded model by running a test inference:

- **POST /api/v1/serving/models/{name}/warmup**
- Runs an inference with a single zero-value input `[0.0]` on the loaded model and reports the latency.
- Response:
  ```json
  {
    "status": "warmed_up",
    "model_name": "my_model",
    "version_num": 1,
    "latency_ms": 0.05
  }
  ```
- `latency_ms` is the time taken for the warmup inference in milliseconds.
- Return **404** if the model is not currently loaded for serving.

---

## Corrections

### Pipeline Validation: Self-Dependency

The pipeline validation endpoint does not detect steps that depend on themselves. A step listing its own name in its `dependencies` array is always invalid:

- Add a validation check: if a step's `dependencies` array contains its own name, add an error `"step \"X\" depends on itself"` (where X is the step name).
- This check should produce errors even if the step name would also trigger a cycle detection, as self-dependency is a more specific and informative error.
- The check runs alongside other dependency checks (after the empty name check but before the cycle check).

### Experiment Leaderboard: Consistent Tie-Breaking

When multiple runs have the same metric value in the leaderboard, they must be ordered by run ID in ascending lexicographic order for deterministic results. Without this, the leaderboard order for tied entries would be non-deterministic.

(This is incorporated into the leaderboard specification above but noted here as a correction-type concern: the implementation must handle ties explicitly.)

### Pipeline Validation: Duplicate Step Name Error Format

The duplicate step name validation error does not quote the step name, making it inconsistent with other validation errors (e.g., the self-dependency error uses quoted names). Fix the error format:

- Change the error from `duplicate step name: X` to `duplicate step name: "X"` (with the step name in double quotes).
- This is a formatting-only correction — the duplicate detection logic itself is already correct.

### Experiment Run Deletion: Return Deleted Run Data

The existing `DELETE /api/v1/experiments/{name}/runs/{id}` endpoint currently returns only a status message. Modify it to return the full deleted run data:

- Response: the deleted run object including `id`, `parameters`, `metrics`, `tags`, `created_at`.
- The status code remains 200 on success and 404 when the experiment or run is not found.
- This correction enables clients to confirm which run was deleted and preserve its data before it is removed.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. Trimmed mean aggregation, CSV header export format, version diff, serving health check, experiment cloning, model version filtering, pipeline validation (including empty name check), batch inference strategy echo, annotations, templates, skip conditions, variable context, output transforms, serving statistics, and all other features retain their existing functionality.
