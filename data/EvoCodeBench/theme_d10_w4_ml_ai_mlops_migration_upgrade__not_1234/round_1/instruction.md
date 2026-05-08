`/app` contains `mlpipe`, a Go CLI tool for ML model inference pipeline management. It manages a model registry, loads custom binary weight files, runs preprocessing pipelines, and produces predictions.

The tool has known issues in its weight-file reader and preprocessing normalization that produce wrong inference results. The binary weight reader incorrectly parses one of the header fields, and the normalization step doesn't properly map values into the configured scale range — it ignores the lower bound.

Fix these bugs so that inference produces mathematically correct results.

Beyond bug fixes, the tool needs three new capabilities:

**1. Input statistics profiling (`mlpipe stats --input <file>`)**

Analyze a CSV input file and report per-column statistics. Output must include, for each numeric column:
- count (non-missing values)
- missing (count of NaN/NA/empty values)
- min, max, mean, stddev (population standard deviation)

After per-column stats, output a Pearson correlation matrix between all pairs of columns (only for rows where both columns have non-missing values). Format the correlation matrix as a labeled table with column headers and row labels, values rounded to 4 decimal places.

**2. Model comparison (`mlpipe diff <model1> <model2> --input <file>`)**

Run inference using both models on the same input file and compare results. Both models must accept the same number of input features — error out with a clear message if they don't. Report:
- Per-row absolute differences (one line per row)
- Aggregate metrics: MAE (mean absolute error), RMSE (root mean square error), max absolute error

If models have different output dimensions, compare only the overlapping outputs and note the dimension mismatch.

**3. Batch inference (`mlpipe batch <model> --dir <input_dir> --output-dir <output_dir> [--format csv|json]`)**

Process all `.csv` files in the input directory through the specified model. Write one output file per input file (same basename, with output format extension) to the output directory. Report a summary: total files processed, total rows, any files that failed (with error reason). Failed files should not stop processing of remaining files.

Additionally:
- When running inference, validate that the input CSV column count matches the model's expected feature count. If mismatched, print an error message including expected vs actual counts and exit with code 1.
- If a registered model's directory no longer exists on disk, commands that access it should report "model directory not found" instead of crashing with a raw filesystem error.
