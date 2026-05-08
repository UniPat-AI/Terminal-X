# High-Performance Columnar DataFrame Library Development Roadmap

## Overview

This library is a high-performance DataFrame toolkit built on a columnar memory model with lazy evaluation and automatic query optimization. It provides comprehensive operations for data manipulation, aggregation, and I/O, and exposes both eager (`DataFrame`, `Series`) and lazy (`LazyFrame`) interfaces for flexible data processing.

---

## Goals

Our goal for this release is to expand the library's expression capabilities across several axes. The centerpiece is a new `union()` top-level function that provides unordered concatenation — unlike the existing `concat()`, `union()` explicitly drops row-ordering guarantees, enabling the engine to choose faster execution strategies. This function supports all existing concatenation strategies (vertical, diagonal, horizontal, align) and works uniformly across DataFrames, LazyFrames, Series, and Expressions.

In parallel, we plan to strengthen the Array and List namespaces with expression evaluation and aggregation primitives (`arr.eval`, `arr.agg`, `list.agg`, `list.item`), introduce rolling rank operations (`rolling_rank`, `rolling_rank_by`), add regex-based column renaming (`name.replace`), single-value extraction from expressions (`Expr.item`), and a `separator` parameter for struct unnesting. These are independent improvements that can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Unordered Concatenation** — A new top-level function that concatenates DataFrames, LazyFrames, Series, or Expressions without guaranteeing row order
- **Target 2: Array Expression Evaluation** — Enable running arbitrary expressions against fixed-width Array column elements, with both list-returning and scalar-returning variants
- **Target 3: Rolling Rank Operations** — Add windowed ranking with both integer-window and temporal-window variants
- **Target 4: Expression and List Value Extraction** — Extract single scalar values from expressions and list elements, plus a general list aggregation method
- **Target 5: Column Name Pattern Replacement** — Regex-based column renaming via the name expression namespace
- **Target 6: Struct Unnesting with Separator** — Add a separator parameter to prefix unnested struct field names

---

## Target 1: Unordered Concatenation

Users frequently concatenate DataFrames where the resulting row order is irrelevant — for example, when merging partitioned data or combining results from parallel computations. The existing `concat()` function preserves input order, which prevents certain engine optimizations. A new `union()` function provides the same concatenation capabilities but explicitly drops row-ordering guarantees, giving the engine freedom to choose faster strategies.

The function should support all existing concatenation strategies and work uniformly across all major types (DataFrame, LazyFrame, Series, Expr). When only a single element is passed, it should be returned directly (same object identity) without copying.

A typical usage looks like:

```python
import library as pl

df1 = pl.DataFrame({"a": [1, 2], "b": [3, 4]})
df2 = pl.DataFrame({"a": [5, 6], "b": [7, 8]})
result = pl.union([df1, df2])  # 4 rows, order not guaranteed
```

### Requirements

1. **`union()` function** — importable from the top-level namespace (e.g., `pl.union(...)`). Signature:
   - `items`: an `Iterable` of homogeneous types (all DataFrames, all LazyFrames, all Series, or all Exprs)
   - `how` (keyword-only, default `"vertical"`): concatenation strategy. Valid values:
     - `"vertical"` — stack rows, all frames must share the same schema
     - `"vertical_relaxed"` — stack rows, columns with mismatched types are cast to a common supertype
     - `"diagonal"` — stack rows, missing columns filled with `null`
     - `"diagonal_relaxed"` — diagonal with type relaxation
     - `"horizontal"` — place frames side by side, shorter frames padded with `null`
     - `"align"` (alias for `"align_full"`) — full outer join on common columns
     - `"align_full"`, `"align_inner"`, `"align_left"`, `"align_right"` — join variants on common columns

2. **Single-element optimization**: if the iterable contains exactly one element, return it directly without any processing (preserving object identity).

3. **Type-specific behavior**:
   - `Series` only supports the `"vertical"` strategy; passing any other `how` value must raise `ValueError` with message containing `"Series only supports 'vertical' concat strategy"`.
   - `LazyFrame` inputs produce a `LazyFrame` result.
   - `Expr` inputs (used inside aggregation contexts like `group_by(...).agg(...)`) concatenate expression results.

4. **Align strategies**: the `"align"` family requires at least one common column across all inputs. If no common columns exist, raise `InvalidOperationError` with message containing `"requires at least one common column"`.

5. **Row ordering**: the result does NOT guarantee any specific row ordering. Tests will use order-independent comparison.

6. **Empty DataFrames**: when unioning with empty DataFrames (schema only, no rows), the non-empty data should be preserved.

---

## Target 2: Array Expression Evaluation

The Array dtype represents fixed-width sequences (e.g., `Array(Int64, 3)` — every row has exactly 3 elements). Currently, operations on Array columns are limited to a fixed set of aggregations (sum, mean, etc.). Users need the ability to run arbitrary expressions against Array elements — for example, ranking elements within each row, filtering, or applying custom transformations.

Two new methods are needed: `arr.eval()` for length-preserving (or variable-length with `as_list`) transformations, and `arr.agg()` for aggregations that reduce each array to a scalar.

A typical usage:

```python
df = pl.DataFrame({"vals": [[1, 4], [8, 5], [3, 2]]}, schema={"vals": pl.Array(pl.Int64, 2)})
ranked = df.select(pl.col("vals").arr.eval(pl.element().rank()))
# Each row contains ranks: [[1.0, 2.0], [2.0, 1.0], [2.0, 1.0]]

summed = df.select(pl.col("vals").arr.agg(pl.element().sum()))
# Each row reduced to scalar: [5, 13, 5]
```

### Requirements

1. **`ExprArrayNameSpace.eval(expr, *, as_list=False)`** — run an expression against each row's array elements.
   - `expr` (`Expr`): the expression to evaluate. Use `pl.element()` to reference elements within the array.
   - `as_list` (`bool`, keyword-only, default `False`):
     - When `False`: output preserves the `Array` dtype (e.g., `Array(Float64, 2)`). If the expression is not length-preserving, raise `InvalidOperationError` with a message mentioning `"as_list"`.
     - When `True`: output is `List` dtype, allowing variable-length results (e.g., `pl.element().unique()` may reduce array size).
   - `null` input rows produce `null` output rows.
   - Available on both `Expr` (via `pl.col("x").arr.eval(...)`) and `Series` (via `series.arr.eval(...)`).

2. **`ExprArrayNameSpace.agg(expr)`** — run an aggregation expression, automatically reducing each array to a scalar.
   - `expr` (`Expr`): an aggregation expression using `pl.element()`.
   - Scalar-producing expressions (e.g., `pl.element().sum()`, `pl.element().mean()`, `pl.element().n_unique()`) return a flat column.
   - Non-scalar expressions (e.g., `pl.element().rank()`, `pl.element() + 1`) implode the result into a list.
   - `null` input rows produce `null` output.
   - Empty arrays (width 0) return the aggregation's identity value (e.g., `0` for sum).

---

## Target 3: Rolling Rank Operations

Rolling window computations (rolling mean, sum, std, etc.) are well-established, but rolling rank — assigning ranks within a sliding window — is missing. This is useful for computing relative positions over time, such as percentile ranks within a moving window. Two variants are needed: one using an integer window size (row-based), and one using a temporal duration (time-based, relative to a datetime/date column).

A typical usage:

```python
s = pl.Series("a", [1, 4, 4, 1, 9])
result = s.to_frame().select(pl.col("a").rolling_rank(3, method="average"))
# [null, null, 2.5, 1.0, 3.0]
```

### Requirements

1. **`Expr.rolling_rank(window_size, method="average", *, seed=None, min_samples=None, center=False)`** — rolling rank with integer window.
   - `window_size` (`int`): number of rows in the window.
   - `method` (`str`, default `"average"`): rank method. One of `"average"`, `"min"`, `"max"`, `"dense"`, `"random"`.
   - `seed` (`int | None`, default `None`): random seed, only used when `method="random"`.
   - `min_samples` (`int | None`, default `None`): minimum non-null values required to produce a result. When `None`, equals `window_size`.
   - `center` (`bool`, keyword-only, default `False`): if `True`, place the window label at the center of the window.
   - Returns `Float64` when `method="average"`, otherwise returns the library's index type (an unsigned integer type).
   - Rows where the window has fewer than `min_samples` non-null values produce `null`.
   - Decorated as unstable (may emit a stability warning).

2. **`Expr.rolling_rank_by(by, window_size, method="average", *, seed=None, min_samples=1, closed="right")`** — rolling rank with temporal or integer-based window keyed by another column.
   - `by` (`IntoExpr`): the column to base the window on. Must be of type `Datetime`, `Date`, `UInt64`, `UInt32`, `Int64`, or `Int32`.
   - `window_size` (`timedelta | str`): window length as a duration string (e.g., `"3d"`, `"2i"`) or `timedelta`.
   - `method` (`str`, default `"average"`): same as `rolling_rank`.
   - `seed` (`int | None`, default `None`): same as above.
   - `min_samples` (`int`, default `1`): minimum non-null values. Note: default is `1`, not `None`.
   - `closed` (`str`, keyword-only, default `"right"`): window boundary inclusion. One of `"left"`, `"right"`, `"both"`, `"none"`.
   - Return type same as `rolling_rank`.
   - Available on both `Expr` and `Series` (via dispatch).

---

## Target 4: Expression and List Value Extraction

When working with single-value results (e.g., after filtering to a unique row, or with single-element lists), users need a way to extract the scalar value at the expression level rather than collecting to Python. Three methods address this need: `Expr.item()` for general expressions, `list.item()` for list columns, and `list.agg()` for running aggregation expressions against list elements.

### Requirements

1. **`Expr.item()`** — extract a single value from an expression. Takes no arguments.
   - If the expression produces exactly one value, returns that value as a scalar column.
   - If the expression produces zero or more than one value, raises `ComputeError` with message `"aggregation 'item' expected a single value, got N values"` (where N is the actual count).
   - Decorated as unstable.

2. **`ExprListNameSpace.item()`** — extract the single value from each sublist. Takes no arguments.
   - Each sublist must contain exactly one element; otherwise raises `ComputeError` with the same message format as `Expr.item()`.
   - Returns a flat column with the same inner dtype (e.g., `List(Int64)` with single-element lists → `Int64`).
   - Decorated as unstable.

3. **`ExprListNameSpace.agg(expr)`** — run an aggregation expression against each list's elements, producing a scalar result per list.
   - `expr` (`Expr`): expression using `pl.element()` to reference list elements.
   - Scalar-producing expressions (e.g., `pl.element().sum()`) return a flat column with the aggregated dtype.
   - Available on both `Expr` and `Series`.

---

## Target 5: Column Name Pattern Replacement

Users frequently need to rename columns by pattern — replacing prefixes, suffixes, or arbitrary substrings. The existing `name.prefix()`, `name.suffix()`, and `name.map()` methods handle simple cases, but regex-based replacement is needed for more complex transformations (e.g., extracting and rearranging name components). A new `name.replace()` method provides this capability.

### Requirements

1. **`ExprNameNameSpace.replace(pattern, value, *, literal=False)`** — rename columns by regex replacement.
   - `pattern` (`str`): a regex pattern (Rust `regex` crate syntax, not Python `re`).
   - `value` (`str`): replacement string. Supports capture group references: `$1`, `${1}`, and named groups `${name}`.
   - `literal` (`bool`, keyword-only, default `False`): if `True`, treat `pattern` as a literal string (no regex interpretation).
   - All occurrences of the pattern in the column name are replaced (not just the first).
   - If `literal=False` and the pattern is invalid regex, raise `ComputeError`.
   - The `$` character in `value` is special (capture group reference); use `$$` to insert a literal `$`.

---

## Target 6: Struct Unnesting with Separator

When unnesting struct columns, the resulting field columns use the struct field names directly. This can cause name collisions when unnesting multiple struct columns that share field names. A new `separator` parameter prefixes each field column with the struct column name and a separator string, ensuring unique output names.

### Requirements

1. **`DataFrame.unnest(..., separator=None)` and `LazyFrame.unnest(..., separator=None)`** — add a `separator` keyword-only parameter (type `str | None`, default `None`).
   - When `separator` is `None` (default): behavior is unchanged — fields are extracted with their original names.
   - When `separator` is a string: output columns are named `"{struct_column_name}{separator}{field_name}"`.
     - For example, unnesting column `"t"` with fields `a`, `b` using `separator="::"` produces columns `"t::a"`, `"t::b"`.
   - Works with multiple struct columns in a single call.
   - The parameter must be keyword-only.

---

## Completion Criteria

- All new functions and methods importable from their documented namespaces
- Existing APIs remain unchanged (backward compatibility)
- `union()` accessible as a top-level function (e.g., `pl.union(...)`)
- Array and List namespace methods accessible via `.arr.eval()`, `.arr.agg()`, `.list.agg()`, `.list.item()` on both Expr and Series
- Rolling rank methods accessible as `.rolling_rank()` and `.rolling_rank_by()` on Expr
- Name namespace method accessible as `.name.replace()` on Expr
- `unnest()` accepts optional `separator` keyword on both DataFrame and LazyFrame
