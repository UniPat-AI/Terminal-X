# Database Driver Adapter Architecture Modernization Roadmap

## Overview

This library provides a suite of database driver adapters that enable an ORM to interface with various database engines through JavaScript-native drivers. Each adapter bridges the ORM's internal query protocol with a specific driver library (PostgreSQL, LibSQL/SQLite, Neon, PlanetScale, etc.), handling connection management, query translation, and transaction orchestration.

---

## Goals

Our primary goal is to modernize the driver adapter architecture by introducing a factory-based connection pattern. Currently, users must first instantiate the underlying database driver and then wrap it in an adapter — a two-step process that leaks driver-specific details. We plan to consolidate this into a single factory that accepts configuration directly and manages driver lifecycle internally. This redesign also flattens the transaction API: instead of acquiring a `TransactionContext` and then starting a transaction from it, adapters will expose a direct `startTransaction` method with explicit isolation level control.

As part of this transition, we will build out a mock and binding infrastructure that supports the new factory pattern. Mock adapters enable lightweight testing without any database, while binding functions wrap raw adapters and factories with error-capturing logic used by the ORM's native bridge layer.

The following capabilities are planned for this release:

- **Target 1: Driver Adapter Core Types & Mock Utilities** — Redesign the adapter type hierarchy and provide testing infrastructure
- **Target 2: Adapter Binding Infrastructure** — Implement error-capturing wrappers for the new adapter and factory interfaces
- **Target 3: LibSQL Adapter Factory** — Migrate the LibSQL/SQLite adapter to the new factory pattern with isolation level support

---

## Target 1: Driver Adapter Core Types & Mock Utilities

The current adapter type hierarchy uses the name `SqlConnection` for the main adapter interface, which conflates connections with adapters and introduces an unnecessary `TransactionContext` intermediate layer. Users must call `transactionContext()` to get a context, then `startTransaction()` on that context — a confusing two-step dance.

This target renames and restructures the type hierarchy to reflect the factory pattern, adds explicit isolation level support, and introduces mock utilities for testing adapters without a database.

After this target, a typical usage pattern would be: create a mock adapter with `mockAdapter('sqlite')`, verify it has the expected provider and method signatures, and use `mockAdapterFactory('postgres')` to get a factory stub whose `connect()` resolves to an adapter.

### Requirements

1. **Isolation level type**: Define an `IsolationLevel` type in the adapter utilities types module, exported from `@prisma/driver-adapter-utils`. It must be a string union of exactly these five values: `'READ UNCOMMITTED'`, `'READ COMMITTED'`, `'REPEATABLE READ'`, `'SNAPSHOT'`, `'SERIALIZABLE'`.

2. **Error kind for invalid isolation level**: Add a new variant to the `Error` type union: `{ kind: 'InvalidIsolationLevel', level: string }`. This is used by adapters that do not support all isolation levels to report the unsupported level.

3. **Renamed adapter interface — `SqlDriverAdapter`**: The interface previously named `SqlConnection` must be renamed to `SqlDriverAdapter`. It retains all query and execute methods (`queryRaw`, `executeRaw`, `executeScript`, `dispose`, `getConnectionInfo?`), but the `transactionContext()` method is replaced by `startTransaction(isolationLevel?: IsolationLevel): Promise<Transaction>`. The `TransactionContext` interface must be removed entirely — transaction creation goes directly through the adapter.

4. **Factory interfaces**: Introduce a generic `DriverAdapterFactory<Query, Result>` interface (replacing the old `DriverAdapter` name) with a single `connect(): Promise<Queryable<Query, Result>>` method, plus `AdapterInfo` fields. Then define:
   - `SqlDriverAdapterFactory extends DriverAdapterFactory<SqlQuery, SqlResultSet>` with `connect(): Promise<SqlDriverAdapter>`
   - `SqlMigrationAwareDriverAdapterFactory extends SqlDriverAdapterFactory` adding `connectToShadowDb(): Promise<SqlDriverAdapter>`

5. **Error-capturing type updates**: Replace `ErrorCapturingSqlConnection` with `ErrorCapturingSqlDriverAdapter`. Remove `ErrorCapturingTransactionContext`. Add `ErrorCapturingSqlDriverAdapterFactory` and `ErrorCapturingSqlMigrationAwareDriverAdapterFactory`, both extending `ErrorCapturingInterface<...>` of their respective factory interfaces and including an `errorRegistry: ErrorRegistry` field.

6. **Mock adapter function** (`mockAdapter`): A function exported from `@prisma/driver-adapter-utils` that accepts a `provider` parameter (`'mysql' | 'sqlite' | 'postgres'`) and returns a `SqlDriverAdapter` stub. The stub must have:
   - `provider` set to the passed value
   - `adapterName` set to `'@prisma/adapter-mock'`
   - `queryRaw`, `executeRaw`, `startTransaction`, `executeScript`, `dispose` — all returning a rejected promise with a descriptive `Error` (e.g., `'Not implemented: queryRaw'`)

7. **Mock factory functions**: 
   - `mockAdapterFactory(provider)`: Returns a `SqlDriverAdapterFactory` with `provider`, `adapterName: '@prisma/adapter-mock'`, and `connect()` that resolves to `mockAdapter(provider)`.
   - `mockMigrationAwareAdapterFactory(provider)`: Same as above but also includes `connectToShadowDb()` resolving to `mockAdapter(provider)`.

8. **Mock adapter errors object** (`mockAdapterErrors`): An exported object with keys `queryRaw`, `executeRaw`, `startTransaction`, `executeScript`, `dispose`, each mapped to the `Error` instance used by `mockAdapter`. Keyed by method name with message `'Not implemented: {methodName}'`.

9. **Export updates**: The package index must export all new functions (`mockAdapter`, `mockAdapterFactory`, `mockMigrationAwareAdapterFactory`, `mockAdapterErrors`) and types (`IsolationLevel`, `SqlDriverAdapter`, `SqlDriverAdapterFactory`, `SqlMigrationAwareDriverAdapterFactory`, `ErrorCapturingSqlDriverAdapter`, `ErrorCapturingSqlDriverAdapterFactory`, `ErrorCapturingSqlMigrationAwareDriverAdapterFactory`, `DriverAdapterFactory`, `Queryable`). The old names (`SqlConnection`, `TransactionContext`, `ErrorCapturingSqlConnection`, `ErrorCapturingTransactionContext`) must no longer be exported.

---

## Target 2: Adapter Binding Infrastructure

The ORM's native bridge layer requires wrapped versions of adapters and factories that capture errors into a registry for later retrieval. Currently, only a single `bindAdapter` function exists, which wraps `SqlConnection` and internally creates a `TransactionContext` binding.

This target introduces dedicated binding functions for the new factory interfaces and updates `bindAdapter` to work with `SqlDriverAdapter` (the renamed interface from Target 1). The binding functions wrap each async method with error-capturing logic that catches `DriverAdapterError` instances and records them in an `ErrorRegistry`.

### Requirements

1. **`bindAdapter` update**: The existing `bindAdapter` function signature changes to accept `(adapter: SqlDriverAdapter, errorRegistry?: ErrorRegistryInternal)`. When `errorRegistry` is not provided, a new internal registry is created. The returned `ErrorCapturingSqlDriverAdapter` wraps:
   - `queryRaw`, `executeRaw`, `executeScript`, `dispose` — each wrapped with async error capturing
   - `startTransaction` — wraps the call and applies error-capturing to the returned `Transaction`
   - `getConnectionInfo` — if present on the adapter, wrapped with sync error capturing
   - `adapterName`, `provider`, `errorRegistry` — passed through

2. **`bindSqlAdapterFactory`**: A new exported function accepting `SqlDriverAdapterFactory` and returning `ErrorCapturingSqlDriverAdapterFactory`. It creates a single `ErrorRegistryInternal` and wraps:
   - `connect()` — wrapped with async error capturing (per Req 4), returning `Promise<Result<ErrorCapturingSqlDriverAdapter>>`. On success, the resolved adapter's methods are also error-captured using the same shared registry
   - `adapterName`, `provider`, `errorRegistry` — passed through

3. **`bindMigrationAwareSqlAdapterFactory`**: A new exported function accepting `SqlMigrationAwareDriverAdapterFactory` and returning `ErrorCapturingSqlMigrationAwareDriverAdapterFactory`. Same as above but additionally wraps `connectToShadowDb()` with the same error-capturing pattern, returning `Promise<Result<ErrorCapturingSqlDriverAdapter>>`.

4. **Error wrapping semantics**: All wrapped async functions must:
   - On success: return `ok(result)`
   - On `DriverAdapterError`: return `err(error.cause)` (unwrap the cause)
   - On other errors: register the error in the registry and return `err({ kind: 'GenericJs', id: registeredId })`

5. **Removed**: Any transaction context binding logic is no longer needed (since `TransactionContext` is removed).

6. **Export updates**: `bindSqlAdapterFactory` and `bindMigrationAwareSqlAdapterFactory` must be exported from the package index alongside the existing `bindAdapter`.

---

## Target 3: LibSQL Adapter Factory

The LibSQL adapter currently exposes a `PrismaLibSQL` class that implements `SqlConnection`, requiring users to first create a `@libsql/client` client instance and pass it in. A separate `PrismaLibSQLWithMigration` class handles migration-aware connections by internally creating clients.

This target restructures the LibSQL adapter to use the factory pattern. A new abstract base class manages connection creation, and concrete implementations handle platform differences (Node.js vs web). The adapter class is simplified to directly implement `SqlDriverAdapter` with inline transaction support and explicit isolation level validation.

After this target, creating a LibSQL adapter would look like: instantiate the factory with connection options (e.g., `{ url: ':memory:' }`), call `factory.connect()` to get an adapter, then use `adapter.startTransaction('SERIALIZABLE')` for transactional work.

### Requirements

1. **`PrismaLibSQLAdapter`** (renamed from `PrismaLibSQL`): A class that implements `SqlDriverAdapter`. It must:
   - Accept a client instance in its constructor
   - **Error conversion**: When `queryRaw`, `executeRaw`, or `executeScript` encounter an error from the underlying libsql client, the error must be converted to a `DriverAdapterError`. Specifically, SQLite errors (those with a numeric `rawCode` property) must produce `DriverAdapterError({ kind: 'sqlite', extendedCode: rawCode, message: error.message })`. This ensures the ORM layer receives structured, provider-specific error information.
   - Implement `executeScript(script: string): Promise<void>` — executes the provided SQL script against the underlying client
   - Implement `startTransaction(isolationLevel?: IsolationLevel): Promise<Transaction>`:
     - If `isolationLevel` is provided and is NOT `'SERIALIZABLE'`, throw a `DriverAdapterError` with `{ kind: 'InvalidIsolationLevel', level: isolationLevel }`
     - Transaction options: `{ usePhantomQuery: true }`
     - Must ensure concurrent transaction safety (only one transaction active at a time)
   - Implement `dispose(): Promise<void>` — close the client

2. **`PrismaLibSQLAdapterFactoryBase`** (abstract class, replacing `PrismaLibSQLWithMigration`): Implements `SqlMigrationAwareDriverAdapterFactory` with:
   - `provider = 'sqlite'` and `adapterName` from the package name
   - Constructor accepting `LibSqlConfig` (the `@libsql/client` `Config` type)
   - `connect(): Promise<SqlDriverAdapter>` — creates and returns a connected `SqlDriverAdapter`
   - `connectToShadowDb(): Promise<SqlDriverAdapter>` — returns a `SqlDriverAdapter` backed by an ephemeral in-memory database, regardless of the factory's configuration
   - `abstract createClient(config: LibSqlConfig): Client` — subclasses provide platform-specific client creation

3. **`PrismaLibSQLAdapterFactory`** (concrete class for Node.js): Extends `PrismaLibSQLAdapterFactoryBase`, provides the Node.js platform implementation of `createClient`. Defined in a separate `libsql-node` module.

4. **`PrismaLibSQLWebAdapterFactory`** (concrete class for web): Extends `PrismaLibSQLAdapterFactoryBase`, provides the web platform implementation of `createClient`. Defined in a separate `libsql-web` module.

5. **Export structure**: The package must have two entry points:
   - Main entry (Node.js): exports `PrismaLibSQLAdapterFactory as PrismaLibSQL` from `libsql-node`
   - Web entry (`/web`): exports `PrismaLibSQLWebAdapterFactory as PrismaLibSQL` from `libsql-web`
   - Both `PrismaLibSQLAdapter` and `PrismaLibSQLAdapterFactoryBase` must also be exported from the main `libsql` module (for direct import by tests and internal usage).

6. **Backward compatibility**: The main export name remains `PrismaLibSQL`, so existing user code `import { PrismaLibSQL } from '@prisma/adapter-libsql'` continues to work, but the class is now a factory (users pass config options directly, not a pre-created client).

---

## Completion Criteria

- All new types, interfaces, and functions are importable from their documented paths
- Mock adapter utilities create stubs with correct provider, adapter name, and method signatures
- Binding functions correctly wrap adapters and factories with error-capturing logic
- LibSQL adapter factory creates working connections using in-memory SQLite
- LibSQL transactions support SERIALIZABLE isolation and reject unsupported levels with `InvalidIsolationLevel` error
- Existing adapter export names preserved for backward compatibility
