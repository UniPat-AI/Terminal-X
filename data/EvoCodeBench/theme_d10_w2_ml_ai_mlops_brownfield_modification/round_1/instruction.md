Nexus needs a pipeline engine. Right now it tracks models and experiments individually, but we need it to manage complete ML workflows as directed acyclic graphs of steps that produce and consume typed artifacts.

**Pipeline definitions** are JSON configuration files. Each pipeline has a `name`, optional `parameters` (string key-value with defaults), a `max_parallel` limit (default 4), an optional `resource_limit` (with `cpu` and `memory_mb` fields), and a list of `steps`. Each step has:

- `name` (unique within the pipeline)
- `type`: one of `shell` (runs a command), `train` (creates an experiment, runs command, parses metrics from stdout lines in `key=value` format, then marks experiment completed), or `evaluate` (runs evaluation command)
- `command`: the shell command to execute (supports `${param_name}` substitution from pipeline parameters)
- `depends_on`: list of step names that must complete first
- `inputs`: list of artifact names this step consumes (must come from a dependency's `outputs`)
- `outputs`: list of artifact names this step produces
- `resources`: optional `{"cpu": N, "memory_mb": N}` — each step's resource ask must not exceed the pipeline's `resource_limit`
- `timeout_seconds`: per-step timeout (0 means no limit)
- `retry`: optional `{"max_retries": N, "backoff_base_seconds": N}` with exponential backoff
- `condition`: optional expression like `${param} == value` or `${param} != value` — if false the step is skipped
- `experiment_config` (for `train` steps): `{"name": "...", "params": {...}, "metrics": ["..."]}`
- `dataset_ref` (for `evaluate` steps): string reference

**DAG validation** (`nexus pipeline validate <config.json>`): Before execution, validate:
1. No duplicate step names
2. No cycles (report the cycle path in the error)
3. All step dependencies reference existing steps
4. All input artifacts are produced by some step, and that producer is a transitive dependency of the consumer
5. No two steps produce the same output artifact name
6. No step's resource requirements exceed the pipeline's resource limit

**Execution** (`nexus pipeline run <config.json> [--param key=value ...] [--max-parallel N]`):
- Merge CLI params over config defaults
- Steps run as soon as all dependencies are satisfied
- Concurrency limited by `max_parallel` and resource constraints (don't start a step if its resource requirement plus all currently-running steps' resources would exceed the pipeline limit)
- `shell` steps: execute the command, capture combined stdout+stderr, track exit code
- `train` steps: create an experiment record via the existing tracker, execute the command, parse each stdout line matching `key=value` (where value is a float) as a metric logged to that experiment, mark experiment completed (or failed if the command fails)
- `evaluate` steps: run command, register output artifacts as type `metrics`
- If a dependency fails, dependent steps also fail with "dependency failed"
- Steps with a false condition are marked `skipped` and treated as completed for dependency purposes
- Each step supports retries with exponential backoff: delay = `backoff_base_seconds ^ attempt` seconds

**Artifact tracking**: Each artifact has `name`, `type` (data/model/metrics/log), `producer` step name, `path`, and `size`. Output artifacts for shell steps are written to `<run_dir>/artifacts/<step_name>/<artifact_name>` with the step's stdout as content. After execution, `nexus pipeline artifacts <run-id>` prints the full manifest as JSON with a `lineage` map showing which steps consumed each artifact.

**Checkpoint and resume**: After each step completes, save a checkpoint to `<run_dir>/checkpoint.json` containing completed step names, step statuses, artifacts, and parameters. `nexus pipeline resume <run-id>` reloads the checkpoint, skips already-completed steps, and re-executes remaining steps from where execution left off.

**Status and history**:
- Each run gets a unique ID and tracks: pipeline name, status (`pending`/`running`/`succeeded`/`failed`), parameters, start/end times, and per-step details (status, timing, output, error, artifacts, experiment ID if any, retry count)
- `nexus pipeline status <run-id>` prints the run as JSON
- `nexus pipeline list` prints all runs as a JSON array

**Integration**: Experiments created by `train` steps must appear in `nexus experiment list`. Pipeline run data should persist independently from the existing nexus store so that `nexus pipeline list` and `nexus pipeline status` work across invocations.

Run state (including checkpoints and artifacts) lives under `/tmp/nexus/runs/<run-id>/`.

Print the full run JSON to stdout when `nexus pipeline run` completes (or fails). Exit code 0 on success, 1 on validation or execution failure.
