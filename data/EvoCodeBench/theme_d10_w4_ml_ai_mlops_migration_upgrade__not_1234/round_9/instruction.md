Add input data validation to the inference pipeline. Before running inference, the tool should validate that input data meets basic quality requirements.

**Requirements:**

1. **`mlpipe validate-input <model> --input <file>`**: Check if input data is compatible with a model:
   - Verify column count matches model's expected feature count
   - Check for non-numeric values in data rows (report which rows have issues)
   - Check for missing values (NA, NaN, empty). Missing values make the row invalid; report both the total missing-cell count and the affected row in the issue list.
   - Row numbers in issue messages are data-row numbers after an optional header is skipped: the first data row is `Row 1`, even if it appears on CSV file line 2.
   - Report summary: total rows, valid rows, rows with issues
   - Exit 0 if all rows are valid, exit 1 if any rows have issues

   Output format:
   ```
   Validating input for model '<name>' (<features> features expected)
   Total rows:    <N>
   Valid rows:    <N>
   Invalid rows:  <N>
   Missing values: <N> cells
   ```
   If there are invalid rows, list the first 5 issue rows, including rows invalid only because of missing values:
   ```
   Issues:
     Row <N>: <description>
   ```

2. **`mlpipe run` with `--strict` flag**: When `--strict` is passed, run validation before inference parsing and abort if any rows are invalid. Print the validation summary and issue rows, then exit 1 without printing predictions. Without `--strict`, behavior is unchanged (best-effort inference as before).

3. **`mlpipe schema <model>`**: Display the expected input schema for a model:
   - Number of features
   - Feature names (from pipeline config or model.meta if available, otherwise "f1", "f2", ...)
   - Value type (always "float64")
   - Output count and activation (for v2)

   Output format:
   ```
   Model: <name>
   Input features: <N>
     f1: float64
     f2: float64
     ...
   Output: <N> values
   Activation: <type>
   ```

**Error cases:**
- `validate-input` with nonexistent model: exit 1, "not found"
- `validate-input` with nonexistent file: exit 1, "file not found"
- `schema` with nonexistent model: exit 1, "not found"
