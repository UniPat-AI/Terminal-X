Build a command-line tool called `repro-verify` in Go that verifies the integrity and reproducibility of machine learning model checkpoints and experiment artifacts.

The tool must support these subcommands:

## `repro-verify verify-checkpoint <file>`

Parses and validates a binary checkpoint file in the MLCK format (defined below). On success, outputs a JSON object to stdout:

```json
{
  "valid": true,
  "format_version": 1,
  "num_tensors": 3,
  "metadata": {"name": "resnet50-epoch10", "framework": "pytorch", "seed": 42, "timestamp": "2024-01-15T10:30:00Z"},
  "tensors": [
    {"name": "conv1.weight", "dtype": "float32", "shape": [64, 3, 7, 7], "checksum": "<sha256-hex-of-tensor-data>"},
    {"name": "conv1.bias", "dtype": "float32", "shape": [64], "checksum": "<sha256-hex>"},
    {"name": "fc.weight", "dtype": "float64", "shape": [1000, 2048], "checksum": "<sha256-hex>"}
  ],
  "file_checksum": "<sha256-hex-of-entire-file-minus-trailing-32-bytes>"
}
```

If the file is invalid (bad magic, version mismatch, checksum mismatch, truncated), output:
```json
{"valid": false, "error": "<description>"}
```

Exit code 0 for valid files, 1 for invalid files.

## MLCK Binary Format

```
Header (16 bytes):
  Bytes 0-3:   Magic "MLCK" (ASCII)
  Bytes 4-7:   Version (uint32 little-endian, must be 1)
  Bytes 8-11:  Number of tensors (uint32 LE)
  Bytes 12-15: Metadata length in bytes (uint32 LE)

Metadata section:
  Variable-length UTF-8 JSON, exactly metadata_length bytes

For each tensor (repeated num_tensors times):
  Name length:  uint32 LE
  Name:         UTF-8 string, name_length bytes
  Dtype:        uint8 (0=float32, 1=float64, 2=int32, 3=int64)
  Ndim:         uint32 LE
  Shape:        ndim × uint32 LE values
  Data:         raw bytes, size = product(shape) × sizeof(dtype)
                (float32=4, float64=8, int32=4, int64=8)

Footer (32 bytes):
  SHA-256 hash of all preceding bytes (header + metadata + tensors)
```

## `repro-verify compare-outputs <file1> <file2> [flags]`

Compares two MLCK checkpoint files tensor-by-tensor. Both files must be valid. Tensors are matched by name. Flags:

- `--atol <float>`: absolute tolerance (default 1e-7)
- `--rtol <float>`: relative tolerance (default 1e-5)
- `--mode <strict|relaxed>`: strict requires all elements within tolerance; relaxed allows up to 0.1% outliers

Output JSON to stdout:
```json
{
  "match": true,
  "mode": "strict",
  "atol": 1e-7,
  "rtol": 1e-5,
  "tensor_results": [
    {"name": "conv1.weight", "match": true, "max_abs_diff": 1.2e-8, "max_rel_diff": 3.4e-6, "num_mismatches": 0, "total_elements": 9408},
    {"name": "fc.weight", "match": false, "max_abs_diff": 0.5, "max_rel_diff": 0.1, "num_mismatches": 42, "total_elements": 2048000}
  ],
  "missing_in_file1": ["extra_tensor"],
  "missing_in_file2": []
}
```

`missing_in_file1` lists tensor names that exist in file2 but are absent from file1. `missing_in_file2` lists tensor names that exist in file1 but are absent from file2.

The comparison formula: elements match if `|a - b| <= atol + rtol * |b|`. The overall `match` is true only when all tensors match AND there are no missing tensors in either file.

Exit code 0 if match is true, 1 otherwise.

## `repro-verify validate-manifest <file.toml>`

Validates an experiment manifest TOML file. Required fields:
- `experiment.name` (string, non-empty)
- `experiment.timestamp` (string, RFC3339 format)
- `environment.python_version` (string, semver-like "3.x.y")
- `environment.seed` (integer, >= 0)
- `environment.deterministic` (boolean)
- `dependencies` (array of tables, each with `name` string and `version` string)
- `outputs.checkpoint_path` (string, non-empty)
- `outputs.metrics` (table with at least one numeric field)

Output JSON:
```json
{
  "valid": true,
  "warnings": ["optional field 'environment.gpu_id' missing"]
}
```

Or on failure:
```json
{
  "valid": false,
  "errors": ["missing required field: experiment.name", "invalid timestamp format"]
}
```

Optional fields that generate warnings if absent: `environment.gpu_id`, `environment.cuda_version`, `git.commit`, `git.branch`.

Exit code 0 if valid, 1 if invalid.

## `repro-verify audit-lineage <file.json>`

Validates an experiment lineage DAG. The input JSON has this structure:
```json
{
  "experiments": [
    {
      "id": "exp-001",
      "name": "base-training",
      "parents": [],
      "checkpoint_hash": "abc123...",
      "timestamp": "2024-01-10T08:00:00Z"
    },
    {
      "id": "exp-002",
      "name": "fine-tune-v1",
      "parents": ["exp-001"],
      "checkpoint_hash": "def456...",
      "timestamp": "2024-01-12T14:00:00Z"
    }
  ]
}
```

Validations:
1. No duplicate IDs
2. All parent references resolve to existing experiment IDs
3. No cycles in the DAG
4. Timestamps are monotonically increasing along any path (child timestamp > all parent timestamps)
5. All `checkpoint_hash` values are non-empty strings

Output JSON:
```json
{
  "valid": true,
  "num_experiments": 5,
  "num_roots": 1,
  "num_leaves": 2,
  "max_depth": 4,
  "topological_order": ["exp-001", "exp-002", "exp-003", "exp-004", "exp-005"]
}
```

`max_depth` is the length of the longest root-to-leaf path measured in number of nodes (a single root experiment with no children has `max_depth` 1; a root with one child has `max_depth` 2).

On validation failure:
```json
{
  "valid": false,
  "errors": ["cycle detected involving: exp-003, exp-004", "timestamp violation: exp-002 (2024-01-12) has parent exp-003 (2024-01-15)"]
}
```

Exit code 0 if valid, 1 otherwise.

## `repro-verify generate-report <manifest.toml> [flags]`

Generates a comprehensive reproducibility verification report. Flags:
- `--checkpoint <file>`: checkpoint file to verify
- `--compare <file>`: second checkpoint to compare against the one given by `--checkpoint` (requires `--checkpoint`; ignored if `--checkpoint` is not provided)
- `--lineage <file>`: lineage file to audit

Runs all applicable verifications and produces a combined JSON report:
```json
{
  "report_version": "1.0",
  "timestamp": "<current-RFC3339>",
  "manifest": {"valid": true, "warnings": [...]},
  "checkpoint": {"valid": true, "num_tensors": 3, "file_checksum": "..."},
  "comparison": {"match": false, "summary": "2/5 tensors differ"},
  "lineage": {"valid": true, "depth": 4},
  "overall_reproducible": false,
  "issues": ["Tensor comparison failed: 2 tensors differ beyond tolerance"]
}
```

`overall_reproducible` is true only when: manifest is valid, checkpoint is valid (if provided), comparison matches (if provided), and lineage is valid (if provided). The `issues` array lists all problems found.

Exit code 0 if overall_reproducible is true, 1 otherwise.

## `repro-verify merge-checkpoints <output> <file1> <file2> ... [flags]`

Creates a new MLCK checkpoint file by merging tensors from multiple input files. All input files must be valid MLCK files. Requires at least 2 input files.

Flags:
- `--conflict <first|last|average>`: how to handle tensors with the same name appearing in multiple files (default: `first`)
  - `first`: keep the tensor from the first file that contains it
  - `last`: keep the tensor from the last file that contains it
  - `average`: compute element-wise average of all occurrences. Requires same shape across all occurrences; if shapes differ, exit with error. Dtypes are promoted to the widest compatible type.

Dtype promotion rules for `--conflict average` (applied pairwise, left to right):
- float32 + float64 → float64
- int32 + float32 → float32
- int64 + float64 → float64
- int32 + int64 → int64
- Same types → same type

The output metadata is produced by merging all input metadata objects in order (later files' fields override earlier ones for the same key).

The output file must be a valid MLCK v1 file with correct magic, version, tensor count, metadata, tensor data, and SHA-256 footer.

Tensor ordering in the output: tensors appear in the order they are first encountered when iterating files left-to-right, tensors top-to-bottom within each file.

Output JSON to stdout:
```json
{
  "output_file": "<path>",
  "num_input_files": 3,
  "total_tensors": 5,
  "conflicts_resolved": 2,
  "conflict_strategy": "average",
  "tensor_sources": [
    {"name": "conv1.weight", "sources": ["file1.bin", "file2.bin"], "resolution": "averaged"},
    {"name": "fc.weight", "sources": ["file1.bin"], "resolution": "unique"}
  ]
}
```

`sources` lists the basenames of files containing that tensor. `resolution` is `"unique"` if the tensor appeared in only one file, or `"first"`/`"last"`/`"averaged"` matching the conflict strategy used.

Exit code 0 on success, 1 on error.

## `repro-verify drift-analysis <file1> <file2> <file3> ... [flags]`

Analyzes how tensor values change across an ordered sequence of MLCK checkpoints representing training snapshots at different epochs. Requires at least 2 input files. All must be valid MLCK files.

For each tensor that appears in ALL input files (matched by name) and has the same shape across all files, compute across consecutive checkpoint pairs (pair i = file[i] vs file[i+1]):

- `step_changes`: list of mean absolute element-wise differences for each consecutive pair. For a tensor with E elements and consecutive files A and B: `step_change = sum(|a_k - b_k| for k in 0..E-1) / E`.
- `mean_change`: arithmetic mean of `step_changes`
- `max_change`: maximum of `step_changes`
- `convergence`: `"converging"` if `step_changes` is strictly monotonically decreasing; `"diverging"` if strictly monotonically increasing; `"oscillating"` otherwise. With only 1 step (2 files), always `"converging"`.
- `stability_score`: `1.0 - (last_step_change / first_step_change)`, clamped to `[0.0, 1.0]`. If `first_step_change` is 0, `stability_score` is `1.0`.

Tensors that don't appear in all files or have inconsistent shapes across files are listed in `skipped_tensors`.

All element values are read as float64 for computation regardless of stored dtype (int32 and int64 values are cast to float64).

Output JSON to stdout:
```json
{
  "num_snapshots": 4,
  "num_analyzed_tensors": 3,
  "skipped_tensors": ["batch_norm.running_mean"],
  "tensors": [
    {
      "name": "conv1.weight",
      "step_changes": [0.05, 0.02, 0.008],
      "mean_change": 0.026,
      "max_change": 0.05,
      "convergence": "converging",
      "stability_score": 0.84
    }
  ],
  "overall_convergence": "converging"
}
```

`overall_convergence` is `"converging"` if more than half of analyzed tensors are converging, `"diverging"` if more than half are diverging, `"mixed"` otherwise. Ties go to `"mixed"`.

Exit code 0 always (drift analysis is informational, not pass/fail validation).

## General requirements

- The binary must be buildable with `go build -o repro-verify .` from `/app/`
- All output goes to stdout as JSON (one JSON object per invocation, no extra text)
- Stderr may contain progress or debug information but is not part of the verified output
- The tool must handle the standard Go module structure with `go.mod` already present
- No external dependencies beyond the Go standard library
