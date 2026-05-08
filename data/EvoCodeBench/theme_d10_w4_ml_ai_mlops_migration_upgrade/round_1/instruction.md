**gomlops** is a Go-based ML model lifecycle management platform built as a monolithic HTTP service. We are planning a major modernization effort, but before any migration work can begin, the system must pass a thorough validation against its original design contracts.

Build and run the server (`cd /app && go build -o gomlops . && ./gomlops`), then verify each subsystem against the contracts below. Fix every deficiency you find so the system fully conforms.

---

## Model Registry

- Register new models with name, framework, description, and optional tags.
- Create numbered versions under a model (auto-incrementing from 1). Each version carries a `metrics` map (string→float64), a `tags` list, and an optional `model_config` object. New versions start in `development` stage.
- Promote versions through lifecycle stages following these valid transitions:
  - `development` → `staging` or `archived`
  - `staging` → `production` or `archived`
  - `production` → `archived`
- **Only one version per model may be in `production` at any time.** Promoting a version to `production` must automatically demote the current production version (if any) to `archived`.
- **GET model details must return versions sorted by version number descending** (latest version first).
- List models with optional filtering by `framework` and/or `tag` query parameters.
- **Delete a model** (DELETE endpoint). Deleting a model must also automatically unload it from the serving cache if it is currently loaded. Return 404 if the model does not exist.

## Pipeline Engine

- Execute multi-step pipelines where each step declares a name, type, config, and a list of dependency step names.
- Resolve execution order via topological sort. Reject pipelines containing dependency cycles.
- **Steps with dependencies must receive as input the merged outputs from all their declared dependencies** — specifically, all `"data"` arrays from dependency outputs are concatenated into a single `"data"` array for the dependent step. Steps with no dependencies receive the pipeline's initial input.
- Built-in step types:
  - `transform`: apply a transformation to the `"data"` array. Modes include `scale` (multiply by `factor`), `offset` (add `offset`), `normalize` (min-max scale to [0,1]), `identity` (pass-through), `clip` (clamp to `[low, high]`), `log` (natural log).
  - `validate`: check data against constraints (`min_value`, `max_value`, `min_count`). Returns `{"valid": bool, "errors": [...], "data": [...]}`.
  - `aggregate`: compute a statistic over the `"data"` array. Operations: `sum`, `mean`, `count`, `min`, `max`.
  - `filter`: select elements from the `"data"` array based on a comparison condition. The config specifies `"mode"` (one of `gt`, `lt`, `gte`, `lte`, `eq`, `ne`) and `"threshold"` (a number). For example, `{"mode": "gt", "threshold": 5}` keeps only elements strictly greater than 5.
  - `export`: format data for output. Formats: `json`, `csv`, `summary`.
- **The `normalize` transform must use min-max normalization**: `(x - min) / (max - min)`. The result range is [0, 1] when max ≠ min.
- Report per-step execution time (`duration_ms`) and `status` ("success" or "failed"). Mark the entire pipeline as "failed" if any step fails.

## Experiment Tracker

- Create named experiments. Log runs under an experiment with `parameters` (string→float64), `metrics` (string→float64), and `tags` (string→string).
- Compute aggregate metrics across all runs in an experiment:
  - `mean`: arithmetic mean of the metric values.
  - `median`: middle value (average of two middle values for even-length lists).
  - `p95`, `p99`: linear interpolation percentile. For a sorted array of `n` values, the rank is `p * (n - 1)`. If the rank is not an integer, interpolate linearly between the two nearest values. For example, `p95` of `[10, 20, 30, 40, 50]` has rank `0.95 * 4 = 3.8`, giving `40 * 0.2 + 50 * 0.8 = 48.0`.
  - `weighted_mean`: weighted average using a specified parameter as weight. Formula: `sum(value_i * weight_i) / sum(weight_i)`.
- **Aggregation must only consider runs that actually contain the specified metric.** Runs that lack the metric entirely must be skipped — they must not contribute a zero or any other default value to the aggregation.
- **The aggregation response must include a `count` field** indicating how many runs were actually used in the computation (i.e., runs that had the specified metric). This count must reflect the number of runs after filtering, not the total number of runs in the experiment.

## Model Serving

- Load a model version for serving by specifying model name + version number, or model name + stage.
- Accept inference requests with `model_name` and `input` (array of floats), routed to the loaded model.
- **Inference response must include**: `model_name` (string), `version` (integer — the version number, not the stage name), `predictions` (array of floats), and `latency_ms` (float).
- Supported model types in `model_config`:
  - `linear`: `{"model_type": "linear", "weights": [...], "bias": float}` → prediction = `sum(weights[i] * input[i]) + bias`
  - `polynomial`: `{"model_type": "polynomial", "coefficients": [...]}` → for each input x, prediction = `sum(coefficients[i] * x^i)`
- Reject inference requests for models that are not loaded, with an appropriate error.
- Unloading a model removes it from the serving cache.
