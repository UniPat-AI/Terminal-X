# Columnar Data Processing Library — Python API Enhancement Roadmap

## Overview

This library provides a high-performance columnar data processing engine with a Python API built on top of a compiled Rust core. The Python layer manages schema introspection, data conversion, namespace dispatch, and DataFrame-level operations, while the Rust engine handles computation, I/O, and expression evaluation.

---

## Goals

Our plan for this release cycle focuses on enriching the Python-level API surface with features that improve developer ergonomics and robustness. The central theme is making the library's Python interfaces more capable and safer: schema introspection gains a powerful new search method, the table parser learns to read additional output formats, the correlation API becomes more self-documenting, the extension namespace system gets stronger guardrails, and the binary data namespace reaches feature parity between expression and series contexts.

Among these, the parser extension (Target 2) and the namespace safety enhancement (Target 4) are the most substantial changes, requiring careful design of detection logic and guard conditions respectively. The other three are more targeted additions to existing APIs. All five operate at the Python wrapper layer and do not require changes to the underlying computation engine, and they can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Schema dtype introspection** — Enable searching for data types within a schema, including within nested structures
- **Target 2: ASCII table format parsing** — Extend `from_repr` to reconstruct DataFrames from ASCII-formatted table strings
- **Target 3: Correlation matrix row labels** — Allow DataFrame correlation output to include a column identifying each row
- **Target 4: Namespace registration safety** — Prevent custom namespace extensions from accidentally overriding built-in methods and properties
- **Target 5: Binary series byte access** — Add a direct method to retrieve individual bytes from binary series data

---

## Target 1: Schema dtype introspection

The `Schema` class currently provides methods to iterate over column names and types, but there is no way to quickly check whether a particular data type appears anywhere in the schema — especially within nested types like `List`, `Array`, or `Struct`. This makes it cumbersome to write code that conditionally processes schemas based on what types they contain.

We plan to add a `contains_dtype` method that answers "does this schema contain dtype X?" with optional recursion into nested structures. For example, given a schema with a `List(Float64)` column, a non-recursive check for `Float64` returns `False` (it is not a top-level column type), while a recursive check returns `True` (it exists inside the `List`).

### Requirements

1. **`Schema.contains_dtype(dtype, *, recursive)` method** — importable from `polars` (as a method on `polars.Schema`):
   - `dtype`: a `DataType` instance to search for
   - `recursive`: a keyword-only `bool` parameter (no default — must be explicitly specified)
   - When `recursive=False`: returns `True` if any top-level column dtype equals `dtype`, `False` otherwise
   - When `recursive=True`: returns `True` if `dtype` appears anywhere in the schema, including inside nested types (`List`, `Array`, `Struct`)
   - Returns `bool`

---

## Target 2: ASCII table format parsing

The `from_repr` function currently reconstructs DataFrames only from UTF-8 box-drawing table formats (the default `UTF8_FULL` and `UTF8_FULL_CONDENSED` styles with characters like `┌`, `│`, `┘`). When users or documentation tools render tables in ASCII format (using `+`, `-`, `|`, `=` characters), `from_repr` cannot parse them. This limits interoperability with tools and environments that prefer plain ASCII output.

We plan to extend `from_repr` to auto-detect and parse ASCII table formats (`ASCII_FULL` and `ASCII_FULL_CONDENSED`), in addition to the existing UTF-8 formats. The parser should handle all the same features as UTF-8 parsing: multiple data types, null values, truncated rows/columns, and multi-line headers.

A typical ASCII table looks like:

```
+-----+-----+-----+
| a   | b   | c   |
| --- | --- | --- |
| i64 | f64 | str |
+=====================+
| 1   | 1.5 | x   |
|-----+-----+-----|
| 2   | 2.5 | y   |
+-----+-----+-----+
```

### Requirements

1. **ASCII format support** — `from_repr(data)` must handle ASCII table formats in addition to existing UTF-8 box-drawing formats:
   - **ASCII_FULL** format: uses `+`, `-`, `|`, `=` characters for borders and dividers, with row dividers (`|-----+-----|`) between data rows and a header divider (`+===...===+`) separating the dtype row from data
   - **ASCII_FULL_CONDENSED** format: same border characters but no row dividers between data rows — only header divider and outer borders exist
   - Both formats must support all the same features as UTF-8 parsing: multiple data types, null values, truncated rows/columns, and multi-line headers

2. **Truncation marker compatibility** — The parser must recognize `...` (ASCII three-period ellipsis) as a truncation marker alongside the existing `…` (Unicode single-character ellipsis)

3. **Backward compatibility** — The function signature `from_repr(data: str) -> DataFrame | Series` remains unchanged. Existing UTF-8 format parsing and Series parsing continue to work as before. When no recognized table format is found, the function falls back to Series parsing logic

---

## Target 3: Correlation matrix row labels

When computing a correlation matrix with `DataFrame.corr()`, the output is a square DataFrame where columns correspond to the input columns. However, the rows are unlabeled — a user must remember or reconstruct which row corresponds to which input column. This is inconvenient for display and downstream processing.

We plan to add a `label` parameter that, when provided, inserts a new column at position 0 containing the correlation matrix row labels (the input column names).

### Requirements

1. **`DataFrame.corr(*, label=None, **kwargs)` method** — extend the existing signature:
   - `label`: a keyword-only `str | None` parameter, defaulting to `None`
   - When `label is None`: behavior is unchanged from the current implementation (no label column)
   - When `label` is a string: after computing the correlation matrix, insert a new column at index 0 with:
     - Column name: the value of `label`
     - Values: the original DataFrame's column names (as strings)
   - `**kwargs` continue to be passed through to `numpy.corrcoef`

---

## Target 4: Namespace registration safety

The library supports custom namespace extensions via decorators like `@pl.api.register_dataframe_namespace("name")`. Currently, if a user accidentally registers a namespace with a name that matches an existing method (like `"head"`), property (like `"dtype"`), or dunder method (like `"__or__"`), the registration silently overrides the built-in functionality with only a deprecation warning. This can break core library behavior in subtle and hard-to-debug ways.

We plan to strengthen the registration guard so that it raises an `AttributeError` immediately when the target name collides with a function, property, or private/dunder attribute on the target class. Overriding an existing *custom* namespace (a non-function, non-property, public attribute) should continue to issue a `UserWarning` as before.

### Requirements

1. **Enhanced collision detection for namespace registration** (in the internal namespace creation logic in `polars/api.py`):
   - When the target name matches an existing **method** (function) on the target class: raise `AttributeError` with message `f"cannot override \`{cls.__name__}.{name}\` with custom namespace {ns_class.__name__!r}"`
   - When the target name matches an existing **property** on the target class: raise `AttributeError` with the same message format
   - When the target name is a **private/dunder name** (starts with `_`): raise `AttributeError` with the same message format
   - When the target name matches an existing attribute that is none of the above (e.g., a previously registered custom namespace): issue a `UserWarning` as before

2. **All four registration functions must be protected** — The check applies uniformly to:
   - `register_dataframe_namespace`
   - `register_lazyframe_namespace`
   - `register_series_namespace`
   - `register_expr_namespace`

---

## Target 5: Binary series byte access

The expression API already provides `Expr.bin.get(index, *, null_on_oob)` to retrieve individual bytes from binary columns. However, the `Series.bin` namespace lacks a corresponding `get` method, meaning users must wrap their Series in a DataFrame, apply the expression, and extract the result. This is unnecessarily verbose for direct Series operations.

We plan to add `Series.bin.get()` that dispatches to the existing expression-level implementation, following the standard namespace dispatch pattern used throughout the library.

### Requirements

1. **`Series.bin.get(index, *, null_on_oob=False)` method** — added to the `BinaryNameSpace` class in `polars/series/binary.py`:
   - `index`: `int | IntoExpr` — the byte position to retrieve from each binary value. Supports negative indexing (e.g., `-1` for the last byte)
   - `null_on_oob`: keyword-only `bool`, default `False`:
     - `True` → out-of-bounds indices produce `null`
     - `False` → out-of-bounds indices raise an error
   - Returns a `Series` of dtype `UInt8`
   - The method must produce results identical to `Expr.bin.get()` applied via the expression API (i.e., wrapping the series in a DataFrame, applying the expression, and extracting the result column should yield the same output)

---

## Completion Criteria

- `Schema.contains_dtype()` method available and correctly handles both recursive and non-recursive dtype search
- `pl.from_repr()` successfully parses ASCII_FULL and ASCII_FULL_CONDENSED table formats
- `DataFrame.corr(label=...)` inserts a label column when requested
- Custom namespace registration raises `AttributeError` when targeting methods, properties, or private names
- `Series.bin.get()` returns byte values consistent with `Expr.bin.get()`
- All existing APIs remain unchanged (backward compatibility)
