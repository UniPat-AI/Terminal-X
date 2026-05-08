# ORM & Query Builder Development Roadmap

## Overview

This release focuses on three complementary goals. First, we want to give application developers observability into what the library does at the connection level — every query, transaction begin/commit/rollback — so they can integrate with their logging and monitoring infrastructure. Second, we are extending the query DSL to cover SQL constructs that users currently have to express through raw strings. Third, we are improving the ergonomics of common workflows around SQLite serialization and data insertion.

Several smaller improvements are also part of this release. The `define_sql_function!` macro modernizes the way custom SQL functions are declared, producing cleaner type aliases instead of helper modules. And a new `skip_insertion` attribute simplifies working with database-generated columns.

The existing `SimpleConnection::batch_execute` method in `src/connection/mod.rs` and the `Connection` trait show how connection-level operations are structured. The `sql_function!` macro in `src/expression/functions/mod.rs` is the predecessor of the new `define_sql_function!` macro and can serve as a reference for its usage patterns.

---

## Goals

We are preparing the next release of the library. The central theme of this release is strengthening the developer experience around query composition, connection observability, and data portability.

The following capabilities are planned for this release:

- **Target 1: Connection Instrumentation** — Users currently have no built-in way to log or measure queries; we plan to add a hook-based instrumentation system.
- **Target 2: CASE WHEN SQL Expression** — The query DSL lacks conditional branching; we plan to add `CASE WHEN ... THEN ... ELSE ... END` support.
- **Target 3: SQLite Database Serialization** — There is no way to snapshot or transfer an in-memory SQLite database; we plan to add serialize/deserialize methods.
- **Target 4: `define_sql_function!` Macro** — The existing `sql_function!` macro generates helper types that conflict with newer type-inference features; we plan to introduce an improved replacement.
- **Target 5: Skip Insertion Field Attribute** — Struct fields that map to generated database columns must currently be manually excluded; we plan to add a derive attribute that skips them automatically.

---

## Target 1: Connection Instrumentation

Application developers need visibility into what queries the library executes, how long transactions take, and whether operations succeed or fail. Currently, the only way to observe connection activity is to enable database-level logging, which is not always available or practical. We plan to add a composable instrumentation system that lets users attach callbacks to any connection.

### Requirements

1. **`src/connection/instrumentation.rs`** (new file):

Introduce a trait `Instrumentation` with a single required method:

```
fn on_connection_event(&mut self, event: InstrumentationEvent<'_>);
```

This trait must be implemented for any closure `F` where `F: FnMut(InstrumentationEvent<'_>) + Send + 'static`, for `Box<dyn Instrumentation>`, and for `Option<T> where T: Instrumentation`.

Introduce an enum `InstrumentationEvent<'a>` (marked `#[non_exhaustive]`) with the following variants:

- `StartEstablishConnection { url: &'a str }` — emitted before a connection is opened
- `FinishEstablishConnection { url: &'a str, error: Option<&'a ConnectionError> }` — emitted after a connection attempt completes
- `StartQuery { query: &'a dyn DebugQuery }` — emitted before a query is executed
- `CacheQuery { sql: &'a str }` — emitted when a prepared statement is added to the cache
- `FinishQuery { query: &'a dyn DebugQuery, error: Option<&'a crate::result::Error> }` — emitted after a query completes
- `BeginTransaction { depth: NonZeroU32 }` — emitted before a transaction begins (depth 1 = top-level)
- `CommitTransaction { depth: NonZeroU32 }` — emitted before a commit
- `RollbackTransaction { depth: NonZeroU32 }` — emitted before a rollback

All variants and the enum itself should be `#[non_exhaustive]`.

Introduce a helper trait `DebugQuery: Debug + Display` for opaque query representations.

Provide two module-level functions:

- `set_default_instrumentation(default: fn() -> Option<Box<dyn Instrumentation>>) -> QueryResult<()>` — sets a global constructor that every new connection will use
- `get_default_instrumentation() -> Option<Box<dyn Instrumentation>>` — returns an instance from the current global constructor

2. **`src/connection/mod.rs`**: Export `Instrumentation`, `InstrumentationEvent`, `DebugQuery`, `set_default_instrumentation`, and `get_default_instrumentation` from `diesel::connection`.

3. **`Connection` trait** (in `src/connection/mod.rs`): Add a required method:

```
fn set_instrumentation(&mut self, instrumentation: impl Instrumentation);
```

4. **`SqliteConnection`** (in `src/sqlite/connection/mod.rs`): Implement `set_instrumentation` for `SqliteConnection`. A newly established connection should automatically attach the default instrumentation (if one has been configured via `set_default_instrumentation`). Once instrumented, connection operations emit the corresponding `InstrumentationEvent` variants — for example, `batch_execute("SELECT 1")` emits `StartQuery` followed by `FinishQuery`, while a `transaction(|conn| ...)` emits `BeginTransaction`, the inner query events, and `CommitTransaction` (or `RollbackTransaction` on failure).

### Usage

```rust
use diesel::connection::{set_default_instrumentation, InstrumentationEvent};

// Set up global instrumentation for all new connections
set_default_instrumentation(|| {
    Some(Box::new(|event: InstrumentationEvent<'_>| {
        println!("DB event: {:?}", event);
    }))
}).unwrap();

// Or instrument a specific connection
let mut conn = SqliteConnection::establish(":memory:").unwrap();
conn.set_instrumentation(|event: InstrumentationEvent<'_>| {
    log::info!("Query event: {:?}", event);
});
```

---

## Target 2: CASE WHEN SQL Expression

The query DSL currently has no way to express conditional logic within a `SELECT` clause. Users must resort to raw SQL strings for `CASE WHEN ... THEN ... ELSE ... END` expressions. We plan to add first-class support for this SQL construct.

### Requirements

1. **`src/expression/case_when.rs`** (new file):

Provide a public function:

```
pub fn case_when<C, T, ST>(condition: C, if_true: T) -> helper_types::case_when<C, T, ST>
```

where `C: Expression` with a boolean SQL type, `T: AsExpression<ST>`, and `ST: SqlType + TypedExpressionType`.

The returned `CaseWhen` struct supports two builder methods:

- `.when(condition, if_true)` — adds another `WHEN ... THEN ...` branch, returning a new `CaseWhen`
- `.otherwise(else_value)` — sets the `ELSE` clause, changing the return SQL type from `Nullable<ST>` to `ST`

Without `.otherwise()`, the expression's SQL type is `Nullable<ST>` (since SQL `CASE` without `ELSE` returns `NULL` when no condition matches). With `.otherwise()`, the SQL type is `ST`.

The generated SQL should be: `CASE WHEN {cond1} THEN {val1} WHEN {cond2} THEN {val2} ... ELSE {else_val} END`.

Implement `QueryFragment` for all supported backends (including SQLite).

2. **`src/expression/mod.rs`**: Add `mod case_when;` and re-export the `case_when` function via `diesel::dsl::case_when`.

3. **`src/expression/helper_types.rs`**: Add type aliases `case_when<C, T, ST>`, `When<W, C, T>`, and `Otherwise<W, E>`.

### Usage

```rust
use diesel::dsl::case_when;

// Basic conditional: returns Some(id) for matching rows, None otherwise
let results: Vec<(i32, Option<i32>)> = users
    .select((id, case_when(name.eq("Sean"), id)))
    .load(conn)
    .unwrap();
// → [(1, Some(1)), (2, None)]

// With ELSE clause: returns non-nullable result
let results: Vec<(i32, i32)> = users
    .select((id, case_when(name.eq("Sean"), id).otherwise(0)))
    .load(conn)
    .unwrap();
// → [(1, 1), (2, 0)]
```

---

## Target 3: SQLite Database Serialization

Users working with in-memory SQLite databases currently have no way to take a snapshot of the database state or transfer it between connections. We plan to add serialization and deserialization support using SQLite's native serialize API.

### Requirements

1. **`src/sqlite/connection/serialized_database.rs`** (new file):

Introduce a `SerializedDatabase` struct that represents a serialized snapshot of an SQLite database. It must:

- Provide `fn as_slice(&self) -> &[u8]` to access the serialized bytes
- Implement `Deref<Target = [u8]>` (delegating to `as_slice`)
- Properly manage the memory of the underlying serialized data (the buffer is allocated by SQLite's C API and must be freed when the struct is dropped)
- Derive or implement `Debug`

2. **`src/sqlite/connection/mod.rs`**: Export `SerializedDatabase` and add two methods to `SqliteConnection`:

- `pub fn serialize_database_to_buffer(&mut self) -> SerializedDatabase` — serializes the current in-memory database state into a byte buffer
- `pub fn deserialize_readonly_database_from_buffer(&mut self, data: &[u8]) -> QueryResult<()>` — loads a serialized byte buffer as a read-only in-memory database

A serialize/deserialize roundtrip must preserve all data in the database.

### Usage

```rust
let conn = &mut SqliteConnection::establish(":memory:").unwrap();
// ... populate database with tables and data ...

// Snapshot the current database state
let snapshot: SerializedDatabase = conn.serialize_database_to_buffer();
let bytes: &[u8] = snapshot.as_slice();

// Restore into another connection
let conn2 = &mut SqliteConnection::establish(":memory:").unwrap();
conn2.deserialize_readonly_database_from_buffer(bytes).unwrap();
// conn2 now contains a read-only copy of the original database
```

---

## Target 4: `define_sql_function!` Macro

The existing `sql_function!` macro generates a module with the same name as the function, which creates a name collision when used with newer type-inference features. We plan to introduce `define_sql_function!` as a replacement that generates a cleaner type alias instead.

### Requirements

1. **`diesel_derives/src/lib.rs`**: Add a new `#[proc_macro] pub fn define_sql_function(input: TokenStream) -> TokenStream` entry point.

The key difference from the legacy `sql_function!`:

- **Helper type**: Instead of generating a module `fn_name` containing `pub type HelperType<X> = ...`, generate a type alias `pub type fn_name<X> = ...` directly at the call site's scope.
- **SQLite registration**: For SQLite custom functions, generate the `register_impl` and `register_nondeterministic_impl` functions inside a `{fn_name}_utils` module (instead of inside the `{fn_name}` module).

For example:

```
define_sql_function!(fn add_mul(x: Integer, y: Integer, z: Double) -> Double);
```

generates (conceptually):

```
pub fn add_mul<X, Y, Z>(x: X, y: Y, z: Z) -> add_mul<X, Y, Z> { ... }
pub type add_mul<X, Y, Z> = ...;

#[cfg(feature = "sqlite")]
pub(crate) mod add_mul_utils {
    pub fn register_impl<Conn>(conn: &mut Conn, f: impl FnMut(i32, i32, f64) -> f64) -> QueryResult<()> { ... }
}
```

Also deprecate the existing `sql_function!` macro with a deprecation message pointing to `define_sql_function!`.

2. **`src/expression/functions/mod.rs`**: Re-export `define_sql_function` from `diesel_derives` so users can access it as `diesel::define_sql_function!`.

---

## Target 5: Skip Insertion Field Attribute

When using `#[derive(Insertable)]`, all fields of the struct are included in the generated `INSERT` statement. For columns that are `GENERATED ALWAYS AS ...` in the database, this causes an error because the database does not allow inserting into generated columns. We plan to add a field-level attribute `#[diesel(skip_insertion)]` that excludes the annotated field from the insertion.

### Requirements

Add support for a `#[diesel(skip_insertion)]` field-level attribute in the `Insertable` derive macro. When a struct field is annotated with this attribute, the generated `INSERT` statement must exclude that field's column.

This attribute must be parsed as part of the existing `#[diesel(...)]` attribute system in the derive macro crate (`diesel_derives`). The `Insertable` derive expansion must detect and respect this attribute.

The struct can still derive `Queryable` and `Selectable` normally — only the insertion is affected.

### Usage

```rust
#[derive(Insertable)]
#[diesel(table_name = user_with_generated)]
struct NewUser {
    first_name: String,
    last_name: String,
    #[diesel(skip_insertion)]
    full_name: String,  // GENERATED ALWAYS AS (first_name || ' ' || last_name) STORED
}
```

Inserting `NewUser` generates `INSERT INTO user_with_generated (first_name, last_name) VALUES (?, ?)` — the `full_name` column is omitted, allowing the database to compute it automatically.

---

## Completion Criteria

- All new types importable from their documented paths (`diesel::connection::Instrumentation`, `diesel::dsl::case_when`, `diesel::sqlite::SerializedDatabase`, `diesel::define_sql_function!`)
- Existing APIs remain backward compatible
- `InstrumentationEvent` variants are `#[non_exhaustive]`
- `case_when` generates correct SQL for all three supported backends
- SQLite serialization roundtrip preserves all data
- `define_sql_function!` functions produce the same SQL as `sql_function!` functions
- `#[diesel(skip_insertion)]` fields are excluded from INSERT but present in SELECT
