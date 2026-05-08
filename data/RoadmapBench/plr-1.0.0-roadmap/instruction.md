# DataFrame Engine API Modernization Development Roadmap

## Overview

This library is a high-performance DataFrame engine for data manipulation and analysis, built on a columnar memory model with lazy evaluation support. Its development is progressively modernizing the public API surface — introducing first-class schema objects, splitting ambiguous methods into clear variants, and aligning naming conventions with industry-standard terminology.

---

## Goals

Our primary goal for this release is to establish a stable, well-organized public API that clearly separates concerns and eliminates ambiguity. The centerpiece is a new `Schema` class — a first-class ordered mapping of column names to data types that replaces ad-hoc dictionary usage throughout the API. Once `Schema` exists, a new `collect_schema()` method on lazy frames can return it directly, providing a proper programmatic interface for schema inspection.

In parallel, several independent improvements are ready to land: splitting the overloaded `replace` method into two distinct variants (`replace` for lenient mapping and `replace_strict` for exhaustive mapping), renaming the confusingly-named `melt` operation to `unpivot` with cleaner parameter names, adding a new `extract_many` string expression for multi-pattern extraction, introducing a `json_normalize` utility for flattening semi-structured data, restructuring the exception hierarchy for clarity, and fixing `clip` to no longer propagate null bounds. These are self-contained and can be implemented in any order, but `Schema` should be tackled first as it is a dependency for the lazy frame schema resolution improvements.

The following capabilities are planned for this release:

- **Target 1: Schema Class** — A first-class ordered mapping for column name → data type relationships
- **Target 2: Replace / Replace-Strict Split** — Separate lenient replacement from strict exhaustive replacement
- **Target 3: Unpivot (Melt Rename)** — Rename `melt` to `unpivot` with cleaner parameter conventions
- **Target 4: Multi-Pattern String Extraction** — A new string expression for extracting multiple patterns at once
- **Target 5: JSON Normalize** — Flatten semi-structured JSON data into tabular form
- **Target 6: Exception Hierarchy Restructuring** — Rename and reorganize exception classes for clarity
- **Target 7: Schema Resolution and Performance Warnings** — Proper schema resolution for lazy frames with performance guidance
- **Target 8: Clip Null Behavior** — Fix `clip` to stop propagating nulls from bound columns

---

## Target 1: Schema Class

Currently, schema information is represented as plain Python dictionaries (`dict[str, DataType]`), which don't preserve insertion order guarantees across all Python versions and lack convenience methods. We plan to introduce a dedicated `Schema` class that provides an ordered mapping with utility methods for common schema operations.

A typical usage would be: create a schema `s = Schema({"foo": Int8(), "bar": String()})`, then access `s.names()` for column names, `s.dtypes()` for data types, and `s.len()` for the count.

### Requirements

1. **`Schema` class** — importable from the top-level namespace (i.e. accessible as `pl.Schema`), defined in a dedicated `schema` module.
   - Subclass of `OrderedDict[str, DataType]` — inherits all standard dict behavior (subscript access, iteration, equality, etc.)
   - Constructor accepts either a `Mapping[str, DataType]` or an `Iterable[tuple[str, DataType]]`
   - `names() -> list[str]` — returns the column names as a list (the keys)
   - `dtypes() -> list[DataType]` — returns the data types as a list (the values)
   - `len() -> int` — returns the number of columns

2. **No type validation on construction** — the `Schema` class should store whatever values are passed, even if they are not instantiated data types. For example, `Schema({"foo": pl.List, "bar": int})` should work without raising errors.

3. **Equality semantics** — two `Schema` objects are equal only if they have the same keys in the same order with the same data type values. Different key order means different schemas.

---

## Target 2: Replace / Replace-Strict Split

The current `replace` method on expressions and series is overloaded: it handles both "replace what you can, leave the rest" (lenient) and "every value must be mapped" (strict) use cases through the same interface with a `default` parameter. This leads to confusion about when unmapped values are silently kept versus when they cause errors.

We plan to split this into two distinct methods:
- `replace(old, new)` — lenient: unmapped values are left unchanged, the output column retains the original data type
- `replace_strict(old, new, *, default=..., return_dtype=...)` — strict: unmapped values raise an error unless a `default` is provided, and the output type is inferred from the `new` values (or set via `return_dtype`)

A typical usage: `series.replace({1: 10, 2: 20})` leaves unmapped values like `3` as-is, while `series.replace_strict({1: 10, 2: 20})` raises `InvalidOperationError` with "incomplete mapping" for unmapped value `3`. Providing `default=0` catches unmapped values: `series.replace_strict({1: 10, 2: 20}, default=0)`.

### Requirements

1. **`replace(old, new)` method** (on `Expr` and `Series`) — lenient replacement:
   - Accepts a mapping `dict` or separate `old`/`new` arguments
   - Unmapped values are kept unchanged
   - Output dtype matches the input dtype (values are cast to the input type)
   - `None`/null keys in the mapping match null values in the input
   - When `old` and `new` are separate sequences, `new` can be a single scalar (many-to-one replacement)
   - Duplicate keys in `old` raise `InvalidOperationError` with message containing "must not contain duplicates"
   - The `default` and `return_dtype` parameters are deprecated (issue deprecation warnings when used)

2. **`replace_strict(old, new, *, default=<no default>, return_dtype=None)` method** (on `Expr` and `Series`) — strict replacement:
   - Accepts a mapping `dict` or separate `old`/`new` arguments
   - When no `default` is provided: non-null unmapped values raise `InvalidOperationError` with "incomplete mapping"; null values not in the mapping pass through as null (they are not considered unmapped)
   - When `default` is provided: unmapped values (including nulls not in the mapping) are replaced with the default (can be a scalar, `None`, or an `Expr`/`pl.col` reference)
   - `None`/null keys in the mapping match null values in the input
   - `return_dtype` controls the output dtype; when not set, dtype is inferred from `new` values (a single Python integer scalar infers as `Int32`)
   - When `old` and `new` are separate sequences, `new` can be a single scalar (many-to-one)
   - Empty mapping `{}` with no default returns the input unchanged; empty mapping with default replaces all values

---

## Target 3: Unpivot (Melt Rename)

The `melt` method name comes from a different data analysis tradition and is not immediately intuitive to all users. We plan to rename it to `unpivot` — the inverse of `pivot` — with parameter names that better describe their role.

After the change, users would call `df.unpivot(index="A", on=["B", "C"])` instead of the old `df.melt(id_vars="A", value_vars=["B", "C"])`.

### Requirements

1. **`unpivot()` method** on both `DataFrame` and `LazyFrame`:
   - Parameters: `on` (columns to unpivot, replaces `value_vars`), `index` (columns to keep, replaces `id_vars`), `variable_name` (default `"variable"`), `value_name` (default `"value"`)
   - When `on` is omitted, all columns not in `index` are unpivoted; if no columns remain (all are in `index`), the result has zero rows with a `value` column of dtype `Null`
   - When neither `on` nor `index` is specified, all columns are unpivoted
   - Column values of different types are cast to a common supertype (e.g. int columns become string when mixed with string columns)
   - Attempting to unpivot `List` type columns raises `InvalidOperationError`

2. **Backward compatibility**: Both `DataFrame.melt()` and `LazyFrame.melt()` must still work but issue a deprecation warning (matching the string `"unpivot"`). The old parameters `id_vars`/`value_vars` map to `index`/`on` respectively.

---

## Target 4: Multi-Pattern String Extraction

Currently, extracting multiple patterns from a string requires multiple separate regex operations. We plan to add an `extract_many` expression to the string namespace for efficient multi-pattern matching in a single pass.

Usage: `pl.col("text").str.extract_many(["pattern1", "pattern2", ...])` returns a list column with all matched patterns for each row.

### Requirements

1. **`str.extract_many(patterns, *, ascii_case_insensitive=False, overlapping=False)` method** on the string expression namespace:
   - `patterns` — a list of literal string patterns, or a column name / expression referencing a column of `List[String]` type (per-row pattern lists)
   - `overlapping=False` (default): returns only the first non-overlapping matches (leftmost-first)
   - `overlapping=True`: returns all matches including overlapping ones
   - Returns a column of `List[String]` type containing the matched patterns for each row
   - When `patterns` is a string (column name), the patterns are taken from the corresponding column for each row

---

## Target 5: JSON Normalize

Working with semi-structured JSON data (nested dicts) is common but currently requires manual flattening. We plan to add a `json_normalize` function that flattens nested dictionaries into a tabular DataFrame, similar to pandas' `json_normalize` but returning a DataFrame from this library.

Usage: `pl.json_normalize(data, max_level=1)` where `data` is a list of dicts, flattening nested keys up to the specified depth with `"."` as separator.

### Requirements

1. **`json_normalize(data, *, separator=".", max_level=None, ...)` function** — importable from the top-level namespace as `pl.json_normalize`:
   - `data` — a dict or list of dicts (deserialized JSON objects)
   - `separator` (default `"."`) — nested keys are joined with this separator (e.g. `{"a": {"b": 1}}` becomes column `"a.b"`)
   - `max_level` (default `None` meaning unlimited) — maximum depth of normalization; `0` means no flattening (dicts become JSON strings), `1` means flatten one level, etc.
   - Returns a `DataFrame`
   - Empty list input returns an empty `DataFrame`
   - Non-dict values at leaf level are kept as-is; dict values beyond `max_level` are serialized as JSON strings
   - When a key appears as a dict in some rows and as a non-dict scalar in others, the scalar values are kept in a column named with the original key (e.g. `"name"`), while the dict values are expanded into separator-joined sub-columns (e.g. `"name.first"`, `"name.last"`). Both the original key column and the expanded sub-columns coexist in the result, with `null` filling rows where the respective value is absent.
   - Accepts a single dict (treated as a one-row input)
   - This function is marked as **unstable** (may issue `UnstableWarning`)

---

## Target 6: Exception Hierarchy Restructuring

The current exception hierarchy has inconsistent naming and overly flat structure. We plan to reorganize it with clearer names, a proper hierarchy, and dedicated SQL-related exceptions.

### Requirements

1. **Rename `PolarsPanicError` to `PanicException`** — importable from `polars.exceptions`. The class represents unexpected panics in the underlying engine.

2. **Add `PerformanceWarning`** — a new warning base class (subclass of `PolarsWarning`) for performance-related warnings. `CategoricalRemappingWarning` should become a subclass of `PerformanceWarning` instead of `PolarsWarning`.

3. **Add SQL exception classes**: `SQLInterfaceError` and `SQLSyntaxError` — both subclasses of `PolarsError`, importable from `polars.exceptions`.

4. **Rename `ModuleUpgradeRequired` to `ModuleUpgradeRequiredError`** — consistent with `Error` suffix convention.

5. **Remove `InvalidAssert` exception** — this error class is no longer part of the public API.

6. **Add `DataOrientationWarning`** — a new warning (subclass of `PolarsWarning`) issued when row orientation is inferred during DataFrame construction without explicit `orient` parameter.

7. **All exception and warning classes** must be importable from `polars.exceptions` module (e.g. `from polars.exceptions import PanicException, PerformanceWarning, SQLInterfaceError`).

---

## Target 7: Schema Resolution and Performance Warnings

Accessing schema information on a lazy frame currently uses a `.schema` property that can silently trigger expensive computation. We plan to introduce a dedicated `collect_schema()` method that makes the cost explicit, and issue `PerformanceWarning` when the old property access patterns are used.

Usage: `lf.collect_schema()` returns a `Schema` object, e.g. `Schema({'foo': Int64, 'bar': Float64})`.

### Requirements

1. **`collect_schema() -> Schema` method** on `LazyFrame`:
   - Returns a `Schema` object (from Target 1) representing the resolved schema
   - The returned `Schema` supports subscript access (`schema["col"]`), `.names()`, `.dtypes()`, `.len()`

2. **`PerformanceWarning` on `.columns` and `.dtypes` property access** on `LazyFrame`:
   - Accessing `lf.columns` issues a `PerformanceWarning` (importable from `polars.exceptions`) indicating that `collect_schema()` is the preferred way to access schema information
   - Accessing `lf.dtypes` issues the same `PerformanceWarning`
   - The properties must still return the correct values (they continue to work, just with a warning)

---

## Target 8: Clip Null Behavior

The `clip` operation currently propagates nulls from bound columns — if a lower or upper bound value is null for a given row, the result for that row becomes null, even when the original value is valid. This is counterintuitive: a null bound should mean "no constraint on this side", not "null the result".

After the fix, `clip(lower_bound, upper_bound)` should treat null bounds as absent constraints: if only the lower bound is null, the result is constrained only by the upper bound (and vice versa).

### Requirements

1. **`clip(lower_bound, upper_bound)` behavior change**:
   - When `lower_bound` is null for a row, it is treated as "no lower constraint" — the value is only constrained by `upper_bound`
   - When `upper_bound` is null for a row, it is treated as "no upper constraint" — the value is only constrained by `lower_bound`
   - When both bounds are null, the original value is returned unchanged
   - When the original value is null, the result is null regardless of bounds
   - This applies to all numeric and temporal types (integers, floats, datetime)

---

## Completion Criteria

- All new classes, methods, and functions importable from their documented paths
- `Schema` class usable as return type for `collect_schema()`
- `replace` (lenient) and `replace_strict` (strict) both available on expressions and series
- `unpivot` method available on both DataFrame and LazyFrame, with `melt` issuing deprecation warning
- `str.extract_many` available in the string expression namespace
- `json_normalize` available at the top-level namespace
- All renamed/new exception classes importable from `polars.exceptions`
- `clip` correctly handles null bounds as absent constraints
- Existing APIs remain unchanged (backward compatibility) unless explicitly noted as breaking
