Two changes this round:

**Fix standard deviation in `report`**: The `metric_summary` in the report command currently uses population standard deviation (dividing by N). It should use sample standard deviation with Bessel's correction (dividing by N-1). When there's only one experiment (N=1), std should be 0.0.

**Add `mlpipe sweep <pipeline.yaml> --metric <name> --param <name>`**: Analyze how a single parameter affects a specific metric. The command takes a pipeline that has been previously run and examines the relationship between one parameter and one metric across all completed experiments.

The sweep should:

1. Validate that the specified metric exists as a declared metric (any objective) in the pipeline's stage definitions. Error if not found.

2. Validate that the specified parameter exists in the pipeline's parameter definitions. Error if not found.

3. Group experiments by the specified parameter's value. For each group, collect the specified metric's value from the experiment's state files. If an experiment doesn't have the metric (stage skipped/failed), exclude it from that group. Error if no experiments have the metric at all.

4. For each group (parameter value), compute:
   - `count`: number of experiments with the metric
   - `mean`: arithmetic mean
   - `std`: sample standard deviation (Bessel's correction, N-1; 0.0 when count=1)
   - `min`: minimum value
   - `max`: maximum value

5. Compute the one-way ANOVA F-statistic across all groups:
   - Between-group variance: `sum(n_k * (mean_k - grand_mean)^2) / (K - 1)` where K is the number of groups, n_k is group size, mean_k is group mean, grand_mean is the overall mean of all values.
   - Within-group variance: `sum((n_k - 1) * var_k) / (N - K)` where N is the total number of observations and var_k is the sample variance of group k.
   - `F = between_group_variance / within_group_variance`
   - If K < 2 or N <= K, set F to null.

6. Determine the `best_value`: the parameter value whose group has the best mean for the metric. "Best" depends on the metric's declared objective: lowest mean for `minimize`, highest mean for `maximize`. For `report` objectives, use highest mean. Break ties alphabetically by parameter value (as strings).

7. Compute `effect_size`: `(max_group_mean - min_group_mean) / pooled_std`, where `pooled_std = sqrt(within_group_variance)`. If pooled_std is 0 or within_group_variance cannot be computed (K < 2 or N <= K), set effect_size to null. Round to 4 decimal places.

Output JSON format:
```json
{
  "parameter": "learning_rate",
  "metric": "train_loss",
  "objective": "minimize",
  "groups": [
    {
      "value": "0.001",
      "count": 4,
      "mean": 0.533,
      "std": 0.0343,
      "min": 0.492,
      "max": 0.574
    }
  ],
  "anova_f": 1020.3,
  "best_value": "0.001",
  "effect_size": 28.88
}
```

Groups sorted alphabetically by `value` (as strings). All floating-point values in the output should be rounded to 4 decimal places.
