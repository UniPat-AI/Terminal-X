# ORM Query Builder Development Roadmap

## Overview

The library's query builder is designed around a core principle: every SQL construct should be representable through Rust's type system, with the compiler enforcing query validity at compile time. While the existing DSL covers the majority of standard SQL operations (SELECT, JOIN, WHERE, GROUP BY, ORDER BY), several important SQL features remain accessible only through raw SQL escape hatches.

This release closes that gap in three major directions. First, we plan to add SQL type coercion (`CAST`) and window function support, which are the two most-requested missing DSL features and are critical for analytical and reporting workloads. Second, we aim to make aggregate expressions more flexible by supporting inline modifiers (`DISTINCT`, `FILTER`, `ORDER BY`) that avoid the need for subqueries. Third, we want to improve the ergonomics of common query patterns with combination clause pagination (`LIMIT`/`OFFSET` on `UNION`/`INTERSECT`/`EXCEPT` results).

The existing codebase provides strong foundations for these additions. The `ExpressionMethods` trait in `diesel/src/expression_methods/global_expression_methods.rs` is the standard extension point for adding new DSL methods on all expressions. The `QueryFragment` trait pattern (implementing `walk_ast` to emit SQL) is used consistently throughout the codebase and should be followed for new expression types. The `diesel::dsl` module re-exports all top-level DSL functions and type aliases. The `CombineDsl` trait and `CombinationClause` type in `diesel/src/query_builder/combination_clause.rs` handle UNION/INTERSECT/EXCEPT queries and serve as the extension point for Target 4.

---

## Goals

We are preparing the next major release of the library. The central theme of this release is **expanding the query DSL** with more expressive analytical and type-safe constructs, enabling users to build complex SQL queries entirely through Rust's type system.

The following capabilities are planned for this release:

- **Target 1: CAST Operator** — Users currently have no way to express SQL `CAST(expr AS type)` through the typed DSL; they must fall back to raw SQL for any type coercion.
- **Target 2: Window Functions** — Analytical queries using `RANK()`, `ROW_NUMBER()`, and frame specifications are common in reporting, but the library lacks a type-safe DSL for window expressions.
- **Target 3: Aggregate Expression Modifiers** — Aggregate functions like `COUNT` and `SUM` cannot currently express `DISTINCT`, `FILTER`, or `ORDER BY` clauses within the aggregate call itself.
- **Target 4: Combination Clause Limit & Offset** — `UNION`, `INTERSECT`, and `EXCEPT` queries currently do not support `LIMIT` or `OFFSET`, forcing users to wrap them in subqueries.

---

## Target 1: CAST Operator

Users frequently need to coerce SQL types—converting an integer to text for string operations, or casting between numeric precisions. Currently, the only option is raw SQL via `sql()`, which loses all compile-time type checking. We plan to add a typed `CAST` expression to the DSL.

### Requirements

1. **`diesel/src/expression/cast.rs`** (new file):

Introduce a `Cast<E, ST>` expression type that wraps any expression `E` and a target SQL type `ST`, generating `CAST(expr AS sql_type)` SQL. The type should implement `Expression` (with `SqlType = ST`), `QueryFragment` (emitting `CAST(... AS ...)` via `walk_ast`), `SelectableExpression`, `AppearsOnTable`, and `ValidGrouping` (delegating to the inner expression). The `Cast` type should also implement `QueryId` and `DieselNumericOps`.

Define three traits:

1. **`KnownCastSqlTypeName<DB>`**: Associates a SQL type with its textual name for a specific backend. Has an associated constant `const SQL_TYPE_NAME: &'static str`. Implement blanket delegation for `Nullable<ST>`. Provide implementations for:
   - SQLite backend: `Int4` → `"integer"`, `Int8` → `"bigint"`, `Text` → `"text"`, `Json` → `"json"` (Note: `Jsonb` is a PostgreSQL-only type; do **not** implement `KnownCastSqlTypeName` for `Jsonb` on the SQLite backend)
   - PostgreSQL backend: `Bool` → `"bool"`, `Int2` → `"int2"`, `Int4` → `"int4"`, `Int8` → `"int8"`, `Float` → `"float4"`, `Double` → `"float8"`, `Numeric` → `"numeric"`, `Text` → `"text"`, `Date` → `"date"`, `Interval` → `"interval"`, `Time` → `"time"`, `Timestamp` → `"timestamp"`, `Uuid` → `"uuid"`, `Json` → `"json"`, `Jsonb` → `"jsonb"`

2. **`CastsTo<ST>`**: Marker trait indicating that `Self` can always be safely cast to `ST`. The trait must extend `FallibleCastsTo<ST>`. Implement for common safe conversions: `Int4 → Int8`, `Int4 → Float4`, `Int4 → Float8`, `Int4 → Text`, `Int4 → Bool` (reverse), `Int8 → Float4`, `Int8 → Float8`, `Int8 → Text`, `Float4 → Float8`, `Float4 → Text`, `Float8 → Text`, `Bool → Int4`, `Bool → Text`, `Date → Text`, `Time → Text`, `Json → Text`. (Note: `Jsonb`-related conversions such as `Jsonb → Text` and `Json → Jsonb` are PostgreSQL-only and should be gated behind the `postgres` feature; do **not** implement them unconditionally.) Provide blanket impl for `Nullable<ST1>: CastsTo<Nullable<ST2>>` where `ST1: CastsTo<ST2>`.

3. **`FallibleCastsTo<ST>`**: Marker trait for casts that may fail at runtime (e.g., `Text → Int4`). All `CastsTo` implies `FallibleCastsTo`. Additional fallible-only casts: `Int8 → Int4`, `Float8 → Int4`, `Float8 → Float4`, `Text → Int4`, `Text → Int8`, `Text → Float4`, `Text → Float8`, `Text → Json`, `Text → Jsonb`, `Text → Bool`, `Text → Date`, `Text → Time`. Provide blanket impl for Nullable.

2. **`diesel/src/expression_methods/global_expression_methods.rs`** (modify existing):

Add two new methods to the `ExpressionMethods` trait:

- `fn cast<ST>(self) -> Cast<Self, ST>` where `ST: SingleValue`, `Self::SqlType: CastsTo<ST>` — safe cast
- `fn fallible_cast<ST>(self) -> Cast<Self, ST>` where `ST: SingleValue`, `Self::SqlType: FallibleCastsTo<ST>` — potentially failing cast

Both return `Cast::new(self)`.

3. **`diesel/src/expression/mod.rs`**: Declare and make `cast` module publicly accessible. Add `Cast` to `helper_types` as a type alias: `type Cast<Expr, ST> = cast::Cast<Expr, ST>`.

4. **`diesel/src/dsl.rs`** (or equivalent): Re-export the `Cast` type alias so users can reference it as `diesel::dsl::Cast<_, _>`.

---

## Target 2: Window Functions

Window functions (`RANK()`, `ROW_NUMBER()`, `DENSE_RANK()`, etc.) are essential for analytical queries. They operate over a "window" of rows defined by `PARTITION BY`, `ORDER BY`, and frame specifications. We plan to add a complete type-safe DSL for constructing window function expressions.

### Requirements

1. **`diesel/src/expression/functions/window_functions.rs`** (new file):

Define the following window-only SQL functions. Use the `define_sql_function!` macro (or define equivalent struct-based implementations manually) to create each function. Each function should be accessible from `diesel::dsl`:

- `row_number() -> BigInt`
- `rank() -> BigInt`
- `dense_rank() -> BigInt`
- `percent_rank() -> Double`
- `cume_dist() -> Double`
- `ntile(num_buckets: Integer) -> Integer`

These are "window-only" functions — they can only appear inside a window expression (i.e., with an `OVER` clause). You must also define an `IsWindowFunction` marker trait and implement it for each of the above function types, so the type system can enforce that these functions always appear with an `OVER` clause.

2. **`diesel/src/expression/functions/aggregate_expressions/over_clause.rs`** (new file):

Define an `OverClause` type that represents the `OVER(...)` SQL clause. This type wraps a partition-by clause, an order-by clause, and an optional frame specification. It implements `QueryFragment` to emit the `OVER(PARTITION BY ... ORDER BY ... frame_spec)` SQL. The `OverClause` must also implement `Expression`, `SelectableExpression`, `AppearsOnTable`, and `ValidGrouping` (window expressions are `NonAggregate`).

3. **`diesel/src/expression/functions/aggregate_expressions/partition_by.rs`** (new file):

Define a `PartitionByClause<Expr>` wrapper that emits `PARTITION BY expr` SQL.

4. **`diesel/src/expression/functions/aggregate_expressions/frame_clause.rs`** (new file):

Implement SQL frame specification types and traits. Define frame mode types `Rows`, `Range`, and `Groups` (all in `diesel::dsl::frame`). Define frame bound types `UnboundedPreceding`, `UnboundedFollowing`, `CurrentRow`. Define exclusion types `ExcludeCurrentRow`, `ExcludeGroup`, `ExcludeTies`, `ExcludeNoOthers`.

Provide a `FrameClauseDsl` trait with methods:
- `frame_start_with(self, start)` — `ROWS/RANGE/GROUPS start_bound`
- `frame_between(self, start, end)` — `ROWS/RANGE/GROUPS BETWEEN start AND end`
- `frame_start_with_exclusion(self, start, exclusion)` — with EXCLUDE clause
- `frame_between_with_exclusion(self, start, end, exclusion)` — BETWEEN with EXCLUDE

`FrameClauseDsl` must be re-exported to `diesel::prelude` (in the same way as `WindowExpressionMethods` and `AggregateExpressionMethods`).

Provide a `FrameBoundDsl` trait on integers with methods:
- `fn preceding(self)` — `N PRECEDING`
- `fn following(self)` — `N FOLLOWING`

5. **`diesel/src/expression_methods/mod.rs`** (modify existing):

Add the `WindowExpressionMethods` trait to the public API. This trait is implemented for any aggregate or window function expression and provides:

- `fn over(self) -> OverClause<...>` — bare `OVER()` (entire result set)
- `fn partition_by<E>(self, expr: E) -> OverClause<...>` — `OVER(PARTITION BY expr)`
- `fn window_order<E>(self, expr: E) -> OverClause<...>` — `OVER(ORDER BY expr)` (also callable on result of `partition_by`)
- `fn frame_by<F>(self, frame: F) -> OverClause<...>` — attach a frame clause (also callable on result of `partition_by` or `window_order`)

The type system should ensure that window-only functions (marked with `IsWindowFunction`) can only be used with an `OVER` clause — attempting to use `rank()` directly in a select without `.over()`, `.partition_by()`, etc. should be a compile-time error.

6. **`diesel/src/expression/functions/mod.rs`**: Declare and export the new submodules `window_functions` and `aggregate_expressions`.

7. **`diesel/src/dsl.rs`**: Re-export window functions (`rank`, `row_number`, `dense_rank`, `percent_rank`, `cume_dist`, `ntile`) and the `frame` module from `diesel::dsl`.

---

## Target 3: Aggregate Expression Modifiers

Standard SQL allows aggregate functions to include inline modifiers: `COUNT(DISTINCT col)`, `SUM(col) FILTER (WHERE condition)`, and `COUNT(col ORDER BY other_col)`. Currently, `DISTINCT` requires wrapping the entire query in a subquery. We plan to add these modifiers directly to aggregate function calls.

### Requirements

1. **`diesel/src/expression/functions/aggregate_expressions/`** (extend the module from Target 2):

Define an `AggregateExpressionMethods` trait accessible from `diesel::expression_methods` (and `diesel::prelude`). This trait is implemented for aggregate function expressions (e.g., `count(...)`, `sum(...)`, `avg(...)`) and provides:

- `fn aggregate_distinct(self) -> ...` — wraps the aggregate to produce `COUNT(DISTINCT col)` or `SUM(DISTINCT col)`. Emits the `DISTINCT` keyword before the expression inside the aggregate parentheses.
- `fn aggregate_all(self) -> ...` — explicit `ALL` modifier (the SQL default). Emits `ALL` keyword.
- `fn aggregate_filter<P>(self, predicate: P) -> ...` where `P` is a boolean expression — produces `COUNT(col) FILTER (WHERE predicate)`. This is NOT supported on MySQL.
- `fn aggregate_order<E>(self, expr: E) -> ...` — produces `COUNT(col ORDER BY expr)` within the aggregate call.

---

## Target 4: Combination Clause Limit & Offset

`UNION`, `INTERSECT`, and `EXCEPT` queries currently support `ORDER BY` (via `positional_order_by`) but not `LIMIT` or `OFFSET`. Users who need pagination over combined result sets must use raw SQL or nest the combination in a subquery. We plan to extend `CombinationClause` to support these clauses directly.

### Requirements

1. **`diesel/src/query_builder/combination_clause.rs`** (modify existing):

Extend the `CombinationClause` struct to carry `Order`, `LimitOffset` type parameters (defaulting to `NoOrderClause` and `LimitOffsetClause<NoLimitClause, NoOffsetClause>`).

Implement the standard DSL traits on `CombinationClause`:
- `LimitDsl` — `fn limit(self, limit: i64) -> ...` producing `... LIMIT N`
- `OffsetDsl` — `fn offset(self, offset: i64) -> ...` producing `... OFFSET N`
- The existing `PositionalOrderDsl` should continue to work

Update `QueryFragment` implementation to emit the combination query followed by ORDER BY, LIMIT, and OFFSET clauses in the correct SQL order.

Ensure that `.limit()`, `.offset()`, and `.positional_order_by()` can be chained in any order on the result of `.union()`, `.intersect()`, `.except()`, and their `_all` variants.

---

## Completion Criteria

- All new types are importable from their documented module paths
- `ExpressionMethods::cast()` and `fallible_cast()` compile and produce correct `CAST(... AS ...)` SQL
- Window functions produce correct `OVER(PARTITION BY ... ORDER BY ... frame)` SQL
- Window-only functions (e.g., `rank()`) cannot be used without an `OVER` clause (compile-time enforcement)
- Aggregate modifiers (`aggregate_distinct`, `aggregate_filter`, etc.) produce correct SQL
- `UNION`/`INTERSECT`/`EXCEPT` queries support `.limit()` and `.offset()`
- Existing APIs remain backward compatible — no breakage of current public interfaces
