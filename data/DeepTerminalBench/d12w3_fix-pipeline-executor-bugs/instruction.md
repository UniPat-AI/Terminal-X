# Fix the Buggy Task Pipeline Executor

A task pipeline executor is provided in `/app/repo/pipeline.py`. This tool reads task definitions from a YAML configuration file and executes shell commands in the correct dependency order with support for task groups, conditional execution, weighted priority scheduling, and environment variable propagation. However, it contains **multiple bugs** that cause incorrect behavior.

## What the tool should do

The pipeline executor:

1. **Parses a YAML pipeline config** that defines tasks with:
   - `name`: unique task identifier
   - `command`: shell command to execute
   - `depends_on`: list of task names this task depends on (optional, default `[]`)
   - `retries`: number of retry attempts on failure (optional, default 0). `retries: N` means up to N additional attempts after the initial one, for N+1 total attempts maximum.
   - `timeout`: maximum execution time **per attempt** in seconds (optional, default 300)
   - `group`: task group name for grouped execution (optional, default `null`)
   - `priority`: integer priority where **lower number = higher priority** (optional, default 100). Tasks are executed in priority order within the constraints of dependencies. If two tasks have the same priority, they are ordered alphabetically by name.
   - `env`: dictionary of environment variables specific to this task (optional, default `{}`). Task-level env vars override global pipeline env vars, which override OS-level environment variables.
   - `allow_failure`: boolean (optional, default `false`). When set to `true` on a task, if that task fails:
     - Its status is still reported as `"failed"`.
     - **Downstream dependency handling**: tasks that depend on this allow_failure task treat its failure as non-blocking. The failed allow_failure dependency is considered satisfied for dependency checking purposes.
     - **Downstream propagation**: failure is NOT propagated to transitive dependents (they are not skipped).
     - **Group cancellation**: failure of an allow_failure task does NOT trigger group cancellation for its group members.

   The config may also have a top-level `env` dictionary for global pipeline environment variables.

2. **Resolves dependencies** and determines execution order using topological sorting, then sorts tasks at the same topological level by `(priority, name)`.

3. **Detects circular dependencies** and raises a `CycleError` (a subclass of `ValueError`) with a message containing "cycle" (case-insensitive) if the dependency graph contains any cycles.

4. **Executes tasks** in the resolved order:
   - A task runs only after **all** of its dependencies have completed successfully, or are allow_failure tasks that failed (see above).
   - If a task fails (non-zero exit code), it is retried up to the configured number of times. Each attempt is subject to the per-attempt timeout.
   - If any single attempt exceeds the `timeout`, that attempt is killed and counts as a failed attempt.
   - If a task fails after exhausting all attempts, all tasks that directly or transitively depend on it are **skipped** — unless the failed task has `allow_failure: true`.

5. **Groups**: Tasks in the same group share a collective constraint: if **any** task in a group fails (after its retries) **and that task does NOT have allow_failure set**, all remaining **unexecuted** tasks in that same group are also marked as `"cancelled"` (even if they don't directly depend on the failed task). Tasks already completed before the failure keep their status. Cancelled tasks have `attempts: 0` and `duration: 0.0`. An allow_failure task that fails does NOT trigger group cancellation.

6. **Environment variables**: Each task's command runs with a merged environment. The priority order is (highest to lowest): task-specific `env` > global pipeline `env` > OS environment. That is, task-level variables override global variables, which override inherited OS variables.

7. **Produces an execution report** as a list of dictionaries in execution order, one per task, each containing:
   - `name`: task name
   - `status`: one of `"success"`, `"failed"`, `"skipped"`, `"cancelled"`
   - `attempts`: total number of execution attempts made (0 for skipped/cancelled tasks). For a failed task that exhausted all retries: attempts = retries + 1.
   - `duration`: total wall-clock time in seconds across all attempts (0.0 for skipped/cancelled)

## Known issues

The implementation has bugs that cause it to deviate from the specification above. Your job is to find and fix all the bugs so the tool works correctly according to the specification above.

## Constraints

- You must fix the bugs in `/app/repo/pipeline.py` — do not rewrite the file from scratch. Preserve the overall structure and class/function organization.
- The fix should not require any additional pip packages beyond `pyyaml` (already installed).
- Python 3.10+ can be assumed.
