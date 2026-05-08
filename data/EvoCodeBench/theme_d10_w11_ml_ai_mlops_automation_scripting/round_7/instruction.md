Two changes this round:

**Change `compare` composite scoring to importance-weighted averaging:**

The compare command currently computes each experiment's composite score as the simple arithmetic mean of normalized metric values (equal weight for all shared metrics). This treats a metric that barely varies across experiments the same as one that shows dramatic differences, which dilutes the ranking signal.

Change composite scoring to importance-weighted averaging: each shared metric's weight is the sample standard deviation of that metric's normalized values across all included experiments (Bessel's correction, dividing by n-1). Normalize weights to sum to 1. When there is only 1 experiment or all weights are 0 (every metric has identical normalized values across all experiments), fall back to equal weights (1/K each for K shared metrics).

This changes `composite_score`, `rank`, and `summary.best_experiment`. It does NOT change `normalized` values, Pareto frontier, `dominance_depth`, or `correlations`.

**Add `mlpipe profile <pipeline.yaml>` command:**

A pipeline execution profiling command that analyzes performance characteristics of completed experiments. Exits with non-zero code and error message if the pipeline can't be loaded, has validation errors, or has zero completed experiments.

Output JSON:

```json
{
  "pipeline": "image-classifier",
  "total_experiments": 12,
  "completed_experiments": 10,
  "critical_path": {
    "stages": ["data-ingestion", "preprocessing", "model-training", "evaluation", "export"],
    "mean_duration_seconds": 4.5,
    "fraction_of_total": 0.82
  },
  "stage_profiles": [
    {
      "name": "data-ingestion",
      "mean_duration_seconds": 1.5,
      "std_duration_seconds": 0.3012,
      "coefficient_of_variation": 0.2008,
      "bottleneck_score": 0.2308,
      "is_bottleneck": true
    }
  ],
  "parameter_sensitivity": {
    "learning_rate": {
      "training_loss": 0.8765,
      "eval_accuracy": 0.1234
    }
  },
  "parallel_speedup": {
    "sequential_mean_seconds": 5.5,
    "parallel_mean_seconds": 4.5,
    "max_speedup": 1.2222
  }
}
```

**critical_path**: The longest-duration path through the stage dependency DAG.

Compute each stage's mean duration across completed experiments using the same duration computation as the status command (from `start_time`/`end_time` in stage state files, in seconds, each individual stage duration rounded to 1 decimal place before aggregation). For each stage, compute its "longest path to here" value: `longest_to[stage] = stage_mean_duration + max(longest_to[dep] for dep in depends_on)`. Stages with no dependencies have `longest_to = stage_mean_duration`. The critical path ends at the stage with the maximum `longest_to` value; if tied, the stage that appears first in topological order. Reconstruct the path by tracing back: at each stage, follow the dependency with the highest `longest_to` value; break ties by choosing the dependency that comes first in topological order.

- `stages`: ordered list from the first stage on the path (a root with no selected dependency) to the last (highest longest_to)
- `mean_duration_seconds`: the critical path's total duration (= the maximum longest_to value). Rounded to 1 decimal place.
- `fraction_of_total`: critical path duration / sum of all stage mean durations. 0 if the sum is 0. Rounded to 4 decimal places.

**stage_profiles** (array in topological stage order):
- `mean_duration_seconds`: mean of stage durations across completed experiments. Rounded to 1 decimal place.
- `std_duration_seconds`: sample standard deviation (Bessel's correction, N-1). 0 if only 1 completed experiment. Rounded to 4 decimal places.
- `coefficient_of_variation`: std / mean. 0 if mean is 0. Rounded to 4 decimal places.
- `bottleneck_score`: stage mean / sum of all stage means. 0 if the sum is 0. Rounded to 4 decimal places.
- `is_bottleneck`: true if bottleneck_score > 1.0 / number_of_stages

**parameter_sensitivity** (all keys sorted alphabetically at both levels):
For each pipeline parameter and each metric with `minimize` or `maximize` objective, compute eta-squared — the proportion of variance in that metric explained by that parameter. Group completed experiments by the parameter's value (extract parameter values from experiment IDs using the same logic as the export command). For each group, collect the metric values from that experiment's stage state files.

`eta_squared = SS_between / SS_total` where:
- `SS_total = sum((x_i - grand_mean)^2)` across all values
- `SS_between = sum(n_k * (mean_k - grand_mean)^2)` across all groups

If SS_total is 0, fewer than 2 groups with data, or fewer than 2 total values, eta_squared is 0. Rounded to 4 decimal places. Metrics with `report` objective are excluded.

**parallel_speedup**:
- `sequential_mean_seconds`: sum of all stage mean durations. Rounded to 1 decimal place.
- `parallel_mean_seconds`: the critical path duration. Rounded to 1 decimal place.
- `max_speedup`: sequential / parallel. 1.0 if either value is 0. Rounded to 4 decimal places.

Experiments are scoped to the pipeline's parameter grid (same scoping as report, export, status). Stages with no completed experiments have mean duration 0.
