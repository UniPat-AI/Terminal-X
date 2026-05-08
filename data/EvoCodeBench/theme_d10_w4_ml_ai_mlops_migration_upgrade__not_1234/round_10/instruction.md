Add model performance benchmarking and weight pruning capabilities.

**Requirements:**

1. **`mlpipe benchmark <model> --input <file> [--runs <N>]`**: Measure inference performance.
   - Run inference N times (default: 10) on the input file
   - Report timing statistics:
     - Total time
     - Average time per run
     - Average time per row
     - Rows per second (throughput)
   - Output format:
     ```
     Benchmark: <model> (<N> runs, <rows> rows per run)
     Total time:    <X>ms
     Avg per run:   <X>ms
     Avg per row:   <X>us
     Throughput:    <X> rows/sec
     ```

2. **`mlpipe prune <model> --threshold <value> [--dry-run]`**: Remove near-zero weights.
   - Set any model weight-matrix value whose absolute value is below the threshold to exactly 0.0
   - Do not count or modify bias values; `total weights`, `pruned count`, and `new sparsity` are computed only over the weight matrix.
   - Report: total weights, pruned count, new sparsity percentage
   - With `--dry-run`, only report what would happen without modifying the weights file
   - Without `--dry-run`, overwrite the weights.bin file with pruned weights
   - Before pruning (when not dry-run), automatically create a checkpoint named `pre-prune`
   - Output format:
     ```
     Pruning '<model>' (threshold=<value>)
     Total weights:  <N>
     Pruned:         <N> (<X.X>%)
     New sparsity:   <X.X>%
     ```
     With `--dry-run` add: `(dry run - no changes made)`

**Error cases:**
- Both commands with nonexistent model: exit 1, "not found"
- `prune` with threshold <= 0: exit 1, "threshold must be positive"
- `benchmark` with nonexistent input: exit 1, "file not found"
