# High-Performance DataFrame Library Development Roadmap

## Overview

This library is a high-performance DataFrame framework built on Apache Arrow, providing an expressive API for data manipulation in both eager and lazy evaluation modes. Its development is progressively enriching the expression system and I/O capabilities to enable more flexible, type-safe data workflows.

---

## Goals

Our primary goal for this release is to introduce **lazy data type expressions** — a mechanism that allows expressions to reference column data types dynamically at evaluation time, rather than requiring concrete types at definition time. This `DataTypeExpr` abstraction integrates across the expression API (casting, batch mapping, range generation, value replacement), forming a coherent extension to the type system.

In parallel, we plan to deliver several I/O and API improvements: enhanced Parquet scan parameters for handling schema mismatches, bidirectional search support for sorted data, new Series convenience methods for top-k selection by auxiliary columns, and finer control over Parquet field nullability. These are independent of the main `DataTypeExpr` work and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Lazy DataType Expressions** — Enable expressions to reference column data types dynamically through a new `DataTypeExpr` class
- **Target 2: Parquet Scan Parameter Enhancements** — Add `extra_columns` and `missing_columns` parameters with deprecation of the legacy boolean flag
- **Target 3: Descending Search Support** — Allow `search_sorted` to operate on descendingly-sorted data
- **Target 4: Series Top-K by Auxiliary Column** — Add `top_k_by` and `bottom_k_by` convenience methods to Series
- **Target 5: Parquet Field Nullability Control** — Add a `required` parameter to `ParquetFieldOverwrites`

---

## Target 1: Lazy DataType Expressions

Currently, when an expression needs to specify a data type (e.g., the return type of `map_batches`, the output type of `int_range`), users must provide a concrete `DataType` instance. This is limiting in contexts where the desired type depends on another column's type — for instance, generating a range whose element type matches column "a" without knowing "a"'s type at expression-definition time.

This target introduces a `DataTypeExpr` class that represents a lazily evaluated data type. Combined with a `dtype_of()` factory function, users can write expressions like `pl.int_range(1, 5, dtype=pl.dtype_of("a"))` that resolve the concrete type when the expression is evaluated in a DataFrame context.

A typical usage would be: create a DataFrame with typed columns, then use `dtype_of("column_name")` wherever a `return_dtype` or `dtype` parameter is accepted — the actual type resolution happens at evaluation time based on the schema context.

### Requirements

1. **`DataTypeExpr` class** — importable from the top-level package namespace (i.e., `from polars import DataTypeExpr`), and also available via `polars.DataTypeExpr`.
   - A class representing a lazily instantiated `DataType` that can be used in an `Expr`.
   - Constructor: internal only (created via `dtype_of()` or `DataType.to_dtype_expr()`), not directly instantiated by users.
   - Method `collect_dtype(context) -> DataType`: materializes the lazy type in a specific context.
     - `context` accepts: `SchemaDict` (a `dict`), `Schema`, `DataFrame`, or `LazyFrame`.
     - For `Schema`: uses it directly.
     - For `dict`: wraps in `Schema`.
     - For `DataFrame`: extracts `.schema`.
     - For `LazyFrame`: calls `.collect_schema()`.
     - Raises `TypeError` for unsupported context types with message `"DataTypeExpr.collect_dtype did not expect {context!r}"`.

2. **`dtype_of()` function** — importable from the top-level package namespace (`from polars import dtype_of`), also listed in `__all__`.
   - Signature: `dtype_of(col_or_expr: str | Expr) -> DataTypeExpr`
   - If `col_or_expr` is a `str`, converts it to `col(col_or_expr)` first.
   - Returns a `DataTypeExpr` that lazily resolves to the data type of the given column or expression.
   - Marked as **unstable** (using the `@unstable()` decorator).

3. **`DataType.to_dtype_expr()` method** — added to the `DataType` base class.
   - Signature: `to_dtype_expr(self) -> DataTypeExpr`
   - Returns a `DataTypeExpr` with a static (non-lazy) `DataType`.
   - Also available at the class level via the `DataTypeClass` metaclass, so `pl.Int64.to_dtype_expr()` works.

4. **`parse_into_datatype_expr()` helper** — added to `polars.datatypes._parse`.
   - Signature: `parse_into_datatype_expr(input: Any) -> DataTypeExpr`
   - If `input` is already a `DataTypeExpr`, returns it unchanged.
   - Otherwise, parses `input` into a concrete `DataType` and wraps it as a `DataTypeExpr`.

5. **Expression integration** — the following existing APIs must accept `DataTypeExpr` in addition to their current `PolarsDataType` parameter:
   - `Expr.map_batches(return_dtype=...)` — type annotation updated to `PolarsDataType | DataTypeExpr | None`
   - `Expr.replace_strict(return_dtype=...)` — type annotation updated to `PolarsDataType | DataTypeExpr | None`
   - `Expr.cast(dtype=...)` — type annotation updated to `PolarsDataType | DataTypeExpr | type[Any]`
   - `int_range(dtype=...)` / `int_ranges(dtype=...)` / `arange(dtype=...)` — type annotation updated to `PolarsIntegerType | DataTypeExpr`

6. **Module exports** — `DataTypeExpr` and `dtype_of` must be added to:
   - `polars/__init__.py` (import + `__all__`)
   - `polars/_reexport.py` (re-export)

---

## Target 2: Parquet Scan Parameter Enhancements

When scanning multiple Parquet files with different schemas (e.g., one file has columns `[a, b]` and another has `[a, b, c]`), the current API uses a boolean `allow_missing_columns` parameter to control behavior. This is coarse-grained and lacks control over *extra* columns. Additionally, the boolean interface doesn't clearly communicate the semantics.

This target replaces the boolean flag with two string-literal parameters that separately control missing and extra columns, while deprecating the old parameter.

### Requirements

1. **`missing_columns` parameter** — added to both `scan_parquet()` and `read_parquet()` in `polars.io.parquet.functions`.
   - Type: `Literal["insert", "raise"]`
   - Default: `"raise"`
   - Behavior:
     - `"insert"`: columns defined in the schema but missing from the data are inserted with null values.
     - `"raise"`: raises a `SchemaError` when columns are missing.
   - Passed to the Rust backend in place of the old boolean.

2. **`extra_columns` parameter** — added to `scan_parquet()` (and `read_parquet()` if applicable).
   - Type: `Literal["ignore", "raise"]`
   - Default: `"raise"`
   - Behavior:
     - `"ignore"`: silently ignores columns present in the data but not in the defined schema.
     - `"raise"`: raises a `SchemaError` when extra columns are encountered.
   - Passed to the Rust backend.

3. **Deprecation of `allow_missing_columns`** — the existing boolean parameter must be deprecated.
   - When `allow_missing_columns` is not `None`, issue a deprecation warning with the message:
     `"the parameter 'allow_missing_columns' for '{read|scan}_parquet' is deprecated. Use the parameter 'missing_columns' instead and pass one of ('insert', 'raise')."`
   - Convert the boolean: `True` → `missing_columns="insert"`, `False` → `missing_columns="raise"`.
   - The parameter remains in the function signature as `allow_missing_columns: bool | None = None` for backwards compatibility.

---

## Target 3: Descending Search Support

The `search_sorted` method currently assumes the input data is sorted in ascending order. Users working with descendingly-sorted data must reverse their data first, which is both inconvenient and potentially expensive.

This target adds a `descending` keyword-only parameter to both `Expr.search_sorted()` and `Series.search_sorted()`, allowing direct search in descending-sorted data without preprocessing. For example, given a series `[5, 4, 3, 2]`, calling `series.search_sorted(4, descending=True)` returns the correct insertion index `1`.

### Requirements

1. **`Expr.search_sorted()`** — add a keyword-only parameter `descending: bool = False`.
   - Full signature becomes: `search_sorted(self, element, side="any", *, descending=False) -> Expr`

2. **`Series.search_sorted()`** — add a keyword-only parameter `descending: bool = False`.
   - The parameter is forwarded via the expression-based implementation.

---

## Target 4: Series Top-K by Auxiliary Column

The `Expr` API already provides `top_k_by()` and `bottom_k_by()` for selecting the top/bottom k elements ordered by auxiliary columns. However, the `Series` class lacks these convenience methods, forcing users to convert to a DataFrame first.

This target adds `top_k_by` and `bottom_k_by` methods directly to `Series`, delegating to the expression-based implementation. For example, `series.top_k_by("a", 3)` returns the 3 elements of the series corresponding to the largest values when sorted by column "a".

### Requirements

1. **`Series.top_k_by()`** — new method on `Series`.
   - Signature: `top_k_by(self, by: IntoExpr | Iterable[IntoExpr], k: int = 5, *, reverse: bool | Sequence[bool] = False) -> Series`
   - Returns the `k` largest elements ordered by the `by` column(s).
   - Non-null elements are always preferred over null elements regardless of `reverse`.
   - Output order is not guaranteed; users should call `sort()` if needed.

2. **`Series.bottom_k_by()`** — new method on `Series`.
   - Signature: `bottom_k_by(self, by: IntoExpr | Iterable[IntoExpr], k: int = 5, *, reverse: bool | Sequence[bool] = False) -> Series`
   - Returns the `k` smallest elements ordered by the `by` column(s).
   - Same null-handling and ordering semantics as `top_k_by`.

---

## Target 5: Parquet Field Nullability Control

The `ParquetFieldOverwrites` class (in `polars.io.parquet`) allows users to customize Parquet field metadata (field IDs, Arrow metadata) when writing. Currently, there is no way to control whether a field is marked as required (non-nullable) in the Parquet schema.

This target adds a `required` parameter that controls field nullability. When `required=True`, writing null values to that field raises an error, and the Parquet schema marks the field as non-nullable. This applies recursively to nested types (List, Array, Struct) through the existing `children` mechanism.

### Requirements

1. **`required` parameter** — added to `ParquetFieldOverwrites.__init__()`.
   - Type: `bool | None`
   - Default: `None` (existing behavior, does not override the default nullability)
   - When `True`: the field is marked as required (non-nullable) in the Parquet schema. Attempting to write null values raises `InvalidOperationError` with a message containing `"missing value"`.
   - When `False`: the field is explicitly marked as nullable.
   - When `None`: the field uses the default nullability behavior.
   - The parameter must be keyword-only, consistent with the existing constructor style.
   - Must be serialized as part of the field overwrites dictionary passed to the Rust backend.

2. **Nested type support** — the `required` flag works with nested types:
   - **List/Array**: `required=True` on the outer field makes the list itself non-nullable (no null lists), but inner elements can still be null unless `children=ParquetFieldOverwrites(required=True)` is also set.
   - **Struct**: `required=True` on the struct makes the struct non-nullable, but individual struct fields can still be null unless their own `children` overwrites specify `required=True`.

---

## Completion Criteria

- `DataTypeExpr` and `dtype_of` importable from the top-level namespace and functional in expression contexts
- `scan_parquet` and `read_parquet` accept `missing_columns` and `extra_columns` parameters; `allow_missing_columns` triggers a deprecation warning
- `search_sorted` accepts `descending` parameter on both `Expr` and `Series`
- `Series.top_k_by()` and `Series.bottom_k_by()` methods available and functional
- `ParquetFieldOverwrites` accepts `required` parameter and enforces nullability constraints
- All existing APIs remain backward compatible
