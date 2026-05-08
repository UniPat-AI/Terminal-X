# High-Performance DataFrame Library Enhancement Roadmap

## Overview

This library is a high-performance DataFrame engine designed for data manipulation and analysis, with a focus on speed and memory efficiency. The Python API layer provides ergonomic access to the underlying compute engine, covering data construction, transformation, I/O, and type system utilities.

---

## Goals

Our plan for this release is to expand the `concat` operation's alignment capabilities, making it a more versatile tool for combining DataFrames that share partial key columns. Currently, only a full outer alignment strategy is available — we aim to support inner, left, and right alignment strategies as well, bringing the alignment system in line with established join semantics.

Alongside this main feature, several independent improvements are ready to land: a custom encoder parameter for the JSON normalization utility, enhancements to the data type system (a new type introspection method, improved validation, and better interop dtype handling), extended window function parameters that unlock ordering control that the engine already supports internally, and improved timezone handling for datetime literals with fixed UTC offsets. These changes span the Python API layer and can be delivered independently.

The following capabilities are planned for this release:

- **Target 1: Concat Alignment Strategies** — Extend `concat` to support `align_full`, `align_inner`, `align_left`, and `align_right` alignment modes
- **Target 2: JSON Normalize Custom Encoder** — Allow users to pass a custom encoder function to `json_normalize` for controlling how nested dicts are serialized
- **Target 3: DataType System Enhancements** — Add an `is_object()` introspection method, validate `Array` shape arguments, and fix empty NumPy array dtype handling
- **Target 4: Expression Enhancements** — Expose `descending` parameter in window `over()` and fix a one-column DataFrame regression in `is_in`
- **Target 5: Timezone Handling for Literals** — Support fixed-offset timezone objects in `lit()` and accept broader `tzinfo` subclasses in the `Datetime` type constructor

---

## Target 1: Concat Alignment Strategies

The `concat` function currently supports an `"align"` strategy that auto-determines common key columns and aligns rows using a full outer join. However, users often need inner, left, or right alignment semantics — for example, keeping only rows present in the first frame (left), or only rows present in all frames (inner). Currently, achieving this requires manual multi-step join operations.

We plan to generalize the alignment strategy by introducing four explicit variants: `align_full` (identical to the existing `align`), `align_inner`, `align_left`, and `align_right`. Each variant determines the type of join used to align frames on their common key columns. The existing `"align"` string becomes an alias for `"align_full"`.

A typical usage would be: given three DataFrames sharing an `"id"` column but with different value columns, `concat([df1, df2, df3], how="align_left")` would produce a single DataFrame containing only rows whose `"id"` appears in `df1`, with value columns from all three frames (null-filled where a frame has no matching row).

### Requirements

1. **New alignment strategy values**: The `how` parameter of `concat` must accept four new string values in addition to existing ones:
   - `"align_full"` — equivalent to the existing `"align"` (full outer join); `"align"` remains as an alias
   - `"align_inner"` — inner join alignment (only rows with keys present in all frames)
   - `"align_left"` — left join alignment (only rows with keys present in the first/leftmost frame)
   - `"align_right"` — right join alignment (only rows with keys present in the last/rightmost frame)

2. **Type literal update**: The `ConcatMethod` type alias (in `polars/_typing.py`) must include the four new string literals: `"align_full"`, `"align_inner"`, `"align_left"`, `"align_right"`.

3. **Implementation behavior**:
   - All `align*` strategies require at least one common column across all input frames; raise `InvalidOperationError` if no common columns exist
   - The error message must include the strategy name: `f"{how!r} strategy requires at least one common column"`
   - Common key columns are automatically coalesced (no duplicate key columns in output)
   - Non-key column name collisions raise an error (same behavior as existing `"align"`)
   - Output columns are ordered by first appearance across all frames
   - Results are sorted by the common key columns
   - All `align*` strategies work with both `DataFrame` and `LazyFrame` inputs; raise `TypeError` for `Series`

---

## Target 2: JSON Normalize Custom Encoder

The `json_normalize` function flattens nested JSON-like dictionaries into a flat DataFrame. When `max_level` limits the flattening depth, nested dicts that exceed the depth limit are serialized to string using `json.dumps`. However, users working with high-performance JSON libraries (such as `orjson`) need the ability to plug in their own encoder — both for speed and because different encoders produce different output types (e.g., `orjson.dumps` returns `bytes` rather than `str`).

We plan to add an `encoder` parameter that accepts a callable for serializing nested dicts that exceed the `max_level` depth. When not provided, the function defaults to `json.dumps` (preserving backward compatibility).

A typical usage: `pl.json_normalize(data, max_level=0, encoder=orjson.dumps)` would produce a DataFrame where nested dicts are serialized as `bytes` values (since `orjson.dumps` returns bytes), rather than the default `str` from `json.dumps`.

### Requirements

1. **New `encoder` parameter**: Add an `encoder` keyword argument to `json_normalize` (in `polars/convert/normalize.py`):
   - Type: `JSONEncoder | None`, default `None`
   - When `None`, use `json.dumps` as the encoder
   - When provided, use the given callable instead of `json.dumps` for serializing nested dicts that exceed `max_level`

2. **`JSONEncoder` type alias**: Define in `polars/_typing.py`:
   - `JSONEncoder = Union[Callable[[Any], bytes], Callable[[Any], str]]`
   - Must import `Callable` from `typing`

3. **Consistent encoder usage**: When a custom `encoder` is provided, it must be used for all nested dict serialization throughout the normalization process, replacing the default `json.dumps`. This applies to both the simple (single-dict) and recursive (nested-dict) normalization code paths.

4. **Broader input type handling**: The function must accept `Mapping` types (e.g., `OrderedDict`) in addition to `dict`, and `Iterable`/`Sequence` types in addition to `list`. Invalid input must raise an error with the message `"expected list or dict of objects"`.

---

## Target 3: DataType System Enhancements

The data type class hierarchy needs several improvements: a way to distinguish object-wrapped Python types from other data types, better input validation for array shape specifications, and correct dtype inference for empty NumPy arrays.

### Requirements

1. **`ObjectType` base class and `is_object()` method**: Introduce an intermediate base class `ObjectType(DataType)` in `polars/datatypes/classes.py`. The existing `Object` class must inherit from `ObjectType` instead of `DataType`. Add `is_object()` as a classmethod on `DataType` that returns `True` if the type is a subclass of `ObjectType`, and `False` otherwise.

   - `ObjectType` is defined as: `class ObjectType(DataType): """Base class for object data types."""`
   - `Object` changes from `class Object(DataType)` to `class Object(ObjectType)`
   - `DataType.is_object()` returns `issubclass(cls, ObjectType)`
   - The method must be available both on instances and on the class itself (it's a `@classmethod`)

2. **`Array` shape argument type validation**: When the `shape` parameter of `pl.Array(inner, shape)` is a tuple containing non-integer elements, it must raise `TypeError` with the message `"invalid input for shape"`. Currently `pl.Array(pl.Int8, shape=("x",))` silently proceeds instead of raising an error.

3. **`from_numpy` empty array dtype fix**: When `pl.from_numpy` receives a 1D empty NumPy array with a specified schema (e.g., `pl.from_numpy(np.array([], dtype=np.float64), schema=["a"])`), it must preserve the correct dtype (e.g., `Float64` for `np.float64`) instead of returning `Null` dtype. The current handling of empty arrays incorrectly discards the original dtype information when a schema is provided.

---

## Target 4: Expression Enhancements

The expression API has two ergonomic gaps: window functions lack direct ordering control — users who need descending order within partitions must add explicit sort operations before windowing, which is verbose and error-prone. Additionally, `is_in` expressions regressed when given a one-column DataFrame as input, a common pattern when piping query results into membership checks.

### Requirements

1. **Window function `descending` parameter**: The `Expr.over()` method (in `polars/expr/expr.py`) currently has an `order_by` parameter but does not expose the sort direction. Add two new keyword parameters:
   - `descending: bool = False` — when `True` and `order_by` is given, sort in descending order within each partition
   - `nulls_last: bool = False` — reserved for future use (add to signature but not yet wired to the engine)
   - Parameters are positioned after `order_by` and before `mapping_strategy` in the signature

2. **`is_in` one-column DataFrame fix**: When a one-column `DataFrame` is passed as the `other` argument to `Expr.is_in()` or `Series.is_in()`, it should be treated as a valid collection of values rather than being incorrectly converted. For example, `pl.Series("c", [1, 3]).is_in(a.to_frame())` should produce the same result as `pl.Series("c", [1, 3]).is_in(a)` where `a` is a `Series`.

---

## Target 5: Timezone Handling for Literals

When users create datetime literals with timezone-aware values, the `lit()` function must correctly handle all forms of timezone specification — not just named timezones (like `ZoneInfo("Asia/Kabul")`) but also fixed UTC offsets (like `tzoffset(None, 16200)` from `python-dateutil`).

### Requirements

1. **`Datetime` constructor `tzinfo` acceptance**: In `polars/datatypes/classes.py`, the `Datetime.__init__` method's `time_zone` parameter type must be broadened from `str | timezone | None` to `str | tzinfo | None`, where `tzinfo` is the base class from the `datetime` module. When a `tzinfo` object is passed (including `ZoneInfo`, `timezone.utc`, or third-party subclasses), it should be automatically converted to its string representation.

2. **`lit()` fixed-offset timezone handling**: In `polars/functions/lit.py`, when `lit()` receives a datetime value with a timezone:
   - Named timezones (e.g., `ZoneInfo("Asia/Kabul")`): existing behavior is preserved — the timezone name is used directly
   - Fixed-offset timezones (e.g., `tzoffset(None, 16200)`) without a dtype timezone: the value must be converted to UTC, and the resulting dtype's timezone must be `"UTC"`
   - Fixed-offset timezones with a dtype that specifies a named timezone: if the fixed offset matches the named timezone's UTC offset at the given datetime, use the named timezone; if they don't match, raise `TypeError` about mismatched time zones

---

## Completion Criteria

- All new type literals, parameters, and methods are available from their documented locations
- `pl.concat` accepts all four new alignment strategies and produces correct results
- `pl.json_normalize` accepts an `encoder` parameter and correctly uses it for nested dict serialization
- `DataType.is_object()` correctly identifies `Object` types; `Array` rejects non-integer shape tuples; `from_numpy` preserves dtype for empty arrays
- `Expr.over(descending=True)` correctly reverses the window ordering
- `lit()` correctly handles fixed-offset timezones, converting to UTC or matching to a named timezone as appropriate
- Existing APIs remain unchanged (backward compatibility)
