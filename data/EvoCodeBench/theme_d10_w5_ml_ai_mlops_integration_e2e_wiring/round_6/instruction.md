We need to add pipeline history and auditing capabilities so we can track what happened over time and debug production issues.

## 1. Run History Recording

Every pipeline execution (via `mlpipe run`) now records a run entry in `.mlpipe/runs/`. Each run creates a JSON file named `<unix_timestamp_ms>.json` in that directory.

**Run record format:**

```json
{
  "run_id": "<unix_timestamp_ms>",
  "pipeline": "pipeline-name",
  "started_at": "2024-01-15T10:30:00Z",
  "finished_at": "2024-01-15T10:30:05Z",
  "duration_ms": 5000,
  "status": "success",
  "mode": "standard",
  "cv_folds": null,
  "no_cache": false,
  "skipped_stages": [],
  "stage_summary": {
    "load": {"status": "success", "cache_hit": false, "duration_ms": 100},
    "train": {"status": "success", "cache_hit": true, "duration_ms": 0}
  },
  "cache_stats": {"hits": 1, "misses": 1}
}
```

Fields:
- `run_id`: String form of the Unix timestamp in milliseconds used for the filename.
- `pipeline`: Pipeline name from config.
- `started_at`, `finished_at`: ISO 8601 UTC timestamps.
- `duration_ms`: Total run duration.
- `status`: Final pipeline status.
- `mode`: `"standard"` or `"cv"`.
- `cv_folds`: Integer if CV mode, otherwise `null`.
- `no_cache`: Boolean indicating whether `--no-cache` was used.
- `skipped_stages`: Array of explicitly skipped stage names (from `--skip-stage`).
- `stage_summary`: Map of stage name to abbreviated status.
- `cache_stats`: Cache hit/miss counts (`null` if `--no-cache`).

The run record is written AFTER the pipeline completes (success or failure).

## 2. History Command

New command `mlpipe history [--pipeline <name>] [--status <status>] [--limit N]` lists past runs.

**Output format:**

```json
{
  "runs": [
    {
      "run_id": "1705312205000",
      "pipeline": "my-pipeline",
      "status": "success",
      "started_at": "2024-01-15T10:30:05Z",
      "duration_ms": 5000,
      "mode": "standard"
    }
  ],
  "count": 1
}
```

Runs are sorted by `run_id` descending (most recent first).

Filters:
- `--pipeline <name>`: Only show runs for the named pipeline.
- `--status <status>`: Only show runs with the given status (`success` or `failed`).
- `--limit N`: Return at most N runs (default: all).

## 3. Pipeline Diff Command

New command `mlpipe diff <config1.json> <config2.json>` compares two pipeline configurations and reports differences.

**Output format:**

```json
{
  "pipeline_name": {"old": "pipeline-v1", "new": "pipeline-v2"},
  "stages_added": ["new_stage"],
  "stages_removed": ["old_stage"],
  "stages_modified": {
    "train": {
      "params_changed": {
        "algorithm": {"old": "linear-regression", "new": "random-forest"}
      },
      "deps_changed": {"old": ["load"], "new": ["load", "features"]}
    }
  },
  "stages_unchanged": ["load"]
}
```

Comparison rules:
- Stages are matched by name.
- A stage is "added" if it exists only in config2.
- A stage is "removed" if it exists only in config1.
- A stage is "modified" if its type, params, depends_on, or inputs differ.
- For modified stages, `params_changed` shows only the keys that differ. `deps_changed` appears only if depends_on changed. `type_changed` appears only if the stage type changed. `inputs_changed` appears only if inputs changed.
- A stage is "unchanged" if all fields are identical.
- `pipeline_name` is included only if the pipeline names differ. If they're the same, this field is omitted.

Both configs must be parseable; if either fails to parse, report an error via `exitError`.

## 4. Unchanged Behaviors

All existing pipeline configuration, stage types, algorithms, transform operations, caching, K-fold CV, plan command, registry operations, lineage tracking, ensemble stages, stage skipping, on_failure mode, and all corrections from previous rounds remain unchanged.
