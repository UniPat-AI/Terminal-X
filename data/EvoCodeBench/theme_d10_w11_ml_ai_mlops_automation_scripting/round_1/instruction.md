I need a Go CLI tool called `mlpipe` for orchestrating ML experiment pipelines. Check out the existing project structure — there are pipeline definition YAML files in `pipelines/` and simulated stage scripts in `stages/` that you'll need to work with.

The tool should support these commands:

**`mlpipe validate <pipeline.yaml>`** — Parse the pipeline and report structural issues: circular dependencies between stages, references to undefined stages, duplicate stage names, missing required fields (name, command). Collect and print all errors found (don't stop at the first one). Exit 0 if valid, 1 otherwise.

**`mlpipe plan <pipeline.yaml>`** — Output the execution plan as JSON to stdout:

- `stages_order`: an array of arrays — each inner array is a group of stages that can run in parallel (all their dependencies are in earlier groups). Stages with no dependencies go in the first group.
- `total_experiments`: how many parameter combinations the grid produces (Cartesian product of all `parameters[*].values`). If no parameters are defined, this is 1.
- `parameter_combinations`: the full list of parameter value maps.

**`mlpipe run <pipeline.yaml> [--experiment <index>] [--resume]`** — Execute experiments:

- Without `--experiment`, run every parameter combination. With it, run only the specified zero-indexed combination.
- Each experiment gets an ID derived from its sorted parameter key=value pairs: `exp_<key1>=<val1>_<key2>=<val2>_...` (or `exp_default` when there are no parameters).
- Execute stages in topological order. Before running a stage, substitute `${param_name}` placeholders in its `env` map with the experiment's parameter values. Set those as environment variables for the stage command.
- Capture metrics from each stage's stdout: every line matching `{"metric": "<name>", "value": <number>}` is a metric data point.
- If a stage defines `retry`, re-run it on non-zero exit up to `max_attempts` times total. Delay between retries: `backoff_seconds * 2^(attempt-1)` seconds (first retry after `backoff_seconds`, second after `2*backoff_seconds`, etc.). If `backoff_seconds` is 0, no delay.
- If a stage defines `condition`, check the named metric against the threshold using the given operator. The metric must have been collected from a prior stage in this experiment. If the referenced metric hasn't been collected (e.g., the source stage was skipped or failed), treat the condition as not met. If the condition isn't met, mark the stage as `skipped` along with all stages that transitively depend on it.
- Persist execution state to `.mlpipe/state/<experiment_id>/` with one `<stage_name>.json` per stage. Each file records: `name`, `status` (one of `pending`, `running`, `completed`, `failed`, `skipped`), `exit_code`, `metrics` (array of collected metric objects), `start_time`, `end_time`, `retries`.
- With `--resume`, skip any stage whose state file shows status `completed`, restoring its metrics into the running metric context so conditions evaluate correctly.

**`mlpipe report <pipeline.yaml>`** — Summarize experiment results as JSON to stdout:

- `experiments`: array of `{"id": "...", "metrics": {"metric_name": value, ...}}` across all stages, sorted by experiment ID.
- `metric_summary`: for each metric across all experiments, compute `mean`, `std` (population standard deviation), `min`, `max`.
- `metric_rankings`: for each metric that has a declared objective (`minimize` or `maximize`), rank experiments from best to worst. Each entry has `id`, `value`, `rank` (1-indexed). Metrics with objective `report` are collected and included in experiment results but excluded from rankings.
- `best_experiment`: the experiment ID with the lowest average rank across all objective metrics. Break ties alphabetically by experiment ID.

**`mlpipe artifacts <pipeline.yaml> [--list] [--gc]`** — Content-addressed artifact storage:

- After each stage completes during a run, hash its declared output files using SHA-256 and store copies in `.mlpipe/artifacts/blobs/<hash>`. Maintain an index at `.mlpipe/artifacts/index.json` with entries containing `experiment_id`, `stage_name`, `path`, `hash`, `size`.
- `--list`: print the current artifact index as formatted JSON.
- `--gc`: remove blobs not referenced by any completed experiment (an experiment is completed when all its stages are in `completed` or `skipped` status), then print `{"reclaimed_bytes": N, "remaining_blobs": M}` as JSON.

The tool needs to handle diamond dependencies correctly (where two branches converge — each stage runs once, after all its dependencies complete). Make sure the parameter grid expansion is deterministic — sort parameter names alphabetically, values in their original YAML order.
