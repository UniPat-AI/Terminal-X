We've been running the pipeline tool in production workloads and discovered several behavioral issues that need to be corrected. These corrections fix observable bugs and improve semantic correctness of outputs.

## 1. Metric Computation Edge Cases

### MAPE with Zero Actual Values

The MAPE (Mean Absolute Percentage Error) metric currently returns `0.0` when all actual values in the dataset are zero. This is misleading because `0.0` implies perfect prediction accuracy, when in reality the metric is undefined in this case.

**Corrected behavior:**

- Rows where the actual value is zero should be skipped when computing MAPE (this was already the case for individual rows, but the "all zeros" case needs fixing).
- When **all** actual values are zero (no rows can be used for computation), MAPE should be reported as `null` in the output JSON, not `0.0`.
- When some actual values are zero and some are non-zero, MAPE is computed over the non-zero rows only, as before.

### R-Squared (R2) with Constant Actual Values

The R2 metric currently returns `0.0` when the total sum of squares (SS_tot) is zero (i.e., all actual values are identical). This is incorrect:

- If SS_tot is zero and SS_res is also zero (predictions perfectly match the constant actuals), R2 should be `1.0` (perfect prediction).
- If SS_tot is zero but SS_res is non-zero (predictions differ from the constant actual value), R2 should be reported as `null` — the metric is undefined.

## 2. Registry Compare with Mismatched Metrics

When comparing two model versions using `mlpipe registry compare`, if a metric exists in one version but not the other, the missing value is currently reported as `0.0`. This is misleading because it conflates "metric not computed" with "metric has value zero."

**Corrected behavior:**

- When a metric is present in one version but absent in another, the missing version's value should be `null` (not `0.0`).
- The `delta` and `pct_change` fields should also be `null` when either version's value is `null`.

## 3. Cache Stats Omission with --no-cache

When running a pipeline with `--no-cache`, the output currently includes `"cache_stats": {"hits": 0, "misses": 0}`. This is semantically incorrect — caching was not used at all, so reporting cache statistics is misleading.

**Corrected behavior:**

- When `--no-cache` is used, the `cache_stats` field should be omitted entirely from the pipeline run output.
- When caching is enabled (default), `cache_stats` continues to appear as before with `hits` and `misses` counts.

## 4. Plan Command: Register Stage Cache Status

Register stages have side effects (writing to the model registry). They are never actually cached during pipeline execution. However, the `plan` command currently reports a computed `cache_status` ("hit" or "miss") for register stages, which is misleading.

**Corrected behavior:**

- In the plan output, register stages should have `"cache_status": "uncacheable"` instead of "hit", "miss", or "unknown".
- All other stage types continue to show their computed cache status as before.

## 5. Unchanged Behaviors

All other pipeline behavior remains the same:

- All stage types, algorithms, transform operations, pipeline configuration format.
- Caching mechanics (cache keys, cache storage, invalidation via content hashing).
- K-fold cross-validation execution and fold partitioning.
- Plan command output format (except the register stage cache_status fix above).
- Registry operations (register, list, info, promote) except the compare fix above.
- Artifact lineage tracking.
- All command-line interface and subcommand structure.
