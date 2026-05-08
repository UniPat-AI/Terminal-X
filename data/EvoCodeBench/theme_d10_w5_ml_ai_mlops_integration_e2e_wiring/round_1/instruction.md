We need a command-line ML pipeline orchestrator called `mlpipe`, implemented in Go. It manages end-to-end ML workflows: define pipeline stages as a directed acyclic graph in a JSON config, then `mlpipe` validates, executes, and tracks the entire flow — from data loading through feature engineering, model training, evaluation, and model registration.

The tool must be implemented as a Go program. The final deliverable is a single binary named `mlpipe` located in the project root directory.

## Pipeline Configuration Format

Pipelines are defined in JSON files:

```json
{
  "pipeline": {
    "name": "my-pipeline",
    "params": {"data_dir": "/data", "target_col": "label"}
  },
  "stages": [
    {
      "name": "load-data",
      "type": "data-source",
      "depends_on": [],
      "inputs": {},
      "params": {"path": "${data_dir}/train.csv"}
    },
    {
      "name": "features",
      "type": "transform",
      "depends_on": ["load-data"],
      "inputs": {"data": "load-data.data"},
      "params": {"operations": [{"op": "zscore", "columns": ["age", "income"]}]}
    }
  ]
}
```

- `pipeline.params`: optional global parameters. Any string value in `params` of any stage containing `${key}` is replaced with the corresponding global param value before execution. `--param key=value` CLI flags override config-level params.
- `stages[].depends_on`: array of stage names this stage must wait for.
- `stages[].inputs`: optional map of local port names to `<stage_name>.<output_port>` references. When a stage specifies an input, it receives the artifact produced by that output port.
- `stages[].params`: stage-type-specific configuration.

## Stage Types

### data-source

Loads tabular data from a CSV file. First row is always the header.

**Params:** `path` (string, required), `schema` (optional object mapping column names to `"numeric"` or `"categorical"`).

Without explicit schema, a column is `"numeric"` if every non-empty value in that column parses as a number (integer or float); otherwise it is `"categorical"`.

**Output ports:** `data` — the loaded dataset.

### transform

Applies an ordered sequence of data transformations. Each operation's output feeds the next.

**Params:** `operations` — ordered array of operation objects.

**Operations:**

- `{"op": "zscore", "columns": ["col1", ...]}` — For each listed column: subtract the column mean and divide by standard deviation. If stddev is 0, all output values are 0.
- `{"op": "minmax", "columns": ["col1", ...], "min": 0, "max": 1}` — Scale each listed column to `[min, max]`. If all values are equal, output is `min`. `min` and `max` default to 0 and 1 if omitted.
- `{"op": "onehot", "columns": ["col1", ...]}` — For each listed column, remove it and insert one binary column per unique value, named `<col>_<value>`. New columns are ordered alphabetically by value. Values are `1` or `0`.
- `{"op": "label_encode", "columns": ["col1", ...]}` — Replace each listed column's values with integers: sort unique values alphabetically, assign 0, 1, 2, ...
- `{"op": "log", "columns": ["col1", ...]}` — Natural logarithm. If any value is ≤ 0, the stage fails with an error.
- `{"op": "polynomial", "columns": ["col1", "col2"], "degree": 2}` — Generate all polynomial feature combinations up to the given degree (combinations with replacement). For columns `[a, b]` degree 2, generate: `a^2`, `a*b`, `b^2`. Column names use the format `<c1>*<c2>` for products, `<c>^<n>` for powers. All generated columns are appended; the original columns are kept. Generated column order: sorted lexicographically by the tuple of column names in each term.
- `{"op": "window_agg", "column": "col", "window": 3, "agg": "mean"}` — Sliding window aggregation. For row `i`, aggregate rows from `max(0, i-window+1)` to `i` (inclusive). Supported aggregations: `mean`, `sum`, `max`, `min`. Output column is named `<col>_<agg>_w<window>` and is appended to the dataset. The original column is kept.

**Output ports:** `data` — the transformed dataset.

### split

Splits a dataset into training and test portions.

**Params:** `ratio` (float, fraction for train set, e.g. 0.8), `seed` (integer), `stratify` (optional, column name for stratified splitting).

Deterministic split: generate a permutation of row indices using Fisher-Yates shuffle seeded with `seed`. Take the first `floor(n * ratio)` rows as training, the rest as test. For stratified splitting: apply the same ratio within each class of the stratify column, then concatenate.

**Output ports:** `train`, `test` — the split datasets.

### train

Trains a machine learning model.

**Params:** `algorithm` (string), `target` (column name), `features` (optional list of column names; default: all numeric columns except target), `hyperparams` (object).

The task type (classification vs regression) is auto-detected: if the target column contains only values `0` and `1`, it is classification; otherwise regression.

**Supported algorithms:**

- `linear-regression` — Ordinary least squares via the normal equation (with bias term). Always regression.
- `logistic-regression` — Binary classifier using sigmoid function and gradient descent. Hyperparams: `learning_rate` (float, default 0.01), `epochs` (int, default 1000). Always classification.
- `decision-tree` — CART: Gini impurity for classification splits, variance reduction for regression splits. Hyperparams: `max_depth` (int, default 10), `min_samples_split` (int, default 2).
- `random-forest` — Ensemble of decision trees, each trained on a bootstrap sample using a random feature subset. Hyperparams: `n_estimators` (int, default 10), `max_depth` (int, default 10), `max_features` (`"sqrt"`, `"log2"`, or `"all"`, default `"sqrt"`). Classification: majority vote. Regression: mean.
- `gradient-boost` — Sequential boosted decision trees fit to residuals (regression) or negative gradients of log-loss (classification). Hyperparams: `n_estimators` (int, default 100), `learning_rate` (float, default 0.1), `max_depth` (int, default 3). Initial prediction: mean (regression) or log-odds (classification).
- `knn` — K-nearest neighbors using Euclidean distance. Hyperparams: `k` (int, default 5). Classification: majority vote among k nearest. Regression: mean of k nearest targets.

**Output ports:** `model` — the trained model artifact; `predictions` — model predictions on the training data.

### evaluate

Evaluates a trained model on a dataset.

**Params:** `metrics` (array of metric name strings), `threshold` (optional object: metric name → minimum acceptable value).

**Classification metrics** (when target is binary 0/1, where 1 is the positive class):

- `accuracy` — correct predictions / total
- `precision` — TP / (TP + FP); 0 if denominator is 0
- `recall` — TP / (TP + FN); 0 if denominator is 0
- `f1` — 2 * precision * recall / (precision + recall); 0 if denominator is 0
- `auc` — Area under the ROC curve. Use trapezoidal rule on the sorted prediction scores (the raw continuous output before thresholding). For logistic regression this is the sigmoid output; for tree-based classifiers this is the class-1 probability from leaf proportions; for KNN this is the proportion of positive neighbors.
- `logloss` — -mean(y * ln(p) + (1-y) * ln(1-p)), where p is clamped to [1e-15, 1-1e-15]
- `confusion_matrix` — `{"tp": N, "fp": N, "tn": N, "fn": N}`

**Regression metrics:**

- `mse` — mean squared error
- `rmse` — square root of MSE
- `mae` — mean absolute error
- `r2` — 1 - SS_res / SS_tot, where SS_tot = sum((y - mean(y))²); if SS_tot is 0, r2 is 0
- `mape` — mean(|y - ŷ| / |y|) * 100, skipping rows where y = 0

The `threshold` map gates pass/fail: if all metric values meet or exceed their thresholds, `pass` is true.

**Output ports:** `report` — evaluation report.

### register

Registers a model in the persistent model registry.

**Params:** `model_name` (string), `tags` (optional string array), `stage` (`"staging"` or `"production"`, default `"staging"`), `promotion_rules` (optional object mapping stage name to metric threshold object, e.g. `{"production": {"f1": 0.9}}`).

Version is auto-incremented per model name (starting from 1). The evaluation report metrics (from the connected evaluate stage) are attached to the registry entry.

**Output ports:** `entry` — the registered model entry.

## CLI Commands

All output goes to stdout as JSON. Errors go to stderr as `{"error": "message"}` with a non-zero exit code.

### `mlpipe run <config.json> [--param key=value ...]`

Execute the pipeline. Stages run in topological order. If a stage fails, all stages that depend on it (directly or transitively) are marked `skipped`.

**Output:**
```json
{
  "pipeline": "<name>",
  "status": "success" | "failed",
  "stages": {
    "<stage_name>": {
      "status": "success" | "failed" | "skipped",
      "duration_ms": 42,
      "outputs": {"<port>": "<artifact_id>"},
      "error": "only present if failed"
    }
  },
  "artifacts": {
    "<artifact_id>": {
      "stage": "<stage_name>",
      "port": "<port_name>",
      "type": "dataset" | "model" | "report" | "entry",
      "summary": {}
    }
  }
}
```

**Artifact summaries by type:**
- `dataset`: `{"rows": N, "columns": N, "column_names": [...], "column_types": [...]}`
- `model`: `{"algorithm": "...", "target": "...", "features": [...], "hyperparams": {...}}`
- `report`: `{"metrics": {"name": value, ...}, "pass": true/false}`
- `entry`: `{"name": "...", "version": N, "stage": "..."}`

**Artifact IDs** follow the format: `<pipeline_name>-<stage_name>-<port_name>-<unix_timestamp>`.

### `mlpipe validate <config.json>`

Validate a pipeline config without executing.

```json
{"valid": true, "errors": []}
{"valid": false, "errors": ["cycle detected involving stages: a, b, c", "stage 'x' references unknown dependency 'y'"]}
```

**Validation checks:** cycle detection, missing dependency references, duplicate stage names, unknown stage types (`data-source`, `transform`, `split`, `train`, `evaluate`, `register` are the only valid types), input port references to non-existent stage or output port names.

### `mlpipe registry list [--name <name>] [--stage <stage>] [--tag <tag>]`

List models in the registry, optionally filtered. Returns a JSON array:
```json
[{"name": "...", "version": 1, "stage": "staging", "tags": [...], "metrics": {...}, "registered_at": "2024-01-15T10:30:00Z"}, ...]
```
Sorted by name ascending, then version descending.

### `mlpipe registry info <name>:<version>`

Return full details for a specific model version:
```json
{"name": "...", "version": 1, "stage": "staging", "tags": [...], "metrics": {...}, "hyperparams": {...}, "artifact_refs": {...}, "promotion_rules": {...}, "registered_at": "..."}
```

### `mlpipe registry promote <name>:<version> <target_stage>`

Promote a model to a new stage. Valid transitions: `staging` → `production` → `archived`. Skipping stages is not allowed.

If `promotion_rules` exist for the target stage and the model's metrics do not meet the thresholds, promotion fails.

Promoting to `production` automatically archives any existing `production` model of the same name.

```json
{"success": true, "message": "promoted to production", "previous_stage": "staging", "new_stage": "production"}
{"success": false, "message": "metric f1 (0.75) below threshold (0.9)"}
```

### `mlpipe registry compare <name>:<v1> <name>:<v2>`

Compare two versions of the same model:
```json
{
  "model_name": "...",
  "versions": [1, 2],
  "metrics_diff": {
    "f1": {"v1": 0.85, "v2": 0.91, "delta": 0.06, "pct_change": 7.06}
  },
  "hyperparams_diff": {
    "learning_rate": {"v1": 0.01, "v2": 0.001}
  }
}
```
`pct_change` is `(v2 - v1) / |v1| * 100`. If `v1` is 0, `pct_change` is `null`.

### `mlpipe lineage <artifact_id> [--direction up|down|both]`

Query artifact lineage. Default direction is `both`.

```json
{
  "artifact_id": "...",
  "lineage": [
    {"id": "art-1", "stage": "load", "port": "data", "type": "dataset", "inputs": [], "outputs": ["art-2"]},
    {"id": "art-2", "stage": "transform", "port": "data", "type": "dataset", "inputs": ["art-1"], "outputs": []}
  ]
}
```
`up`: ancestors only. `down`: descendants only. `both`: full connected graph.

## State Persistence

All registry entries, artifacts, and run metadata persist in a `.mlpipe/` directory relative to the current working directory as JSON files. This directory is created automatically on first use. Specifically:
- `.mlpipe/registry.json` — array of all registered model entries
- `.mlpipe/artifacts.json` — map of artifact ID to artifact metadata (stage, port, type, inputs, outputs, timestamp)
- `.mlpipe/runs/` — each pipeline run saves a `<pipeline_name>-<timestamp>.json` with the full run output

## Error Handling

- Invalid JSON config: `{"error": "invalid config: <parse error>"}`
- File not found: `{"error": "file not found: <path>"}`
- DAG cycle: `{"error": "cycle detected involving stages: <stage1>, <stage2>, ..."}`
- Unknown stage type: error listed in validation
- Stage execution failure: the stage's error field is set and downstream stages are skipped
- Registry model not found: `{"error": "model not found: <name>:<version>"}`
- Invalid promotion: `{"error": "invalid promotion: <reason>"}`
