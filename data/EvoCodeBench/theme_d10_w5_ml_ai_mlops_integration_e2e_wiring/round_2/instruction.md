We want to extend `mlpipe` with two new capabilities: **pipeline execution caching** and **K-fold cross-validation**. A new `plan` command is also added. All existing commands, formats, and behaviors remain unchanged.

---

## 1. Stage-Level Execution Caching

### Overview

Every stage execution is now eligible for caching. When a stage runs successfully, its outputs are stored in a content-addressable cache under `.mlpipe/cache/`. On a subsequent run, before executing a stage, `mlpipe` checks whether a valid cache entry exists. If it does, the stage is marked as a cache hit and its outputs are loaded from cache instead of being recomputed.

### Cache Key

The cache key for a stage is a SHA-256 hex digest computed from the following components, in order:

1. The stage type string (e.g., `"transform"`).
2. The canonical JSON encoding of the stage's resolved `params` (i.e., after global-param substitution), with object keys sorted alphabetically at every level of nesting.
3. For each input port of the stage, in alphabetical order of port name: the cache key of the upstream stage that produced that input. If an input comes from a stage that was itself a cache hit, the key used is the cache key that was loaded, not a newly computed one.

These three components are concatenated with a newline separator (`\n`) before hashing. A `data-source` stage's cache key is computed from its type, its params (including the resolved `path`), and the SHA-256 hex digest of the file content at `path` (appended as a fourth component, also newline-separated). This means that if the source file changes, the cache key changes.

The cache key string fed to SHA-256 is:

```
<stage_type>\n<canonical_params_json>\n<input_port1_name>=<upstream_cache_key1>\n<input_port2_name>=<upstream_cache_key2>\n...
```

For `data-source` stages (which have no input ports), the file digest is appended as a final component:

```
data-source\n<canonical_params_json>\n<file_sha256_hex>
```

If a stage has no inputs and is not a `data-source`, the third component is an empty string (i.e., there is a trailing `\n` after the params JSON followed by nothing, so the string is `<type>\n<params>\n`).

### Cache Storage

Each cache entry is stored as a directory at `.mlpipe/cache/<cache_key>/`. The directory contains:

- `meta.json` — a JSON object:
  ```json
  {
    "cache_key": "<hex>",
    "stage_name": "<name>",
    "stage_type": "<type>",
    "created_at": "<RFC3339>",
    "output_ports": ["port1", "port2"]
  }
  ```
- One file per output port: `<port_name>.json` — the serialized output artifact data (the same data that would be in the `artifacts` map, including the `summary` object).

The serialized form of each output is sufficient to reconstruct the artifact for downstream stages. Specifically:

- For `dataset` outputs: the full dataset (column names, column types, all rows) is stored in `<port_name>.json` as:
  ```json
  {
    "type": "dataset",
    "columns": [...],
    "types": {"col": "numeric"|"categorical", ...},
    "rows": [["val", ...], ...]
  }
  ```
- For `model` outputs: the model artifact metadata (algorithm, target, features, hyperparams) is stored, plus enough internal model state to allow prediction. The format is implementation-defined as long as loading from cache produces identical predictions to the original model.
- For `report` outputs:
  ```json
  {"type": "report", "metrics": {...}, "pass": true|false}
  ```
- For `entry` outputs:
  ```json
  {"type": "entry", "name": "...", "version": N, "stage": "..."}
  ```

### Cache Hit Behavior

A cache hit occurs when the computed cache key matches an existing `.mlpipe/cache/<key>/` directory that contains a valid `meta.json`. On a cache hit:

- The stage's `StageResult` in the run output has an additional field `"cache_hit": true`.
- `duration_ms` is 0 for cache-hit stages (or the actual time to load from cache, which should be negligible — either 0 or the real read time is acceptable).
- The stage `status` is `"success"`.
- The artifact IDs for the stage's outputs are generated identically to a normal run (using the current run timestamp), but the artifact content is loaded from cache.
- The artifacts produced by a cache-hit stage are identical in content to the originally cached artifacts.
- Downstream stages receive the cached outputs and can use them normally.

### Cache Miss Behavior

On a cache miss, the stage executes normally. After successful execution, the outputs are written to `.mlpipe/cache/<cache_key>/`. A failed stage does not produce a cache entry.

### Cache Scope

The cache is stored in `.mlpipe/cache/` relative to the current working directory and is shared across all pipeline runs in that directory. Cache entries are never automatically evicted.

### Run Output Changes

The `mlpipe run` output gains one new top-level field:

```json
{
  "pipeline": "...",
  "status": "success"|"failed",
  "stages": {
    "<stage_name>": {
      "status": "success"|"failed"|"skipped",
      "cache_hit": true,
      "duration_ms": 0,
      "outputs": {"<port>": "<artifact_id>"},
      "error": "..."
    }
  },
  "artifacts": { ... },
  "cache_stats": {
    "hits": N,
    "misses": N
  }
}
```

`cache_hit` is `true` only when the stage was served from cache. It is omitted (not `false`) for stages that were not cache hits. `cache_stats.hits` is the count of stages that were cache hits; `cache_stats.misses` is the count that ran normally (excluding `skipped` stages). Skipped stages contribute to neither count.

### Disabling the Cache

Running with `--no-cache` disables cache reads and writes for that run entirely. All stages execute normally. The `cache_stats` field is still present but both values are 0. `cache_hit` is never set.

```
mlpipe run <config.json> [--param key=value ...] [--no-cache]
```

---

## 2. K-Fold Cross-Validation

### Command

```
mlpipe run --cv K <config.json> [--param key=value ...] [--no-cache]
```

`K` is a positive integer ≥ 2. When `--cv K` is specified, the pipeline is executed in cross-validation mode instead of the standard single-pass mode.

### Pipeline Requirements for CV Mode

The pipeline config must contain exactly one stage of type `split`. If there is no `split` stage, or more than one `split` stage, `mlpipe run --cv K` exits with:

```json
{"error": "cv mode requires exactly one split stage"}
```

The pipeline must also contain at least one stage of type `train` that (directly or transitively) depends on the `split` stage, and at least one stage of type `evaluate` that depends on a `train` stage that depends on the `split` stage. Otherwise the run exits with:

```json
{"error": "cv mode requires train and evaluate stages downstream of the split stage"}
```

### CV Execution Logic

1. All stages upstream of (and not including) the `split` stage execute exactly once, in topological order. This is the "pre-split" subgraph.

2. The dataset arriving at the `split` stage (from its input) is partitioned into K folds using the `seed` param from the `split` stage's params (same seed as standard mode). If `stratify` is specified in the split params, stratified K-fold partitioning is used. The K-fold partitioning works as follows:
   - Without stratify: shuffle all row indices using Fisher-Yates with the given seed, then assign fold indices 0 through K-1 cyclically to the shuffled indices. Fold `i` contains every row whose shuffled position `j` satisfies `j % K == i`.
   - With stratify: within each class, shuffle the rows of that class using Fisher-Yates with the same seed, then assign fold indices cyclically within that class. The folds are assembled by collecting rows belonging to each fold from all classes.
   - Fold sizes may differ by at most 1 row.

3. For each fold `i` from 0 to K-1:
   - The training set for fold `i` is the union of all folds except fold `i`.
   - The test set for fold `i` is fold `i`.
   - All stages in the "post-split" subgraph (the `split` stage and all stages that transitively depend on it) execute once per fold, receiving the fold's train/test split as the outputs of the `split` stage.
   - The post-split stages execute in topological order for each fold independently.

4. Stages upstream of `split` that are not in the post-split subgraph execute only once and their outputs are reused across all folds.

5. Stage execution caching applies normally in CV mode. Cache keys for post-split stages incorporate the fold index as an additional component. The cache key for a stage in fold `i` is computed by appending `\nfold=<i>` to the cache key string before hashing.

### CV Output Format

When `--cv K` is used, the `mlpipe run` output has a different structure:

```json
{
  "pipeline": "<name>",
  "status": "success"|"failed",
  "cv_folds": K,
  "stages": {
    "<stage_name>": {
      "status": "success"|"failed"|"skipped",
      "cache_hit": true,
      "duration_ms": 42,
      "outputs": {"<port>": "<artifact_id>"},
      "error": "..."
    }
  },
  "fold_results": [
    {
      "fold": 0,
      "status": "success"|"failed",
      "stages": {
        "<stage_name>": {
          "status": "success"|"failed"|"skipped",
          "cache_hit": true,
          "duration_ms": 42,
          "outputs": {"<port>": "<artifact_id>"},
          "error": "..."
        }
      }
    }
  ],
  "cv_results": {
    "metrics": {
      "<metric_name>": {
        "mean": <float>,
        "std": <float>,
        "per_fold": [<float>, ...]
      }
    }
  },
  "artifacts": {
    "<artifact_id>": { ... }
  },
  "cache_stats": {
    "hits": N,
    "misses": N
  }
}
```

Explanation of fields:

- `stages`: contains only the pre-split stages (those that execute exactly once). Post-split stages appear only in `fold_results`.
- `fold_results`: array of K objects, one per fold, each with its own `stages` map containing only the post-split stages for that fold.
- `cv_results.metrics`: aggregated evaluation metrics across all folds. Only metrics from stages of type `evaluate` are included. If there are multiple evaluate stages downstream of the split, all of their metrics are aggregated together (if the same metric name appears in multiple evaluate stages of the same fold, the values are averaged before being included in the fold's contribution). The `per_fold` array has K elements in fold order. `std` is the population standard deviation (divide by K, not K-1).
- `artifacts`: all artifacts from all folds and pre-split stages, keyed by their artifact IDs. Artifact IDs for fold-specific stages use the format `<pipeline_name>-<stage_name>-<port_name>-<unix_timestamp>-fold<i>`.
- `cache_stats.hits` and `cache_stats.misses` count across all stages (both pre-split and fold-specific).

### CV Status

The top-level `status` is `"success"` if all folds complete without any failed stages. If any fold has a failed stage, the top-level `status` is `"failed"`. Folds after the first failure still execute (all K folds always run, regardless of earlier fold failures).

### CV and the Registry

Register stages downstream of the split in CV mode register a model for each fold. Each fold's register stage produces one registry entry. The model names for each fold append `-fold<i>` to the configured `model_name`. For example, if `model_name` is `"my-model"`, fold 0 registers `"my-model-fold0"`, fold 1 registers `"my-model-fold1"`, etc.

---

## 3. Execution Plan Command

### Command

```
mlpipe plan <config.json> [--param key=value ...] [--cv K]
```

This command outputs the execution plan for a pipeline without executing it. It validates the config first; if invalid, it exits with the validation errors:

```json
{"error": "invalid pipeline: <first validation error>"}
```

### Plan Output Format

```json
{
  "pipeline": "<name>",
  "mode": "standard"|"cv",
  "cv_folds": K,
  "execution_order": ["stage1", "stage2", ...],
  "stages": {
    "<stage_name>": {
      "type": "<stage_type>",
      "depends_on": ["..."],
      "input_types": {"<port>": "dataset"|"model"|"report"|"entry"},
      "output_types": {"<port>": "dataset"|"model"|"report"|"entry"},
      "cache_status": "hit"|"miss"|"unknown",
      "cv_phase": "pre-split"|"per-fold"|null
    }
  },
  "edges": [
    {"from": "<stage_name>", "to": "<stage_name>", "port": "<output_port>"}
  ]
}
```

Field details:

- `mode`: `"cv"` if `--cv K` is passed, otherwise `"standard"`.
- `cv_folds`: present only when `mode` is `"cv"`, set to K.
- `execution_order`: the topological order of stages. In CV mode, pre-split stages come first, then the post-split stages are listed once (representing one fold's execution). The order does not repeat per-fold; the `cv_phase` field indicates which stages repeat.
- `stages.<name>.input_types`: a map of input port name to artifact type. The type is inferred from the stage type that provides the input:
  - Output port `data` from `data-source` and `transform` → `"dataset"`
  - Output ports `train` and `test` from `split` → `"dataset"`
  - Output port `model` from `train` → `"model"`
  - Output port `predictions` from `train` → `"dataset"`
  - Output port `report` from `evaluate` → `"report"`
  - Output port `entry` from `register` → `"entry"`
- `stages.<name>.output_types`: same mapping, for each output port of this stage.
- `stages.<name>.cache_status`:
  - `"hit"` if the cache key can be computed at plan time and a valid cache entry exists.
  - `"miss"` if the cache key can be computed and no entry exists.
  - `"unknown"` if the cache key cannot be determined at plan time (e.g., the stage depends on a `data-source` whose file content is not accessible, or a dependency is `"unknown"`). In practice, if the source file is readable, the key is computable; if not, it is `"unknown"`.
  - In CV mode, `cache_status` for per-fold stages is `"unknown"` because fold-specific keys depend on runtime fold data.
- `stages.<name>.cv_phase`:
  - `"pre-split"` for stages that execute once before the split.
  - `"per-fold"` for the split stage and all stages that transitively depend on it.
  - `null` when `mode` is `"standard"`.
- `edges`: one edge per data dependency. An edge `{"from": "A", "to": "B", "port": "data"}` means stage B receives the `data` output of stage A. Only edges that correspond to actual input connections (explicit `inputs` map entries, or the implicit wiring resolved by the runtime) are listed.

The `plan` command never writes to `.mlpipe/` or modifies any state.

---

## 4. Updated Validation

The `mlpipe validate` command gains no new checks from this feature set. However, `mlpipe run --cv K` performs the CV-specific structural checks described above (single split stage, downstream train+evaluate stages) before execution begins, and emits errors as described.

---

## 5. Error Handling Additions

- `--cv K` with K < 2:
  ```json
  {"error": "cv folds must be >= 2"}
  ```
- `--cv K` with a non-integer K:
  ```json
  {"error": "invalid cv folds: <value>"}
  ```
- Cache directory not writable: the stage executes normally and the cache write is silently skipped (no error surfaced to the user; the stage still succeeds).
- `mlpipe plan` on a config with a validation error exits with a non-zero code and:
  ```json
  {"error": "invalid pipeline: <first validation error message>"}
  ```

---

## 6. Unchanged Behaviors

All of the following remain exactly as specified in the original requirements:

- Pipeline JSON config format, global param substitution, `--param` overrides.
- All six stage types and their params, logic, and output ports.
- All seven transform operations and their semantics.
- All six ML algorithms and their training and prediction logic.
- DAG validation (`mlpipe validate`) and all validation checks.
- `mlpipe registry list`, `info`, `promote`, `compare` commands and their formats.
- `mlpipe lineage` command and its format.
- State persistence in `.mlpipe/registry.json`, `.mlpipe/artifacts.json`, `.mlpipe/runs/`.
- Artifact ID format for non-CV runs: `<pipeline_name>-<stage_name>-<port_name>-<unix_timestamp>`.
- All error message formats for existing error conditions.
- The standard `mlpipe run` (without `--cv`) output format, with the addition of the `cache_stats` field and the optional `cache_hit` field on stage results.
