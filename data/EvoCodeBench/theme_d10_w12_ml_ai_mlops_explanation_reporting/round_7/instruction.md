The specification has been updated to v7 (`/app/docs/spec_v7.md`). The changes from v6 include:

1. **Regression analysis metric ordering (correction)**: The compare command's regression analysis table in Markdown output previously listed metrics in alphabetical order (using `sort.Strings`). This was an oversight from v3. The table must now list metrics in the standard metric order for the task type, matching the order used in the evaluate output. For regression: `mse`, `rmse`, `mae`, `r_squared`, `smape`. For binary classification: `accuracy`, `precision`, `recall`, `f1`, `auc_roc`, `log_loss`. Only metrics present in the regression analysis are listed, but they follow the standard order. This change only affects Markdown output; JSON uses unordered object keys.

2. **`--json` flag for `summary` command (extension)**: A new `--json` flag has been added to the `summary` command. When `--json` is present, the command outputs a JSON object to stdout instead of the text summary line. The JSON structure includes `model` (with `name`, `version`, `task_type`), `split_count` (integer), and `primary_metrics` (object mapping metric names to float values rounded to 4 decimal places). When `--json` is not present, behavior is unchanged (text line to stdout).

Update the implementation to match the new specification. All existing functionality from v1-v6 must continue to work unchanged.
