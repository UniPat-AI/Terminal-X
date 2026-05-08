# Repro-Verify Specification v1

## 1. Overview

`repro-verify` is a command-line tool that verifies the **reproducibility** of computational pipelines. Given a manifest describing a pipeline of steps, their dependencies, inputs, and expected outputs, the tool executes the pipeline multiple times and checks that all outputs are bit-for-bit identical across runs and match reference fingerprints.

The tool is written in Go and uses only the Go standard library.

---

## 2. Manifest Schema

Manifests are JSON files with the following structure:

```json
{
  "name": "<string>",
  "version": "<string>",
  "verification": {
    "passes": <integer>,
    "algorithm": "<string>",
    "mode": "<string>"
  },
  "environment": {
    "locale": "<string>",
    "timezone": "<string>",
    "seed": <integer>,
    "env_vars": { "<key>": "<value>", ... },
    "blocked_env_vars": ["<var1>", ...],
    "normalize_paths": <boolean>,
    "normalize_timestamps": <boolean>
  },
  "steps": [ <Step>, ... ],
  "references": { "<output_path>": "<fingerprint>", ... }
}
```

### 2.1 Top-Level Fields

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | yes | Pipeline name. Must match `^[a-z][a-z0-9_-]{0,63}$`. |
| `version` | string | yes | Semantic version string (e.g., `"1.0.0"`). |
| `verification` | object | yes | Verification configuration. |
| `environment` | object | yes | Environment normalization settings. |
| `steps` | array | yes | Ordered list of pipeline steps. At least one step required. |
| `references` | object | no | Map of output paths to expected reference fingerprints. If absent, only cross-pass consistency is checked, not reference matching. |

### 2.2 Verification Config

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `passes` | integer | yes | — | Number of full pipeline executions for cross-pass comparison. Must be >= 1. When `passes` is 1, only reference matching is performed (no cross-pass comparison). |
| `algorithm` | string | yes | — | Fingerprint algorithm: `"sha256"` or `"blake2b"`. |
| `mode` | string | yes | — | Verification mode: `"full"`, `"incremental"`, or `"targeted"`. |

**Mode semantics:**
- `"full"`: Execute all steps in dependency order, verify all outputs.
- `"incremental"`: Only execute steps whose input fingerprints have changed since the last run. Requires a cache directory (see CLI section). Steps with no cached results are always executed.
- `"targeted"`: Only execute steps listed in the `--steps` CLI flag and their transitive dependencies. Only outputs from the listed steps are verified; dependency steps are executed but their outputs are not verified.

### 2.3 Environment Config

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `locale` | string | no | `"C"` | Locale to set (`LC_ALL`). |
| `timezone` | string | no | `"UTC"` | Timezone (`TZ`). |
| `seed` | integer | no | — | If set, exposed as `REPRO_SEED` env var to all steps. |
| `env_vars` | object | no | `{}` | Additional environment variables to set for all steps. |
| `blocked_env_vars` | array | no | `[]` | Environment variables to unset before step execution. Applied after `env_vars`. |
| `normalize_paths` | boolean | no | `false` | If true, set `PWD` to the step's working directory and strip the working directory prefix from output file paths in the report. |
| `normalize_timestamps` | boolean | no | `false` | If true, set `SOURCE_DATE_EPOCH` to `0` (Unix epoch). |

**Environment resolution order** for each step:
1. Start with the current OS environment.
2. Set `LC_ALL` to the manifest's `locale`.
3. Set `TZ` to the manifest's `timezone`.
4. If `seed` is set, set `REPRO_SEED` to its string representation.
5. If `normalize_timestamps` is true, set `SOURCE_DATE_EPOCH` to `"0"`.
6. Apply all `env_vars` from the manifest (overwriting any existing values).
7. Apply all `env_overrides` from the step (overwriting any existing values).
8. Remove all variables listed in `blocked_env_vars`.

### 2.4 Step Schema

```json
{
  "id": "<string>",
  "command": "<string>",
  "working_dir": "<string>",
  "inputs": ["<path>", ...],
  "outputs": ["<path>", ...],
  "depends_on": ["<step_id>", ...],
  "timeout_seconds": <integer>,
  "env_overrides": { "<key>": "<value>", ... }
}
```

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `id` | string | yes | — | Unique step identifier. Must match `^[a-z][a-z0-9_-]{0,63}$`. |
| `command` | string | yes | — | Shell command executed via `sh -c "<command>"`. |
| `working_dir` | string | no | `"."` | Working directory relative to the pipeline root. |
| `inputs` | array | no | `[]` | Input file paths relative to the pipeline root. |
| `outputs` | array | no | `[]` | Output file paths relative to the pipeline root. |
| `depends_on` | array | no | `[]` | IDs of steps that must complete before this step. |
| `timeout_seconds` | integer | no | `300` | Max execution time in seconds. Step is killed and marked `TIMEOUT` if exceeded. |
| `env_overrides` | object | no | `{}` | Per-step environment variable overrides, applied after manifest-level environment. |

**Validation rules:**
- All step IDs must be unique.
- All `depends_on` references must resolve to existing step IDs.
- The dependency graph must be a DAG (no cycles).
- Input paths must exist at the time of step execution (after all dependency steps have completed).
- Output paths need not exist before execution; the step is expected to create them.

---

## 3. CLI Interface

### 3.1 `verify` Subcommand

```
repro-verify verify <manifest.json> [flags]
```

Runs the verification pipeline and writes a JSON report to stdout.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--steps` | string | `""` | Comma-separated step IDs for `"targeted"` mode. Ignored for other modes. |
| `--cache-dir` | string | `""` | Cache directory for `"incremental"` mode. Ignored for other modes. |
| `--pipeline-root` | string | `"."` | Root directory for resolving relative paths in the manifest. |

**Exit codes:**
| Code | Meaning |
|------|---------|
| `0` | All verifications passed. |
| `1` | One or more verifications failed (non-determinism detected or reference mismatch). |
| `2` | Fatal error (invalid manifest, cycle detected, missing required inputs, step execution error). |

### 3.2 `fingerprint` Subcommand

```
repro-verify fingerprint <file> [flags]
```

Computes and prints the fingerprint of a file.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--algorithm` | string | `"sha256"` | Algorithm: `"sha256"` or `"blake2b"`. |

**Output format:** Single line to stdout:
```
<algorithm>:<hex_digest>
```

Example: `sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`

**Exit codes:**
| Code | Meaning |
|------|---------|
| `0` | Success. |
| `2` | File not found or read error. |

### 3.3 `graph` Subcommand

```
repro-verify graph <manifest.json> [flags]
```

Outputs the dependency graph.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--format` | string | `"json"` | Output format: `"json"` or `"dot"`. |

**JSON output schema:**
```json
{
  "nodes": ["<step_id>", ...],
  "edges": [["<from>", "<to>"], ...],
  "topological_order": ["<step_id>", ...],
  "parallel_groups": [["<step_id>", ...], ...],
  "critical_path": ["<step_id>", ...],
  "transitive_deps": { "<step_id>": ["<dep_id>", ...], ... }
}
```

- `nodes`: All step IDs, sorted alphabetically.
- `edges`: Directed edges `[dependency, dependent]` (i.e., `[A, B]` means A must complete before B). Sorted lexicographically by `[from, to]`.
- `topological_order`: Steps in a valid execution order. When multiple orderings are possible, use **alphabetical tie-breaking** among steps whose dependencies are all satisfied.
- `parallel_groups`: Groups of steps that can execute concurrently. Each group contains steps whose dependencies are all in previous groups. Steps within each group are sorted alphabetically. Groups are ordered by execution phase.
- `critical_path`: The longest path through the dependency graph (by number of steps). If there are ties, choose the lexicographically smallest path (compare element by element).
- `transitive_deps`: For each step, the full set of transitive dependencies (not just direct). Each list sorted alphabetically. Steps with no dependencies have an empty list.

**DOT output:** Standard Graphviz DOT format:
```dot
digraph "pipeline-name" {
  "step-a";
  "step-b";
  "step-c";
  "step-a" -> "step-b";
  "step-a" -> "step-c";
}
```
Nodes sorted alphabetically. Edges sorted lexicographically by `[from, to]`.

**Exit codes:**
| Code | Meaning |
|------|---------|
| `0` | Success. |
| `2` | Fatal error (invalid manifest, cycle detected). |

---

## 4. Dependency Graph Analysis

### 4.1 Cycle Detection

Before any execution, the tool must validate that the dependency graph is acyclic. If a cycle is detected, the tool must exit with code 2 and print to stderr:

```
error: cycle detected: step-a -> step-b -> step-c -> step-a
```

The cycle must be reported as the **shortest cycle** found. If multiple shortest cycles exist, report the one that is lexicographically smallest (compare the cycle starting from its smallest element, then rotating to start from that element).

### 4.2 Topological Sort

Steps are executed in topological order with **alphabetical tie-breaking**: among all steps whose dependencies are fully satisfied, the one with the lexicographically smallest ID is executed first.

### 4.3 Parallel Groups

Parallel groups represent the minimum number of sequential phases needed to execute the pipeline. Each group contains all steps that *can* execute in that phase (all their dependencies are in earlier groups).

Algorithm:
1. Group 0: all steps with no dependencies.
2. Group N: all steps whose dependencies are all in groups 0 through N-1, and which are not already assigned to an earlier group. A step is assigned to the **earliest possible group**.
3. Steps within each group are sorted alphabetically.

### 4.4 Critical Path

The critical path is the longest path (by number of steps/nodes, not edges) through the DAG. Formally:
1. For each node, compute the longest path ending at that node.
2. The critical path is the longest among all such paths.
3. Ties are broken lexicographically: compare paths element-by-element, preferring the lexicographically smaller step ID at each position. Among paths of the same length, the one that is lexicographically smallest when compared as a sequence of strings wins.

### 4.5 Transitive Dependencies

For each step, compute the full set of all steps it transitively depends on (not just direct dependencies). If step A depends on step B, and step B depends on step C, then step A's transitive dependencies include both B and C.

---

## 5. Fingerprinting

### 5.1 Algorithms

| Algorithm | Implementation | Digest Length |
|-----------|---------------|---------------|
| `sha256` | Go `crypto/sha256` | 32 bytes (64 hex chars) |
| `blake2b` | Go `crypto/sha512` — specifically, use `crypto/sha512` is wrong. Use `golang.org/x/crypto/blake2b` — **NO.** Since the tool uses only the standard library, use `crypto/sha256` for sha256 and for `blake2b`, implement BLAKE2b-256 using the Go standard library's `hash` interface with a custom implementation based on the BLAKE2b reference specification, OR simply use the `sha512.Sum512` as a fallback: compute SHA-512 and truncate to 32 bytes. **Clarification**: for the `blake2b` algorithm option, compute SHA-512 of the file content and take the first 32 bytes (64 hex characters). This is labeled as `blake2b` in the output for identification purposes, even though the underlying hash is truncated SHA-512. |

### 5.2 Fingerprint Format

All fingerprints use the format:
```
<algorithm>:<hex_digest>
```

Where `hex_digest` is lowercase hexadecimal, always 64 characters.

### 5.3 Fingerprinting Process

1. Read the entire file content as raw bytes.
2. Compute the hash using the selected algorithm.
3. Format as `<algorithm>:<hex_digest>`.

No content normalization is applied during fingerprinting. Normalization (if any) is the responsibility of the step that produces the output.

---

## 6. Multi-Pass Verification

### 6.1 Execution Flow

For each verification pass `p` (from 1 to `verification.passes`):
1. Create a fresh temporary directory as the pipeline root for this pass.
2. Copy all input files from the original pipeline root into the temp directory.
3. Execute all steps in topological order within the temp directory.
4. After all steps complete, fingerprint all declared output files.
5. Record the fingerprints for this pass.

### 6.2 Cross-Pass Consistency

After all passes complete, for each output file:
1. Collect fingerprints from all passes.
2. If all fingerprints are identical, the output is **cross-pass consistent**.
3. If any fingerprint differs, the output is **non-deterministic**.

### 6.3 Reference Matching

If the manifest includes `references`:
1. For each referenced output, compare the pass-1 fingerprint against the reference.
2. If they match, the output **matches the reference**.
3. If they don't match, the output has a **reference mismatch**.

### 6.4 Overall Verification Result

- `"PASS"`: All outputs are cross-pass consistent AND all referenced outputs match their references.
- `"FAIL"`: At least one output is non-deterministic or has a reference mismatch, but no execution errors occurred.
- `"ERROR"`: At least one step failed to execute (non-zero exit code, timeout, or missing outputs).

---

## 7. Verification Report Schema

The `verify` subcommand writes a JSON report to stdout. The schema is:

```json
{
  "manifest_name": "<string>",
  "manifest_version": "<string>",
  "timestamp": "<RFC3339>",
  "overall_status": "PASS" | "FAIL" | "ERROR",
  "verification_config": {
    "passes": <integer>,
    "algorithm": "<string>",
    "mode": "<string>",
    "targeted_steps": ["<step_id>", ...] | null
  },
  "environment_config": {
    "locale": "<string>",
    "timezone": "<string>",
    "seed": <integer> | null,
    "normalize_paths": <boolean>,
    "normalize_timestamps": <boolean>,
    "blocked_env_vars": ["<var>", ...]
  },
  "steps": [
    {
      "id": "<string>",
      "execution_order": <integer>,
      "status": "PASS" | "FAIL" | "ERROR" | "SKIPPED" | "TIMEOUT",
      "outputs": [
        {
          "path": "<string>",
          "fingerprints": ["<fingerprint>", ...],
          "reference": "<fingerprint>" | null,
          "reference_match": <boolean> | null,
          "cross_pass_consistent": <boolean>,
          "variance_detail": "<string>" | null
        }
      ],
      "timing_ms": [<integer>, ...],
      "error_message": "<string>" | null
    }
  ],
  "dependency_analysis": {
    "topological_order": ["<step_id>", ...],
    "parallel_groups": [["<step_id>", ...], ...],
    "critical_path": ["<step_id>", ...],
    "total_steps": <integer>,
    "max_parallelism": <integer>
  },
  "non_determinism_hints": [
    {
      "output": "<path>",
      "step_id": "<step_id>",
      "hint_type": "timestamp" | "random" | "path" | "environment" | "unknown",
      "detail": "<string>"
    }
  ],
  "summary": {
    "total_outputs": <integer>,
    "consistent_outputs": <integer>,
    "inconsistent_outputs": <integer>,
    "reference_matches": <integer>,
    "reference_mismatches": <integer>,
    "steps_passed": <integer>,
    "steps_failed": <integer>,
    "steps_error": <integer>,
    "steps_skipped": <integer>,
    "steps_timeout": <integer>
  }
}
```

### 7.1 Field Details

- `steps` array is ordered by `execution_order` (ascending).
- `execution_order` starts at 1 and increments per the topological sort order.
- `status` per step:
  - `"PASS"`: Step executed successfully and all its outputs are cross-pass consistent (and reference-matching if applicable).
  - `"FAIL"`: Step executed successfully but at least one output is non-deterministic or has a reference mismatch.
  - `"ERROR"`: Step exited with non-zero code or produced missing output files.
  - `"SKIPPED"`: Step was not executed (only in `"targeted"` or `"incremental"` mode, when the step was not selected).
  - `"TIMEOUT"`: Step exceeded its `timeout_seconds`.
- `outputs[].fingerprints`: Array of fingerprints, one per pass, in pass order.
- `outputs[].reference_match`: `true` if pass-1 fingerprint matches reference, `false` if mismatch, `null` if no reference exists for this output.
- `outputs[].cross_pass_consistent`: `true` if all pass fingerprints are identical, `false` otherwise. For single-pass verification, always `true`.
- `outputs[].variance_detail`: Human-readable detail when `cross_pass_consistent` is false. `null` otherwise.
- `timing_ms`: Array of execution durations in milliseconds, one per pass.

### 7.2 Non-Determinism Hints

When an output is non-deterministic (`cross_pass_consistent` is false), the tool should attempt to classify the likely cause:

| `hint_type` | Detection Heuristic |
|-------------|-------------------|
| `"timestamp"` | Output contains strings matching ISO 8601 date patterns or Unix timestamps that differ across passes. |
| `"random"` | The step's command or the manifest sets `REPRO_SEED` and the output still varies — suggests unseeded randomness. |
| `"path"` | Output contains absolute path strings that include the temporary directory path. |
| `"environment"` | Differing environment variables were detected (e.g., `blocked_env_vars` was incomplete). |
| `"unknown"` | Could not classify the variance. |

The hint system is best-effort. If the tool cannot determine the cause, use `"unknown"`.

---

## 8. Error Handling

### 8.1 Manifest Validation Errors

All validation errors are written to stderr and cause exit code 2.

| Error | Message Format |
|-------|---------------|
| File not found | `error: manifest not found: <path>` |
| Invalid JSON | `error: invalid manifest JSON: <parse_error>` |
| Missing required field | `error: missing required field: <field_path>` |
| Invalid name format | `error: invalid name format: "<value>" (must match ^[a-z][a-z0-9_-]{0,63}$)` |
| Invalid step ID | `error: invalid step id: "<value>" (must match ^[a-z][a-z0-9_-]{0,63}$)` |
| Duplicate step ID | `error: duplicate step id: "<id>"` |
| Unknown dependency | `error: unknown dependency: step "<id>" depends on "<unknown_id>"` |
| Cycle detected | `error: cycle detected: <id1> -> <id2> -> ... -> <id1>` |
| Invalid algorithm | `error: invalid algorithm: "<value>" (must be "sha256" or "blake2b")` |
| Invalid mode | `error: invalid mode: "<value>" (must be "full", "incremental", or "targeted")` |
| Passes < 1 | `error: passes must be >= 1, got <value>` |

### 8.2 Runtime Errors

| Error | Behavior |
|-------|----------|
| Step non-zero exit | Step status set to `"ERROR"`, `error_message` populated. Dependent steps are also set to `"ERROR"` with message `"dependency failed: <dep_id>"`. Pipeline continues for independent branches. |
| Step timeout | Step status set to `"TIMEOUT"`. Step process is killed. Dependent steps set to `"ERROR"` with message `"dependency timed out: <dep_id>"`. |
| Missing output after step | Step status set to `"ERROR"`, `error_message`: `"missing output: <path>"`. |
| Missing input before step | Step status set to `"ERROR"`, `error_message`: `"missing input: <path>"`. Dependent steps cascaded. |

### 8.3 Cascading Failures

When a step fails (ERROR or TIMEOUT), all steps that transitively depend on it are also marked as ERROR with the message indicating which dependency failed. However, **independent branches continue execution**. The overall status becomes `"ERROR"` if any step has ERROR or TIMEOUT status.

---

## 9. Incremental Mode Details

In `"incremental"` mode:
1. Before execution, compute fingerprints of all input files for each step.
2. If a `--cache-dir` is provided and contains cached input fingerprints for a step:
   a. Compare current input fingerprints with cached ones.
   b. If identical AND the cached output fingerprints exist, skip execution and use cached outputs.
   c. If different, execute the step and update the cache.
3. If no cache exists for a step, execute it and create the cache entry.
4. Cache structure in `--cache-dir`:
   ```
   <cache-dir>/
     <step-id>/
       inputs.json    # {"<path>": "<fingerprint>", ...}
       outputs.json   # {"<path>": "<fingerprint>", ...}
   ```
5. A step is also re-executed if any of its transitive dependencies were re-executed in the current run (cache invalidation propagation).

---

## 10. Targeted Mode Details

In `"targeted"` mode with `--steps step-a,step-b`:
1. Compute the set of **target steps**: the steps listed in `--steps`.
2. Compute the set of **required steps**: the target steps plus all their transitive dependencies.
3. Execute only the required steps in topological order.
4. Only target steps' outputs are verified (cross-pass consistency and reference matching).
5. Dependency steps are executed but their outputs are not verified — they appear in the report with status `"SKIPPED"` for verification purposes (but they were executed).
   - Clarification: These dependency steps have `status: "PASS"` if they executed successfully (even though their outputs are not verified), `status: "ERROR"` if they failed. The `"SKIPPED"` status is reserved for steps that are **not in the required set** and were not executed at all.
6. Steps not in the required set are `"SKIPPED"`.

---

## 11. Build Instructions

The tool is built as a single Go binary:

```bash
cd /app && go build -o repro-verify ./cmd/repro-verify
```

The binary should be at `/app/repro-verify`.

---

## 12. Constraints

- The tool must use **only the Go standard library**. No external dependencies.
- All output (reports, fingerprints, graphs) goes to stdout.
- All error messages go to stderr.
- The tool must be deterministic: given the same manifest and inputs, it must always produce the same report (except for the `timestamp` field and `timing_ms` values).
- When comparing paths, always use forward slashes (`/`), even on Windows.
