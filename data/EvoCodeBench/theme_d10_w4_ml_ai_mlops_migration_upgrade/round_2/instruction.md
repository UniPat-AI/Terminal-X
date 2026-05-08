We're starting the first phase of platform enhancements. Below are three new capabilities to add (each with deeper requirements than a basic implementation), two behavior corrections, one new aggregation function, and five system-integration features that modify existing subsystems.

---

## New Capabilities

### Model Version Comparison

Add an endpoint for comparing metrics across specific versions of a model:

- **GET /api/v1/models/{name}/versions/compare?versions=1,2,3** — Compare the specified versions.
- The `versions` query parameter is a comma-separated list of integer version numbers.
- Response structure:
  ```json
  {
    "model": "<model_name>",
    "versions": [
      {"number": 1, "stage": "production", "metrics": {"accuracy": 80, "loss": 50}},
      {"number": 2, "stage": "staging", "metrics": {"accuracy": 85, "loss": 40}},
      {"number": 3, "stage": "development", "metrics": {"accuracy": 90, "loss": 30}}
    ],
    "metric_summary": {
      "accuracy": {"min": 80, "max": 90, "first": 80, "last": 90, "improvement": 10, "mean": 85, "trend": "improving"},
      "loss": {"min": 30, "max": 50, "first": 50, "last": 30, "improvement": -20, "mean": 40, "trend": "degrading"}
    }
  }
  ```
- The `versions` array in the response must be sorted by version number ascending.
- `metric_summary` covers every metric that appears in **any** of the compared versions. For each metric:
  - `min` / `max`: the minimum and maximum values across compared versions that have the metric (skip versions that lack it).
  - `first` / `last`: the values from the lowest-numbered and highest-numbered versions, respectively, among those that have the metric.
  - `improvement`: `last - first`.
  - `mean`: the arithmetic mean of the metric's values across all compared versions that have it.
  - `trend`: `"improving"` if `improvement > 0`, `"degrading"` if `improvement < 0`, `"stable"` if `improvement == 0`.
- Return **404** if the model does not exist.
- Return **400** if any requested version number does not exist, or if fewer than 2 versions are specified, or if duplicate version numbers appear in the query.

### Pipeline Templates

Add the ability to save pipeline definitions as named, reusable templates:

- **POST /api/v1/pipelines/templates** — Create a new template. Request body: `{"name": "...", "description": "...", "pipeline": {...}}` where the `pipeline` object has the same structure as in the direct pipeline execution endpoint. Optionally includes `"parameters"` (see Template Parameters section below). Return **201** on success.
- **GET /api/v1/pipelines/templates** — List all saved templates. Returns an array of template objects. Default sort is alphabetical by name (ascending). Supports an optional `?sort=created_at` query parameter to sort by creation time ascending instead.
- **GET /api/v1/pipelines/templates/{name}** — Retrieve a template by name.
- **PUT /api/v1/pipelines/templates/{name}** — Update an existing template's description, parameters, and/or pipeline definition. Request body: `{"description": "...", "parameters": [...], "pipeline": {...}}`. Returns the updated template object. Sets the `updated_at` timestamp on the template. Return **404** if the template does not exist.
- **DELETE /api/v1/pipelines/templates/{name}** — Delete a template.
- **POST /api/v1/pipelines/templates/{name}/execute** — Execute a saved template with the given input: `{"input": {...}, "params": {...}}`. Uses the standard pipeline engine and returns the same result format as the direct pipeline execution endpoint. The `params` field is optional and used for parameter substitution (see Template Parameters section).

Requirements:
- Templates are stored in memory only (no persistence across server restarts).
- Template response objects include `name`, `description`, `parameters`, `pipeline`, `created_at`, and `updated_at` fields. `updated_at` is `null` when a template has never been updated, and contains a timestamp after an update. `parameters` is `null` when no parameters are declared.
- **Name validation**: Template names must match the pattern `[a-zA-Z0-9_-]+` (one or more alphanumeric characters, underscores, or hyphens) and be at most 64 characters long. Return **400** if the name is invalid (empty names also fail this validation).
- Return **409** (Conflict) when creating a template whose name already exists.
- Return **404** when getting, updating, deleting, or executing a template that does not exist.

### Batch Inference

Add a batch inference endpoint that processes multiple inference requests in a single call:

- **POST /api/v1/serving/batch** — Process a batch of inference requests.
- Request body: `{"requests": [{"model_name": "...", "input": [...]}, ...], "strategy": "independent"}`.
- The `strategy` field is optional and defaults to `"independent"`:
  - `"independent"`: Every request is processed regardless of whether other requests succeed or fail.
  - `"stop_on_error"`: Requests are processed in order. If any request fails, all subsequent requests are **not** executed and appear in the results with `{"model_name": "...", "status": "skipped"}` instead of a normal result or error.
- Response structure (independent strategy):
  ```json
  {
    "results": [
      {"model_name": "m1", "version": 1, "predictions": [...], "latency_ms": 0.5},
      {"model_name": "m2", "error": "model \"m2\" is not loaded for serving"}
    ],
    "total_latency_ms": 1.5,
    "summary": {"total": 2, "succeeded": 1, "failed": 1}
  }
  ```
- Response structure (stop_on_error strategy, error at index 1):
  ```json
  {
    "results": [
      {"model_name": "m1", "version": 1, "predictions": [...], "latency_ms": 0.5},
      {"model_name": "m2", "error": "model \"m2\" is not loaded for serving"},
      {"model_name": "m3", "status": "skipped"}
    ],
    "total_latency_ms": 1.5,
    "summary": {"total": 3, "succeeded": 1, "failed": 1, "skipped": 1}
  }
  ```
- Each request in the batch is processed independently (under `"independent"` strategy). A failure in one request must not affect others.
- Successful results include `model_name`, `version` (integer version number), `predictions`, and `latency_ms`.
- Failed results include `model_name` and `error` (string description).
- Skipped results (only with `"stop_on_error"`) include `model_name` and `"status": "skipped"`.
- `summary` always includes `total`, `succeeded`, and `failed`. When strategy is `"stop_on_error"`, it also includes `skipped`.
- `total_latency_ms` reports the wall-clock time for the entire batch.
- Return **400** if the `requests` array is empty or missing.

---

## Behavior Corrections

### Normalize Transform — Zero-Range Behavior

When all values in the data array are identical (max equals min), the `normalize` transform must return **0.5** for each element instead of 0.0. The value 0.5 represents the midpoint of the [0, 1] normalization range, indicating that all values are at an equal relative position when there is no spread. This applies only when max == min; all other normalize behavior remains unchanged.

### Experiment Aggregation — Run Identification

The experiment metric aggregation response must now include a `"run_ids"` field: an array of string run IDs listing exactly which runs contributed to the computation. These are the runs that contained the specified metric (consistent with the existing `count` field). The order of IDs matches the order in which runs were encountered.

---

## New Pipeline Aggregation Function

The `aggregate` pipeline step type must now support an additional operation:

- `"range"`: computes `max - min` of the data array. Returns `0` for arrays with fewer than 2 numeric elements.

This operation uses the same step interface as existing aggregation operations (`sum`, `mean`, `count`, `min`, `max`), and its result is stored in the `result` field of the step output (same as other aggregate operations).

---

## Pipeline Variable Context

Add a variable context system to the pipeline engine that allows steps to capture values from their output and make them available to subsequent steps as config parameters.

- **Setting variables**: Any pipeline step can include a `"set_vars"` field — a JSON object mapping variable names to output field names. After the step executes successfully, each mapping extracts a value from the step's output:
  - `"set_vars": {"avg": "result"}` extracts `output["result"]` and stores it as variable `avg`.
  - The extracted value must be numeric (int or float). Return a pipeline error containing "non-numeric variable" if the output field's value is not numeric.
  - Return a pipeline error containing "output field not found" if the specified output field does not exist in the step's output.

- **Using variables**: Step config values can reference variables using the `"${variable_name}"` syntax:
  - If a config value (in the step's `config` map) is exactly the string `"${variable_name}"`, it is replaced with the numeric value of that variable before the step executes.
  - The variable-setting step must be a direct or transitive dependency of the step using the variable. If the referenced variable was set by a step not in the dependency chain, return a pipeline error containing "variable not in dependency chain".
  - If the variable name has not been set by any step, return a pipeline error containing "undefined variable".

- **Execution semantics**: Variables are scoped to a single pipeline execution. They are set in topological (dependency) order. The `set_vars` extraction happens immediately after the step executes and after any output transforms are applied.

---

## Pipeline Output Transforms

Add an optional `"output_transform"` field to pipeline steps that post-processes the step's `data` array output before it is passed to dependent steps or returned in the result.

- **Supported transforms**:
  - `"sort_asc"`: Sort the `data` array numerically in ascending order.
  - `"sort_desc"`: Sort the `data` array numerically in descending order.
  - `"unique"`: Remove duplicate numeric values from the `data` array, preserving the order of first occurrence.
  - `"reverse"`: Reverse the order of elements in the `data` array.
  - `"take"`: Keep only the first N elements of the `data` array, where N is specified by the `"take_count"` field in the step's `config`. If the array has fewer than N elements, return all elements.

- **Applicability**: Output transforms only apply to steps that produce a `data` array in their output (i.e., `transform` and `filter` step types). For steps that produce other output formats (like `aggregate`'s `result`), the `output_transform` field is silently ignored.

- **Interaction with variables**: If both `output_transform` and `set_vars` are present on a step, the transform is applied first. Then `set_vars` extracts from the **transformed** output.

- **Interaction with dependent steps**: Dependent steps receive the **transformed** output (not the pre-transform output).

---

## Tag-Filtered Experiment Aggregation

Extend the existing experiment metric aggregation endpoint to support filtering runs by their tags before computing the aggregation.

- **Query parameter**: `tag_filter=key:value` (can appear multiple times in the query string).
  - Example: `?type=mean&tag_filter=env:prod`
  - Example: `?type=mean&tag_filter=env:prod&tag_filter=team:alpha`
  - When multiple `tag_filter` parameters are present, a run must match **all** of them (AND semantics).
  - A run matches a filter `key:value` if and only if its tags map contains the key with exactly the specified value.

- When tag filters are present, only runs matching all filters are considered for the aggregation. The `count`, `run_ids`, and computed `value` all reflect only the matching runs.

- When no `tag_filter` parameters are present, behavior is exactly as before (all runs are considered).

- Return **400** with a message containing "no runs match" if the tag filters result in zero matching runs for the specified metric (after both tag filtering AND metric-existence filtering).

---

## Template Parameters

Enhance the pipeline template system to support parameterized template definitions that can be customized at execution time.

- **Parameter declarations**: When creating a template (POST), the request body can include a `"parameters"` field — an array of parameter definitions:
  ```json
  {
    "name": "my-template",
    "description": "...",
    "parameters": [
      {"name": "factor", "type": "number", "default": 2.0},
      {"name": "mode", "type": "string"}
    ],
    "pipeline": {
      "name": "p",
      "steps": [{"name": "s1", "type": "transform", "config": {"mode": "${param.mode}", "factor": "${param.factor}"}}]
    }
  }
  ```
  Each parameter has:
  - `name` (string, required): The parameter name.
  - `type` (string, required): Either `"number"` or `"string"`.
  - `default` (optional): A default value used when the parameter is not provided at execution time. If omitted, the parameter is required at execution time.

- **Parameter substitution at execution time**: When executing a template, the request body can include `"params"`:
  ```json
  {"input": {"data": [1,2,3]}, "params": {"factor": 5, "mode": "scale"}}
  ```
  Before executing the pipeline, all string values within the pipeline's step `config` maps are scanned:
  - If a config value is exactly `"${param.NAME}"`, it is replaced with the parameter's value, using the correct JSON type: number parameters become JSON numbers, string parameters become JSON strings.
  - Parameters not provided in `params` use their declared `default` values.
  - Return **400** with a message containing "missing required parameter" if a parameter with no default is not provided in `params`.
  - Return **400** with a message containing "unknown parameter" if `params` contains a key that does not match any declared parameter name.

- **Template response format**: Template objects in all responses (create, get, list, update) include the `parameters` field. The value is the array of parameter definitions, or `null` if no parameters were declared.

- **Updating templates**: The PUT endpoint also accepts `"parameters"` in the request body to update parameter declarations.

---

## Experiment Run Deletion

Add the ability to remove individual runs from an experiment, with immediate effect on all subsequent aggregation queries.

- **DELETE /api/v1/experiments/{name}/runs/{id}** — Delete a specific run.
  - Returns **200** with `{"status": "deleted"}` on success.
  - Returns **404** if the experiment does not exist or if the specified run ID is not found within the experiment.
  - After deletion, subsequent aggregation queries must reflect the reduced set of runs: `value`, `count`, and `run_ids` all update accordingly. For example, deleting a run that contributed to a mean aggregation must change the mean value (unless the value happens to remain the same), decrease the count by one, and remove the run's ID from `run_ids`.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. The model registry, stage lifecycle, pipeline engine, experiment tracker, and serving subsystem retain their existing functionality.
