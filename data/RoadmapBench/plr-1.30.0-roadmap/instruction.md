# DataFrame Processing Library Schema and List Enhancements Development Roadmap

## Overview

This library is a high-performance DataFrame processing engine written in Rust with Python bindings. It provides lazy and eager evaluation modes for data transformation, IO, and analysis. Its development is progressively enriching the DataFrame API with schema management utilities, list operations, and IO flexibility.

---

## Goals

Our primary goal for this release is to introduce `match_to_schema` — a powerful new method for matching or evolving a DataFrame's schema into a target schema. This addresses a long-standing need: when combining data from multiple sources (different Parquet files, database exports, API responses), schemas frequently drift. Rather than manually detecting and fixing mismatches, `match_to_schema` provides a declarative way to specify the target schema and how to handle discrepancies (missing columns, extra columns, struct field mismatches, type upcasting). This capability will be available on both `LazyFrame` and `DataFrame`.

In parallel, we plan to enhance the list namespace with a new `filter` method for element-wise filtering within sublists, and add a `nulls_equal` parameter to `list.contains` and `arr.contains` to control null propagation behavior. We will also make the `partition_by` parameter of `.over()` optional, enabling global window operations ordered by a specific column without partitioning.

Additionally, we are introducing two IO-focused improvements: a `ScanCastOptions` class that provides fine-grained control over type casting when scanning Parquet files with schema mismatches, and support for reading and writing custom file-level Parquet metadata. These IO enhancements complement `match_to_schema` by addressing schema flexibility at the file scanning level.

The following capabilities are planned for this release:

- **Target 1: Schema Matching and Evolution** — Declarative schema matching with configurable handling of missing columns, extra columns, struct fields, and type upcasting
- **Target 2: List Namespace Enhancements** — Element-wise list filtering and null-aware containment checks
- **Target 3: Global Window Operations** — Allow `.over()` without `partition_by` for global ordered window functions
- **Target 4: Scan Cast Options** — Configurable type casting policies for Parquet file scanning
- **Target 5: Parquet Custom Metadata** — Read and write custom file-level metadata in Parquet files

---

## Target 1: Schema Matching and Evolution

When combining data from heterogeneous sources, schema mismatches are inevitable — columns may be missing, extra, in different order, or have slightly different types. Currently, users must manually detect and reconcile these differences. We plan to introduce `match_to_schema`, a method that declaratively matches or evolves a frame's schema to a target specification.

A typical usage: given a LazyFrame with columns `["a", "b"]` and a target schema `{"a": Int64, "b": String, "c": Datetime}`, calling `match_to_schema` with `missing_columns="insert"` would produce a frame with columns `["a", "b", "c"]` where `c` is filled with nulls of the target type.

### Requirements

1. **`LazyFrame.match_to_schema`** — a new method importable via `polars.LazyFrame`. Accepts a target `schema` (dict or `Schema` object) as the first positional argument, plus six keyword-only parameters:

   - `missing_columns`: controls behavior when the input is missing columns defined in the target schema.
     - `"raise"` (default): raise `SchemaError`
     - `"insert"`: insert the missing column filled with null values of the target type
     - Can also be a `dict` mapping column names to `"insert"`, `"raise"`, or an `Expr` (expression to fill the column with instead of nulls)
   - `missing_struct_fields`: controls behavior when struct columns are missing fields defined in the target schema.
     - `"raise"` (default): raise `SchemaError`
     - `"insert"`: insert missing struct fields with null values
     - Can also be a `dict` mapping column names to `"insert"` or `"raise"`
   - `extra_columns`: controls behavior when the input has columns not present in the target schema.
     - `"raise"` (default): raise `SchemaError` (error message should include the extra column names in the format `extra columns in \`match_to_schema\`: "col1", "col2"`)
     - `"ignore"`: silently drop extra columns
   - `extra_struct_fields`: controls behavior for extra struct fields.
     - `"raise"` (default): raise `SchemaError`
     - `"ignore"`: silently drop extra struct fields
     - Can also be a `dict` mapping column names to `"ignore"` or `"raise"`
   - `integer_cast`: controls integer type upcasting.
     - `"forbid"` (default): raise `SchemaError` if integer types don't match exactly
     - `"upcast"`: allow lossless casting from narrower to wider integer types (e.g., Int32 → Int64)
   - `float_cast`: controls float type upcasting.
     - `"forbid"` (default): raise `SchemaError` if float types don't match exactly
     - `"upcast"`: allow casting from lower to higher precision floats (e.g., Float32 → Float64)

   The method returns a new `LazyFrame` with the matched schema. Column ordering follows the target schema.

   This method is marked as **unstable**.

2. **`DataFrame.match_to_schema`** — same signature and behavior, available on `DataFrame`. Delegates to the lazy implementation internally.

3. **Behavior rules**:
   - When schema matches exactly, returns the data unchanged (column order adjusted to match target if needed)
   - `missing_columns="insert"` does not satisfy `missing_struct_fields` — if a struct column exists but is missing fields, `missing_struct_fields` must be separately configured
   - `extra_columns="ignore"` does not satisfy `extra_struct_fields` — if a struct column matches the target but has extra fields, `extra_struct_fields` must be separately configured
   - `integer_cast="upcast"` does not permit downcasting (e.g., Int64 → Int32 is still an error)
   - `float_cast="upcast"` does not permit integer-to-float or float-to-integer casting
   - When `missing_columns` is a dict with an `Expr` value, the expression is evaluated to fill the missing column (e.g., `{"c": pl.col.a.cast(pl.String)}`)

---

## Target 2: List Namespace Enhancements

Users frequently need to filter elements within list columns based on a condition, and also need finer control over how null values behave when checking list membership. We plan to add a `filter` method to the list namespace and extend `contains` with null-awareness.

For filtering: given a column of lists like `[[1,2,3,4,5], [1,3,7,8]]`, calling `.list.filter(pl.element() < 5)` would produce `[[1,2,3,4], [1,3]]` — each sublist filtered element-wise.

For null-aware containment: given `[[1, 2, None], [None]]`, checking `.list.contains(None)` should allow the user to choose whether null propagates (returning `None` for lists containing null) or is treated as a matchable value (returning `True`).

### Requirements

1. **`Expr.list.filter(predicate)`** — a new method on `ExprListNameSpace`, importable via `polars.Expr`.
   - `predicate`: a boolean `Expr` evaluated per list element. Use `pl.element()` to refer to the current element.
   - Returns an `Expr` producing list columns with elements filtered by the predicate.
   - Elements not matching the predicate are removed; the sublist dtype is preserved.
   - Works with any element type (integers, strings, etc.) and handles nulls in sublists.
   - When no elements match, returns an empty list (not null).

2. **`Series.list.filter(predicate)`** — same method on the Series list namespace, returning a `Series`.

3. **`nulls_equal` parameter for `Expr.list.contains` and `Expr.arr.contains`**:
   - New keyword-only parameter: `nulls_equal: bool = True`
   - When `nulls_equal=True` (default): null is treated as a distinct, matchable value. Searching for `None` in `[1, 2, None]` returns `True`. For non-null items, standard containment applies: searching for `1` in `[1, 2, None]` returns `True`.
   - When `nulls_equal=False`: null is not treated as matchable, and searching for `None` propagates as null. Searching for `None` in `[1, 2, None]` returns `None`. For non-null items, behavior is the same as `nulls_equal=True`: searching for `1` in `[1, 2, None]` returns `True` (the item is found regardless of nulls in the sublist). The `nulls_equal` parameter only affects searches where the target item is `None`.
   - When the outer list element itself is null (not a list containing null), the result is always `None` regardless of `nulls_equal`.
   - The same parameter is added to `Series.list.contains` and `Series.arr.contains` with identical semantics.

---

## Target 3: Global Window Operations

Window functions via `.over()` currently require a `partition_by` argument. However, users sometimes need a global window ordered by a specific column — for example, computing a running cumulative sum across the entire DataFrame ordered by a timestamp column, without any partitioning. We plan to make the `partition_by` parameter optional.

A typical usage: `pl.col("a").cum_sum().over(order_by="i")` computes a cumulative sum of column `a` ordered by column `i` across all rows, without partitioning.

### Requirements

1. **`Expr.over()` with optional `partition_by`** — the `partition_by` parameter changes from required to optional (default `None`).
   - When `partition_by=None` and `order_by` is specified: the window function operates over the entire DataFrame as a single partition, ordered by the given column(s).
   - When both `partition_by=None` and `order_by=None` (i.e., `.over()` called with no arguments): raise `InvalidOperationError`.
   - All other existing `.over()` behavior remains unchanged.

---

## Target 4: Scan Cast Options

When scanning Parquet datasets composed of files written at different times, schemas may have drifted — integer columns widened, float precision changed, datetime time units shifted, struct fields added or removed. Currently, scanning such datasets fails with a schema mismatch error. We plan to introduce `ScanCastOptions`, a configuration class that specifies which type coercions are allowed during scanning.

### Requirements

1. **`ScanCastOptions` class** — a new class defined in `polars.io.cast_options` and re-exported at the top-level `polars` namespace, accessible as `pl.ScanCastOptions`.
   - Constructor parameters (all keyword-only):
     - `integer_cast`: `"upcast"` | `"forbid"` (default `"forbid"`) — allow lossless widening of integer types
     - `float_cast`: `"forbid"` | `"upcast"` | `"downcast"` | collection of `{"upcast", "downcast"}` (default `"forbid"`) — control float precision changes
     - `datetime_cast`: `"forbid"` | `"nanosecond-downcast"` | `"convert-timezone"` | collection of `{"nanosecond-downcast", "convert-timezone"}` (default `"forbid"`) — control datetime coercions
     - `missing_struct_fields`: `"insert"` | `"raise"` (default `"raise"`) — handle missing struct fields in data
     - `extra_struct_fields`: `"ignore"` | `"raise"` (default `"raise"`) — handle extra struct fields in data
   - This class is marked as **unstable**.

2. **`scan_parquet` integration** — the `scan_parquet` function gains a new keyword parameter:
   - `cast_options: ScanCastOptions | None = None`
   - When `None` (default), existing strict behavior is preserved.
   - When provided, the scanning engine applies the specified casting policies to reconcile schema differences across files.
   - An unstable warning is issued when `cast_options` is not `None`.

3. **Behavior rules**:
   - `integer_cast="upcast"` allows only widening (e.g., Int8 → Int32), not narrowing. Scanning files where the first file has Int32 and second has Int8 should still raise `SchemaError` when only `integer_cast="upcast"` is set.
   - `float_cast` with only `"upcast"` allows Float32 → Float64 but not the reverse.
   - `datetime_cast="nanosecond-downcast"` allows nanosecond precision to be downcast to microsecond or millisecond.
   - `missing_struct_fields="insert"` inserts missing fields with nulls.
   - `extra_struct_fields="ignore"` silently drops extra fields.

---

## Target 5: Parquet Custom Metadata

Parquet files support custom key-value metadata at the file level, useful for storing provenance information, schema versions, or processing flags. We plan to support both writing and reading this metadata through the existing Parquet IO functions.

### Requirements

1. **`metadata` parameter on `DataFrame.write_parquet`** — a new keyword parameter:
   - `metadata: dict[str, str] | Callable | None = None`
   - When a `dict`, the key-value pairs are written as custom file-level Parquet metadata.
   - When a callable, it receives a context object and returns a `dict[str, str]`. The callable is invoked once per output file (relevant when `partition_by` is used).
   - This feature is marked as **experimental**.

2. **`metadata` parameter on `LazyFrame.sink_parquet`** — same parameter and behavior as `write_parquet`.

3. **`read_parquet_metadata(source)` function** — a new function importable from `polars`:
   - Accepts a file path (`str` or `Path`) or file-like object (`IO[bytes]` or `bytes`).
   - Returns a `dict[str, str]` containing all file-level Parquet metadata (including the `ARROW:schema` key set by Arrow).
   - Returns an empty dict if no custom metadata is present.
   - This function is marked as **experimental**.

---

## Completion Criteria

- All new methods and classes importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- `match_to_schema` available on both `LazyFrame` and `DataFrame`
- `list.filter` and `nulls_equal` parameter available on both `Expr` and `Series` namespaces
- `.over()` accepts `None` for `partition_by`
- `ScanCastOptions` properly integrates with `scan_parquet`
- Custom Parquet metadata round-trips correctly through write and read
