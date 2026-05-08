Add an `export` command that outputs experiment results as a structured table to stdout.

`./mlpipe export <pipeline_yaml> [flags]`

**Columns** (in this exact order): `experiment_id`, then all parameter names from the pipeline definition (sorted alphabetically), then for each metric name across all stages (sorted alphabetically, regardless of objective): both the raw value column (`<metric>`) and immediately after it a normalized value column (`<metric>_norm`), then `composite_score`, then `pareto_optimal`.

The `<metric>_norm` columns use the same min-max normalization as the report (inverted for minimize objectives, 0.5 for constant metrics). For metrics with objective `report`, the `_norm` column is empty. The `pareto_optimal` column is `yes` if the experiment is Pareto-optimal across all objective metrics (using the direction-aware raw values: higher-is-better after considering objective direction), `no` otherwise. With only report metrics, every experiment is Pareto-optimal. An experiment is Pareto-dominated if another experiment is at least as good on every objective metric and strictly better on at least one.

One row per experiment. Parameter values are extracted from the experiment ID using the pipeline's parameter definitions. Raw metric values are formatted to their stored precision. Normalized values use 4 decimal places. The `composite_score` column uses the same 4-decimal-place value from the report computation; empty when there are no objective metrics.

**Supported flags:**

- `--sort-by <column_name>`: sort rows by the named column instead of the default. The column name must exactly match a header name (including `_norm` columns). Default sort: alphabetically by `experiment_id`.
- `--descending`: reverse the sort order.
- `--format <fmt>`: output format. `csv` (default), `json`, or `markdown`.
  - `csv`: comma-separated, one header row + data rows.
  - `json`: a JSON array of objects, one per experiment, keys matching column headers, in the same row order as csv would produce after sorting. Numeric values as numbers (not strings), empty cells as `null`.
  - `markdown`: a GitHub-flavored Markdown table with `|`-separated columns, a header row, a separator row of `---`, and data rows. Numeric columns right-aligned in the separator (use `---:` for every column after `experiment_id` and parameter columns; parameter and `experiment_id` columns use `---`).
- `--filter <expr>`: filter experiments before output. Multiple `--filter` flags are ANDed. Each expression is one of:
  - `<param_or_metric>=<value>`: exact match (string comparison).
  - `<param_or_metric>!=<value>`: not equal.
  - `<param_or_metric>><value>`: greater than (numeric comparison; error if non-numeric).
  - `<param_or_metric><<value>`: less than (numeric comparison).
  - `<param_or_metric>>=<value>`: greater than or equal.
  - `<param_or_metric><=<value>`: less than or equal.
  - Column names in filter expressions refer to raw value columns (not `_norm` columns). Filtering on `composite_score` and `pareto_optimal` is also supported.

When sorting by a numeric column, values are compared numerically. Ties are broken alphabetically by experiment ID (ascending, regardless of `--descending`). Exit with a non-zero code if the pipeline has not been run, if `--sort-by` references a non-existent column, or if a `--filter` expression references a non-existent column.
