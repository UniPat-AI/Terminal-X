This round introduces behavioral changes that conflict with prior assumptions, along with new features.

---

## Behavioral Changes (Conflicts)

### 1. Experiment Mean Aggregation: Trimmed Mean

The `mean` aggregation type for experiment metrics now computes a **trimmed mean** when there are 4 or more data points:

- When the number of matching runs is **4 or more**, the highest and lowest values are dropped before computing the mean. This produces a more robust average that is less sensitive to outliers.
- When the number of matching runs is **fewer than 4**, the regular arithmetic mean is computed (no trimming).
- This applies to both unfiltered and tag-filtered aggregations.
- Example: values `[70, 80, 85, 90, 95]` with 5 points >= 4, so drop lowest (70) and highest (95), trimmed mean = (80 + 85 + 90) / 3 = 85.

### 2. Pipeline CSV Export: Header Row

The pipeline `export` step with `format: "csv"` now includes a header row in the output:

- Previously, CSV output was just comma-separated values: `1,2,3`.
- Now, the first line is a header `index,value` followed by a newline, then each data element on its own line in `index,value` format.
- Example for data `[10, 20, 30]`:
  ```
  index,value\n0,10\n1,20\n2,30
  ```
- The `content` field in the export output contains this multi-line string.
- Other export formats (`json`, `summary`) remain unchanged.

### 3. Annotation Keys Are Now Case-Insensitive

Previously, annotation keys were case-sensitive. Now, annotation keys are normalized to **lowercase** on both write and read:

- When adding an annotation via `AddAnnotation`, the key is converted to lowercase before storing. For example, adding key `"Review_Status"` stores it as `"review_status"`.
- The duplicate-key check is case-insensitive: if `"review_status"` exists and you try to add `"Review_Status"`, it should return the "already exists" error.
- `GetAnnotations` returns all keys in lowercase.
- `DeleteAnnotation` also normalizes the key to lowercase for lookup.
- The key validation regex (`^[a-zA-Z0-9_]+$`) still applies to the **original** key before normalization (so the key must still be valid alphanumeric+underscore characters).
- The annotation key in the handler validation also uses the lowercased version for the regex check after normalization (but since lowercasing only changes letter case and the regex allows both, this is always fine).

### 4. Model Version Tags Are Now Deduplicated and Sorted

When creating a model version, tags are now automatically **deduplicated** and **sorted alphabetically**:

- If the creation request includes duplicate tags like `["beta", "alpha", "beta", "gamma", "alpha"]`, the stored (and returned) tags will be `["alpha", "beta", "gamma"]`.
- This applies only at version creation time. The tags array in the response and in subsequent reads will always be deduplicated and sorted.
- If the tags array is empty or nil, it remains as-is (empty array).

---

## New Features (Extensions)

### 5. Model Version Diff

Add an endpoint to compare the metrics and configuration between two versions of a model:

- **GET /api/v1/models/{name}/versions/diff?v1=1&v2=2**
- Compares version `v1` and version `v2` of the named model.
- Response:
  ```json
  {
    "model": "my_model",
    "v1": 1,
    "v2": 2,
    "metric_diff": {
      "accuracy": {"v1": 80.0, "v2": 90.0, "delta": 10.0},
      "loss": {"v1": 50.0, "v2": 40.0, "delta": -10.0}
    },
    "stage_diff": {"v1": "staging", "v2": "production"},
    "tags_diff": {"v1": ["v1-tag"], "v2": ["v2-tag"]}
  }
  ```
- `metric_diff`: For each metric that exists in **either** version, show the v1 value, v2 value, and the delta (v2 - v1). If a metric exists in only one version, the missing side is `null` and the delta is also `null`.
- `stage_diff`: The stages of both versions.
- `tags_diff`: The tag arrays of both versions.
- Return **400** if `v1` or `v2` query parameters are missing or not valid integers, or if v1 == v2.
- Return **404** if the model does not exist or either version does not exist.

### 6. Serving Health Check

Add a per-model health check endpoint that verifies a loaded model's status against the registry:

- **GET /api/v1/serving/models/{name}/health**
- Checks the loaded model against the current registry state.
- Response:
  ```json
  {
    "model_name": "my_model",
    "status": "healthy",
    "loaded_version": 2,
    "loaded_stage": "production",
    "registry_stage": "production",
    "stage_match": true
  }
  ```
- `status` is `"healthy"` when the loaded version's stage in the registry matches the stage that was recorded when the model was loaded. Otherwise, `status` is `"stale"`.
- `stage_match` is `true` when `loaded_stage` equals `registry_stage`, `false` otherwise.
- If the model's registry entry or the loaded version no longer exists in the registry (e.g., model was deleted), `status` is `"orphaned"`, `registry_stage` is `"unknown"`, and `stage_match` is `false`.
- Return **404** if the model is not currently loaded for serving.

### 7. Experiment Metric Correlation

Add an endpoint to compute the Pearson correlation coefficient between two metrics across all runs of an experiment:

- **GET /api/v1/experiments/{name}/correlation?metrics=accuracy,loss**
- `metrics` is a comma-separated pair of exactly two metric names.
- Computes the Pearson correlation coefficient `r` between the two metrics across all runs that have **both** metrics.
- Response:
  ```json
  {
    "experiment": "exp1",
    "metric_x": "accuracy",
    "metric_y": "loss",
    "r": -0.95,
    "count": 5
  }
  ```
- `r` is the Pearson correlation coefficient, rounded to 4 decimal places (as a float, not string).
- `count` is the number of runs that have both metrics.
- If fewer than 2 runs have both metrics, return **400** with an error message.
- If the standard deviation of either metric is zero (all values are the same), `r` is `0`.
- Return **400** if the `metrics` parameter is missing, or does not contain exactly two metric names.
- Return **404** if the experiment does not exist.

### 8. Pipeline Execution History

Add endpoints to record and list pipeline execution results in memory:

- **POST /api/v1/pipelines/history/record**
  - Body:
    ```json
    {
      "pipeline_name": "my_pipeline",
      "status": "success",
      "total_time_ms": 123.45,
      "step_count": 3
    }
    ```
  - Records a pipeline execution result. Each record gets a sequential ID (starting from 1) and a `recorded_at` timestamp (ISO 8601 / RFC3339 format).
  - Response:
    ```json
    {
      "id": 1,
      "pipeline_name": "my_pipeline",
      "status": "success",
      "total_time_ms": 123.45,
      "step_count": 3,
      "recorded_at": "2025-01-01T00:00:00Z"
    }
    ```
  - Return **400** if `pipeline_name` is empty.
  - This endpoint is the only operation that creates pipeline history records. Normal `POST /api/v1/pipelines/execute` requests do not automatically add entries to the history.

- **GET /api/v1/pipelines/history?limit=10**
  - Returns the last N execution records (most recent first).
  - `limit` (optional, default 10): Maximum number of records to return.
  - Response:
    ```json
    {
      "records": [...],
      "total": 25,
      "returned": 10
    }
    ```
  - `total` is the total number of stored records. `returned` is the number actually returned (min of total and limit).

### 9. Model Version Rollback

Add an endpoint to roll back a model version to its initial state:

- **POST /api/v1/models/{name}/versions/{num}/rollback**
- Restores the version's stage to `"development"` (the stage at creation time).
- Preserves annotations but removes all lineage records for that version (sets lineage to empty array).
- Also resets `demoted_by` to 0.
- Response:
  ```json
  {
    "status": "rolled_back",
    "model": "my_model",
    "version": 2,
    "stage": "development"
  }
  ```
- Return **404** if the model or version does not exist.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. Experiment cloning, model version filtering, pipeline validation (including empty name check), batch inference strategy echo, templates, skip conditions, variable context, output transforms, and all other features retain their existing functionality.
