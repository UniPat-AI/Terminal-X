# Build Script Cache & Parallel Execution Optimizer

## Overview

You're given a build automation system that compiles 20 build targets from 60 source files organized across 5 modules. The system currently works correctly but is extremely slow because it:

1. Builds all targets sequentially (no parallelism)
2. Never caches any build results (rebuilds everything every time)
3. Doesn't track file changes (no incremental builds)
4. Doesn't analyze the dependency graph for optimization opportunities
5. Reads and hashes every file from disk on every invocation (no mtime caching)

Your task is to optimize this build system to achieve significant performance improvements while maintaining correctness.

## System Architecture

The build system consists of five Python modules in `/app/`:

- **`build_engine.py`** - Main orchestrator that loads targets, resolves dependencies, and executes builds
- **`cache_manager.py`** - Content-addressable build cache (currently a no-op stub)
- **`dep_graph.py`** - Dependency graph resolution (currently basic topological sort only)
- **`parallel_executor.py`** - Build execution engine (currently sequential only)
- **`file_hasher.py`** - File hashing utilities (currently no mtime caching)
- **`build_config.py`** - Configuration constants (do not modify)

Build targets are defined as JSON files in `/app/build_targets/` (20 targets). Source files are in `/app/source_files/` (60 files across 5 modules). The build manifest is stored at `/app/build_manifest.json`.

## Dependency Graph

The 20 build targets form a DAG with approximately 5 levels:
- **Level 0**: 5 library targets with no dependencies
- **Level 1**: 5 module targets depending on level 0
- **Level 2**: 5 module/binary targets depending on levels 0-1
- **Level 3**: 3 binary targets depending on levels 1-2
- **Level 4**: 2 test targets depending on levels 2-3

Each target has 2-4 source files and 0-3 dependencies on other targets.

## Required Optimizations

### 1. Content-Addressable SHA-256 Caching (`cache_manager.py`)

Implement a file-based cache where:
- Cache keys are computed as SHA-256 of the concatenation of: sorted source file hashes, sorted dependency artifact hashes, and a config hash
- Cache entries are stored as files in `/app/cache/` with the cache key as filename
- On cache hit, skip the build and restore the cached artifact
- Track cache hit/miss statistics

### 2. Dependency-Aware Parallel Execution (`parallel_executor.py`)

Implement thread-pool based parallel execution:
- Use `concurrent.futures.ThreadPoolExecutor` with configurable max workers
- Only execute a target when ALL of its dependencies have completed
- Track execution timeline (start time, end time, worker ID) for each target
- Ensure thread safety for all shared state

### 3. Incremental Build Support (`build_engine.py`)

When `--mode incremental` is specified:
- Load the previous build manifest
- Compare current file hashes against stored hashes to detect changed files
- Use reverse dependency mapping to find all affected targets
- Only rebuild affected targets (and their transitive dependents)
- Cache unaffected targets from the previous build

### 4. Dependency Graph Optimization (`dep_graph.py`)

Enhance the dependency graph with:
- **Critical path analysis**: Find the longest weighted path through the DAG
- **Parallelism levels**: Group targets into levels where all targets in a level can build in parallel (Kahn's algorithm)
- **Reverse dependency mapping**: Map source files to the targets that depend on them
- **Max depth calculation**: Compute the maximum depth of the DAG
- **Circular dependency detection**: Verify the graph is a valid DAG

### 5. File I/O Optimization (`file_hasher.py`)

Optimize file hashing with mtime-based caching:
- Before reading a file, check its mtime (modification time)
- If mtime matches the cached value, return the cached hash without reading the file
- Track I/O statistics (files read, bytes read, cache hit rate)

## Execution Protocol

The system is invoked in two passes:

**Pass 1 (Full Build):**
```bash
python3 /app/build_engine.py --mode full --max-workers 4
```

**Pass 2 (Incremental Build):**
After modifying `source_files/module_3/util.py`, run:
```bash
python3 /app/build_engine.py --mode incremental --max-workers 4
```

## Output Files

All output files must be written to `/app/output/` as JSON:

### `cache_stats.json`
```json
{
  "total_targets": 20,
  "cache_hits": <int>,
  "cache_misses": <int>,
  "cache_hit_rate": <float 0.0-1.0>,
  "cache_size_bytes": <int>,
  "cached_targets": [<list of target names that were cache hits>]
}
```

### `execution_timeline.json`
```json
{
  "total_wall_clock_sec": <float>,
  "sequential_estimate_sec": <float>,
  "speedup_ratio": <float>,
  "max_workers": 4,
  "timeline": [
    {
      "target": "<name>",
      "start_sec": <float>,
      "end_sec": <float>,
      "worker_id": <int>,
      "status": "built" | "cached"
    }
  ]
}
```

### `build_report.json`
```json
{
  "build_mode": "incremental",
  "total_targets": 20,
  "targets_built": <int>,
  "targets_cached": <int>,
  "targets_skipped": <int>,
  "build_time_sec": <float>,
  "estimated_full_build_sec": <float>,
  "speedup_vs_full": <float>,
  "changed_files": [<list of changed file paths>],
  "affected_targets": [<list of affected target names>]
}
```

### `dep_analysis.json`
```json
{
  "total_targets": 20,
  "total_edges": <int>,
  "max_depth": <int>,
  "critical_path": [<ordered list of target names>],
  "critical_path_length": <int>,
  "circular_dependencies": [],
  "parallelism_levels": [[<targets at level 0>], [<targets at level 1>], ...],
  "reverse_deps": {"<source_file_path>": [<list of target names>]}
}
```

### `io_stats.json`
```json
{
  "total_files_read": <int>,
  "total_bytes_read": <int>,
  "hash_cache_hits": <int>,
  "hash_cache_misses": <int>,
  "hash_cache_hit_rate": <float 0.0-1.0>
}
```

## Performance Requirements

- **Parallel speedup**: The wall clock time with 4 workers must be at least 1.67x faster than sequential estimate (speedup_ratio >= 1.67)
- **Incremental speedup**: The incremental build must be at least 3.3x faster than a full build (speedup_vs_full >= 3.3)
- **Cache effectiveness**: On incremental build, cache hit rate must be > 0.5 (at least 12 of 20 targets from cache)
- **Affected target precision**: The incremental build must correctly identify only the targets affected by the file change (not rebuild everything)

## Constraints

- Do not modify `build_config.py`
- Do not modify any files in `build_targets/` or `source_files/`
- All output must be valid JSON
- The build system must remain correct (all targets built in valid dependency order)
- Use only Python standard library (no pip packages)
