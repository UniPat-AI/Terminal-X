Phase 2 continues with behavioral changes that conflict with prior assumptions, plus new features building on existing infrastructure.

---

## Behavioral Changes (Conflicts)

### Normalize Transform — Symmetric Range [-1, 1]

The normalize transform now maps values to the **[-1, 1]** range instead of [0, 1]:

- New formula: `2 * (x - min) / (max - min) - 1`
- When all values are identical (zero range), return **0.0** (the midpoint of [-1, 1]).
- This replaces the previous [0, 1] normalization and the 0.5 zero-range behavior entirely.
- Example: normalizing `[10, 20, 30, 40, 50]` produces `[-1.0, -0.5, 0.0, 0.5, 1.0]`.

### Production Demotion — Staging Instead of Archived

When a new version is promoted to production, the previously-production version is now demoted to **staging** instead of archived:

- This allows the old production version to be re-promoted later without requiring a new version.
- All other stage transition rules remain unchanged (development can go to staging or archived, staging can go to production or archived, production can go to archived directly, and archived has no outbound transitions).
- Example: If version 1 is in production and version 2 is promoted to production, version 1 becomes `"staging"` (not `"archived"`).

### Weighted Mean — Metric-Based Weights

The `weighted_mean` experiment aggregation now reads weight values from the run's **metrics** map instead of the parameters map:

- Previously: `weighted_mean` with `weight_param=w` used `run.Parameters["w"]` for the weight.
- Now: `weighted_mean` with `weight_param=w` uses `run.Metrics["w"]` for the weight.
- The computation formula is unchanged — only the data source for weights changes.
- Runs that lack the weight metric are skipped (consistent with how runs lacking the target metric are already skipped).

### Template Execution Metadata

When a pipeline is executed through a template (`POST /api/v1/pipelines/templates/{name}/execute`), the response now includes a `"template_info"` top-level field alongside the existing pipeline result fields:

```json
{
  "template_info": {
    "template_name": "my_template",
    "resolved_params": {"factor": 5, "mode": "scale"},
    "defaults_used": ["factor"]
  },
  "status": "success",
  "steps": [...],
  "total_time_ms": 1.2
}
```

- `template_name`: the name of the template used.
- `resolved_params`: the complete parameter map after defaults are applied (includes both user-provided and default values). If the template has no parameters, this is `{}`.
- `defaults_used`: an alphabetically sorted array of parameter names where the default value was used (i.e., the user did not provide a value). If no defaults were used or the template has no parameters, this is `[]`.
- Previously, template execution returned the raw pipeline result. This change adds the `template_info` field while all existing fields (`status`, `steps`, `total_time_ms`) remain at the top level.

### Model Detail Stage Summary

The `GET /api/v1/models/{name}` response now includes a `"stage_summary"` field that counts how many versions are in each stage:

```json
{
  "name": "my_model",
  "framework": "pytorch",
  "versions": [...],
  "stage_summary": {
    "development": 2,
    "staging": 1,
    "production": 1,
    "archived": 0
  }
}
```

- The `stage_summary` always contains all four stages as keys, with integer counts.
- All existing fields in the model detail response remain unchanged.
- This affects only the single-model detail endpoint, not the model list endpoint.

---

## New Features (Extensions)

### Pipeline Step Skip Condition

Pipeline steps can now be conditionally skipped based on a pipeline variable's value:

- A step's `config` map may include a `"skip_condition"` key with the structure:
  ```json
  {"var": "avg", "op": "gt", "threshold": 50}
  ```
- Supported operators: `"gt"`, `"lt"`, `"eq"`, `"gte"`, `"lte"`, `"ne"`.
- Evaluation:
  - If the referenced variable exists in the pipeline variable context (set by a prior step's `set_vars`) and the condition evaluates to true, the step is **skipped**.
  - A skipped step produces output `{"status": "skipped", "data": []}` and has step status `"skipped"` in the pipeline result.
  - If the referenced variable does not exist, the skip condition is ignored and the step executes normally.
  - `set_vars` and `output_transform` are NOT applied on skipped steps.
  - The pipeline continues execution — skipped steps are not failures.
  - Downstream steps that depend on a skipped step receive its output through the normal dependency merge mechanism.

### Experiment Metric History

Add an endpoint to retrieve the chronological history of a specific metric across all runs:

- **GET /api/v1/experiments/{name}/metrics/{metric}/history**
- Response:
  ```json
  {
    "experiment": "exp1",
    "metric": "accuracy",
    "history": [
      {"run_id": "run_1", "value": 80.0},
      {"run_id": "run_2", "value": 85.0}
    ],
    "count": 2
  }
  ```
- The `history` array includes only runs that have the specified metric, ordered by the order runs were added to the experiment.
- Return **404** if the experiment does not exist.
- Return **400** with a message containing "no values found" if no runs contain the specified metric.

### Experiment Run Metric Update

Add an endpoint to update an existing run's metrics:

- **PUT /api/v1/experiments/{name}/runs/{id}** — Update a run's metrics.
- Request body: `{"metrics": {"key": value, ...}}`.
- New metric keys are added to the run; existing keys have their values overwritten.
- Returns the updated run object on success.
- Return **404** if the experiment does not exist or the run ID is not found.
- After updating, subsequent aggregation queries reflect the updated metric values.

### Experiment Run Search

Add an endpoint to search/filter runs within an experiment based on metric conditions:

- **POST /api/v1/experiments/{name}/runs/search**
- Request body:
  ```json
  {
    "filters": [
      {"metric": "accuracy", "op": "gt", "value": 80},
      {"metric": "loss", "op": "lt", "value": 50}
    ]
  }
  ```
- Supported operators: `"gt"`, `"lt"`, `"gte"`, `"lte"`, `"eq"`.
- All filters must match for a run to be included (AND logic).
- A run must have the specified metric to match — runs missing a filtered metric are excluded.
- Response: `{"runs": [...run objects...], "count": N}`.
- If `filters` is empty or not provided, return all runs.
- Return **404** if the experiment does not exist.

---

## Unchanged Behavior

All existing endpoints and behaviors not mentioned above continue to operate as previously specified. Pipeline templates, batch inference, version comparison, tag-filtered aggregation, pipeline variable context, pipeline output transforms, experiment run deletion, and the `range` aggregation operation retain their existing functionality.
