Two updates are required for the project documentation and implementation.

1. Update `/app/docs/analysis_rules.md` and the implementation for timeline conflict resolution. When multiple shard entries for the same `(epoch, step)` have different metric values, the entry with the **earliest** timestamp now wins (previously it was the latest). This reflects the principle that the first-recorded measurement is the most reliable.

2. Add a new `diff` subcommand to `/app/docs/spec.md`, `/app/docs/output_schema.md`, and the implementation. The existing docs may not contain this command yet, so use the contract below.

The new command form is:

```bash
mlforge diff <evidence-dir> <file1> <file2>
```

`file1` and `file2` are checkpoint filenames inside `<evidence-dir>`. The command must compare the two checkpoint files tensor by tensor and write JSON to stdout. For every tensor name present in either file, include one entry in `tensor_diffs`, sorted by tensor name lexicographically.

The JSON output must have this structure:

```json
{
  "status": "ok",
  "file_a": "model_epoch1.mlck",
  "file_b": "model_epoch2.mlck",
  "tensor_diffs": [
    {
      "name": "layer1.weight",
      "shape_match": true,
      "shape_a": [4, 3],
      "shape_b": [4, 3],
      "max_abs_diff": 1.234,
      "mean_abs_diff": 0.567
    }
  ],
  "summary": {
    "total_tensors_a": 2,
    "total_tensors_b": 2,
    "common_tensors": 2,
    "shape_mismatches": 0,
    "only_in_a": [],
    "only_in_b": []
  }
}
```

Field requirements:

- `file_a` and `file_b` are the basenames of `file1` and `file2`.
- `tensor_diffs` is the key name to use for per-tensor results; do not use `tensors`.
- `shape_a` and `shape_b` are the tensor shapes from each file. If a tensor is absent from one file, that side's shape is `null`.
- `shape_match` is `true` only when the tensor exists in both files and the two shapes are identical.
- `max_abs_diff` and `mean_abs_diff` are present only for tensors with `shape_match: true`. Compute them over the matching tensor's float32 element-wise absolute differences.
- `summary.total_tensors_a` and `summary.total_tensors_b` are the tensor counts in each file.
- `summary.common_tensors` is the number of tensor names present in both files.
- `summary.shape_mismatches` is the number of common tensors with different shapes.
- `summary.only_in_a` and `summary.only_in_b` are arrays of tensor names present in only one file, sorted lexicographically.
- If either checkpoint filename does not exist under `<evidence-dir>`, the command must exit non-zero and print an error to stderr.

Update the implementation accordingly. Existing command outputs remain structurally the same -- only the conflict resolution values may change for timeline-related outputs.
