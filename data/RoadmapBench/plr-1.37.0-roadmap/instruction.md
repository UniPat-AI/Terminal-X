# High-Performance DataFrame Library Development Roadmap

## Overview

This library is a high-performance, in-memory DataFrame engine designed for fast analytical workloads. Its Python API wraps a compiled Rust core, providing expressive lazy evaluation, predicate pushdown, and columnar execution. The library is progressively expanding its query surface — adding new aggregation primitives, improving its partitioned-write pipeline, and enriching expression-level metadata facilities.

---

## Goals

Our primary goal for this release is to introduce a unified `PartitionBy` configuration object that replaces the current collection of specialized partitioning classes (`PartitionByKey`, `PartitionMaxSize`, `PartitionParted`). The new API consolidates key-based partitioning, size-based splitting, and custom file path routing into a single, composable interface. This simplification reduces cognitive overhead and makes the partitioned-write pipeline easier to extend in future releases.

In parallel, we plan to land several independent expression-level and API enhancements: ordering-aware aggregation methods (`min_by` / `max_by`), hashable expression metadata (enabling expressions to be used as dictionary keys and set members), a new `null_on_oob` safety parameter for index-based element access, and convenience additions to the Series and Array namespaces. These are self-contained and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Unified Partitioned-Write API** — A single `PartitionBy` class that replaces three separate partitioning strategies
- **Target 2: Ordering Aggregations (`min_by` / `max_by`)** — Aggregate by value while ordering by a different column
- **Target 3: Expression Meta Hashing** — Make expression metadata hashable so expressions can live in sets and dicts
- **Target 4: Out-of-Bounds Safety for `get`** — Add `null_on_oob` parameter to control error-vs-null behavior on index access
- **Target 5: Series & Namespace API Additions** — `Series.sql()`, `collect_all(lazy=…)`, `Series.arr.mean()`

---

## Target 1: Unified Partitioned-Write API

The library currently offers three separate classes for partitioned file output: one for key-based partitioning, one for size-based splitting, and one for pre-sorted data. Users must choose the right class up front, and the three share no common configuration surface. We plan to unify them into a single `PartitionBy` class that supports key-based partitioning, row-count limits, byte-size limits, and custom file-path routing — all as orthogonal, composable options on one object.

Once implemented, users can write `lf.sink_parquet(PartitionBy("out/", key="year", max_rows_per_file=1000))` instead of choosing between multiple classes. The old classes should still exist but emit deprecation warnings pointing to `PartitionBy`.

### Requirements

1. **`FileProviderArgs` dataclass** — importable from `polars.io.partition` and from `polars` top-level (`from polars import FileProviderArgs`).
   - A `dataclass` with `kw_only=True`.
   - Fields: `index_in_partition: int` (0-based index of the file within its partition), `partition_keys: DataFrame` (single-row DataFrame with the partition key values).

2. **`PartitionBy` class** — importable from `polars.io.partition` and from `polars` top-level (`from polars import PartitionBy`).
   - Constructor signature: `PartitionBy(base_path, *, file_path_provider=None, key=None, include_key=None, max_rows_per_file=None, approximate_bytes_per_file="auto")`.
   - `base_path`: `str | Path` — base output directory.
   - `file_path_provider`: optional callable `Callable[[FileProviderArgs], str | Path | IO[bytes] | IO[str]]` for custom output paths. Receives a `FileProviderArgs` instance.
   - `key`: `str | Expr | Sequence[str | Expr] | Mapping[str, Expr] | None` — expressions to partition by.
   - `include_key`: `bool | None` — whether to include partition key columns in output files. Only valid when `key` is set.
   - `max_rows_per_file`: `int | None` — maximum rows per output file.
   - `approximate_bytes_per_file`: `int | Literal["auto"] | None` — approximate byte size limit per file, measured as estimated in-memory DataFrame size. Default is `"auto"`.
   - **Validation rules:**
     - If all of `key`, `max_rows_per_file` are `None` AND `approximate_bytes_per_file` is `"auto"`, raise `ValueError` with message containing `"at least one of ('key', 'max_rows_per_file', 'approximate_bytes_per_file') must be specified for PartitionBy"`.
     - If `key` is `None` but `include_key` is not `None`, raise `ValueError` with message `"cannot use 'include_key' without specifying 'key'"`.
   - **`approximate_bytes_per_file` resolved values** (accessible via `_pl_partition_by.approximate_bytes_per_file`):
     - When `"auto"` and `max_rows_per_file` is `None`: `4_294_967_295`.
     - When `"auto"` and `max_rows_per_file` is set: `(1 << 64) - 1` (effectively unlimited).
     - When explicitly `None`: `(1 << 64) - 1`.
   - The constructor must emit an unstable warning: `"`PartitionBy` functionality is considered unstable"`.

3. **Sink method integration** — `LazyFrame.sink_parquet()`, `sink_csv()`, `sink_ndjson()`, and `sink_ipc()` must accept `PartitionBy` objects in their `path` parameter (in addition to existing types: `str`, `Path`, `IO[bytes]`, `_SinkDirectory`).

4. **Deprecation of old classes** — `PartitionByKey`, `PartitionMaxSize`, and `PartitionParted` must emit deprecation warnings in their constructors, directing users to use `PartitionBy` instead.

---

## Target 2: Ordering Aggregations (`min_by` / `max_by`)

When users need "the row with the smallest/largest value of column A, but returning column B", they currently must sort-then-head or use window functions. We plan to add dedicated `min_by` and `max_by` methods that express this pattern directly: select the value of the calling expression at the row where the `by` column is minimal/maximal.

For example, given a DataFrame with columns `a` (float) and `b` (string), `pl.col("b").min_by("a")` returns the `b` value from the row where `a` is smallest.

### Requirements

1. **`Expr.min_by(by)` / `Expr.max_by(by)`** — new methods on the `Expr` class, decorated as unstable.
   - `by`: `IntoExpr` — the column used to determine the smallest/largest element. Accepts expression input; strings are parsed as column names.
   - Returns an `Expr` representing the aggregation.
   - Semantics: `min_by` finds the row where `by` is minimal and returns the calling expression's value at that row. `max_by` finds the row where `by` is maximal.

2. **`Series.min_by(by)` / `Series.max_by(by)`** — new methods on the `Series` class, decorated as unstable.
   - `by`: `IntoExpr` — same semantics as the `Expr` variants.
   - Returns a scalar value (not a Series).

---

## Target 3: Expression Meta Hashing

The expression metadata namespace (`Expr.meta`) provides structural introspection — checking expression equality, extracting output names, etc. Currently, meta objects cannot be hashed, which prevents using them as dictionary keys or storing them in sets. We plan to make `Expr.meta` hashable, add string representations, provide a way to recover the original expression, and improve the error message when users accidentally try to hash a bare `Expr`.

### Requirements

1. **`Expr.__hash__`** — override to raise `TypeError` with the message: `f"unhashable type: 'Expr'\n\nConsider hashing '{self}.meta'."` (where `{self}` is the string representation of the expression). This guides users toward the correct hashable interface.

2. **`ExprMetaNameSpace.__hash__`** — make `Expr.meta` objects hashable. Two structurally equal expression meta objects must produce the same hash.

3. **`ExprMetaNameSpace.__str__`** — return a human-readable string representation that ends with `.meta`.

4. **`ExprMetaNameSpace.__repr__`** — return a detailed representation that contains `.meta`.

5. **`ExprMetaNameSpace.as_expression()`** — return the original `Expr` that this meta namespace was derived from.

6. **Behavioral contract**: two `Expr.meta` objects that are structurally equal (same expression tree) must hash to the same value, so they deduplicate correctly in sets. For instance, `{pl.col("a").meta, pl.col("a").meta}` should have length 1, and `{pl.col("a").meta, (pl.col("b") + 1).meta, (pl.col("b") + 2).meta}` should have length 3.

---

## Target 4: Out-of-Bounds Safety for `get`

`Expr.get(index)` currently raises an error when the index is out of bounds. For use cases where out-of-bounds access is expected (e.g., `.get(0)` on a filtered group that may be empty), we plan to add a `null_on_oob` parameter that returns `null` instead of raising.

### Requirements

1. **`Expr.get(index, *, null_on_oob=False)`** — add a keyword-only `null_on_oob: bool = False` parameter.
   - When `null_on_oob=True`: out-of-bounds indices produce `null` instead of an error.
   - When `null_on_oob=False` (default): out-of-bounds indices raise `OutOfBoundsError` (importable from `polars.exceptions`). The error message should contain `"gather indices are out of bounds"`.
   - Negative indexing is supported (add a note in the docstring that negative indexing is supported).

---

## Target 5: Series & Namespace API Additions

Several small but useful API additions round out this release: a `sql` method on Series for query convenience, a `lazy` mode for `collect_all`, and a missing `mean` aggregation in the array namespace.

### Requirements

1. **`Series.sql(query, *, table_name="self")`** — execute a SQL query against the calling Series.
   - `query`: `str` — the SQL query. The calling Series is available as a table with the name given by `table_name` (default `"self"`).
   - `table_name`: `str` — optional explicit table name (default `"self"`).
   - Returns a `DataFrame`.

2. **`pl.collect_all(lazy_frames, ..., lazy=False)`** — add a `lazy: bool = False` keyword parameter.
   - When `lazy=True`: return a `LazyFrame` instead of `list[DataFrame]`. This is intended for pipelines where all inputs sink to disk. The parameter is marked as unstable.
   - When `lazy=False` (default): existing behavior (returns `list[DataFrame]`).

3. **`Series.arr.mean()`** — compute the mean of values within each sub-array of an Array-typed Series.
   - Returns a `Series` of `Float64`.
   - Null handling: a null sub-array produces a null output. Within each sub-array, null elements are ignored (mean is computed over non-null values only); a sub-array where all elements are null produces null.
   - Example: `pl.Series("a", [[1, 2], [4, 3]], dtype=pl.Array(pl.Int64, 2)).arr.mean()` returns `[1.5, 3.5]`.
   - Add `mean()` to the `ArrayNameSpace` class (`Series.arr.mean()`) so it is accessible at the Series level, consistent with other aggregation methods such as `min()`, `max()`, and `sum()`.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- `PartitionBy` accepted by all four sink methods (`sink_parquet`, `sink_csv`, `sink_ndjson`, `sink_ipc`)
- Old partitioning classes emit deprecation warnings
- `Expr.meta` objects usable in sets and as dict keys
- `Expr.get(null_on_oob=True)` returns null on out-of-bounds instead of raising
- Existing APIs remain unchanged (backward compatibility)
