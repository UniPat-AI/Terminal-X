# High-Performance DataFrame Library Enhancement Roadmap

## Overview

This library is an in-memory columnar DataFrame engine optimized for speed and memory efficiency. Built on a Rust core with Python bindings, it provides expressive APIs for data manipulation, I/O, and analysis. The current development cycle focuses on expanding the type system, enriching namespace operations, and improving I/O flexibility.

---

## Goals

Our primary goal for this release is to extend the type system with a 128-bit signed integer type, enabling representation of values that exceed the 64-bit range. This is a foundational enhancement that integrates across construction, serialization, type groups, and binary reinterpretation.

In parallel, we plan to introduce several new namespace operations: a `dt.replace` method for fine-grained datetime/date component substitution, a `bin.reinterpret` method for interpreting raw binary buffers as typed numerical data, and `cat.len_chars` / `cat.len_bytes` methods for measuring string lengths of categorical values directly without casting. These are independent of each other and can be implemented in any order.

Additionally, we are enhancing the I/O layer with a `skip_lines` parameter for CSV reading, extending spreadsheet readers to support multiple workbooks and a `drop_empty_cols` control, enabling arithmetic subtraction between Time-typed columns, and adding a convenience `Schema.to_frame()` method.

The following capabilities are planned for this release:

- **Target 1: 128-Bit Signed Integer Type** — Extends the integer type hierarchy with a wider signed integer for large-value domains
- **Target 2: Datetime Component Replacement** — Allows selective replacement of individual datetime/date components (year, month, day, etc.)
- **Target 3: Binary Buffer Reinterpretation** — Interprets raw binary data as typed numerical columns with configurable endianness
- **Target 4: Categorical String Length Operations** — Computes byte-length and character-length of categorical values without casting to string
- **Target 5: CSV Line Skipping** — Adds a raw line-based skip mechanism for CSV files with non-CSV header content
- **Target 6: Time Subtraction and Schema Utilities** — Enables subtraction between Time-typed columns and provides a convenience method for creating empty frames from schemas
- **Target 7: Spreadsheet Multi-Source and Column Control** — Supports reading from multiple workbook files and controlling empty column retention

---

## Target 1: 128-Bit Signed Integer Type

Currently the library's signed integer types go up to 64-bit (`Int64`), which cannot represent values exceeding approximately ±9.2×10¹⁸. Some domains (financial identifiers, large counters, certain hash representations) need wider integers. This target introduces `Int128`, a 128-bit signed integer type that slots into the existing type hierarchy.

A user should be able to write `pl.Series([1, 2, 3], dtype=pl.Int128)` and have it work like any other integer type — participating in type groups, selectors, casting, and arithmetic.

### Requirements

1. **`Int128` data type class**: Define a new class `Int128` that extends `SignedIntegerType`, importable from `polars` and from `polars.datatypes`. Mark it as unstable (this is a work-in-progress feature).

2. **Type group membership**: `Int128` must be included in:
   - `SIGNED_INTEGER_DTYPES` (the frozenset of signed integer types in `polars.datatypes.group`)
   - `INTEGER_DTYPES` and `NUMERIC_DTYPES` (by virtue of being in signed integers)
   - The type must be recognized by `is_signed_integer()` and `is_integer()` methods

3. **Top-level export**: `pl.Int128` must be accessible directly as a top-level attribute of the `polars` module, listed in `__all__`.

4. **Series construction**: `pl.Series([value], dtype=pl.Int128)` must create a series with dtype `Int128`. Values that overflow 64-bit but fit in 128-bit signed range should be representable.

---

## Target 2: Datetime Component Replacement

When working with datetime data, users frequently need to replace individual components — for example, normalizing all dates to the first of the month, or shifting all times to a specific hour. Currently this requires extracting components, manipulating them, and reconstructing the datetime. The `dt.replace` method provides a direct, declarative approach.

Given a Series of dates `[2024-04-01, 2025-03-16]` and calling `.dt.replace(day=15)`, the result should be `[2024-04-15, 2025-03-15]`. Each component (year, month, day, hour, minute, second, microsecond) can be replaced independently, either with a literal integer or with a column expression.

### Requirements

1. **`Expr.dt.replace()`** method on the datetime expression namespace, with keyword-only parameters:
   - `year`, `month`, `day`, `hour`, `minute`, `second`, `microsecond`: each accepts `int | IntoExpr | None`, default `None`
   - `ambiguous`: accepts `Ambiguous | Expr`, default `"raise"`. Controls handling of ambiguous datetimes in time-zone-aware series. Valid values: `"raise"`, `"earliest"`, `"latest"`, `"null"`.
   - When a parameter is `None`, that component is left unchanged
   - When a parameter is an `int`, all rows get that literal value for that component
   - When a parameter is a column name (string) or expression, each row's component comes from the corresponding row of that column
   - Returns an `Expr` of the same dtype (Date or Datetime)

2. **`Series.dt.replace()`** method on the Series datetime namespace, with the same keyword-only parameters but accepting `int | Series | None` instead of `int | IntoExpr | None` for component parameters and `Ambiguous | Series` for `ambiguous`. Returns a `Series`.

3. **Null propagation**: If the input datetime is null, the output is null regardless of replacement values. If a replacement column value is null for a row, that component retains its original value.

4. **Date support**: When applied to a `Date`-typed column, only `year`, `month`, `day` are meaningful. The result dtype remains `Date`.

5. **Time unit and timezone preservation**: The result preserves the original time unit (`ms`, `us`, `ns`) and time zone of a Datetime column.

6. **Calling with no arguments**: `dt.replace()` with no component arguments returns the original values unchanged (identity operation).

---

## Target 3: Binary Buffer Reinterpretation

Binary data columns sometimes contain raw byte representations of numerical values (e.g., from network protocols, file formats, or hardware sensors). Currently, interpreting these bytes as numbers requires manual Python-level conversion. The `bin.reinterpret` method enables direct, vectorized interpretation of binary buffers into typed numerical columns.

For example, given a binary column containing 4-byte little-endian values, calling `.bin.reinterpret(dtype=pl.Int32, endianness="little")` should produce an `Int32` column with the correctly decoded integers.

### Requirements

1. **`Expr.bin.reinterpret()`** method on the binary expression namespace:
   - `dtype` (keyword-only): a `PolarsDataType` specifying the target numerical type. Must be a numeric type (integer or float). Passing a non-numeric type (e.g., `String`) raises `InvalidOperationError`.
   - `endianness` (keyword-only): `"little"` or `"big"`, default `"little"`.
   - Returns an `Expr` of the specified `dtype`.

2. **`Series.bin.reinterpret()`** method on the Series binary namespace, same parameters, returns a `Series`.

3. **Size handling**:
   - If a binary value has **fewer bytes** than needed for the target dtype, the result for that row is `null`.
   - If a binary value has **more bytes** than needed for the target dtype, the result for that row is `null`. Only exact-size buffers produce valid numeric output.

4. **Supported target dtypes**: All integer types (`Int8`, `UInt8`, `Int16`, `UInt16`, `Int32`, `UInt32`, `Int64`, `UInt64`, `Int128`) and float types (`Float32`, `Float64`).

---

## Target 4: Categorical String Length Operations

Categorical columns store string values as integer codes referencing a lookup table. Currently, to measure the string length of categorical values, users must first cast to `String` type, then call `str.len_bytes()` or `str.len_chars()`. This is wasteful because it materializes the full string representation. The `cat.len_bytes` and `cat.len_chars` methods operate directly on the categorical representation.

For example, given a categorical Series `["Café", "345", "東京", None]`, calling `.cat.len_bytes()` should return `[5, 3, 6, null]` (UTF-8 byte lengths), and `.cat.len_chars()` should return `[4, 3, 2, null]` (Unicode scalar value counts).

### Requirements

1. **`Expr.cat.len_bytes()`**: Returns an `Expr` of dtype `UInt32` representing the byte-length of each categorical value's string representation. Null values map to null.

2. **`Expr.cat.len_chars()`**: Returns an `Expr` of dtype `UInt32` representing the character count (Unicode scalar values) of each categorical value's string representation. Null values map to null.

3. **`Series.cat.len_bytes()`** and **`Series.cat.len_chars()`**: Series-level counterparts returning `Series` of dtype `UInt32`.

4. **Correctness with global string cache**: Both methods must produce correct results regardless of whether the global string cache (`StringCache`) is active. When the global cache is active, the physical indices may not start at 0 (because other series may have pre-filled the cache), but the character/byte lengths must still correspond to the correct string values.

5. **Works in all execution contexts**: The methods must work in DataFrame expressions, LazyFrame expressions, and GroupBy aggregation contexts.

---

## Target 5: CSV Line Skipping

CSV files sometimes have non-CSV header lines at the top (metadata, comments with unbalanced quotes, etc.) that the CSV parser cannot handle with `skip_rows` because `skip_rows` respects CSV escaping rules. The `skip_lines` parameter skips by raw newline characters only, without interpreting CSV structure.

For example, a file might have three lines of human-readable header text (possibly containing quotes) before the actual CSV data starts. Using `skip_lines=3` skips those three raw lines by newline character, then the CSV parser begins parsing from the fourth line.

### Requirements

1. **`skip_lines` parameter** on `read_csv()` and `scan_csv()`:
   - Type: `int`, default `0`
   - Skips the specified number of lines by counting newline characters only — CSV escaping and quoting are **not** respected during this skip
   - After skipping, the CSV parser begins normally (the next line is treated as header if `has_header=True`)
   - Contrast with `skip_rows`: `skip_rows` respects CSV escaping/comments when skipping; `skip_lines` does not

2. **Both eager and lazy paths**: The parameter must work in both `pl.read_csv()` (eager) and `pl.scan_csv()` (lazy), producing equivalent results.

---

## Target 6: Time Subtraction and Schema Utilities

This target bundles two independent small improvements.

**Time column subtraction**: Currently, subtracting two columns of `Time` dtype is not supported and raises an error. We plan to enable `time_col_a - time_col_b`, returning a `Duration` column. For example, if `foo_time` is `00:00:00.000009` (9 microseconds) and `bar_time` is `00:00:00.000001`, the result of `foo_time - bar_time` is a duration of 8 microseconds.

**Schema.to_frame()**: The `Schema` class currently has no convenient way to create an empty DataFrame or LazyFrame with its column definitions. We plan to add a `to_frame()` method that returns an empty DataFrame (or LazyFrame) matching the schema.

### Requirements

1. **Time subtraction**: Subtracting two `Time`-typed columns produces a `Duration` column. The operation must be symmetric: `a - b` and `b - a` should produce negated results.

2. **`Schema.to_frame()`** method:
   - `eager` parameter (keyword-only): `bool`, default `True`
   - When `eager=True`, returns an empty `DataFrame` with the schema's columns and dtypes
   - When `eager=False`, returns an empty `LazyFrame` with the schema's columns and dtypes
   - An empty schema produces a frame with zero columns

---

## Target 7: Spreadsheet Multi-Source and Column Control

When working with spreadsheet data split across multiple workbook files, users currently must read each file individually and concatenate. Additionally, the spreadsheet readers always drop empty unnamed columns, with no way to preserve them for inspection. This target introduces both capabilities.

For example, passing a list of paths `[path1, path2, path3]` to `read_excel` should read the specified sheet from each file and vertically concatenate the results. And passing `drop_empty_cols=False` should preserve empty unnamed columns in the output.

### Requirements

1. **Multi-source support for `read_excel()`**: The `source` parameter now accepts a list of paths/file-like objects in addition to a single source. When a list is provided:
   - Each source is read independently using the same parameters
   - Results are concatenated vertically using `"vertical_relaxed"` concatenation
   - Multiple sheets from multiple workbooks simultaneously is not allowed: if multiple sources are given, `sheet_id` and `sheet_name` must select a single sheet (not a list of sheets or `sheet_id=0`)
   - When a list is given and multiple sheets are requested, raise `ValueError` with message `"cannot return multiple sheets from multiple workbooks"`

2. **`drop_empty_cols` parameter** on `read_excel()`:
   - Type: `bool`, default `True`
   - When `True` (default), empty unnamed columns (columns with empty string or `_duplicated_N` / `__UNNAMED__N` pattern names that contain only nulls or zeros) are dropped — this preserves the existing behavior
   - When `False`, these empty columns are retained in the output
   - The parameter must be passed through to all engine backends (calamine, openpyxl, xlsx2csv)

---

## Completion Criteria

- All new types, methods, and parameters are accessible from their documented namespaces
- Existing APIs remain unchanged (backward compatibility)
- New namespace methods work in DataFrame expressions, LazyFrame expressions, and Series contexts
- The `Int128` type participates correctly in type groups and selectors
- CSV `skip_lines` works in both eager and lazy reading paths
- Spreadsheet readers accept both single and multi-source inputs
