Two changes this round:

**Fix `report`, `export`, and `sweep` to scope experiments to the pipeline's parameter grid:**

The `report` command currently reads ALL experiment directories from `.mlpipe/state/`, including experiments that belong to other pipelines. This produces incorrect results when multiple pipelines have been run. Fix `report` so that it only includes experiments whose IDs match the expected parameter combinations from the given pipeline YAML. Generate the expected experiment IDs using the same parameter expansion logic used by `plan` and `run` (sorted parameter names, `exp_` prefix, `key=value` joined with underscores). Only these experiment IDs should appear in the report output, metric_summary, metric_rankings, composite_scores, normalized_metrics, metric_importance, score_sensitivity, and best_experiment.

The same scoping fix must also apply to the `export` command and the `sweep` command: when given a pipeline YAML, they should only include experiments that match that pipeline's parameter grid.

If none of the expected experiments have any state data, exit with an error message and non-zero code.

**Add `mlpipe status <pipeline.yaml> [flags]` command:**

A new command that shows execution status with detailed analytics. It generates expected experiment IDs from the parameter grid, then checks `.mlpipe/state/` for each experiment's stage results.

Output JSON format:

```json
{
  "pipeline": "pipeline-name",
  "total_experiments": 12,
  "completed_experiments": 10,
  "failed_experiments": 1,
  "pending_experiments": 1,
  "experiments": [
    {
      "id": "exp_...",
      "status": "completed",
      "stages": [
        {
          "name": "stage-name",
          "status": "completed",
          "exit_code": 0,
          "retries": 0,
          "duration_seconds": 1.5
        }
      ],
      "completed_stages": 3,
      "total_stages": 3,
      "total_duration_seconds": 4.2,
      "parameters": {"param1": "val1", "param2": "val2"}
    }
  ],
  "stage_summary": {
    "stage-name": {
      "completed": 10,
      "failed": 1,
      "skipped": 0,
      "pending": 1,
      "mean_duration_seconds": 1.3,
      "max_duration_seconds": 2.1
    }
  },
  "parameter_breakdown": {
    "learning_rate": {
      "0.001": {"completed": 4, "failed": 0, "pending": 0},
      "0.01": {"completed": 3, "failed": 1, "pending": 0},
      "0.1": {"completed": 3, "failed": 0, "pending": 1}
    }
  },
  "health": {
    "completion_rate": 0.8333,
    "failure_rate": 0.0833,
    "most_failed_stage": "model-training",
    "slowest_stage": "model-evaluation",
    "estimated_remaining_seconds": 4.2
  }
}
```

Experiment-level `status` rules:
- `"completed"` if all stages have status `"completed"` or `"skipped"`.
- `"failed"` if any stage has status `"failed"`.
- `"running"` if any stage has status `"running"`.
- `"pending"` if the experiment directory doesn't exist or no stage files are present.

For each experiment, `stages` lists every stage defined in the pipeline (in topological/execution order), with the status read from the corresponding `.json` state file. If no state file exists for a stage, its status is `"pending"`, exit_code is -1, retries is 0, and duration_seconds is 0. `completed_stages` counts stages with status `"completed"` (not "skipped"). `total_stages` is the total number of pipeline stages.

`duration_seconds` for each stage is computed from the `start_time` and `end_time` fields in the stage's state JSON file (both RFC3339 format). If either field is missing or the stage hasn't run, duration is 0. `total_duration_seconds` for an experiment is the sum of all its stages' durations. All durations are rounded to 1 decimal place.

`stage_summary` aggregates across all experiments for each stage. `pending` counts experiments where that stage has no state file. `mean_duration_seconds` is the mean duration across experiments where the stage completed (0 if none completed). `max_duration_seconds` is the maximum duration across completed instances (0 if none).

`parameter_breakdown` groups experiments by each parameter. For each parameter, for each distinct value, count how many experiments with that parameter value are completed, failed, or pending. Parameter names sorted alphabetically; values sorted alphabetically within each parameter.

`health` section:
- `completion_rate`: completed_experiments / total_experiments, rounded to 4 decimal places.
- `failure_rate`: failed_experiments / total_experiments, rounded to 4 decimal places.
- `most_failed_stage`: the stage name with the most failures across all experiments. If tied, the one that comes first in topological order. If no failures, null.
- `slowest_stage`: the stage name with the highest mean_duration_seconds. If tied, the one that comes first in topological order. If no stages have completed, null.
- `estimated_remaining_seconds`: for pending experiments, estimate their duration by using the mean total_duration_seconds of completed experiments. Multiply mean duration by number of pending experiments. 0 if no pending experiments or no completed experiments to estimate from. Round to 1 decimal place.

`parameters` in each experiment entry maps parameter names to their values, extracted from the experiment ID using the pipeline's parameter definitions (same extraction logic as the export command).

The `experiments` array is sorted alphabetically by experiment ID. The `stages` array within each experiment follows the pipeline's stage execution order (topological sort).

Supported flags:
- `--filter-status <status>`: only include experiments with the given status in the `experiments` array. Valid values: `completed`, `failed`, `pending`, `running`. The summary counts and `stage_summary`/`parameter_breakdown`/`health` are still computed from ALL experiments (not filtered). Only the `experiments` array is filtered.
- `--stage <name>`: only show the named stage in each experiment's `stages` array (and error if the stage doesn't exist in the pipeline). `stage_summary` still includes all stages.

Exit with a non-zero code if the pipeline YAML cannot be loaded or has validation errors. Exit with zero even if no experiments have been run (all will be "pending").
