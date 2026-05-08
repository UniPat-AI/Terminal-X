The specification has been updated to v2 (`/app/docs/spec_v2.md`). The changes from v1 include:

1. **Bootstrap Confidence Intervals**: The `evaluate` command now supports bootstrap confidence interval computation for metrics. New flags `--bootstrap`, `--confidence`, and `--seed` control this feature. Confidence intervals should appear in both JSON and Markdown report outputs.

2. **sMAPE replaces MAPE**: The regression metric previously named `mape` has been corrected to `smape` (Symmetric Mean Absolute Percentage Error) with an updated formula. The metric key changes from `mape` to `smape` in all outputs.

Update the implementation to match the new specification. All existing functionality from v1 must continue to work (with the MAPE-to-sMAPE correction applied).
