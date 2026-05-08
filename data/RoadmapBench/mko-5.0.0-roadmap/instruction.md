# TypeScript ORM Framework Development Roadmap

## Overview

This library is a data-mapper ORM for TypeScript and JavaScript, built on top of the Unit of Work and Identity Map patterns. It supports SQL databases (PostgreSQL, MySQL, MariaDB, SQLite) and MongoDB, providing decorators for entity definition, a powerful query builder, schema migrations, and an extensible metadata layer. Its development is progressively expanding the type safety guarantees and feature completeness of its core abstractions.

---

## Goals

We plan to introduce a comprehensive **seeder package** that enables populating databases with initial or test data through entity factories and composable seeder classes. In parallel, we are expanding the core type system with **explicit built-in types** for all common database column kinds (integer, boolean, decimal, UUID, etc.), replacing the implicit type inference that previously handled these columns. The **logging subsystem** will be completely reworked from a single concrete class into a pluggable interface with a default implementation, enabling users to provide custom loggers.

A major architectural addition is **polymorphic embeddable** support—the ability to define multiple embeddable classes for a single embedded property, with the correct class selected at runtime based on a discriminator column. We are also adding several new **enum-level constructs** (flush modes, isolation levels, new event types, new lock modes) that enrich the runtime configuration surface, and **typed query builder variants** so that `select()`, `count()`, `insert()`, `update()`, `delete()`, and `truncate()` return appropriately typed builder instances with new convenience methods. Finally, a **check constraint decorator** and support for **callback-based collection removal** round out the release.

The following capabilities are planned for this release:

- **Target 1: Seeder Package** — A new package for database seeding with entity factories and composable seeders
- **Target 2: Core Type System Expansion** — Explicit built-in type classes for all common column kinds, with a type registry map
- **Target 3: Logging Architecture** — Replace the monolithic logger class with a pluggable interface and default implementation
- **Target 4: Polymorphic Embeddables** — Discriminator-based embeddable class selection at runtime
- **Target 5: New Enums and Core Constructs** — Flush modes, isolation levels, new event types, lock modes, and a DTO base class
- **Target 6: QueryBuilder Typed Variants** — Type-aware builder subtypes and new convenience methods
- **Target 7: Check Constraint Decorator and Collection Callback** — New decorator for check constraints and callback-based collection item removal

---

## Target 1: Seeder Package

Database seeding is a common need for both development and testing workflows—populating a database with realistic initial data, test fixtures, or seed records. Currently, users must write ad-hoc scripts using the EntityManager API directly. We plan to introduce a dedicated seeder package that provides a structured approach: abstract `Seeder` classes that define seed logic, a `Factory` class that generates entity instances with fake data (powered by the `@faker-js/faker` library), and a `SeedManager` that orchestrates seeder execution, file generation, and integration with the ORM.

After implementation, a user can define a factory for an entity type, call `factory.makeOne()` to create an in-memory instance or `factory.createOne()` to persist it, and compose multiple seeders through a parent seeder that delegates to child seeders.

### Requirements

1. **`Seeder` abstract class** — importable from `@mikro-orm/seeder`:
   - Abstract method `run(em: EntityManager): Promise<void>` — must be implemented by subclasses to define seed logic
   - Protected method `call(em: EntityManager, seeders: { new(): Seeder }[]): Promise<void>` — executes each child seeder with an isolated EntityManager context

2. **`Factory<T>` abstract class** — importable from `@mikro-orm/seeder`:
   - Abstract readonly property `model` — the entity class constructor `{ new(): T }`
   - Abstract method `definition(faker: Faker): Partial<T>` — returns default property values using the faker instance
   - `makeOne(overrideParameters?: Partial<T>): T` — creates a single entity instance using `em.create()`, calls `em.persist()` on it (but does not flush), returns the entity. Override parameters are merged on top of `definition()` defaults
   - `make(amount: number, overrideParameters?: Partial<T>): T[]` — creates `amount` entities, persists them all in one call (but does not flush), returns the array
   - `createOne(overrideParameters?: Partial<T>): Promise<T>` — creates a single entity instance, persists it, and flushes the EntityManager, returning the persisted entity
   - `create(amount: number, overrideParameters?: Partial<T>): Promise<T[]>` — creates `amount` entity instances, persists them all, and flushes the EntityManager, returning the persisted array
   - `each(eachFunction: (entity: T) => void): this` — registers a callback applied to each entity after creation but before persist/flush; returns `this` for chaining
   - Constructor takes `em: EntityManager`

3. **`SeedManager` class** — importable from `@mikro-orm/seeder`:
   - Constructor takes `em: EntityManager`
   - `seed(...seederClasses: { new(): Seeder }[]): Promise<void>` — executes each seeder in an isolated EntityManager context, ensuring data is persisted after each seeder completes
   - `seedString(...seederClasses: string[]): Promise<void>` — accepts seeder class names as strings, resolves them from the configured seeder path, and executes them as seeders
   - `createSeeder(seederClass: string): Promise<string>` — generates a new seeder file at the configured seeder path, returns the file path. The file name follows kebab-case conversion of the class name with a `.seeder.ts` suffix (e.g., `DatabaseSeeder` → `database-seeder.seeder.ts`)
   - The generated seeder file contains: import of `EntityManager` from `@mikro-orm/core`, import of `Seeder` from `@mikro-orm/seeder`, and an exported class extending `Seeder` with an empty `run` method

4. **Re-exports** — `@mikro-orm/seeder` also re-exports the `faker` instance and `Faker` type from `@faker-js/faker`

---

## Target 2: Core Type System Expansion

The ORM currently handles common column types (integer, boolean, varchar, etc.) through implicit inference without dedicated type classes. This makes it difficult to customize column type declarations and comparison behavior per type. We plan to introduce explicit built-in type classes for all common column kinds, each extending the existing abstract `Type` base class, along with a type registry map for convenient programmatic access.

After implementation, users can import specific type classes like `IntegerType` or `BooleanType` from `@mikro-orm/core`, and use the `types` map (or its `t` shorthand) to look up type classes by name.

### Requirements

1. **New type classes** — all importable from `@mikro-orm/core`, each extending the abstract `Type` base class. Each type class must implement `getColumnType()` (returns the platform-appropriate SQL column type declaration) and `compareAsType()` (returns the JavaScript type string used for value comparison):
   - `BooleanType` — `compareAsType()` returns `'boolean'`
   - `IntegerType` — `compareAsType()` returns `'number'`
   - `SmallIntType` — `compareAsType()` returns `'number'`
   - `TinyIntType` — `compareAsType()` returns `'number'`
   - `FloatType` — `compareAsType()` returns `'number'`
   - `DoubleType` — `compareAsType()` returns `'string'`
   - `DecimalType` — `compareAsType()` returns `'string'`
   - `StringType` — `compareAsType()` returns `'string'`
   - `TextType` — `compareAsType()` returns `'string'`
   - `UuidType` — `compareAsType()` returns `'string'`
   - `DateTimeType` — `compareAsType()` returns `'Date'`
   - `EnumType` — `compareAsType()` returns `'string'`
   - `UnknownType` — a fallback type for unmapped column types

2. **`types` registry map** — importable from `@mikro-orm/core`:
   - An object mapping string keys to type class constructors: `{ date: DateType, time: TimeType, datetime: DateTimeType, bigint: BigIntType, blob: BlobType, array: ArrayType, enumArray: EnumArrayType, enum: EnumType, json: JsonType, integer: IntegerType, smallint: SmallIntType, tinyint: TinyIntType, float: FloatType, double: DoubleType, boolean: BooleanType, decimal: DecimalType, string: StringType, uuid: UuidType, text: TextType }`

3. **`t` shorthand** — importable from `@mikro-orm/core`, an alias for `types`

---

## Target 3: Logging Architecture

The current logging system is a single concrete `Logger` class in the utils module with limited functionality—it only supports `log()`, `setDebugMode()`, and `isEnabled()` methods, depends on the `ansi-colors` npm package, and offers no way to plug in a custom logger implementation. We plan to replace this with a proper logging architecture: a `Logger` interface defining the full logging contract, a `DefaultLogger` concrete implementation, and an internal `colors` utility that removes the external dependency.

After implementation, users can provide a custom logger implementing the `Logger` interface, or use the built-in `DefaultLogger` which supports log levels (info, warning, error), configurable debug modes, query logging with timing, and color output controlled by environment variables.

### Requirements

1. **`Logger` interface** — importable from `@mikro-orm/core` (via the `logging` module):
   - `log(namespace: LoggerNamespace, message: string, context?: LogContext): void`
   - `error(namespace: LoggerNamespace, message: string, context?: LogContext): void`
   - `warn(namespace: LoggerNamespace, message: string, context?: LogContext): void`
   - `logQuery(context: LogContext): void`
   - `setDebugMode(debugMode: boolean | LoggerNamespace[]): void`
   - `isEnabled(namespace: LoggerNamespace): boolean`

2. **`LoggerNamespace` type** — `'query' | 'query-params' | 'discovery' | 'info'`

3. **`LogContext` interface**:
   - Optional properties: `query?: string`, `params?: unknown[]`, `took?: number`, `level?: 'info' | 'warning' | 'error'`, `connection?: { type?: string; name?: string }`

4. **`LoggerOptions` interface**:
   - `writer: (message: string) => void` — output function
   - `debugMode?: boolean | LoggerNamespace[]`
   - `highlighter?: Highlighter`
   - `usesReplicas?: boolean`

5. **`DefaultLogger` class** — implements `Logger`, importable from `@mikro-orm/core`:
   - Constructor takes `options: LoggerOptions`
   - Public property `debugMode` initialized from `options.debugMode ?? false`
   - `log()` — formats and outputs the message with the namespace prefix and level-appropriate formatting
   - `error()` — logs the message at error level
   - `warn()` — logs the message at warning level
   - `logQuery()` — logs query string with optional timing info and connection info (when using replicas)
   - `isEnabled(namespace)` — returns true if `debugMode` is `true`, or if `debugMode` is an array containing the namespace

---

## Target 4: Polymorphic Embeddables

Embeddable classes allow embedding value objects directly into an entity's table columns. Currently, each embedded property maps to exactly one embeddable class. We plan to support polymorphic embeddables—a single embedded property that can hold instances of different embeddable subclasses, with the correct class determined at runtime by a discriminator column. This mirrors the single-table inheritance pattern but applied to embeddables.

After implementation, a user can define an abstract base embeddable with `@Embeddable({ abstract: true, discriminatorColumn: 'type' })`, concrete subclasses with `@Embeddable({ discriminatorValue: SomeEnum.VALUE })`, and embed them in an entity with `@Embedded()` where the property type is a union of the concrete classes. The ORM will automatically instantiate the correct subclass when reading from the database.

### Requirements

1. **Abstract embeddable declaration** — the `@Embeddable()` decorator accepts:
   - `abstract: true` — marks the class as an abstract polymorphic base (not directly instantiable)
   - `discriminatorColumn: string` — the property name used to distinguish subclasses (e.g., `'type'`)

2. **Concrete embeddable declaration** — concrete subclasses use:
   - `@Embeddable({ discriminatorValue: value })` — the discriminator value that identifies this subclass

3. **Embedding polymorphic properties**:
   - `@Embedded()` on a property typed as a union of concrete embeddable classes (e.g., `Cat | Dog`)
   - `@Embedded({ object: true })` for JSON-serialized polymorphic embeddables
   - Array embeddables: property typed as `(Cat | Dog)[]` with default `[]`

4. **`OptionalProps` symbol** — importable from `@mikro-orm/core`:
   - A `unique symbol` exported as `const OptionalProps: unique symbol`
   - Used in entity classes to declare which properties are optional via `[OptionalProps]?: 'propName'` (TypeScript computed property key)
   - This allows the ORM to know which properties can be omitted when creating entities with `em.create()`

5. **Runtime behavior**:
   - When creating entities via `em.create()`, the discriminator value in the data determines which embeddable subclass to instantiate
   - When loading from the database, the ORM reads the discriminator column value and instantiates the correct subclass with `instanceof` working correctly
   - Embeddable-specific properties (e.g., `canMeow` on Cat, `canBark` on Dog) are `null` for non-matching types when stored in columns (not applicable properties), and populated for matching types
   - When using `orm.em.assign()`, the discriminator value determines the embeddable subclass. Assigning without a `type` field to a polymorphic array embeddable throws an error about unknown class prototype
   - Querying by embedded properties works: `em.find(Owner, { pet: { name: 'someValue' } })` translates to the correct column query
   - `wrap(entity).toObject()` correctly serializes polymorphic embeddables including subclass-specific properties

---

## Target 5: New Enums and Core Constructs

The ORM's runtime configuration relies on enumerated values for flush strategies, lock modes, event types, and other behavioral switches. We plan to expand these with several new enums and types that enable auto-flush behavior, transaction isolation control, new lock modes, a new lifecycle event, and a base class for plain-object DTOs.

### Requirements

1. **`FlushMode` const enum** — importable from `@mikro-orm/core`:
   - `FlushMode.COMMIT` (value `0`) — delays flush until transaction commit
   - `FlushMode.AUTO` (value `1`) — flushes only when necessary (default)
   - `FlushMode.ALWAYS` (value `2`) — flushes before every query

2. **`PopulateHint` enum** — importable from `@mikro-orm/core`:
   - `PopulateHint.INFER` (value `0`)
   - `PopulateHint.ALL` (value `1`)

3. **`IsolationLevel` enum** — importable from `@mikro-orm/core`:
   - `IsolationLevel.READ_UNCOMMITTED` = `'read uncommitted'`
   - `IsolationLevel.READ_COMMITTED` = `'read committed'`
   - `IsolationLevel.SNAPSHOT` = `'snapshot'`
   - `IsolationLevel.REPEATABLE_READ` = `'repeatable read'`
   - `IsolationLevel.SERIALIZABLE` = `'serializable'`

4. **`EventType` additions**:
   - New value `EventType.onLoad` = `'onLoad'` — fires after entity is fully loaded (unlike `onInit` which fires for references too)

5. **`LockMode` additions**:
   - `LockMode.PESSIMISTIC_PARTIAL_WRITE` = `4`
   - `LockMode.PESSIMISTIC_WRITE_OR_FAIL` = `5`
   - `LockMode.PESSIMISTIC_PARTIAL_READ` = `6`
   - `LockMode.PESSIMISTIC_READ_OR_FAIL` = `7`

6. **`PlainObject` abstract class** — importable from `@mikro-orm/core`:
   - An empty abstract class that DTOs can extend so the ORM treats instances as plain objects (POJOs)

7. **`TransactionOptions` interface** — importable from `@mikro-orm/core`:
   - Properties: `ctx?: Transaction`, `isolationLevel?: IsolationLevel`, `flushMode?: FlushMode`

---

## Target 6: QueryBuilder Typed Variants

The query builder currently returns `this` (the generic `QueryBuilder` type) from all operation methods (`select()`, `insert()`, `update()`, etc.), losing type information about which kind of query is being built. We plan to introduce typed builder subtypes so that each operation method returns the appropriate subtype, and the builder can be directly awaited.

After implementation, `qb.select(...)` returns a `SelectQueryBuilder<T>` (awaiting yields `T[]`), `qb.count(...)` returns a `CountQueryBuilder<T>` (awaiting yields `number`), and so on. New convenience methods `getCount()`, `indexHint()`, and `setFlushMode()` are also added.

### Requirements

1. **Typed query builder subtypes** — all importable from `@mikro-orm/knex`:
   - `SelectQueryBuilder<T>` — `select()` and `addSelect()` return this type
   - `CountQueryBuilder<T>` — `count()` returns this type
   - `InsertQueryBuilder<T>` — `insert()` returns this type
   - `UpdateQueryBuilder<T>` — `update()` returns this type
   - `DeleteQueryBuilder<T>` — `delete()` returns this type
   - `TruncateQueryBuilder<T>` — `truncate()` returns this type

2. **`getCount()` method** on `QueryBuilder`:
   - Returns `Promise<number>` — executes the query as a count query and returns the count value directly

3. **`indexHint(sql: string)` method** on `QueryBuilder`:
   - Appends an index hint to the FROM clause of the query
   - Returns `this` for chaining

4. **`setFlushMode(flushMode?: FlushMode)` method** on `QueryBuilder`:
   - Sets the flush mode for this specific query builder instance
   - Returns `this` for chaining

---

## Target 7: Check Constraint Decorator and Collection Callback

Two smaller additions round out the release. First, a `@Check()` decorator that declares database-level check constraints on entities. Second, the `Collection.remove()` method now accepts a predicate callback in addition to direct entity references, and the `@UseRequestContext()` decorator is moved from the Nest.js integration to the core package.

### Requirements

1. **`@Check()` decorator** — importable from `@mikro-orm/core`:
   - Accepts a `CheckOptions<T>` object (which is the same as `CheckConstraint<T>`)
   - Can be applied at entity level (class decorator) or property level (property decorator)
   - When applied at property level, automatically sets the `property` field to the decorated property name
   - Registers the check constraint in the entity's metadata

2. **`Collection.remove()` callback support**:
   - `Collection.remove()` now accepts `(T | Reference<T> | ((item: T) => boolean))[]` as arguments
   - When the first argument is a function (predicate), all items in the collection for which the predicate returns `true` are removed

3. **`UseRequestContext` decorator factory** — importable from `@mikro-orm/core`:
   - A method decorator factory — called as `@UseRequestContext()` (with parentheses) — that ensures the decorated method executes within a fresh `RequestContext`
   - The decorated class must have an `orm: MikroORM` property; throws an error if not present
   - The original method is called within the request context with all original arguments preserved

---

## Completion Criteria

- All new classes and functions importable from their documented paths (`@mikro-orm/core`, `@mikro-orm/seeder`, `@mikro-orm/knex`)
- Existing APIs remain unchanged (backward compatibility)
- New type classes all extend the abstract `Type` base class
- The `DefaultLogger` implements the `Logger` interface
- Polymorphic embeddables work end-to-end with SQLite (create, read, update, query)
- All new enum values have their correct numeric or string values
- Query builder methods return correctly typed subtypes
