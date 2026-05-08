# High-Performance DataFrame Engine Python API Development Roadmap

## Overview

This library is a high-performance DataFrame engine built in Rust with Python bindings. Its Python layer provides ergonomic APIs for data manipulation, I/O, and visualization, serving as the primary interface for data scientists and engineers working with structured data at scale.

---

## Goals

Our plan for this release centres on extending the cloud I/O story with a pluggable credential provider framework. Users working with cloud-hosted data (S3, GCS) currently rely on environment variables or manual configuration — we plan to introduce a formal credential provider abstraction that integrates natively with scan operations, allowing seamless authentication through standard cloud SDKs.

In parallel, we are modernizing the plotting integration by simplifying how tooltips are generated. The current approach constructs per-field tooltip encodings from the chart's encoding channels, which interacts poorly with complex Altair schema wrappers. We plan to replace this with Altair's native `tooltip=True` mark property, producing cleaner chart specifications and eliminating a class of edge-case bugs.

Additionally, several smaller but important API improvements are ready to land: new convenience methods on Series for accessing first/last elements and approximate cardinality, a new `Expr.struct.unnest()` alias, and support for unnesting multiple struct columns in a single lazy operation.

The following capabilities are planned for this release:

- **Target 1: Cloud Credential Provider Module** — Introduce a pluggable credential provider framework for cloud I/O operations
- **Target 2: Series API Extensions** — Add scalar-returning convenience methods for first/last access and approximate cardinality
- **Target 3: Struct and LazyFrame Unnest Enhancements** — Add expression-level struct unnest and fix multi-column lazy unnest
- **Target 4: Plotting Tooltip Refactoring** — Replace per-field tooltip encoding with native Altair mark tooltips

---

## Target 1: Cloud Credential Provider Module

Users working with cloud-hosted Parquet files (on S3 or GCS) currently need to configure credentials through environment variables or storage options dictionaries. This target introduces a formal credential provider abstraction: an abstract base class that concrete providers (AWS, GCP) implement, along with an auto-selection mechanism that picks the right provider based on the file path scheme. This makes cloud authentication declarative and extensible.

After implementation, users will be able to pass `credential_provider="auto"` to `scan_parquet` for automatic provider selection, or supply a custom callable that returns credentials on demand.

### Requirements

1. **`CredentialProviderFunctionReturn` type alias**: Define a type alias `CredentialProviderFunctionReturn` as `tuple[dict[str, Optional[str]], Optional[int]]` — a 2-tuple of (credentials dict, optional expiry timestamp). This should be importable from `polars.io.cloud.credential_provider` and re-exported from `polars.io.cloud`.

2. **`CredentialProvider` abstract base class**: Create an abstract base class `CredentialProvider` that inherits from `abc.ABC`. It must define a single abstract method `__call__(self) -> CredentialProviderFunctionReturn` which concrete providers implement to fetch credentials. Importable from `polars.io.cloud` and re-exported at the top level (`polars.CredentialProvider`).

3. **`CredentialProviderFunction` type alias**: Define `CredentialProviderFunction` as `Union[Callable[[], CredentialProviderFunctionReturn], CredentialProvider]`. This represents anything that can provide credentials — either a bare callable or a provider instance. Importable from `polars.io.cloud` and re-exported at the top level.

4. **`CredentialProviderAWS` class**: A concrete credential provider for AWS that inherits from `CredentialProvider`.
   - Constructor `__init__(self, *, profile_name: str | None = None)` accepts an optional AWS profile name.
   - On instantiation, it must emit an unstable warning and check that `boto3` is importable (raise `ImportError` with message `"boto3 must be installed to use \`CredentialProviderAWS\`"` if missing).
   - `__call__` returns a credentials dict with keys `"aws_access_key_id"`, `"aws_secret_access_key"`, `"aws_session_token"` plus `None` as the expiry.
   - Importable from `polars.io.cloud` and re-exported at top level (`polars.CredentialProviderAWS`).

5. **`CredentialProviderGCP` class**: A concrete credential provider for GCP that inherits from `CredentialProvider`.
   - Constructor `__init__(self)` takes no parameters. On instantiation, it checks that `google.auth` is importable (raise `ImportError` if missing).
   - Importable from `polars.io.cloud` and re-exported at top level (`polars.CredentialProviderGCP`).

6. **`polars.io.cloud` package**: Create a new package `polars/io/cloud/` with `__init__.py` that exports all five names: `CredentialProvider`, `CredentialProviderAWS`, `CredentialProviderGCP`, `CredentialProviderFunction`, `CredentialProviderFunctionReturn`.

7. **Top-level exports**: Add all five credential provider names to `polars/__init__.py` so they are importable directly as `pl.CredentialProvider`, `pl.CredentialProviderAWS`, etc.

8. **`credential_provider` parameter for `scan_parquet`**: Add a new parameter `credential_provider: CredentialProviderFunction | Literal["auto"] | None = None` to the `scan_parquet` function.
   - When `"auto"` is passed and no `storage_options` are provided, auto-detect the cloud type from the source path scheme (`s3://` → AWS, `gs://`/`gcs://` → GCP) and instantiate the corresponding provider.
   - When `"auto"` is passed but `storage_options` is also provided, disable auto-selection (set to `None`).
   - When `None` is passed, no credential provider is used.

9. **Cloud type inference utility**: Create `polars/io/cloud/_utils.py` with a helper function `_infer_cloud_type(source)` that examines the source path(s) and returns the cloud type based on the URI scheme: `"aws"` for `s3://`/`s3a://`, `"gcp"` for `gs://`/`gcs://`, `"file"` for `file://`, `"azure"` for `az://`/`adl://`/`abfs://`, `"http"` for `http://`/`https://`, or `None` for local paths or unrecognized schemes.

---

## Target 2: Series API Extensions

The Series class currently lacks direct scalar-returning methods for accessing the first and last elements, and for getting an approximate unique count. Users must use expression-based workarounds (`s.head(1).item()`, `s.to_frame().select(pl.col(s.name).approx_n_unique()).item()`). This target adds these as first-class Series methods that return Python scalars directly, consistent with other aggregation methods.

Additionally, the bitwise aggregation methods (`bitwise_and`, `bitwise_or`, `bitwise_xor`) currently return Series objects through the expression dispatch mechanism. They should return Python scalars directly, matching the semantics of other scalar aggregation methods like `sum()` and `mean()`.

### Requirements

1. **`Series.first()`**: Return the first element of the Series as a Python scalar, or `None` if the Series is empty. If the first element is a null value, return `None` (the null is returned as-is, not skipped). Return type is `PythonLiteral | None`.

2. **`Series.last()`**: Return the last element of the Series as a Python scalar, or `None` if the Series is empty. If the last element is a null value, return `None` (the null is returned as-is, not skipped). Return type is `PythonLiteral | None`.

3. **`Series.approx_n_unique()`**: Return the approximate number of unique values as a Python scalar. Return type is `PythonLiteral | None`.

4. **`Series.bitwise_and()`**: Change the return type from `Self` (Series) to `PythonLiteral | None`. The method should return the bitwise AND aggregation as a Python scalar directly, consistent with other scalar aggregation methods like `sum()` and `mean()`. When all values are null, returns `None`.

5. **`Series.bitwise_or()`**: Same change as `bitwise_and` — return `PythonLiteral | None` as a Python scalar.

6. **`Series.bitwise_xor()`**: Same change as `bitwise_and` — return `PythonLiteral | None` as a Python scalar.

---

## Target 3: Struct and LazyFrame Unnest Enhancements

Expanding struct columns into their individual fields is a common operation, but currently requires the verbose `Expr.struct.field("*")` syntax. This target adds `Expr.struct.unnest()` as a more discoverable alias. Additionally, `LazyFrame.unnest()` currently only accepts a single argument for column selection — passing multiple column names as separate arguments silently ignores all but the first. This target fixes it to accept variadic positional arguments.

### Requirements

1. **`Expr.struct.unnest()`**: Add a new method `unnest()` to the `ExprStructNameSpace` class that is equivalent to `self.field("*")`. It should return an `Expr` that expands the struct into its individual fields. For example:
   ```python
   df.select(pl.col("struct_col").struct.unnest())
   ```
   expands `struct_col` into separate columns for each field.

2. **`LazyFrame.unnest(*columns)`**: Fix the `unnest` method on `LazyFrame` to accept multiple positional column arguments. Currently, passing multiple column names as separate arguments (e.g., `lf.unnest("a", "b")`) silently ignores all but the first. After the fix, `lf.unnest("a", "b")` should unnest both struct columns `a` and `b` in one call.

---

## Target 4: Plotting Tooltip Refactoring

The current plotting integration constructs tooltip encodings by extracting field names from the chart's encoding channels and adding them as a tooltip encoding list. This approach breaks when users pass complex Altair schema objects (e.g., `alt.X("a", axis=alt.Axis(labelAngle=-90))`), because extracting a shorthand string from such objects is fragile and version-dependent.

This target replaces the entire tooltip-construction mechanism with Altair's built-in `tooltip=True` mark property, which instructs the Vega-Lite renderer to show all encoded fields in the tooltip automatically. This is simpler, more robust, and produces cleaner chart specifications.

### Requirements

1. **Replace tooltip mechanism in DataFrame plotting**: Refactor all chart-producing methods in `DataFramePlot` (including `bar()`, `line()`, `point()`, and the catch-all `__getattr__`) to use `tooltip=True` as a mark-level property instead of constructing tooltip encodings from the chart's encoding channels. Remove any helper functions that are no longer needed after this change.

2. **Replace tooltip mechanism in Series plotting**: Apply the same refactoring to all chart-producing methods in `SeriesPlot` (including `hist()`, `kde()`, `line()`, and the catch-all `__getattr__`). Remove any helper imports that become unused.

3. **Resulting chart structure**: After refactoring, all charts produced by `DataFrame.plot.*` and `Series.plot.*` should have `result.to_dict()["mark"]["tooltip"]` equal to `True`, rather than having tooltip entries in `result.to_dict()["encoding"]["tooltip"]`. When the user explicitly passes a `tooltip` kwarg to `encode()`, that user-specified tooltip should still appear in the encoding as before.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- Cloud credential provider classes have correct inheritance hierarchy (ABC → concrete)
- Series convenience methods return Python scalars, not Series objects
- Plotting charts use mark-level tooltip instead of encoding-level tooltip
