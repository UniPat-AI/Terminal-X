Add a `mlpipe compare <pipeline1.yaml> <pipeline2.yaml> ...` command for cross-pipeline multi-objective experiment analysis. It takes two or more pipeline YAML files (each must have been previously run) and outputs JSON to stdout.

The command should:

1. For each pipeline, generate its expected experiment IDs from its parameter grid (same logic used by `plan` and `run`). Look up corresponding state directories under `.mlpipe/state/`. If any pipeline has zero matching experiments, exit with an error. If experiment IDs from different pipelines collide, exit with an error.

2. Identify shared objective metrics: metrics with `minimize` or `maximize` objective that are declared in ALL provided pipelines' YAML definitions. Metrics with `report` objective are excluded. If no shared objective metrics exist, exit with an error.

3. For each experiment, collect metric values from its stage state files. If an experiment is missing any shared metric (because a stage was skipped or failed), exclude that experiment from the analysis entirely.

4. Min-max normalize each shared metric across ALL included experiments: `normalized = (value - min) / (max - min)`. If all values for a metric are identical, set normalized to 0.5. For `minimize` objectives, invert after normalization: `inverted = 1 - normalized`. After this step, higher always means better.

5. Compute the Pareto frontier: experiment A dominates experiment B if A's normalized value is >= B's on ALL shared metrics AND strictly greater on at least one. An experiment is Pareto-optimal if no other experiment dominates it.

   Additionally, compute **dominance depth** for each experiment using iterative Pareto peeling (also known as non-dominated sorting). Depth 0 = Pareto frontier (not dominated by any experiment). Depth 1 = experiments that become non-dominated after removing all depth-0 experiments. Depth k = experiments that become non-dominated after removing all experiments with depth < k. Continue until all experiments are assigned a depth.

6. Compute pairwise correlations for each unordered pair of shared metrics, using raw (un-normalized) values:

   **Spearman rank correlation**: Use fractional ranking for tied values (average of the positions they would occupy). Formula: `rho = 1 - 6 * sum(d_i^2) / (n * (n^2 - 1))` where d_i is the difference in fractional ranks for each experiment and n is the number of experiments.

   **Kendall's tau-b**: For every unordered pair of experiments (i, j), compare the two metrics:
   - If both metrics differ between i and j: **concordant** if the metrics move in the same direction (`(a_i - a_j)` and `(b_i - b_j)` have the same sign), **discordant** otherwise.
   - If only the first metric is tied (same value for both experiments but second metric differs): count as `tied_first`.
   - If only the second metric is tied: count as `tied_second`.
   - If both metrics are tied: count as `tied_both` (excluded from all other counts).
   
   Formula: `tau_b = (concordant - discordant) / sqrt((concordant + discordant + tied_first) * (concordant + discordant + tied_second))`
   
   If the denominator is zero (which happens when all values of one metric are identical), set tau to null.

   For both correlations: round to 4 decimal places. If n < 3, set both rho and tau to null.

7. Compute a composite score for each experiment: the arithmetic mean of its normalized (direction-adjusted) values across all shared metrics. Rank experiments by composite score descending. Break ties alphabetically by experiment ID. Ranks are 1-indexed and dense (no gaps).

Output JSON format:
```json
{
  "pipelines": ["name1", "name2"],
  "shared_metrics": ["m1", "m2"],
  "experiments": [
    {
      "id": "exp_...",
      "pipeline": "pipeline-name",
      "metrics": {"m1": 1.5, "m2": 0.3},
      "normalized": {"m1": 0.8, "m2": 0.6},
      "composite_score": 0.7,
      "rank": 1,
      "is_pareto_optimal": true,
      "dominance_depth": 0
    }
  ],
  "pareto_frontier": ["exp_a", "exp_b"],
  "correlations": {
    "m1_vs_m2": {"spearman_rho": -0.85, "kendall_tau": -0.73, "n": 16}
  },
  "summary": {
    "total_experiments": 16,
    "pareto_count": 4,
    "max_dominance_depth": 3,
    "best_experiment": {
      "id": "exp_...",
      "pipeline": "pipeline-name",
      "composite_score": 0.95
    }
  }
}
```

Sorting rules: `pipelines` array in command-line order. `shared_metrics` sorted alphabetically. `experiments` array sorted by `rank` ascending, then by `id` alphabetically for same rank. `pareto_frontier` sorted alphabetically. Correlation keys use format `metricA_vs_metricB` where metricA < metricB alphabetically.
