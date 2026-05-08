After internal review, we've decided to make several breaking changes to improve consistency and prepare for production deployment. These changes affect existing output formats and command behavior.

## 1. Confusion Matrix Output Format Change

The confusion matrix metric output format is changing for ALL classification evaluations, including binary classification.

**Previous behavior:** Binary classification returned a flat object `{"TP": n, "FP": n, "TN": n, "FN": n}`.

**New behavior:** ALL confusion matrices (binary and multi-class) now use a uniform structured format:

```json
{
  "labels": ["0", "1"],
  "matrix": [
    [5, 1],
    [2, 7]
  ]
}
```

Where `labels` is a sorted array of unique class values (as strings), and `matrix[i][j]` is the count of instances with actual class `labels[i]` predicted as class `labels[j]`.

For binary classification, the labels are `["0", "1"]` and the matrix is 2x2. The mapping is:
- `matrix[0][0]` = TN (actual=0, predicted=0)
- `matrix[0][1]` = FP (actual=0, predicted=1)
- `matrix[1][0]` = FN (actual=1, predicted=0)
- `matrix[1][1]` = TP (actual=1, predicted=1)

## 2. Registry List Wrapped Output

The `mlpipe registry list` command output format is changing.

**Previous behavior:** Returns a bare JSON array `[{...}, {...}]`.

**New behavior:** Returns a wrapped object:
```json
{
  "models": [{...}, {...}],
  "count": 2
}
```

The `models` array contains the same registry entry objects as before. The `count` field is the length of the `models` array. When no models match the filters, the output is `{"models": [], "count": 0}`.

## 3. Registry Promote with --force Flag

The `mlpipe registry promote` command behavior changes when promotion rules fail.

**Previous behavior:** When a model fails promotion rules (metric below threshold), the command returns `{"success": false, "message": "metric X below threshold"}` and the promotion is rejected.

**New behavior:**
- Without `--force`: Same as before — promotion is rejected when rules fail.
- With `--force`: Promotion proceeds even when rules fail. The output includes a `"warnings"` array listing which rules were overridden:

```json
{
  "success": true,
  "message": "promoted to production (forced)",
  "previous_stage": "staging",
  "new_stage": "production",
  "warnings": ["metric accuracy (0.7500) below threshold (0.9900)"]
}
```

Command syntax:
```
mlpipe registry promote <name:version> <target_stage> [--force]
```

When `--force` is used and no rules fail, the `warnings` field is an empty array.

## 4. Validate Command Error Format

The `validate` command error output is now consistent with other commands.

**Previous behavior:** When the config file doesn't exist or has invalid JSON, it calls exitError which writes to stderr.

**New behavior:** All validation errors (including file-not-found and parse errors) are reported through the standard validation output on stdout:

```json
{
  "valid": false,
  "errors": ["file not found: config.json"]
}
```

This means `mlpipe validate` NEVER writes to stderr — all output goes to stdout as structured JSON.

## 5. Unchanged Behaviors

- All stage types, algorithms, transform operations, pipeline execution.
- Caching mechanics and cache key computation.
- K-fold cross-validation.
- Plan command output format.
- Registry register, info, compare commands.
- Lineage tracking.
- Stage skipping, ensemble stages, on_failure mode.
- All other existing command-line interface behavior not explicitly mentioned above.
