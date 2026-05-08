The specification has been updated to v5 (`/app/docs/spec_v5.md`). The changes from v4 include:

1. **Bootstrap CI correction for regression tasks**: In previous versions, the `smape` metric was excluded from bootstrap confidence interval computation for regression tasks. This has been corrected. The regression CI metrics are now: `mse`, `rmse`, `mae`, `r_squared`, `smape`. When bootstrap is enabled for a regression evaluation, `smape` must now have a confidence interval computed and included in the output.

2. **`--exclude-metric` flag for `compare` command (extension)**: A new optional `--exclude-metric` flag has been added to the `compare` command. It accepts a comma-separated list of metric names to exclude from regression analysis. Excluded metrics still appear in the performance delta table (both Markdown and JSON), but they are not checked for regression and do not appear in the regression analysis table or JSON output. If a metric name in the exclusion list does not exist in the evaluation results or regression config, it is silently ignored.

Update the implementation to support both changes. All existing functionality from v1/v2/v3/v4 must continue to work unchanged.
