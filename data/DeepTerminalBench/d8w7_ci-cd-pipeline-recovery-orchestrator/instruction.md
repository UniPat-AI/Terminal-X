A CI/CD deployment pipeline got interrupted mid-execution. The pipeline state is recorded in `/app/pipeline_state.json` — each stage object has these fields:
- `id` (string): unique identifier
- `name` (string): human-readable name
- `status`: one of `pending`, `running`, `success`, `failed`, `rolled_back`
- `depends_on` (list of stage IDs): stages that must succeed before this one runs
- `artifacts` (list of file paths): files produced under `/app/artifacts/`
- `rollback_command` (string): shell command to undo the stage
- `retry_policy`: object with `max_retries` (int) and `backoff_seconds` (list of ints)
- `checksum` (string, optional): SHA-256 hex digest of the expected combined artifact content
- `partial_progress` (float, 0.0-1.0, optional): how far the stage got before things broke

Please write a recovery orchestrator at `/app/recover.py` that goes through the following phases, in order.

First, read the pipeline state and build a directed dependency graph. Circular dependencies need to be detected using a proper cycle-detection algorithm. The results go into `/app/output/graph_analysis.json`:
```json
{
  "total_stages": <int>,
  "edges": <int>,
  "has_cycles": <bool>,
  "cycles": [["stageA", "stageB", ...], ...],
  "topological_order": ["stage1", "stage2", ...] or null if cycles exist,
  "unreachable_stages": ["stageX", ...]
}
```
Here, `unreachable_stages` refers to stages whose `depends_on` contains a stage ID not present anywhere in the pipeline. When cycles are found, set `topological_order` to `null` but keep going — don't abort.

Next comes the state analysis. Produce `/app/output/state_report.json`:
```json
{
  "total_stages": <int>,
  "by_status": {"pending": <int>, ...},
  "dependency_violations": ["stage_id", ...],
  "orphaned_artifacts": ["path", ...],
  "stale_stages": ["stage_id", ...],
  "integrity_failures": ["stage_id", ...]
}
```
A few definitions: `dependency_violations` are stages where `depends_on` includes a non-`success` stage. `orphaned_artifacts` lists artifact paths from `failed`/`rolled_back` stages that actually exist on disk under `/app/artifacts/`. `stale_stages` are those still showing status `running`. For `integrity_failures`, check `success` stages whose artifact checksum — the SHA-256 of all artifact file contents concatenated in list order — doesn't match the `checksum` field. If `checksum` is absent, skip that stage.

Then roll back all `failed` and `running` (stale) stages. The rollback commands should be executed **concurrently** via a thread pool with exactly 3 workers. Logging to `/app/output/rollback_log.json` must be thread-safe with no interleaved writes, and the rollback order should respect reverse dependency order when possible.

Each entry in the rollback log looks like:
```json
{"stage_id": "...", "rollback_command": "...", "exit_code": <int>, "output": "...", "duration_ms": <int>, "rolled_back_at": "<ISO8601>"}
```
The rules for special cases: a 30-second timeout per command yields `exit_code=-1` and `output="timeout"`. Empty or missing `rollback_command` gets `exit_code=-2`, `output="skipped: invalid command"`. Stages caught in a cycle get `exit_code=-3`, `output="skipped: circular dependency"`.

Also produce `/app/output/pipeline_state_recovered.json` — the full pipeline state with statuses updated after rollback.

For retry scheduling, look at `rolled_back` stages that still have retries left (previous attempts < `max_retries`). The base time comes from `/app/config/base_time.txt` (ISO 8601 format). Backoff delay is `backoff_seconds[attempt_index]`, clamped to the last element if the index goes past the array length. There's a dependency constraint too: a stage's `estimated_start` must be >= the `estimated_start + delay_seconds` of every `depends_on` stage that's also being retried. Stages with `success` status impose no constraint. Anything involved in a cycle gets excluded from scheduling entirely and goes into a separate `unschedulable` list.

Write the schedule to `/app/output/retry_schedule.json`:
```json
{
  "scheduled": [{"stage_id": "...", "attempt_number": <int>, "delay_seconds": <int>, "estimated_start": "<ISO8601>"}, ...],
  "unschedulable": [{"stage_id": "...", "reason": "circular_dependency"}, ...]
}
```
The `scheduled` array should be sorted by `estimated_start`.

After that, handle artifact cleanup. Orphaned artifacts from `failed`/`rolled_back` stages get deleted. For `success` stages that showed up in `integrity_failures`, move their artifacts to `/app/quarantine/` instead. Artifacts belonging to `success` stages (unless quarantined) and any unreferenced files must not be touched.

Write `/app/output/cleanup_log.json` as an array of `{"path": "...", "action": "deleted"|"quarantined"|"skipped", "reason": "..."}`.

The orchestrator also needs a checkpoint mechanism. After each phase completes, write `/app/output/.checkpoint.json`:
```json
{"last_completed_phase": "A"|"B"|"C"|"D"|"E"|"F", "timestamp": "<ISO8601>"}
```
On re-run, if that checkpoint file exists, skip phases that already completed and resume from the next one. This way, if the orchestrator crashes partway through, re-running it picks up where it left off. For rollback specifically — if `pipeline_state_recovered.json` already exists, don't re-execute rollback commands for stages already marked `rolled_back`.

Finally, write a summary to `/app/output/summary.txt`:
```
Recovery completed at <ISO8601 UTC>
Stages analyzed: <N>
Cycles detected: <N>
Rollbacks executed: <N>
Rollbacks skipped (invalid/cycle): <N>
Artifacts cleaned: <N>
Artifacts quarantined: <N>
Retries scheduled: <N>
Unschedulable stages: <N>
Dependency violations: <N>
Integrity failures: <N>
```

A few things to keep in mind: only Python standard library is allowed — no pip packages. All JSON output must be pretty-printed with indent=2 and all timestamps in UTC ISO 8601. Exit code 0 means everything went fine (rollbacks succeeded or were validly skipped), exit code 1 means at least one rollback command returned non-zero, and exit code 2 means the input state file is missing or couldn't be parsed. The thread pool must use exactly 3 workers for concurrent rollback, and `/app/quarantine/` should be created automatically if it doesn't exist.
