# High-Performance DataFrame Library Enhancement Roadmap

## Overview

This library is a high-performance DataFrame engine built in a compiled systems language with Python bindings. It provides a lazy evaluation framework, an expressive query language, and optimized I/O pipelines for analytical workloads. Development is focused on extending the type system, enriching the aggregation and transformation API, and improving ergonomics for interactive use.

---

## Goals

Our primary goal for this release is to introduce a user-extensible type system that allows external consumers to define custom data types backed by standard storage types. Extension types form the foundation for domain-specific semantics (units, currencies, encoded identifiers) without altering the core engine. The registration mechanism, expression namespace, and Series namespace together create a coherent extension story.

Alongside the type system, we plan to deliver several independent API improvements that enrich everyday workflows: a `having` filter for group-by pipelines, lazy pivot support, new binary-data slicing helpers, richer explode semantics, leftmost-match string operations, and a collection of convenience methods for display and introspection. These are self-contained and can be implemented in any order; the extension type system should be tackled first as it is the release's strategic centerpiece.

The following capabilities are planned for this release:

- **Target 1: Extension Type System** — Enable user-defined data types backed by standard storage types, with a registration API and dedicated expression/series namespaces
- **Target 2: Group-By Having Filter** — Add post-aggregation group filtering and null-aware first/last aggregations
- **Target 3: Lazy Pivot** — Bring pivot support to the lazy evaluation API
- **Target 4: Binary Slice Operations** — Add byte-level slicing helpers to the binary namespace
- **Target 5: Explode Null Handling** — Give users explicit control over how nulls and empty lists behave during explode
- **Target 6: Leftmost String Matching** — Add deterministic leftmost-match semantics to multi-pattern string operations
- **Target 7: Display and Convenience Enhancements** — Add a configurable `show()` method, ordered mode computation, and argument-free single-row access

---

## Target 1: Extension Type System

The library's type system currently covers a fixed set of physical types. Users who need domain-specific semantics (such as currency codes backed by `Int32`, or sensor IDs backed by `String`) must manage the mapping externally. This target introduces a first-class extension type mechanism: a base class for defining custom types, a global registry for type discovery, and dedicated namespaces on both `Expr` and `Series` for converting between extension and storage representations.

A typical usage pattern: define a custom extension type, register it, construct a DataFrame with that type in the schema, perform standard operations, and convert between extension and storage representations as needed.

### Requirements

1. **`BaseExtension` data type class** — A new data type class, importable from the top-level namespace (`from <library> import BaseExtension`), that serves as the abstract base for all user-defined extension types.
   - Constructor: `BaseExtension(name: str, storage: DataType, metadata: str | None = None)`
     - `name`: a unique string identifying the extension type (e.g. `"mylib.currency"`)
     - `storage`: the underlying physical data type (e.g. `pl.Int8`, `pl.String`)
     - `metadata`: an optional metadata string
   - Properties:
     - `ext_name() -> str` — returns the extension type name
     - `ext_storage() -> DataType` — returns the storage type
     - `ext_metadata() -> str | None` — returns the metadata
   - The class must support equality comparison with other `BaseExtension` instances and hashing.
   - It must be subclassable: users can create classes that inherit from `BaseExtension` and call `super().__init__(name=..., storage=...)` in their `__init__`.

2. **`Extension` data type class** — A concrete extension type class, importable from the top-level namespace (`from <library> import Extension`), that inherits from `BaseExtension`. This is the default type used when extension data is loaded without a registered custom class.

3. **Extension type registration functions** — Three functions importable from the top-level namespace:
   - `register_extension_type(ext_name: str, ext_class: type[BaseExtension] | None = None, *, as_storage: bool = False) -> None` — registers an extension type by name. When `as_storage=True`, the extension is treated as storage-only (no Python class needed, `ext_class` may be `None`).
   - `unregister_extension_type(ext_name: str) -> None` — removes a previously registered extension type.
   - `get_extension_type(ext_name: str) -> type[BaseExtension] | str | None` — retrieves the registered class, the string `"storage"` for storage-only types, or `None` if not registered.

4. **`Expr.ext` namespace** — A new namespace on `Expr` providing:
   - `to(dtype: DataType) -> Expr` — converts an expression to the given extension dtype. The expression must have the storage type that matches the target extension type's storage.
   - `storage() -> Expr` — extracts the storage values from an extension-typed expression. Returns the input unchanged if it does not have an extension dtype.

5. **`Series.ext` namespace** — A new namespace on `Series` providing the same two methods:
   - `to(dtype: DataType) -> Series`
   - `storage() -> Series`

6. **DataFrame construction** — When a `BaseExtension` subclass is used in a schema definition (e.g. `pl.DataFrame({"a": [1, 2, 3]}, schema={"a": MyExtType})`), the resulting column should have the extension dtype.

7. **Serialization roundtrip** — Extension types must survive roundtrips through Parquet, IPC (Arrow), and Python pickle serialization. After a write-then-read cycle, the dtype and data must be preserved.

8. **Type preservation under standard operations** — Standard DataFrame operations (e.g., `gather`, `when`/`then`/`otherwise`, `join`) applied to extension-typed columns must preserve the extension dtype in the result. Extension columns must not silently degrade to their storage dtype during these operations.

---

## Target 2: Group-By Having Filter

Group-by pipelines currently require users to perform post-aggregation filtering as a separate `.filter()` step. This target adds a `having()` method directly on the group-by object, allowing SQL-style group filtering within the aggregation chain. Additionally, `first()` and `last()` aggregation shortcuts gain an `ignore_nulls` parameter for null-aware retrieval.

A typical usage pattern: `df.group_by("category").having(pl.col("value").mean() > 10).agg(pl.col("value").sum())` — only groups whose mean exceeds 10 are included in the aggregation result.

### Requirements

1. **`GroupBy.having(*predicates)` method** — Available on `DataFrame.group_by(...)` result objects. Accepts one or more expressions that evaluate to boolean per group. Multiple predicates are combined with logical AND. Returns the same group-by object (chainable). The `having()` method can be called multiple times; each call adds predicates to the existing filter.
   - When `having` predicates are set, calling `map_groups()` must raise `TypeError` with a message indicating that `map_groups` cannot be used when filtering groups with `having`.

2. **`LazyGroupBy.having(*predicates)` method** — Same semantics as the eager version, available on `LazyFrame.group_by(...)` result objects.

3. **`DynamicGroupBy.having(*predicates)` method** — Same semantics, available on dynamic group-by objects.

4. **`GroupBy.first(*, ignore_nulls: bool = False)` and `GroupBy.last(*, ignore_nulls: bool = False)`** — When `ignore_nulls=True`, returns the first/last non-null value per group. If all values are null, returns `None`.

5. **`LazyGroupBy.first(*, ignore_nulls)` and `LazyGroupBy.last(*, ignore_nulls)`** — Same semantics on the lazy API.

6. **`Expr.first(*, ignore_nulls: bool = False)` and `Expr.last(*, ignore_nulls: bool = False)`** — The expression-level aggregation functions also gain the `ignore_nulls` parameter. When `True`, the first/last non-null value in the column (or group) is returned.

---

## Target 3: Lazy Pivot

The eager `DataFrame.pivot()` method is already available, but the lazy evaluation API does not yet support pivot. This target adds `LazyFrame.pivot()`, enabling users to pivot within lazy pipelines for deferred execution and query optimization.

A typical usage: `lf.pivot(on="category", on_columns=["A", "B", "C"], values="amount", aggregate_function="sum").collect()`.

### Requirements

1. **`LazyFrame.pivot()` method** with the following signature:
   - `on: ColumnNameOrSelector | Sequence[ColumnNameOrSelector]` — column(s) whose values become new column headers
   - `on_columns: Sequence[Any] | pl.Series | pl.DataFrame` — the specific value combinations to consider for the output columns
   - `index: ColumnNameOrSelector | Sequence[ColumnNameOrSelector] | None = None` — columns that remain as the row index. At least one of `index` or `values` must be specified.
   - `values: ColumnNameOrSelector | Sequence[ColumnNameOrSelector] | None = None` — columns whose values fill the pivoted cells. At least one of `index` or `values` must be specified.
   - `aggregate_function: PivotAgg | Expr | None = None` — how to aggregate duplicate entries. Accepts `None` (no aggregation), a string (`'min'`, `'max'`, `'first'`, `'last'`, `'sum'`, `'mean'`, `'median'`, `'len'`, `'item'`), or an expression using `pl.element()`.
   - `maintain_order: bool = False` — if `True`, the output rows follow discovery order of the index values.
   - `separator: str = "_"` — delimiter used in generated column names when multiple value columns are pivoted.
   - Returns a `LazyFrame`.
   - When neither `index` nor `values` is specified, raise an error indicating that at least one must be provided.

---

## Target 4: Binary Slice Operations

The binary expression namespace currently supports encode/decode, length, and containment checks, but lacks byte-level slicing. This target adds `slice`, `head`, and `tail` methods for extracting sub-sequences from binary data.

A typical usage: `df.select(pl.col("data").bin.slice(2, 4))` extracts 4 bytes starting at offset 2 from each binary value.

### Requirements

1. **`Expr.bin.slice(offset, length=None)`** — Slice each binary value starting at `offset` for `length` bytes. Negative `offset` counts from the end. If `length` is `None`, slices to the end. Both `offset` and `length` accept expressions. If `offset` is beyond the end of the binary value, an empty bytes value is returned. If `length` exceeds the remaining bytes after `offset`, the result is truncated to the end of the value (no error is raised).
   - Signature: `slice(self, offset: int | IntoExpr, length: int | IntoExpr | None = None) -> Expr`

2. **`Expr.bin.head(n=5)`** — Take the first `n` bytes. Negative `n` means "all bytes except the last `|n|`". Accepts expressions. If `n` exceeds the length of the binary value, the entire value is returned.
   - Signature: `head(self, n: int | IntoExpr = 5) -> Expr`

3. **`Expr.bin.tail(n=5)`** — Take the last `n` bytes. Negative `n` means "all bytes starting at byte `|n|`". Accepts expressions. If `n` exceeds the length of the binary value, the entire value is returned.
   - Signature: `tail(self, n: int | IntoExpr = 5) -> Expr`

All three methods return expressions of `Binary` data type.

---

## Target 5: Explode Null Handling

The `explode` operation currently treats null list elements and empty lists with fixed default semantics. This target adds two boolean flags that give users explicit control over these edge cases, applicable to `Expr.explode()`, `DataFrame.explode()`, and `LazyFrame.explode()`.

### Requirements

1. **`Expr.explode(*, empty_as_null: bool = True, keep_nulls: bool = True)`**
   - `empty_as_null` (default `True`): when `True`, an empty list `[]` explodes into a single `null` row. When `False`, the empty list produces no rows (the group is dropped).
   - `keep_nulls` (default `True`): when `True`, a `null` list value explodes into a single `null` row. When `False`, null list values produce no rows.

2. **`DataFrame.explode()` and `LazyFrame.explode()`** — Both frame-level explode methods accept the same `empty_as_null` and `keep_nulls` keyword arguments with identical semantics.

3. **`Series.explode(*, empty_as_null: bool = True, keep_nulls: bool = True)`** — The `Series`-level `explode` method also accepts the same `empty_as_null` and `keep_nulls` keyword arguments with identical semantics. Both `List` and `Array` typed series support these flags; for `Array` types, "empty" means a zero-length array element (e.g. `Array(T, 0)`).

4. **Behavioral examples**:
   - `Series([[1,2], None]).explode()` → `[1, 2, null]` (both defaults `True`)
   - `Series([[1,2], None]).explode(keep_nulls=False)` → `[1, 2]`
   - `Series([[1,2], []]).explode()` → `[1, 2, null]` (empty_as_null=True)
   - `Series([[1,2], []]).explode(empty_as_null=False)` → `[1, 2]`

---

## Target 6: Leftmost String Matching

The multi-pattern string operations (`str.replace_many`, `str.find_many`, `str.extract_many`) use an Aho-Corasick automaton that, by default, does not guarantee which overlapping match is chosen. This target adds a `leftmost` parameter that guarantees the leftmost match is selected; when multiple patterns could be the leftmost match, the one appearing first in the `patterns` list wins.

### Requirements

1. **`Expr.str.replace_many(..., leftmost: bool = False)`** — When `leftmost=True`, overlapping matches resolve to the leftmost position, with pattern-order tiebreaking.
   - Signature adds: `leftmost: bool = False` keyword argument.
   - The corresponding `Series.str.replace_many` must also accept the `leftmost` parameter.

2. **`Expr.str.find_many(..., leftmost: bool = False)`** — Same semantics. `leftmost` cannot be used together with `overlapping=True`; doing so must raise `ValueError`.

3. **`Expr.str.extract_many(..., leftmost: bool = False)`** — Same semantics and mutual exclusivity with `overlapping`.

---

## Target 7: Display and Convenience Enhancements

This target bundles three small but broadly useful improvements: a configurable `show()` method for DataFrames and LazyFrames, ordered mode computation, and argument-free single-row access.

### Requirements

1. **`DataFrame.show()` and `LazyFrame.show()`** — A method that prints a formatted table representation to stdout with per-call formatting overrides. The method returns `None`. `LazyFrame.show()` must accept the same parameters (same names, same order, same defaults) as `DataFrame.show()`.
   - `limit: int | None = 5` — number of rows to display. Negative values show all rows except the last `|limit|`. `None` shows all rows. For `LazyFrame`, `limit` must not be `None` (raise `ValueError` if it is).
   - All formatting parameters are keyword-only and default to `None` (inheriting the current global config). The supported formatting parameters are: `ascii_tables`, `decimal_separator`, `thousands_separator`, `float_precision`, `fmt_float`, `fmt_str_lengths`, `fmt_table_cell_list_len`, `tbl_cell_alignment`, `tbl_cell_numeric_alignment`, `tbl_cols`, `tbl_column_data_type_inline`, `tbl_dataframe_shape_below`, `tbl_formatting`, `tbl_hide_column_data_types`, `tbl_hide_column_names`, `tbl_hide_dtype_separator`, `tbl_hide_dataframe_shape`, `tbl_width_chars`, `trim_decimal_zeros`.
   - If both `ascii_tables` and `tbl_formatting` are set simultaneously, raise `TypeError`.

2. **`Expr.mode(*, maintain_order: bool = False)`** and **`Series.mode(*, maintain_order: bool = False)`** — When `maintain_order=True`, the returned mode values preserve their original discovery order in the data.

3. **`DataFrame.row()` without arguments** — When called on a single-row DataFrame, `.row()` (with no `index` or `by_predicate`) returns that row as a tuple. On multi-row DataFrames, raise `ValueError`.

---

## Completion Criteria

- All new classes and functions are importable from their documented paths
- Extension types survive serialization roundtrips (Parquet, IPC, pickle)
- `having()` integrates seamlessly into existing group-by chains
- `LazyFrame.pivot()` produces results consistent with the eager `DataFrame.pivot()`
- Binary slice operations handle negative indices and expression arguments
- Explode parameters produce correct results for all combinations of `empty_as_null` and `keep_nulls`
- Leftmost matching is deterministic with respect to pattern order
- Existing APIs remain unchanged (backward compatibility)
