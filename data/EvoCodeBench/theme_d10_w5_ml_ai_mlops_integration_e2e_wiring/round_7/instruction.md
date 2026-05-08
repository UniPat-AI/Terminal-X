We've identified several correctness issues with the recently added features that need to be fixed.

## 1. Ensemble Stage Cache Key Correctness

The ensemble stage cache key computation has a bug. When an ensemble takes models from multiple stages, the cache key must include ALL upstream model cache keys in a deterministic order. Currently, the order depends on Go map iteration order (which is random), causing non-deterministic cache keys.

**Corrected behavior:**

Ensemble stage cache keys must sort the input port names alphabetically before concatenating their upstream cache keys. Specifically, for an ensemble with inputs `{"model_1": "a.model", "model_0": "b.model", "data": "split.test"}`, the cache key input string should order the ports as: `data`, `model_0`, `model_1` (alphabetical).

This applies to ALL stage types, not just ensemble — the cache key computation for input ports should always use alphabetically sorted port names. (Verify that the existing implementation already does this for other stage types, and fix the ensemble case if it doesn't.)

## 2. Stage Skip Interaction with Cache

When a stage is skipped via `--skip-stage`, subsequent runs (without `--skip-stage`) should NOT use cached results from the skipped run. Currently there's no issue because skipped stages don't produce cache entries. However, there's an edge case: if a stage was cached from a previous full run, then skipped in the next run, then run again without skip — the cache should still be valid because skipping doesn't invalidate existing cache entries.

**Corrected behavior (clarification):** This is actually the correct behavior already, so no code change is needed. But there IS a bug: when `--skip-stage` is used and `on_failure` is `"continue"`, stages that depend on skipped stages should be marked `"skipped"` (not `"failed"`). Currently in continue mode, dependent stages of skipped stages might incorrectly get status `"failed"`.

**Fix:** In continue mode, when a stage's dependency was skipped (not failed), the stage itself should be `"skipped"`, not `"failed"`. Update the cascade logic to distinguish between failed dependencies and skipped dependencies.

## 3. History Command with CV Runs

The run history record for CV runs doesn't properly record fold-level information. The `stage_summary` only shows pre-split stages and misses the per-fold stage execution details.

**Corrected behavior:** For CV runs, the `stage_summary` should include a `folds` key:

```json
{
  "stage_summary": {
    "load": {"status": "success", "cache_hit": false, "duration_ms": 100},
    "folds": {
      "0": {"train": {"status": "success", "cache_hit": false}, "eval": {"status": "success"}},
      "1": {"train": {"status": "success", "cache_hit": true}, "eval": {"status": "success"}}
    }
  }
}
```

The `folds` key maps fold index (as string) to a map of stage names to their status within that fold.

## 4. Diff Command with Parameter Substitution

The `diff` command currently compares raw parameter values before parameter substitution. This means two configs that use different parameter names but resolve to the same values are shown as different.

**Corrected behavior:** The `diff` command should apply parameter substitution (`--param` flags and `${...}` resolution) before comparing. This means the command accepts `--param key=value` flags:

```
mlpipe diff config1.json config2.json --param data_dir=/data
```

Parameters are applied to BOTH configs before comparison. If a parameter is used in one config but not the other, that doesn't cause an error — unused parameters are silently ignored.

## 5. Validate Command Error on Ensemble with < 2 Models

The `validate` command should check that ensemble stages have at least 2 model input references (ports matching `model_*`). Currently, this is only checked at execution time, not at validation time.

**Corrected behavior:** Add a validation rule: for stages of type `"ensemble"`, count the number of input ports whose key starts with `"model_"`. If the count is less than 2, report a validation error: `"stage '<name>' ensemble requires at least 2 model inputs"`.

## 6. Unchanged Behaviors

All other pipeline behavior, command interfaces, stage types, algorithms, caching mechanics, registry operations, and output formats remain as specified in previous rounds.
