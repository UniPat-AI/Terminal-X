We're expanding the pipeline tool to handle more realistic production scenarios — specifically around flow control, ensemble models, and validation.

## 1. Stage Skipping

Users sometimes need to re-run a pipeline while bypassing certain stages. The `run` command now accepts `--skip-stage <name>` flags (can be specified multiple times) to skip named stages during execution.

**Behavior:**

- Skipped stages are marked with `"status": "skipped"` in the output. They produce no outputs and have `duration_ms: 0`.
- Any stage that depends on a skipped stage (directly or transitively) is also automatically skipped — this is a cascading skip.
- Skipped stages are not cached and do not count toward `cache_stats`.
- The pipeline status remains `"success"` if only skipped stages are non-successful (i.e., skipping is not a failure).
- If a stage name in `--skip-stage` doesn't exist in the pipeline, the command should return an error: `"unknown stage: <name>"`.

Example:
```
mlpipe run config.json --skip-stage transform --skip-stage eval
```

## 2. Ensemble Stage Type

A new stage type `"ensemble"` is introduced for combining predictions from multiple trained models.

**Configuration:**

```json
{
  "name": "combine",
  "type": "ensemble",
  "depends_on": ["model_a", "model_b"],
  "inputs": {
    "models": ["model_a.model", "model_b.model"],
    "data": "split.test"
  },
  "params": {
    "strategy": "vote",
    "target": "label"
  }
}
```

**Parameters:**
- `strategy`: Either `"vote"` (majority voting, for classification) or `"average"` (mean prediction, for regression).
- `target`: The target column name (used to generate predictions).

**Inputs:**
- `models`: An array of model references (unlike other stages that use string references, ensemble takes an array).
- `data`: A dataset reference for generating predictions.

**Outputs:**
- `predictions`: A dataset containing the ensemble predictions (same format as train stage predictions output).
- `model`: A virtual ensemble model object. This is a model with `algorithm: "ensemble"` and `model_data` containing references to the constituent models. The ensemble model itself is not directly usable for prediction outside the ensemble context.

**Execution:**
- For `"vote"` strategy: Each model predicts on the data. The ensemble prediction for each row is the most common predicted class (mode). Ties are broken by selecting the lowest numeric class value.
- For `"average"` strategy: Each model predicts on the data. The ensemble prediction for each row is the arithmetic mean of all model predictions.
- The ensemble's output ports are `predictions` (dataset) and `model` (model object).

**Validation:**
- Ensemble must have at least 2 model inputs.
- Ensemble stage output ports: `predictions` and `model`.

## 3. Standalone Validate Command

A new command `mlpipe validate <config.json>` performs validation without executing or planning.

**Output format:**
```json
{
  "valid": true,
  "errors": []
}
```

Or on failure:
```json
{
  "valid": false,
  "errors": [
    "stage 'x' references unknown dependency 'y'",
    "cycle detected involving stages: a, b"
  ]
}
```

Unlike `plan`, the `validate` command:
- Does not check cache status.
- Does not compute execution order (beyond what's needed for cycle detection).
- Reports ALL validation errors, not just the first one.
- Never modifies any state.
- Accepts `--param key=value` flags for parameter substitution before validation.

## 4. Pipeline Failure Mode

The pipeline configuration now supports an optional `on_failure` field:

```json
{
  "pipeline": {
    "name": "resilient-pipeline",
    "on_failure": "continue"
  },
  "stages": [...]
}
```

**Modes:**
- `"stop"` (default): Current behavior — when any stage fails, the entire pipeline stops. Stages that haven't run yet are not executed.
- `"continue"`: When a stage fails, execution continues for stages that do NOT depend on the failed stage. Stages that depend on the failed stage are marked as `"skipped"` (not "failed"). The pipeline's overall status is `"failed"` if any stage failed, but all independent paths complete.

**Output in continue mode:**
- Failed stages have `"status": "failed"` with their error message.
- Stages that depend on a failed stage have `"status": "skipped"` with no error.
- Stages on independent paths execute normally.
- The pipeline's `"status"` is `"failed"` if any stage has status `"failed"`.

## 5. Unchanged Behaviors

All existing pipeline configuration, stage types (data-source, transform, split, train, evaluate, register), algorithms, transform operations, caching, K-fold cross-validation, plan command, registry operations, lineage tracking, and the corrections from the previous round remain unchanged.

Ensemble stages participate in caching like any other stage (cache key includes type + params + input cache keys). Ensemble stages are included in plan command output with output ports `predictions` and `model`.
