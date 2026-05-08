# ORM Query Compiler & Driver Adapter Development Roadmap

## Overview

This library is a TypeScript-based ORM that provides type-safe database access through a schema-first approach. Its architecture is currently undergoing a fundamental shift: replacing the standalone Rust-based query engine with a pure TypeScript query compiler that interprets query plans directly through driver adapters.

---

## Goals

Our primary goal in this release is to advance the query compiler architecture by building its core runtime infrastructure: a data mapping layer that transforms raw database results into typed application objects, an enhanced query rendering pipeline with support for batch operations and recursive parameter evaluation, and a structured error system that converts low-level driver errors into user-facing diagnostics with standardized error codes. These components work together to enable the query compiler to handle real workloads end-to-end without falling back to the Rust engine.

In parallel, we plan to expand the driver adapter ecosystem with a new SQLite adapter based on the `better-sqlite3` library, and to refactor error handling across all existing driver adapters (PostgreSQL, Neon, LibSQL, Cloudflare D1) to use a consistent, structured error conversion pattern rather than ad-hoc inline checks.

The following capabilities are planned for this release:

- **Target 1: better-sqlite3 Driver Adapter** — A new driver adapter package enabling native JavaScript SQLite access through the `better-sqlite3` library
- **Target 2: Structured Driver Adapter Error Handling** — A consistent error type system and conversion pattern across all driver adapters
- **Target 3: Query Compiler Runtime Enhancements** — Core interpreter improvements including data mapping, batch rendering, and recursive parameter evaluation
- **Target 4: User-Facing Error & Tracing Infrastructure** — Error code translation from driver adapter errors to ORM-level diagnostics, plus an observability layer for query execution

---

## Target 1: better-sqlite3 Driver Adapter

Users who want to interact with SQLite databases using a JS-native synchronous driver currently have no adapter option. The existing SQLite support requires the Rust engine or the LibSQL adapter (which targets Turso/LibSQL specifically). We plan to create a new adapter package that wraps the popular `better-sqlite3` library, providing synchronous SQLite access through the standard driver adapter interface.

A typical usage pattern would be: create an adapter factory with a database URL (including `":memory:"` for in-memory databases), call `connect()` to obtain a driver adapter instance, then use `queryRaw` and `executeRaw` for SQL operations, with full transaction support via `startTransaction`.

### Requirements

1. **Package structure**: Create a new package `@prisma/adapter-better-sqlite3` with the following exports from its index module:
   - `PrismaBetterSQLite3` — the main export, which is a re-export of the adapter factory class (aliased from the internal name `PrismaBetterSQLite3AdapterFactory`)

2. **Adapter factory** (`PrismaBetterSQLite3AdapterFactory`): Implements the `SqlMigrationAwareDriverAdapterFactory` interface from `@prisma/driver-adapter-utils`.
   - Constructor accepts a configuration object with fields:
     - `url`: a string — either `":memory:"` or a file path (e.g., `"file:./test.db"`)
     - `shadowDatabaseURL` (optional): same format as `url`, defaults to `":memory:"` when not provided
     - Plus any options from the `better-sqlite3` `Options` type
   - `provider` property: `"sqlite"`
   - `adapterName` property: the package name from package.json
   - `connect()`: returns a `Promise<SqlDriverAdapter>` — creates a new `better-sqlite3` Database instance and wraps it in a `PrismaBetterSQLite3Adapter`
   - `connectToShadowDb()`: returns a `Promise<SqlDriverAdapter>` — uses `shadowDatabaseURL` (or `":memory:"`) as the database path
   - The underlying database instance must be configured so that integer values are returned as BigInt (enabling safe handling of large integers)

3. **Adapter** (`PrismaBetterSQLite3Adapter`): Implements `SqlDriverAdapter`, extends the queryable base class.
   - `provider`: `"sqlite"`
   - `executeScript(script: string)`: executes raw SQL using `client.exec(script)`
   - `startTransaction(isolationLevel?)`:
     - If `isolationLevel` is provided and is not `"SERIALIZABLE"`, throws a `DriverAdapterError` with kind `"InvalidIsolationLevel"`
     - Ensures serial transaction execution (only one active transaction at a time)
     - Returns a `BetterSQLite3Transaction` instance
   - `dispose()`: closes the database connection

4. **Queryable base class** (`BetterSQLite3Queryable`):
   - `provider`: `"sqlite"`
   - `adapterName`: package name
   - `queryRaw(query: SqlQuery)`: executes a parameterized SQL query, returns `SqlResultSet` with `columnNames`, `columnTypes`, and `rows` (mapped through the conversion layer)
   - `executeRaw(query: SqlQuery)`: executes a statement, returns the number of `changes`
   - For non-reader statements (e.g., INSERT/UPDATE/DELETE), `queryRaw` should return empty columns and values
   - Errors are caught and re-thrown as `DriverAdapterError` using the error conversion function

5. **Transaction class** (`BetterSQLite3Transaction`): Extends the queryable, implements the `Transaction` interface.
   - `commit()`: releases the transaction lock, returns resolved promise
   - `rollback()`: releases the transaction lock, returns resolved promise

6. **Type conversion** (`conversion.ts`): SQLite column type mapping functions.
   - `getColumnTypes(declaredTypes, rows)`: Maps declared SQL types to `ColumnType` enum values using `mapDeclType`, then infers types from first non-null values for any columns where the declared type is null or unrecognized using this JS-type-to-ColumnType mapping: `typeof value === "string"` → `Text`, `typeof value === "bigint"` → `Int64`, `typeof value === "boolean"` → `Boolean`, `typeof value === "number"` → `UnknownNumber`, `value instanceof ArrayBuffer` or `Buffer` → `Bytes`. Falls back to `Int32` if no non-null value is found.
   - `mapDeclType(declType)`: Maps SQL type strings (case-insensitive) to `ColumnTypeEnum` values:
     - `DECIMAL` → `Numeric`
     - `FLOAT` → `Float`
     - `DOUBLE`, `DOUBLE PRECISION`, `NUMERIC`, `REAL` → `Double`
     - `TINYINT`, `SMALLINT`, `MEDIUMINT`, `INT`, `INTEGER`, `SERIAL`, `INT2` → `Int32`
     - `BIGINT`, `UNSIGNED BIG INT`, `INT8` → `Int64`
     - `DATETIME`, `TIMESTAMP` → `DateTime`
     - `TIME` → `Time`; `DATE` → `Date`
     - `TEXT`, `CLOB`, `CHARACTER`, `VARCHAR`, `VARYING CHARACTER`, `NCHAR`, `NATIVE CHARACTER`, `NVARCHAR` → `Text`
     - `BLOB` → `Bytes`; `BOOLEAN` → `Boolean`; `JSONB` → `Json`
     - Empty string or null → `null`
   - `mapRow(row, columnTypes)`: Transforms a raw row array:
     - `ArrayBuffer`/`Buffer` → `Array.from(new Uint8Array(value))`
     - Non-integer numbers with Int32/Int64 column type → `Math.trunc(value)`
     - Numeric/BigInt DateTime values → `new Date(Number(value)).toISOString()`
     - `bigint` → `.toString()`
   - `mapQueryArgs(args, argTypes)`: Transforms query arguments:
     - `Int32` argType → `Number.parseInt(arg)`
     - `Float`/`Double` argType → `Number.parseFloat(arg)`
     - `boolean` → `1` or `0` (SQLite has no native boolean)
     - `Date` → ISO string with `T` replaced by space and milliseconds removed
     - `Uint8Array` → `Buffer.from(arg)`

7. **Error conversion** (`errors.ts`): `convertDriverError(error)` function that maps `better-sqlite3` error codes to `DriverAdapterError` objects:
   - `SQLITE_BUSY` → `{ kind: "SocketTimeout" }`
   - `SQLITE_CONSTRAINT_UNIQUE` / `SQLITE_CONSTRAINT_PRIMARYKEY` → `{ kind: "UniqueConstraintViolation", fields: [...] }` (fields parsed from error message after `"constraint failed: "` — the message format is `"table.column"`, so split on `"."` and take the last segment as the column name, e.g., `"users.email"` → `["email"]`)
   - `SQLITE_CONSTRAINT_NOTNULL` → `{ kind: "NullConstraintViolation", fields: [...] }` (same parsing as above: extract column name from `"table.column"` format)
   - `SQLITE_CONSTRAINT_FOREIGNKEY` / `SQLITE_CONSTRAINT_TRIGGER` → `{ kind: "ForeignKeyConstraintViolation", constraint: { foreignKey: {} } }`
   - Message starting with `"no such table"` → `{ kind: "TableDoesNotExist", table: ... }`
   - Message starting with `"no such column"` or containing `"has no column named "` → `{ kind: "ColumnNotFound", column: ... }`
   - If error lacks `code` (string) or `message` (string) properties, re-throw as-is

---

## Target 2: Structured Driver Adapter Error Handling

Currently, each driver adapter handles database errors with inline ad-hoc checks in the `onError` method, only mapping to a generic passthrough error object. This makes it impossible for higher layers (like the query compiler) to programmatically react to specific error conditions. We plan to introduce a comprehensive set of structured error types in the driver adapter utilities, then refactor each adapter to extract error conversion into a dedicated function that maps database-specific error codes to these structured types.

After this change, calling an adapter's `onError` would produce a `DriverAdapterError` with a typed `cause` that higher layers can switch on — for example, to translate a `UniqueConstraintViolation` into a user-facing `P2002` error.

### Requirements

1. **Extended Error types** in `@prisma/driver-adapter-utils` (`types.ts`): Add the following new variants to the `Error` union type (in addition to the existing `GenericJs`, `UnsupportedNativeDataType`, `InvalidIsolationLevel`, `postgres`, `sqlite`, `mysql` variants):
   - `{ kind: "LengthMismatch", column?: string }`
   - `{ kind: "UniqueConstraintViolation", fields: string[] }`
   - `{ kind: "NullConstraintViolation", fields: string[] }`
   - `{ kind: "ForeignKeyConstraintViolation", constraint?: { fields: string[] } | { index: string } | { foreignKey: {} } }`
   - `{ kind: "DatabaseDoesNotExist", db?: string }`
   - `{ kind: "DatabaseAlreadyExists", db?: string }`
   - `{ kind: "DatabaseAccessDenied", db?: string }`
   - `{ kind: "AuthenticationFailed", user?: string }`
   - `{ kind: "TransactionWriteConflict" }`
   - `{ kind: "TableDoesNotExist", table?: string }`
   - `{ kind: "ColumnNotFound", column?: string }`
   - `{ kind: "TooManyConnections", cause: string }`
   - `{ kind: "SocketTimeout" }`

2. **Export `isDriverAdapterError`** from `@prisma/driver-adapter-utils` index module. This function checks if an object has `name === "DriverAdapterError"` and a `cause` object. Its parameter type should be `any` (not `{}`).

3. **PostgreSQL adapter error conversion** (`@prisma/adapter-pg`, new `errors.ts` file): Extract a `convertDriverError(error)` function that maps PostgreSQL error codes:
   - `22001` → `LengthMismatch`
   - `23505` → `UniqueConstraintViolation` (parse the constrained field names from `error.detail`)
   - `23502` → `NullConstraintViolation`
   - `23503` → `ForeignKeyConstraintViolation` (use `error.constraint` for the index name when available)
   - `3D000` → `DatabaseDoesNotExist`
   - `28000` → `DatabaseAccessDenied`
   - `28P01` → `AuthenticationFailed`
   - `40001` → `TransactionWriteConflict`
   - `42P01` → `TableDoesNotExist`
   - `42703` → `ColumnNotFound`
   - `42P04` → `DatabaseAlreadyExists`
   - `53300` → `TooManyConnections`
   - Default: passthrough as `{ kind: "postgres", code, severity, message, detail, column, hint }`
   - Non-DB errors (lacking `code`/`severity`/`message` string properties) are re-thrown as-is
   - The adapter's `onError` method should call `throw new DriverAdapterError(convertDriverError(error))` instead of inline checks

4. **LibSQL adapter error conversion** (`@prisma/adapter-libsql`, new `errors.ts` file): Extract `convertDriverError(error)` mapping SQLite extended result codes. The function receives the raw error object from the LibSQL client; read the extended result code from `error.rawCode` (matching the existing `onError` pattern in `libsql.ts`):
   - `2067` / `1555` → `UniqueConstraintViolation`
   - `1299` → `NullConstraintViolation`
   - `787` / `1811` → `ForeignKeyConstraintViolation`
   - Primary code `5` (SQLITE_BUSY) → `SocketTimeout`
   - Message-based: `"no such table"` → `TableDoesNotExist`, `"no such column"` / `"has no column named"` → `ColumnNotFound`
   - Default: `{ kind: "sqlite", extendedCode, message }`

5. **Neon adapter error conversion** (`@prisma/adapter-neon`, new `errors.ts` file): Same mapping as the PostgreSQL adapter (both use PostgreSQL wire protocol).

---

## Target 3: Query Compiler Runtime Enhancements

The query compiler interprets query plan nodes into SQL operations via driver adapters. Currently it handles simple parameter substitution and basic query rendering. We plan to enhance the interpreter with three capabilities: a data mapping layer that restructures raw SQL result rows into nested application objects according to a schema-defined structure; a product generator for computing Cartesian products of parameter lists (needed for batch operations like `createMany`); and support for rendering tuple lists in INSERT statements. Additionally, the existing parameter evaluation needs to become recursive to support nested generator calls.

A typical data mapping usage: the interpreter executes a SQL query that returns flat rows like `{ user_id: 1, user_name: "Alice" }`, then the data mapper restructures this into `{ id: 1, name: "Alice" }` based on a result node specification that maps database column names to application field names with type coercion.

### Requirements

1. **Data mapper** (`DataMapper.ts` in the interpreter directory of the engine runtime package): A new `applyDataMap(data, structure)` function that recursively transforms query results according to a `ResultNode` specification.
   - `ResultNode` is a discriminated union with two variants:
     - `{ type: "Object", fields: Record<string, ResultNode> }` — maps to an object with named fields
     - `{ type: "Value", dbName: string, resultType: PrismaValueType }` — maps a single database column by its `dbName` to a typed value
   - `PrismaValueType` is a discriminated union: `Any | String | Int | BigInt | Float | Boolean | Decimal | Date | Array { inner } | Object | Bytes`
   - When `structure.type` is `"Object"`:
     - If data is `null`, return `null`
     - If data is an array, map each element through the object mapper
     - If data is a single object, map it directly
   - Object mapping: for each field in the structure, look up the corresponding key in the data object:
     - `"Object"` fields: recursively map the nested value
     - `"Value"` fields: look up `node.dbName` in the data, apply type coercion via `mapValue`
     - Missing fields throw an error
   - Value type coercion (`mapValue`):
     - `null` → `null` for any type
     - `String` → string coercion; `Int` → parseInt; `BigInt` → BigInt constructor; `Float`/`Decimal` → parseFloat
     - `Boolean` → `value !== "0"` for non-boolean inputs; `Date` → `new Date(string)`
     - `Bytes` → must be string (throw if not); `Any`/`Object` → passthrough
     - `Array` → map each element through `mapValue` with the inner type

2. **Product generator** (in `generators.ts`): Register a new `"product"` generator in the `GeneratorRegistry`.
   - `generate(lhs, rhs)`: computes the Cartesian product of two values, returning an array of `[left, right]` pairs. Each element from the left operand is paired with each element from the right operand. When one or both operands are non-array scalars, they are treated as single-element collections. Throws if either argument is `undefined`.

3. **Parameter tuple list rendering** (in `renderQuery.ts`): Support a new `"parameterTupleList"` fragment type in template SQL rendering.
   - The parameter value for a `parameterTupleList` fragment must be an array of tuples (array of arrays)
   - Render as comma-separated groups of placeholders: `($1,$2),($3,$4)` (for two 2-element tuples with numbered placeholders)
   - Each tuple's elements are flattened into the argument list with `"Numeric"` arg types
   - Empty input array throws an error

4. **Recursive parameter evaluation** (in `renderQuery.ts`): Replace the existing `substituteParams` (single-pass map) with a recursive `evaluateParam` function.
   - Supports resolving scope references (`prisma__type: "param"`) and generator invocations (`prisma__type: "generatorCall"`) within parameter values
   - Generator arguments must themselves be fully resolved before the generator is invoked
   - Evaluation must handle arbitrarily nested references and generator calls
   - Array-valued results must have each element individually evaluated

5. **SQL result serializer rename**: Rename the existing `serialize` function (in `serialize.ts`) to `serializeSql` (in `serializeSql.ts`). The function behavior is unchanged — it converts `SqlResultSet` rows into objects keyed by column names, supporting dot-separated column names for nested object creation.

6. **New QueryPlan types**: Add the following types to the query plan module:
   - `PrismaValueType` — the discriminated union described in requirement 1
   - `ResultNode` — the discriminated union described in requirement 1
   - `parameterTupleList` variant in the `Fragment` union type: `{ type: "parameterTupleList" }` (no additional fields — the tuple list data is sourced from the corresponding parameter slot, analogous to how existing parameter fragment types work)
   - `dataMap` variant in the `QueryPlanNode` union: `{ type: "dataMap", args: { expr: QueryPlanNode, structure: ResultNode } }`

---

## Target 4: User-Facing Error & Tracing Infrastructure

When the query compiler encounters a database error through a driver adapter, it currently receives a `DriverAdapterError` with a typed cause but has no way to translate this into the standardized error codes (P1000, P2002, etc.) that users expect from the ORM. We plan to build a `UserFacingError` class that maps each structured error kind to its corresponding P-code and renders a human-readable message, plus a `rethrowAsUserFacing` function that the query interpreter calls to intercept adapter errors.

Additionally, the query interpreter needs an observability layer so that database queries can be traced with OpenTelemetry spans. We plan to introduce a `TracingHelper` interface and a `providerToOtelSystem` mapping function that translates adapter provider names to OTel-standard database system names.

### Requirements

1. **UserFacingError class** (new `UserFacingError.ts` in the engine runtime package):
   - Extends `Error`, with properties: `name = "UserFacingError"`, `code: string`, `meta: unknown`
   - Constructor: `(message: string, code: string, meta?: unknown)`
   - `toQueryResponseErrorObject()` method returns `{ error: message, user_facing_error: { is_panic: false, message, meta, error_code: code } }`

2. **`rethrowAsUserFacing(error)`** function:
   - If the error is not a `DriverAdapterError` (checked via `isDriverAdapterError`), re-throw as-is
   - Map the error's `cause.kind` to a P-code:
     - `AuthenticationFailed` → `P1000`
     - `DatabaseDoesNotExist` → `P1003`
     - `SocketTimeout` → `P1008`
     - `DatabaseAlreadyExists` → `P1009`
     - `DatabaseAccessDenied` → `P1010`
     - `LengthMismatch` → `P2000`
     - `UniqueConstraintViolation` → `P2002`
     - `ForeignKeyConstraintViolation` → `P2003`
     - `UnsupportedNativeDataType` → `P2010`
     - `NullConstraintViolation` → `P2011`
     - `TableDoesNotExist` → `P2021`
     - `ColumnNotFound` → `P2022`
     - `InvalidIsolationLevel` → `P2023`
     - `TransactionWriteConflict` → `P2034`
     - `GenericJs` → `P2036`
     - `TooManyConnections` → `P2037`
     - For `postgres`, `sqlite`, `mysql` kinds: no code/message → re-throw original
   - Render a human-readable message based on the error kind. Message templates for each kind:
     - `UniqueConstraintViolation` → `"Unique constraint failed on the {constraint}"`
     - `ForeignKeyConstraintViolation` → `"Foreign key constraint failed on the {constraint}"`
     - `NullConstraintViolation` → `"Null constraint violation on the {constraint}"`
     - `SocketTimeout` → `"Operations timed out after the configured timeout period"`
     - `TableDoesNotExist` → `"The table \`{table}\` does not exist in the current database."`
     - `ColumnNotFound` → `"The column \`{column}\` does not exist in the current database."`
     - `AuthenticationFailed` → `"Authentication failed against database server, the provided database credentials for \`{user}\` are not valid."`
     - Other kinds: render a descriptive message based on the error kind name
   - Constraint rendering: `{ fields: [...] }` → `"fields: (\`f1\`, \`f2\`)"`, `{ index: "..." }` → `"constraint: \`idx\`"`, `{ foreignKey: {} }` → `"foreign key"`, undefined → `"(not available)"`
   - Throw a new `UserFacingError(message, code, driverAdapterError)` with the original error as meta

3. **Export from engine runtime**: The engine runtime package's index module must export `UserFacingError`, `noopTracingHelper`, and the `TracingHelper` type.

4. **Tracing helper** (new `tracing.ts` in the engine runtime package):
   - `TracingHelper` interface with method `runInChildSpan<R>(nameOrOptions: string | ExtendedSpanOptions, callback: SpanCallback<R>): R`
   - `ExtendedSpanOptions`: extends OpenTelemetry `SpanOptions` with a `name: string` field
   - `SpanCallback<R>`: `(span?: Span, context?: Context) => R`
   - `noopTracingHelper`: a `TracingHelper` instance whose `runInChildSpan` simply calls the callback with no arguments
   - `providerToOtelSystem(provider)`: maps driver adapter provider names to OpenTelemetry database system names:
     - `"postgres"` → `"postgresql"`
     - `"mysql"` → `"mysql"`
     - `"sqlite"` → `"sqlite"`
     - Unknown provider → throw (exhaustive switch)

---

## Completion Criteria

- The `@prisma/adapter-better-sqlite3` package is fully functional with conversion, error handling, and adapter factory
- All driver adapters have structured error conversion in dedicated `errors.ts` files
- The query interpreter supports data mapping, product generation, tuple list rendering, and recursive parameter evaluation
- The `UserFacingError` system correctly maps all structured error kinds to P-codes with human-readable messages
- Tracing infrastructure provides a noop helper and provider-to-OTel mapping
- Existing APIs remain unchanged (backward compatibility)
