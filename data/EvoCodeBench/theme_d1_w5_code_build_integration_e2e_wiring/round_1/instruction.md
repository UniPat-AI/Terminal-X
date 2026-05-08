Build a CLI tool called `buildctl` in Go that orchestrates multi-target build pipelines with dependency resolution, parallel execution, and content-addressable artifact caching.

## Pipeline Configuration

The tool reads pipeline definitions from TOML files. A pipeline consists of named targets, each specifying:

- **name**: unique identifier string
- **command**: shell command to execute
- **dependencies**: list of target names that must complete before this target can run
- **inputs**: list of file paths whose content feeds the cache key computation
- **outputs**: list of file paths this target produces
- **env**: optional key-value map of environment variables passed to the command
- **timeout**: optional per-target timeout in seconds (default: 300)

A sample pipeline configuration is provided in `/app/pipeline.toml`.

## Dependency Resolution

Given a set of targets, `buildctl` must:

1. Compute the full transitive closure of dependencies for every requested target.
2. Detect circular dependencies and report the cycle as a readable path in the error message (e.g., `"cycle detected: a -> b -> c -> a"`).
3. Report references to targets that do not exist in the pipeline (e.g., `target "link" depends on missing target "compile-foo"`).
4. Produce a valid topological execution order respecting all dependency constraints.

## Parallel Execution

Independent targets (no transitive dependency relationship between them) may execute concurrently up to a configurable concurrency limit. The default concurrency equals the number of CPU cores, overridable with `--parallel N`.

When a target's command fails (non-zero exit):

- Every target that transitively depends on the failed target is marked **skipped** and never started.
- Other independent targets continue executing normally.
- The overall build exits with code 1.

Each target's command runs as `sh -c "<command>"` in a subprocess with:

- Working directory set to the directory containing the pipeline config file.
- The target's `env` map merged into the inherited environment (target values win on conflict).
- A hard timeout — the subprocess is killed if it exceeds the target's timeout value.

## Content-Addressable Artifact Caching

Build results are cached in a `.buildctl-cache` directory relative to the pipeline config file location. The cache key for a target is the SHA-256 hex digest of the following items concatenated in order:

1. The target's command string.
2. Each key=value pair from the target's `env` map, sorted lexicographically by key.
3. The SHA-256 digest of the content of each input file, with file paths sorted lexicographically. If an input file does not exist, treat its content hash as the hash of an empty byte slice.

When a valid cache entry exists for the computed key, the target execution is skipped entirely and its status is reported as `cached`. The `--no-cache` flag forces all targets to rebuild regardless of cache state.

Each cache entry stores: the cache key, the target name, a UTC timestamp, and the list of output file paths.

## CLI Commands

The binary is invoked as `./buildctl <command> [flags]`.

### `build`

Resolve and execute targets.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--config <path>` | yes | — | Path to TOML pipeline file |
| `--targets <names>` | no | all targets | Comma-separated target names to build (plus their transitive deps) |
| `--parallel <N>` | no | num CPUs | Max concurrent target executions |
| `--no-cache` | no | false | Skip all cache lookups |
| `--report <path>` | no | — | Also write JSON report to this file |

Writes a JSON build report to **stdout** with this structure:

```json
{
  "pipeline": "<pipeline-name>",
  "targets": [
    {
      "name": "<target-name>",
      "status": "built | cached | failed | skipped",
      "cached": true | false,
      "duration_ms": <int>,
      "cache_key": "<hex-sha256>"
    }
  ],
  "summary": {
    "total": <int>,
    "built": <int>,
    "cached": <int>,
    "failed": <int>,
    "skipped": <int>,
    "duration_ms": <int>
  }
}
```

Targets in the array appear in topological (execution) order. Exit code is 0 when every target succeeds or is cached, and 1 when any target fails.

### `graph`

Print the dependency graph in DOT format to stdout.

| Flag | Required |
|------|----------|
| `--config <path>` | yes |

Example output for a pipeline where `link` depends on `compile-lib` and `compile-main`:

```dot
digraph "sample-project" {
  "compile-lib";
  "compile-main";
  "link" -> "compile-lib";
  "link" -> "compile-main";
  "test" -> "link";
}
```

Targets with no dependencies appear as standalone nodes. Edges point from dependent to dependency.

### `clean`

Remove the `.buildctl-cache` directory and all its contents.

| Flag | Required |
|------|----------|
| `--config <path>` | yes |

### `status`

Print cache status for every target as JSON to stdout:

```json
{
  "targets": [
    {
      "name": "<target-name>",
      "cached": true | false,
      "cache_key": "<hex-sha256>",
      "cached_at": "<RFC-3339 timestamp>"
    }
  ]
}
```

The `cache_key` and `cached_at` fields are only present when `cached` is `true`.

| Flag | Required |
|------|----------|
| `--config <path>` | yes |

## Error Handling

All errors are written to stderr. Specific behaviors:

- **Invalid TOML** in the config file: exit 1, human-readable parse error.
- **Circular dependency**: exit 1, error includes the cycle path (`"cycle detected: a -> b -> c -> a"`).
- **Missing dependency**: exit 1, error names both the referencing target and the missing target.
- **Target command failure**: mark that target as `failed` in the report; include the target's stderr output in buildctl's own stderr; mark transitive dependents as `skipped`; continue running other independent targets.
- **Target timeout**: kill the subprocess, treat it as a failure.
- **Missing input file** during cache-key computation: use the SHA-256 of an empty byte slice as that file's content hash (do not error — the file may be produced by a dependency that hasn't run yet on a cache-miss path).
