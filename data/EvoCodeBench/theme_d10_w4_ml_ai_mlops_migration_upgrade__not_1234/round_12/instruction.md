Add model comparison reporting that analyzes and summarizes differences between two models.

**Requirements:**

1. **`mlpipe compare <model1> <model2> [--input <file>]`**: Generate a detailed comparison report between two models.

   Without `--input` (structural comparison only):
   ```
   Comparing '<model1>' vs '<model2>'
   
   Structure:
     Features:   <n1> vs <n2> [MATCH|MISMATCH]
     Outputs:    <n1> vs <n2> [MATCH|MISMATCH]
     Format:     v<n1> vs v<n2> [MATCH|MISMATCH]
     Activation: <a1> vs <a2> [MATCH|MISMATCH]
   
   Weight differences:
     Max absolute diff:  <value>
     Mean absolute diff: <value>
     Weights changed:    <N>/<total> (<X.X>%)
   
   Bias differences:
     Max absolute diff:  <value>
   ```

   With `--input` (adds inference comparison):
   ```
   ... (structural section above) ...
   
   Inference comparison (<N> rows):
     MAE:  <value>
     RMSE: <value>
     Max diff: <value>
     Agreement: <X.X>% (rows where outputs differ by < 0.001)
   ```

   Models must have the same feature and output dimensions for weight comparison. If dimensions differ, only report the structural comparison and skip weight/inference analysis, printing "skipping weight comparison: dimension mismatch".

**Error cases:**
- Either model not found: exit 1, "not found"
- `--input` file not found: exit 1, "file not found"
