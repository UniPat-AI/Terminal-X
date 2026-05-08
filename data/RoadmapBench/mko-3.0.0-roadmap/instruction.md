# TypeScript ORM Enhancement Development Roadmap

## Overview

This library is a TypeScript ORM for SQL and NoSQL databases, providing entity management, query building, schema generation, and database abstraction. Its development is progressively enriching the type system, extensibility APIs, and developer tooling to support a broader range of use cases with greater type safety and flexibility.

---

## Goals

We plan to introduce a **custom type mapping system** that allows developers to define how values are converted between their JavaScript representation, database representation, and JSON serialization form. This is the foundational extension point: once the `Type` abstract class exists, built-in types like `DateType` and `TimeType` can be implemented on top of it, and users can create their own custom types for any database-specific needs.

In parallel, several independent improvements are ready to land: a new naming strategy system with an abstract base class and a case-preserving strategy, an improved logger with namespace-based filtering, new utility methods for path normalization, a simplified entity definition model with cleaner interfaces, and new decorator support for enums, custom repository registration, and serialized primary keys. These are self-contained and can be implemented in any order, though the custom type system should be tackled first as it provides the pattern that other extensibility features follow.

The following capabilities are planned for this release:

- **Target 1: Custom Mapping Types** — An extensible type conversion system for transforming values between JS, database, and JSON representations
- **Target 2: Naming Strategy System** — A pluggable naming convention architecture with an abstract base class and a case-preserving strategy
- **Target 3: Logger Namespace System** — Namespace-based log filtering replacing the simple debug/info split
- **Target 4: Utility Path & Helper Methods** — New static utility methods for path normalization and default value handling
- **Target 5: Simplified Entity Definition** — Cleaner entity interfaces and a new typings module with query type support
- **Target 6: Decorator Enhancements** — New decorators for enum properties, custom repositories, and serialized primary keys

---

## Target 1: Custom Mapping Types

The ORM currently has no mechanism for users to customize how values are stored in the database versus how they appear in application code. For example, a `Date` field might need to be stored as a `YYYY-MM-DD` string in the database but used as a JavaScript `Date` object in the application. Without a custom type system, each driver must handle these conversions ad-hoc.

We plan to introduce an abstract `Type` class that any custom type can extend. The system should support converting values in three directions (JS → database, database → JS, JS → JSON) and declaring the database column type. Two built-in implementations — `DateType` for date-only values and `TimeType` for time-of-day values — will ship alongside the abstract class.

A typical usage would be: annotate an entity property with `{ type: DateType }`, then the ORM automatically converts `Date` objects to `YYYY-MM-DD` strings when writing to the database and back to `Date` objects when reading.

### Requirements

1. **`Type` abstract class** — importable from the `types` module (i.e., `lib/types/Type.ts`, exported via `lib/types/index.ts`).
   - `convertToDatabaseValue(value: any, platform: Platform): any` — converts JS value to database representation. Default implementation: returns value unchanged.
   - `convertToJSValue(value: any, platform: Platform): any` — converts database value to JS representation. Default implementation: returns value unchanged.
   - `toJSON(value: any, platform: Platform): any` — converts JS value to serialized JSON form. Default implementation: delegates to `convertToDatabaseValue`.
   - `getColumnType(prop: EntityProperty, platform: Platform): string` — returns SQL declaration snippet. Default implementation: returns `prop.columnType`.
   - `static getType(cls: Constructor<Type>): Type` — singleton factory: always returns the same instance for a given Type subclass (e.g., calling `getType(DateType)` multiple times must return the same reference).

2. **`DateType` class** — extends `Type`, importable from the `types` module.
   - `convertToDatabaseValue(value, platform)`:
     - If `value` is a `Date` instance, returns its ISO string truncated to 10 characters (i.e., `YYYY-MM-DD`).
     - If `value` is `null` or `undefined`, returns `value` unchanged.
     - If `value` is a string matching `/^\d{4}-\d{2}-\d{2}$/`, returns `value` unchanged.
     - Otherwise, throws a `ValidationError` with message: `Could not convert JS value '{value}' of type '{typeof value}' to type DateType`.
   - `convertToJSValue(value, platform)`:
     - If `value` is `null`, `undefined`, or already a `Date`, returns `value` unchanged.
     - Otherwise, creates `new Date(value)`. If the result's `.toString()` equals `'Invalid Date'`, throws a `ValidationError` with message: `Could not convert database value '{value}' of type '{typeof value}' to type DateType`.
     - Otherwise, returns the `Date` object.
   - `getColumnType(prop, platform)`: delegates to `platform.getDateTypeDeclarationSQL(prop.length)`. Note: you will need to add `getDateTypeDeclarationSQL(length: number): string` to the `Platform` base class, returning `'date'` by default.

3. **`TimeType` class** — extends `Type`, importable from the `types` module.
   - `convertToDatabaseValue(value, platform)`:
     - If `value` is `null` or `undefined`, returns `value` unchanged (via `super.convertToDatabaseValue`).
     - If `value` is a string matching `/^\d{2,}:(?:[0-5]\d):(?:[0-5]\d)$/`, it is valid — delegates to `super.convertToDatabaseValue`.
     - Otherwise (number, Date, or invalid string), throws a `ValidationError` with message: `Could not convert JS value '{stringified}' of type '{type}' to type TimeType` where `{stringified}` is the string representation and `{type}` is the lowercase type name — use `typeof value` for primitives, but use `'date'` for `Date` instances (since `typeof new Date()` returns `'object'`, not `'date'`). Examples: `'number'`, `'date'`, `'string'`.
   - `getColumnType(prop, platform)`: delegates to `platform.getTimeTypeDeclarationSQL(prop.length)`. Note: you will need to add `getTimeTypeDeclarationSQL(length: number): string` to the `Platform` base class, returning `'time'` by default.

4. **Module exports**: `Type`, `DateType`, and `TimeType` must all be exported from the types index module and re-exported from the library's main entry point.

---

## Target 2: Naming Strategy System

The ORM currently has concrete naming strategy classes (`UnderscoreNamingStrategy`, `MongoNamingStrategy`) but no shared abstract base class. This means common functionality (like converting file names to class names) is duplicated. Additionally, some projects prefer to keep entity and property names exactly as written in the code, rather than converting to snake_case.

We plan to introduce an `AbstractNamingStrategy` base class that implements the `NamingStrategy` interface with a shared `getClassName()` method, and an `EntityCaseNamingStrategy` that preserves entity and property names unchanged.

Once in place, a project that prefers exact-case table names can instantiate `new EntityCaseNamingStrategy()` and pass it as the ORM's naming strategy, so that entity class `BookTag` maps directly to a `BookTag` table rather than `book_tag`.

### Requirements

1. **`AbstractNamingStrategy` abstract class** — importable from the `naming-strategy` module.
   - Implements the `NamingStrategy` interface.
   - `getClassName(file: string, separator?: string): string` — converts a file path to a PascalCase class name by extracting the basename (without extension) and converting separator-delimited parts to PascalCase. The `separator` parameter defaults to `'-'`. For example, `'foo-bar.model.ts'` with separator `'-'` yields `'FooBar'`.

2. **`EntityCaseNamingStrategy` class** — extends `AbstractNamingStrategy`, importable from the `naming-strategy` module.
   - `classToTableName(entityName: string): string` — returns `entityName` unchanged.
   - `joinColumnName(propertyName: string): string` — returns `propertyName` unchanged.
   - `joinKeyColumnName(entityName: string, referencedColumnName?: string): string` — returns `entityName` with the first letter lowercased (e.g., `'BookTag'` → `'bookTag'`).
   - `joinTableName(sourceEntity: string, targetEntity: string, propertyName?: string): string` — returns `'{sourceEntity}_to_{targetEntity}'` (e.g., `'BookTag_to_FooBar'`).
   - `propertyToColumnName(propertyName: string): string` — returns `propertyName` unchanged.
   - `referenceColumnName(): string` — returns `'id'`.

3. **Existing naming strategies** (`UnderscoreNamingStrategy`, `MongoNamingStrategy`) should be updated to extend `AbstractNamingStrategy`.

---

## Target 3: Logger Namespace System

The current logger has separate `debug()` and `info()` methods with a simple boolean debug mode toggle. This makes it impossible to filter logs by category (e.g., show only query logs during debugging but suppress discovery output).

We plan to replace the two-method approach with a single `log(namespace, message)` method that supports namespace-based filtering. Debug mode can be set to `true` (all namespaces), `false` (nothing), or an array of specific namespace strings to enable.

For example, enabling only query logging: `new Logger(console.log, ['query'])`. Later, switching to full debug: `logger.setDebugMode(true)`.

### Requirements

1. **`Logger` class** — importable from the utils module.
   - Constructor: `constructor(logger: (message: string) => void, debugMode: boolean | LoggerNamespace[] = false)`
     - `debugMode` property should be public.
   - `log(namespace: LoggerNamespace, message: string): void`:
     - If `debugMode` is `false`, do nothing.
     - If `debugMode` is `true`, invoke the logger callback.
     - If `debugMode` is an array of namespaces, invoke the logger callback only if `namespace` is in the array.
   - `setDebugMode(debugMode: boolean | LoggerNamespace[]): void` — updates the debug mode.
   - The previous `debug()` and `info()` methods are removed.

2. **`LoggerNamespace` type**: `'query' | 'query-params' | 'discovery' | 'info'`

---

## Target 4: Utility Path & Helper Methods

Several utility operations (normalizing file paths, computing relative/absolute paths, setting default values on objects) are needed across the codebase but don't exist yet. We plan to add them as static methods on the existing `Utils` class.

### Requirements

1. **`Utils.normalizePath(path?: string): string`** — importable from the utils module. Normalizes a file path to a canonical form: forward slashes only, no trailing slash, and relative paths without a leading `./` or `/` get `'./'` prepended. An empty/undefined input returns `'.'`.
   - Examples: `normalizePath()` → `'.'`, `normalizePath('./test')` → `'./test'`, `normalizePath('./test/foo/bar/')` → `'./test/foo/bar'`, `normalizePath('test/')` → `'./test'`, `normalizePath('/test')` → `'/test'`.

2. **`Utils.relativePath(path: string, relativeTo: string): string`** — returns `path` relative to `relativeTo`, then normalized via `normalizePath`.
   - Example: `relativePath(process.cwd() + '/tests/', process.cwd())` → `'./tests'`.

3. **`Utils.absolutePath(path: string, baseDir?: string): string`** — if `path` is already absolute, returns it normalized; otherwise resolves against `baseDir` (defaults to `process.cwd()`) and normalizes. An empty string `''` is treated as a relative path and resolves to `baseDir` itself.
   - Example: `absolutePath('./test')` → normalized `process.cwd() + '/test'`.

4. **`Utils.defaultValue(prop: object, key: string, defaultValue: any): void`** — sets `prop[key] = defaultValue` only if `prop[key]` is `undefined`.

---

## Target 5: Simplified Entity Definition

The current entity system requires entities to merge with the `IEntity` interface, which pollutes the entity's public interface with internal ORM methods. We plan to introduce clean marker interfaces that entities implement, plus a centralized typings module that exports all core type definitions.

After this change, entities simply implement a marker interface (e.g., `class User implements IdEntity<User>`), keeping their public interface clean, and type-safe queries use `FilterQuery<User>` for compile-time checking of query conditions.

### Requirements

1. **New entity interfaces** — all importable from the library's main entry point:
   - `IdEntity<T>` — for entities with numeric/string PK on `id` property.
   - `UuidEntity<T>` — for entities with string PK on `uuid` property.
   - `MongoEntity<T>` — for MongoDB entities where `id: string` and `_id: ObjectId` are required.
   - `AnyEntity<T, PK>` — generic base for entities with custom PK property names. Used by the ORM internally to identify entity instances.

2. **`PrimaryKeyType` symbol** — a symbol constant exported from the main entry point. Entities can use `[PrimaryKeyType]: type` to hint the ORM about their primary key type.

3. **New type exports** — the following types must be exported from the library's main entry point:
   - `Constructor<T>` — generic constructor type.
   - `Dictionary<T>` — generic string-keyed object type (defaults to `any` values).
   - `Primary<T>` — infers the primary key type from an entity (resolves `_id`, `uuid`, or `id` in that order).
   - `FilterQuery<T>` — type-safe query conditions supporting nested properties and operators.
   - `OperatorMap<T>` — operator map type supporting: `$eq`, `$ne`, `$in`, `$nin`, `$not`, `$gt`, `$gte`, `$lt`, `$lte`, `$like`, `$re`.
   - `EntityProperty<T>` — full property metadata type.
   - `EntityMetadata<T>` — full entity metadata type.

4. **`WrappedEntity<T, PK>`** — type combining `AnyEntity<T, PK>` with `IWrappedEntity<T, PK>`, providing access to ORM internal methods (`toJSON`, `toObject`, `init`, etc.) via a typed wrapper.

5. **New typings module**: all the above types should be defined in a new `lib/typings.ts` file, re-exported from the library's main entry point (`lib/index.ts`).

---

## Target 6: Decorator Enhancements

The decorator system currently supports `@Entity`, `@Property`, `@PrimaryKey`, and relationship decorators. We plan to add three new decorators for enum properties, custom repository registration, and serialized primary key fields.

For example, `@Enum(() => MyEnum)` on a property will automatically extract the enum values for schema generation, and `@Repository(Book)` on a class registers it as the custom repository for `Book`.

### Requirements

1. **`@Enum()` decorator** — importable from the decorators module and the main entry point.
   - Accepts either an options object `EnumOptions` or a factory function `() => Dictionary`.
   - When given a factory function, calls it to obtain the enum object and extracts its values as `items`.
   - Registers the property in metadata with `enum: true` and `reference: ReferenceType.SCALAR`.
   - `EnumOptions` extends `PropertyOptions` with an additional `items?: (number | string)[] | (() => Dictionary)` field.

2. **`@Repository()` decorator** — importable from the decorators module and the main entry point.
   - Takes an entity class as parameter: `Repository<T>(entity: EntityClass<T>)`.
   - Registers the decorated class as a custom `EntityRepository` for the given entity in metadata.

3. **`@SerializedPrimaryKey()` decorator** — importable from the decorators module and the main entry point.
   - Marks a property as the serialized form of the primary key.
   - Sets `EntityMetadata.serializedPrimaryKey` to the decorated property name (string), following the same pattern as `@PrimaryKey()` which sets `meta.primaryKey` to the property name.

4. **Deprecation of `fk` option**: The `fk` option in `@ManyToOne` and `@OneToMany` decorators is deprecated. Passing `fk` should throw an error with message: `@ManyToOne({ fk })' is deprecated, use 'inversedBy' instead in '{EntityName}.{propertyName}'` (for ManyToOne) or `@OneToMany({ fk })' is deprecated, use 'mappedBy' instead in '{EntityName}.{propertyName}'` (for OneToMany).

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Custom types system fully functional with singleton pattern and validation
- Naming strategies use shared abstract base class
- Logger supports namespace-based filtering with backward-compatible API
- All new utility methods handle edge cases (empty paths, undefined values)
- Entity interfaces exported cleanly without polluting entity classes
- All new decorators register correct metadata
- Existing APIs remain unchanged (backward compatibility)
