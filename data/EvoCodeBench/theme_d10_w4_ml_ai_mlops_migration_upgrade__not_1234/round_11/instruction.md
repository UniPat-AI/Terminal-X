**Corrections:**

1. The `ensemble run` command currently applies postprocessing (rounding, clipping) using only the first model's pipeline config. Fix: each model's individual output should be computed with its own preprocessing and activation, then the ensemble combination (average/max/min) happens on the raw activated outputs. Only AFTER combining should postprocessing (round + clip) be applied, using the first model's postprocessing config. This means preprocessing is per-model but postprocessing is applied once to the combined result.

2. The `prune` command (from Round 10) doesn't update the `profile` output correctly after pruning. After pruning, `mlpipe profile` should show the updated sparsity percentage reflecting the newly zeroed weights. (This is likely already correct if profile reads from the file, but verify the weight statistics update.)

**Extension:**

Add `mlpipe explain <model> --input <file> [--row <N>]`: Show how a prediction was computed for a specific row.
- Default to row 1 if `--row` not specified
- Show step-by-step computation:
  ```
  Explaining prediction for row <N>:
  Input:  [<values>]
  Preprocessed: [<values after normalization>]
  
  Computation:
    w[0] * x[0] = <weight> * <input> = <product>
    w[1] * x[1] = <weight> * <input> = <product>
    ...
    bias = <value>
    raw output = <sum>
    activation(<type>) = <activated_value>
    
  Final output: [<values after postprocessing>]
  ```

**Error cases:**
- `explain` with nonexistent model: exit 1, "not found"
- `explain` with row number out of range: exit 1, "row out of range"
