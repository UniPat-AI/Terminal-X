The `report` command's `best_experiment` selection needs to change. The rank-based approach (averaging ordinal ranks) doesn't account for how much better one experiment is over another — a tiny margin and a huge gap both contribute the same rank difference.

**Change `best_experiment` selection to composite scoring:**

1. For each metric with objective `minimize` or `maximize`, compute a min-max normalized score across all experiments:
   - `maximize`: `normalized = (value - min) / (max - min)`
   - `minimize`: `normalized = (max - value) / (max - min)`
   - When all experiments have the same value for a metric (range = 0), normalized = 0.5
2. Each experiment's composite score = arithmetic mean of its normalized values across all objective metrics.
3. `best_experiment` = experiment with the highest composite score. Break ties alphabetically by experiment ID.
4. Metrics with objective `report` are not included in the composite score calculation (they have no optimization direction).

**Add `composite_scores` to the report output:**

A new top-level field mapping experiment ID to its composite score, rounded to 4 decimal places. Sorted alphabetically by experiment ID when serialized.

**Add `normalized_metrics` to the report output:**

A new top-level field mapping experiment ID to a map of objective metric names to their min-max normalized values (rounded to 4 decimal places). This shows the per-metric breakdown behind each composite score. Sorted alphabetically by experiment ID, and within each experiment, sorted alphabetically by metric name.

**Add `metric_importance` to the report output:**

A new top-level field mapping each objective metric name to its "discriminating power" — computed as the sample standard deviation (Bessel's correction, dividing by n-1) of that metric's min-max normalized values across all experiments. Rounded to 4 decimal places. Sorted alphabetically by metric name.

- Metrics with higher importance scores differentiate experiments more.
- When there is only 1 experiment or when all experiments have the same normalized value, importance = 0.

**Add `score_sensitivity` to the report output:**

A leave-one-metric-out analysis. For each objective metric, recompute the composite score for all experiments *excluding* that metric, and report which experiment would be selected as best and its composite score. A new top-level field mapping metric name to an object with `best_without` (string, experiment ID) and `max_composite` (float, rounded to 4 decimal places). Sorted alphabetically by metric name.

- The recomputed composite uses the same normalization ranges (they don't change — removing a metric from the average doesn't change other metrics' min/max).
- When removing a metric would leave zero objective metrics, `best_without` is the alphabetically first experiment ID and `max_composite` is 0.

```json
{
  "experiments": [...],
  "metric_summary": {...},
  "metric_rankings": {...},
  "composite_scores": {
    "exp_batch_size=32_learning_rate=0.001_optimizer=adam": 0.8571,
    "exp_batch_size=32_learning_rate=0.001_optimizer=sgd": 0.6429
  },
  "normalized_metrics": {
    "exp_batch_size=32_learning_rate=0.001_optimizer=adam": {
      "eval_accuracy": 1.0,
      "train_loss": 0.7143
    },
    "exp_batch_size=32_learning_rate=0.001_optimizer=sgd": {
      "eval_accuracy": 0.2857,
      "train_loss": 1.0
    }
  },
  "metric_importance": {
    "eval_accuracy": 0.5054,
    "train_loss": 0.2020
  },
  "score_sensitivity": {
    "eval_accuracy": {"best_without": "exp_batch_size=32_learning_rate=0.001_optimizer=sgd", "max_composite": 1.0},
    "train_loss": {"best_without": "exp_batch_size=32_learning_rate=0.001_optimizer=adam", "max_composite": 1.0}
  },
  "best_experiment": "exp_batch_size=32_learning_rate=0.001_optimizer=adam"
}
```

When there are no objective metrics (all have `report` objective), `composite_scores`, `normalized_metrics`, `metric_importance`, and `score_sensitivity` should all be empty objects, and `best_experiment` should be the alphabetically first experiment ID.

Note: `metric_rankings` behavior is unchanged — it still ranks experiments per-metric for `minimize` and `maximize` objectives only, and still excludes `report` metrics. The `metric_summary` also stays unchanged (includes all metrics). Only `best_experiment` selection changes from rank-based to composite-score-based.
