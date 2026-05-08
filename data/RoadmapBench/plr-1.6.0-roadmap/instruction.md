# DataFrame Engine Python Interoperability Development Roadmap

## Overview

This library is a high-performance DataFrame engine built in Rust with Python bindings. Its Python layer provides ergonomic APIs for data manipulation, type handling, and visualization, serving as the primary interface for data scientists and engineers working with structured data.

---

## Goals

Our plan for this release centres on improving Python-native interoperability. The core initiative is making the type system more Pythonic: users should be able to pass standard Python types (`int`, `float`, `str`, `datetime`, etc.) anywhere a schema or data type is expected, and convert back seamlessly. This reduces the boilerplate of wrapping every type in library-specific classes and makes the Schema API feel like a natural extension of Python's own type system.

In parallel, we are replacing the previous plotting backend with a new, lightweight integration based on the Altair declarative visualization library. The new backend provides `DataFrame.plot` and `Series.plot` namespaces with dedicated methods for common chart types, eliminating the heavyweight dependency on the previous backend while offering a more composable API built on the Vega-Lite specification.

Additionally, the string operations namespace receives an ergonomic improvement: the `replace_many` method now accepts a Python mapping (dictionary) as syntactic sugar, and the `gather` expression correctly handles string arguments as column references rather than literals.

The following capabilities are planned for this release:

- **Target 1: Schema and DataType Python Type Interoperability** — Enable seamless conversion between library data types and native Python types
- **Target 2: Altair Plotting Backend** — Replace the current plotting backend with Altair-based chart classes
- **Target 3: String Operations and Expression Fixes** — Add mapping support to `replace_many` and fix expression argument handling

---

## Target 1: Schema and DataType Python Type Interoperability

Currently, constructing a `Schema` or working with data types requires explicit use of library-specific type classes (e.g., `pl.Int64()`, `pl.String()`). This creates unnecessary friction for users who think in terms of Python's built-in types. This target bridges that gap by allowing Python types wherever library types are expected, and providing conversion methods to go back.

After implementation, users will be able to write `Schema({"x": int, "y": str})` instead of `Schema({"x": Int64(), "y": String()})`, and call `schema.to_python()` to get `{"x": int, "y": str}` back.

### Requirements

1. **Schema constructor accepts Python types**: The `Schema.__init__` method currently accepts `Mapping[str, DataType]` or `Iterable[tuple[str, DataType]]`. It must also accept native Python types (`int`, `float`, `str`, `bool`, `bytes`, `date`, `datetime`, `timedelta`, `time`, `list`, `object`, `type(None)`, `Decimal`) in place of `DataType`, automatically converting them via the existing type parsing infrastructure. The conversion should happen at construction time — after construction, all values stored in the Schema are proper library `DataType` instances.
   - `int` → `Int64`, `float` → `Float64`, `str` → `String`, `bool` → `Boolean`
   - `bytes` → `Binary`, `date` → `Date`, `datetime` → `Datetime("us")`, `timedelta` → `Duration`
   - `time` → `Time`, `list` → `List`, `object` → `Object`, `type(None)` → `Null`
   - `Decimal` → `Decimal`
   - Enum types passed directly are preserved as-is

2. **Schema item assignment accepts Python types**: `Schema.__setitem__` must also accept Python types, converting them on assignment. For example: `schema["col"] = datetime` should store `Datetime("us")`.

3. **`DataType.from_python(py_type)` class method**: A new class method on `DataType` that converts a Python type to the corresponding library data type. It should raise `TypeError` for unsupported types.
   - Importable as `pl.DataType.from_python`
   - Examples: `DataType.from_python(int)` → `Int64`, `DataType.from_python(float)` → `Float64`

4. **`DataType.to_python()` method**: A new method on `DataType` instances (and class-level data types) that returns the corresponding Python type. This uses the existing type mapping infrastructure.
   - `pl.Int16().to_python()` → `int`
   - `pl.Float32().to_python()` → `float`
   - `pl.String().to_python()` → `str`
   - `pl.Date().to_python()` → `date`
   - `pl.Datetime("us").to_python()` → `datetime`
   - `pl.Duration().to_python()` → `timedelta`
   - `pl.List(pl.Int64).to_python()` → `list`
   - `pl.Array(pl.Date(), 10).to_python()` → `list`
   - `pl.Struct({...}).to_python()` → `dict`
   - `pl.Null().to_python()` → `type(None)`
   - `pl.Binary().to_python()` → `bytes`
   - `pl.Boolean().to_python()` → `bool`
   - `pl.Object().to_python()` → `object`
   - `pl.Decimal().to_python()` → `decimal.Decimal`
   - `pl.Categorical().to_python()` → `str`
   - `pl.Enum(["a", "b"]).to_python()` → `str`

5. **`Schema.to_python()` method**: Returns a `dict[str, type]` mapping column names to their Python type equivalents. It should call `to_python()` on each stored data type.
   - Example: `Schema({"x": pl.Int8(), "y": pl.String()}).to_python()` → `{"x": int, "y": str}`

6. **Python type disambiguation**: Since `datetime` is a subclass of `date` in Python, the type conversion must correctly distinguish between them — `datetime` inputs must map to `Datetime("us")`, not `Date`.

---

## Target 2: Altair Plotting Backend

The library currently delegates visualization to an external plotting backend, but users have reported the dependency is heavyweight and the API is not well-integrated. This target replaces it with a lightweight Altair-based integration that provides dedicated chart methods directly on `DataFrame` and `Series` objects.

After implementation, `df.plot.bar(x="day", y="value", color="group")` produces an interactive Altair bar chart, and `series.plot.hist()` produces a histogram — all without requiring users to learn Altair's API directly.

### Requirements

1. **`DataFramePlot` class**: A new class in `polars/dataframe/plotting.py` that provides Altair-based chart methods for DataFrames.
   - Must be importable from `polars.dataframe.plotting`
   - The constructor takes a `DataFrame`
   - The following methods must be implemented, each accepting positional-only channel parameters and `**kwargs`:
     - `bar(x, y, color, tooltip, /, **kwargs)` → returns an interactive `alt.Chart` bar chart
     - `line(x, y, color, order, tooltip, /, **kwargs)` → returns an interactive `alt.Chart` line chart
     - `point(x, y, color, size, tooltip, /, **kwargs)` → returns an interactive `alt.Chart` point chart
     - `scatter` — must be an alias for `point`
   - All positional parameters default to `None` and are only included in the chart encoding if provided
   - Any undefined attribute that corresponds to a valid Altair mark type (e.g., `area`, `rect`) should produce an interactive chart of that type with the given encoding arguments. Raise `AttributeError` for invalid mark names.

2. **`SeriesPlot` class**: A new class in `polars/series/plotting.py` that provides Series-specific visualizations. The constructor takes a `Series` and uses its name for axis labels (defaulting to `"value"` if the series has no name).
   - Must be importable from `polars.series.plotting`
   - The following methods must be implemented:
     - `hist(/, **kwargs)` → returns an interactive histogram chart with the series values binned along the x-axis. Must raise `ValueError` if the series name is `"count()"`
     - `kde(/, **kwargs)` → returns an interactive kernel density estimation area chart. Must raise `ValueError` if the series name is `"density"`
     - `line(/, **kwargs)` → returns an interactive line chart with row indices on the x-axis. Must raise `ValueError` if the series name is `"index"`
   - Any undefined attribute that corresponds to a valid Altair mark type should produce an interactive chart on a row-indexed representation of the series data. Must raise `ValueError` if the series name is `"index"`, and map `"scatter"` to `"point"`

3. **`DataFrame.plot` property**: Must return a `DataFramePlot` instance. The property import should use the new `DataFramePlot` class from `polars.dataframe.plotting`.

4. **`Series.plot` property**: Must return a `SeriesPlot` instance. The property import should use the new `SeriesPlot` class from `polars.series.plotting`.

5. **Dependency registration**: The library's dependency management module must register `altair` as an optional lazy-loaded dependency (replacing any previous plotting backend).

---

## Target 3: String Operations and Expression Fixes

The string namespace's `replace_many` method currently requires two separate arguments for patterns and replacements, which is verbose when the mapping is straightforward. Additionally, the `gather` expression incorrectly treats bare string arguments as sequence elements rather than column references.

After implementation, `df.select(col("text").str.replace_many({"old": "new", "foo": "bar"}))` works as a convenient shorthand, and `col("data").gather("idx_col")` correctly interprets the string as a column name.

### Requirements

1. **`str.replace_many` mapping support (Expr)**: The `Expr.str.replace_many` method must accept a `Mapping[str, str]` (e.g., a `dict`) as the `patterns` parameter.
   - When a `Mapping` is passed, `replace_with` becomes optional
   - The mapping keys become patterns and values become replacements (order preserved)
   - An empty mapping must return the original string unchanged
   - If `patterns` is not a `Mapping` and `replace_with` is not provided, raise `TypeError` with a message indicating that `replace_with` is required for non-Mapping types
   - The `ascii_case_insensitive` keyword parameter must still work with mapping input
   - The existing two-argument form (patterns list + replace_with list) must continue to work unchanged, including error handling: passing lists of different lengths must raise `InvalidOperationError`
   - When `patterns` is a bare string (`str`), it follows the standard library convention and is parsed as a column name reference (not treated as a literal pattern). If no such column exists, a `ColumnNotFoundError` is raised

2. **`str.replace_many` mapping support (Series)**: The `Series.str.replace_many` method must accept the same `Mapping[str, str]` syntax with identical semantics as the Expr version.

3. **`Expr.gather` string argument handling**: When `gather` receives a bare `str` argument, it must be treated as a column name reference (parsed as an expression), not as a sequence of characters.
   - Example: `pl.col("foo").gather("idx")` should gather values from the "foo" column at indices specified by the "idx" column

---

## Completion Criteria

- All new classes and methods importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- Schema constructed with Python types stores proper library DataType instances
- Plotting methods return Altair Chart objects that can be serialized to JSON
- String replace_many accepts both the new mapping form and the existing two-argument form
- Expression gather correctly interprets string arguments as column references
