# High-Performance DataFrame Library Enhancement Roadmap

## Overview

This library is a high-performance DataFrame engine written in Rust with Python bindings. It provides expressive, lazy-first APIs for data transformation, SQL integration, and efficient columnar operations. The current development focus is on improving API discoverability, strengthening the Python expression system, and tightening runtime validation of columnar operations.

---

## Goals

Our plan for this release is to enrich the data type introspection API by exposing numeric boundary information directly on type classes, so users can reference dtype limits without hard-coding magic constants. In parallel, we aim to extend the bytecode analysis engine that detects inefficient `map_elements` lambdas — currently several common Python string methods are silently accepted even though faster native expressions exist.

On the expression system side, we plan to introduce graph visualization support for individual expressions (currently only the full query plan supports this), and to tighten the array namespace so that calling array-specific operations on non-array columns raises a clear error instead of silently misbehaving.

The following capabilities are planned for this release:

- **Target 1: Numeric DataType Bounds** — Expose min/max boundary values on numeric types as expression-level class methods
- **Target 2: Inefficient map_elements Detection** — Extend the bytecode analyzer to detect and warn about additional Python string patterns
- **Target 3: Expression Graph Visualization** — Add GraphViz plotting support for individual expressions via the meta namespace
- **Target 4: Array Namespace Validation** — Enforce that array-specific explode operations validate their input dtype

---

## Target 1: Numeric DataType Bounds

Users frequently need to reference the minimum and maximum representable values for numeric data types — for example, to set sentinel values, to validate ranges, or to compare computed results against type boundaries. Currently, these values must be hard-coded (e.g., `127` for `Int8` max) or looked up from external documentation.

This target introduces `max()` and `min()` class methods on the `NumericType` base class. These are class methods (called on the type itself, not on an instance) that return literal expressions wrapping the boundary value. This allows them to be composed directly into expression pipelines — for example, `pl.select(pl.Int8.max() == 127)` evaluates to `True`.

### Requirements

1. **`NumericType.max()` class method**: Add a `max()` class method to the `NumericType` base class (defined in `polars/datatypes/classes.py`). It must be callable on any numeric type class (e.g., `pl.Int8.max()`, `pl.Float64.max()`) and return a `polars.Expr` wrapping a literal of that type's maximum value.

2. **`NumericType.min()` class method**: Same pattern as `max()` but returning the minimum value for the given numeric type.

3. **Expected boundary values for all numeric types**:
   - `Int8`: min = -128, max = 127
   - `UInt8`: min = 0, max = 255
   - `Int16`: min = -32768, max = 32767
   - `UInt16`: min = 0, max = 65535
   - `Int32`: min = -2147483648, max = 2147483647
   - `UInt32`: min = 0, max = 4294967295
   - `Int64`: min = -9223372036854775808, max = 9223372036854775807
   - `UInt64`: min = 0, max = 18446744073709551615
   - `Float32`: min = `-inf`, max = `inf`
   - `Float64`: min = `-inf`, max = `inf`

4. **Return type**: Both methods return `pl.Expr`, not raw Python values. The values are extracted via `pl.select(dtype.min()).to_series(0).item()`.

---

## Target 2: Inefficient map_elements Detection

The library's bytecode analysis engine (in `polars/_utils/udfs.py`) inspects user-provided lambdas passed to `map_elements` and warns when a faster native expression exists. Currently it recognizes common Python string methods like `lower()`, `upper()`, `startswith()`, and `endswith()`, but misses several others that have direct native equivalents.

This target extends the detection to cover four additional Python string methods: `removeprefix`, `removesuffix`, `zfill`, and `replace`. Each requires the correct mapping to its native expression counterpart and — for multi-argument methods — new bytecode instruction matching patterns.

### Requirements

1. **New string method mappings**: The bytecode analysis engine in `polars/_utils/udfs.py` must be extended to recognize and map the following Python string methods to their native expression equivalents:
   - `"removeprefix"` → `"str.strip_prefix"`
   - `"removesuffix"` → `"str.strip_suffix"`
   - `"zfill"` → `"str.zfill"`
   - `"replace"` → `"str.replace"`

2. **Multi-argument method calls**: The existing method detection only handles one-argument method calls (e.g., `s.endswith('!')`). `replace` requires two arguments (`s.replace(':', '')`) or three arguments (`s.replace(':', '', 2)`). The detection engine must be extended to handle method calls with two or three arguments.

3. **`replace` expression translation**: The `replace` method has special conversion logic:
   - Two arguments `s.replace(old, new)` (Python's default replaces ALL occurrences) → `str.replace_all(old, new, literal=True)`
   - Three arguments `s.replace(old, new, count)` → `str.replace(old, new, n=count, literal=True)`
   - The `literal=True` parameter is always set because Python's `str.replace` operates on literal strings, not regex patterns.

4. **Generic multi-argument formatting**: For non-replace methods with multiple arguments (e.g., `removeprefix`, `removesuffix`), the expression is formatted as `expr(arg1, arg2, ...)` with repr'd arguments joined by commas. All generated expression strings use compact formatting with no spaces after commas — e.g., `str.zfill(8)`, `str.replace_all(':','',literal=True)`, not `str.replace_all(':', '', literal=True)`.

5. **Expected warning format**: When an inefficient pattern is detected, a `PolarsInefficientMapWarning` is raised. The warning message includes both the original lambda column and the suggested native expression.

---

## Target 3: Expression Graph Visualization

The library already supports GraphViz visualization for lazy query plans via `LazyFrame.show_graph()`. However, there is no equivalent for inspecting individual expression trees — users must either read the tree-formatted string output or mentally parse the expression structure.

This target adds a `show_graph()` method to the expression meta namespace (`Expr.meta`) that renders an expression's internal tree as a GraphViz diagram. It also extracts the common graph rendering logic into a shared utility function `display_dot_graph()` so that both `LazyFrame.show_graph()` and `Expr.meta.show_graph()` use the same rendering pipeline.

### Requirements

1. **`display_dot_graph()` utility function**: Add a new function `display_dot_graph()` to `polars/_utils/various.py` with the following signature:
   ```
   def display_dot_graph(
       *,
       dot: str,
       show: bool = True,
       output_path: str | Path | None = None,
       raw_output: bool = False,
       figsize: tuple[float, float] = (16.0, 12.0),
   ) -> str | None
   ```
   Behavior:
   - If `raw_output=True`: return the `dot` string directly (no rendering).
   - Otherwise: render the DOT graph to SVG (in notebooks) or PNG (in terminal) using the system `dot` command (GraphViz).
   - If `output_path` is given: write the rendered bytes to that path.
   - If `show=True`: display the rendered graph inline (using the appropriate display mechanism for the current environment).
   - If the `dot` binary is not found: raise `ImportError` with a message about GraphViz installation.

2. **`Expr.meta.show_graph()` method**: Add a `show_graph()` method to the `ExprMetaNameSpace` class (in `polars/expr/meta.py`) with the same parameter signature as the utility function above. It should obtain the expression's DOT representation from the Rust backend and pass it to `display_dot_graph()` with all parameters forwarded.

3. **Refactor `LazyFrame.show_graph()`**: The existing inline rendering code in `LazyFrame.show_graph()` (in `polars/lazyframe/frame.py`) should be refactored to use the shared `display_dot_graph()` utility. The method still calls `self._ldf.to_dot(optimized)` to get the DOT string, then delegates rendering to `display_dot_graph()`.

---

## Target 4: Array Namespace Validation

The array namespace provides operations specific to `Array`-typed columns (fixed-size lists). Currently, calling `arr.explode()` on a non-array column silently delegates to the general `explode()` function, which may produce confusing results or silent errors. This target tightens the validation by ensuring that `arr.explode()` calls a dedicated array-specific backend function that validates the input dtype.

### Requirements

1. **`ExprArrayNameSpace.explode()` validation**: In `polars/expr/array.py`, modify the `explode()` method so that it invokes an array-specific backend operation that validates the input dtype. The backend must verify that the input is an `Array` type and raise `InvalidOperationError` with the message `"expected Array type, got: {actual_type}"` if it's not.

2. **`ArrayNameSpace` on Series**: The fix to `ExprArrayNameSpace.explode()` should also apply to the Series-level `ArrayNameSpace.explode()` through the library's existing method dispatch mechanism. No separate method body change should be needed in `series/array.py`.

3. **Positive behavior**: For actual `Array`-typed columns, `arr.explode()` should continue to work correctly — it flattens each fixed-size sub-array into individual rows.

4. **Validation behavior**: When `arr.explode()` is called on a non-Array column (e.g., `Int64`), it should raise `polars.exceptions.InvalidOperationError` with a message matching `"expected Array type, got: i64"` (or the appropriate dtype string).

---

## Completion Criteria

- All new class methods and functions importable from their documented paths
- Numeric type bounds match the specified values for all 10 numeric types
- Inefficient `map_elements` patterns produce `PolarsInefficientMapWarning` for the new string methods
- Expression graph visualization returns valid DOT syntax in raw mode
- Array explode raises `InvalidOperationError` on non-array input
- Existing APIs remain unchanged (backward compatibility)
