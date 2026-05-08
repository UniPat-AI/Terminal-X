# TypeScript ORM Architecture Modernization Development Roadmap

## Overview

This library is a TypeScript ORM for Node.js based on Data Mapper, Unit of Work, and Identity Map patterns. It supports multiple SQL databases and MongoDB, offering decorator-based entity definitions, automatic change tracking, and a powerful query builder. The project is evolving toward a modular architecture with first-class support for advanced relational mapping patterns.

---

## Goals

Our primary goal for this release is to restructure the project into a modular monorepo of focused packages while introducing several high-impact ORM features that have been long requested by users. The centerpiece features are **entity-level filters** (data visibility scopes), **event subscribers** with flush lifecycle hooks, and **embeddable value objects** — these three together dramatically improve how applications can model complex domain logic. Additionally, **single table inheritance** (STI) brings a long-awaited inheritance mapping strategy, closing a significant gap compared to other ORMs.

In parallel, we plan to land several independent improvements: computed properties via SQL formulas, lazy scalar properties for selective loading, significant query builder enhancements (subqueries, raw SQL snippets, auto-joining for updates/deletes), and a structured exception hierarchy for driver errors. These are self-contained and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Filters and Scopes** — Declarative data visibility rules that automatically apply conditions to queries
- **Target 2: Event Subscribers and Flush Events** — Class-based event system for hooking into entity lifecycle and flush operations
- **Target 3: Embeddable Entities** — Value objects embedded as inline columns in parent entity tables
- **Target 4: Single Table Inheritance** — Mapping class hierarchies to a single database table with discriminator column
- **Target 5: Computed Properties and Lazy Scalars** — SQL formula columns and selective property loading
- **Target 6: Query Builder Enhancements** — Subqueries, raw SQL snippets, NULLS ordering, and pagination flags
- **Target 7: Custom Driver Exceptions** — Structured exception hierarchy for database driver errors

---

## Prerequisites: Monorepo Package Structure

Before implementing the feature targets below, the project must be restructured from its current single-package layout (all source code under `lib/`) into a scoped monorepo with packages under `packages/`. This restructuring is the foundation that enables the `@mikro-orm/core` and `@mikro-orm/sqlite` import paths referenced throughout this document.

### Required Package Layout

- **`packages/core/src/`** — Contains all core ORM functionality. Migrate the existing code from `lib/` (decorators, entity management, metadata discovery, unit of work, query building, connections, caching, hydration, naming strategies, utilities, types, etc.) into this package. The entry point `packages/core/src/index.ts` must export the full public API, including all existing exports (e.g., `MikroORM`, `EntityManager`, `Entity`, `PrimaryKey`, `Property`, `ManyToOne`, `OneToMany`, `Collection`, `wrap`, `QueryOrder`, `QueryFlag`, `ReferenceType`, etc.) as well as the new decorators, interfaces, enums, and exception classes introduced in the targets below.

- **`packages/sqlite/src/`** — Contains the SQLite database driver. Extract the SQLite-specific driver, connection, platform, and schema helper code into this package. The entry point `packages/sqlite/src/index.ts` must export `SqliteDriver` and related SQLite-specific classes.

### Module Resolution

Import paths follow the pattern `@mikro-orm/{package-name}`, resolving to `packages/{package-name}/src/`. For example:
- `import { MikroORM, Entity, Filter } from '@mikro-orm/core'` resolves to `packages/core/src/`
- `import { SqliteDriver } from '@mikro-orm/sqlite'` resolves to `packages/sqlite/src/`

### Default Metadata Provider

As part of the monorepo restructuring, the default metadata provider must change. The existing `TsMorphMetadataProvider` (which analyzes TypeScript source files via `ts-morph`) is no longer appropriate as the default because it requires access to TypeScript source files at runtime. Create a new `ReflectMetadataProvider` class in `packages/core/src/metadata/` that uses the `reflect-metadata` library to read type information from decorators at runtime, and set it as the default `metadataProvider` in `Configuration`. The existing `TsMorphMetadataProvider` should remain available as an optional advanced provider.

---

## Target 1: Filters and Scopes

Filters (also called association scopes) allow defining data visibility rules that are automatically applied to queries. This is essential for patterns like soft deletes, multi-tenancy, and row-level security. Without filters, every query must manually include the same conditions, which is error-prone and verbose.

A filter is defined via the `@Filter()` decorator on an entity class. Each filter has a name and a condition — either a static object or a callback function that receives arguments and returns a condition object. Filters can be enabled by default and controlled per-query via the `filters` option on `find()`, `findOne()`, `findAndCount()`, `findOneOrFail()`, `count()`, `nativeUpdate()`, and `nativeDelete()`.

Typical usage: define a `@Filter({ name: 'active', cond: { deletedAt: null }, default: true })` on an entity, and all queries against that entity automatically include the soft-delete condition unless explicitly disabled.

### Requirements

1. **`@Filter()` decorator** — importable from `@mikro-orm/core`. Accepts an options object with:
   - `name: string` — unique filter name
   - `cond: FilterQuery | ((args: Dictionary) => FilterQuery)` — static condition object or callback that receives arguments and returns a condition. The callback may also be async.
   - `default?: boolean` — if `true`, the filter is enabled by default on all queries (default: `false`)
   - Multiple `@Filter()` decorators can be stacked on a single entity
   - Filter metadata is stored in entity metadata under `filters` keyed by filter name

2. **Filter control in FindOptions** — the `filters` option on `em.find()`, `em.findOne()`, `em.count()`, `em.nativeUpdate()`, `em.nativeDelete()` accepts:
   - An array of filter names to enable: `filters: ['expensive', 'long']`
   - An object to enable/disable individual filters: `filters: { hasAuthor: false, long: true }`
   - An object with parameters for parametric filters: `filters: { writtenBy: { name: 'God' } }`
   - `filters: false` to disable all filters (including defaults)
   - `filters: true` to enable only default filters (same as omitting the option)
   - For `nativeUpdate` and `nativeDelete`, the `filters` option is passed as an options object in the third parameter: e.g., `nativeDelete(entityName, where, { filters: false })`. The existing transaction context is handled internally by the EntityManager.

3. **Global filters via EntityManager** — `em.addFilter(name, cond, entityOrArray?, enabled?)`:
   - Registers a filter dynamically on the EM instance
   - If no entity is specified, the filter applies to all entities (global filter)
   - If an entity or array of entities is specified, the filter only applies to those entities
   - Global filters are enabled by default unless `enabled` is explicitly `false`

4. **Filter parameters** — `em.setFilterParams(name, args)`:
   - Sets parameter values for a named filter
   - Parameters are passed to the filter's `cond` callback when the filter is applied
   - If a parametric filter is enabled but no arguments are provided, it should throw an error with message `No arguments provided for filter '{name}'`

---

## Target 2: Event Subscribers and Flush Events

Currently, entity lifecycle hooks (`@BeforeCreate`, `@AfterUpdate`, etc.) are defined directly on entity classes, which pollutes entity prototypes and can't handle cross-entity concerns. Event subscribers provide a clean separation: a standalone class that subscribes to lifecycle events for one or more entities.

Additionally, the flush operation itself had no hooks. Flush events solve this by providing `beforeFlush`, `onFlush`, and `afterFlush` hooks that fire during the commit phase, enabling powerful patterns like automatic audit logging and computed entity creation based on change sets.

A typical subscriber class implements the `EventSubscriber` interface, is decorated with `@Subscriber()`, and optionally restricts which entities it listens to via `getSubscribedEntities()`.

### Requirements

1. **`EventSubscriber<T>` interface** — importable from `@mikro-orm/core`. All methods are optional:
   - `getSubscribedEntities?(): EntityName<T>[]` — restricts which entities this subscriber listens to. If omitted, subscribes to all entities.
   - `onInit?(args: EventArgs<T>): void` — fires when an entity is created via `em.create()` or loaded from DB (synchronous)
   - `beforeCreate?(args: EventArgs<T>): Promise<void>`
   - `afterCreate?(args: EventArgs<T>): Promise<void>`
   - `beforeUpdate?(args: EventArgs<T>): Promise<void>`
   - `afterUpdate?(args: EventArgs<T>): Promise<void>`
   - `beforeDelete?(args: EventArgs<T>): Promise<void>`
   - `afterDelete?(args: EventArgs<T>): Promise<void>`
   - `beforeFlush?(args: FlushEventArgs): Promise<void>`
   - `onFlush?(args: FlushEventArgs): Promise<void>`
   - `afterFlush?(args: FlushEventArgs): Promise<void>`

2. **`EventArgs<T>` interface** — importable from `@mikro-orm/core`:
   - `entity: T` — the entity instance
   - `em: EntityManager` — the EntityManager instance
   - `changeSet?: ChangeSet<T>` — the change set (available in after* hooks)

3. **`FlushEventArgs` interface** — importable from `@mikro-orm/core`:
   - `em: EntityManager` — the EntityManager instance
   - `uow: UnitOfWork` — the UnitOfWork instance, providing access to change sets via `uow.getChangeSets()`, `uow.computeChangeSet(entity)`, `uow.recomputeSingleChangeSet(entity)`
   - Does NOT contain `entity` property (flush events are entity-agnostic)

4. **`@Subscriber()` decorator** — importable from `@mikro-orm/core`:
   - Applied to a class implementing `EventSubscriber`
   - Automatically registers the subscriber instance in metadata storage

5. **Flush event semantics**:
   - `beforeFlush` fires before change set computation — safe to persist new entities here
   - `onFlush` fires after change sets are computed — can inspect and modify change sets
   - `afterFlush` fires as the last step before flush resolves — fires even if there are no changes
   - All three flush events fire on every `em.flush()` call, in order: beforeFlush → onFlush → afterFlush

6. **Event dispatch order**: for a single `persistAndFlush` of entity X:
   - beforeFlush → beforeCreate(X) → afterCreate(X) → onFlush → afterFlush
   - For updates: beforeFlush → beforeUpdate(X) → afterUpdate(X) → onFlush → afterFlush
   - For deletes: beforeFlush → beforeDelete(X) → afterDelete(X) → onFlush → afterFlush

---

## Target 3: Embeddable Entities

Embeddables are classes that are not entities themselves but are embedded within entities. They reduce duplication by extracting common property groups (like addresses, date ranges, coordinates) into reusable value objects. The embedded properties are stored as inline columns in the parent entity's table, with configurable column name prefixes.

A user entity with an embedded address results in a single database table where `address.street` becomes a column named `address_street` (with default prefix) or just `street` (with prefix disabled).

### Requirements

1. **`@Embeddable()` decorator** — importable from `@mikro-orm/core`:
   - Applied to a class that serves as an embeddable value object
   - Sets `embeddable: true` in entity metadata
   - Embeddable classes can only contain properties with basic `@Property()` mapping

2. **`@Embedded()` decorator** — importable from `@mikro-orm/core`. Accepts an options object:
   - `entity?: string | (() => AnyEntity)` — the embeddable class (auto-inferred from type if not provided)
   - `prefix?: string | boolean` — column name prefix strategy:
     - `true` (default): prefix with property name + underscore (e.g., property `address1` → column `address1_street`)
     - A string value: use that string as prefix (e.g., `prefix: 'addr_'` → column `addr_street`)
     - `false`: no prefix (e.g., column is just `street`)
   - `nullable?: boolean` — if `true`, all embedded columns are nullable
   - The embedded property has `reference: ReferenceType.EMBEDDED` in metadata. You will need to add `EMBEDDED = 'embedded'` to the `ReferenceType` enum (currently in `lib/entity/enums.ts`), following the existing naming convention (e.g., `SCALAR = 'scalar'`)
   - During metadata discovery, each property of the embeddable class is expanded into a separate `EntityProperty` entry on the parent entity's metadata, keyed by `{prefix}{fieldName}` (e.g., `address1_street`). These flattened property entries have `reference: ReferenceType.SCALAR` and inherit the original field's type.

3. **Persistence and loading**:
   - When persisting, embeddable object properties are flattened to individual columns with appropriate prefix
   - When loading, column values are reconstituted into an instance of the embeddable class
   - The loaded embeddable must be an `instanceof` the embeddable class (not a plain object)

4. **Querying by embedded properties**:
   - Queries can filter by embedded fields using object notation: `em.findOne(User, { address1: { city: 'London' } })`
   - Regex patterns work on embedded fields: `{ address1: { city: /^London/ } }`
   - `$or` can be used at the entity level with embedded conditions: `{ $or: [{ address1: { city: 'A' } }, { address1: { city: 'B' } }] }`
   - Using operators *inside* the embedded object is not allowed and should throw: `{ address1: { $or: [...] } }` throws with message `Using operators inside embeddables is not allowed, move the operator above. (property: User.address1, payload: ...)`

5. **Assignment via `wrap(entity).assign()`**:
   - Assigning an object to an embedded property creates an instance of the embeddable class
   - The assigned value must be an `instanceof` the embeddable class after assignment

---

## Target 4: Single Table Inheritance

Single Table Inheritance (STI) is an inheritance mapping strategy where all classes of a hierarchy are mapped to a single database table. A discriminator column distinguishes which class each row represents. This is useful when entities share many common fields and the hierarchy is shallow.

For example, a `BaseUser` with subclasses `Employee`, `Manager`, and `CompanyOwner` (where `CompanyOwner extends Manager extends BaseUser`) can all be stored in a single `base_user` table with a `type` column.

### Requirements

1. **Discriminator configuration** in `@Entity()` options on the root entity:
   - `discriminatorColumn: string` — the column name used to store the type discriminator (e.g., `'type'`)
   - `discriminatorMap: Record<string, string>` — maps discriminator values to entity class names (e.g., `{ employee: 'Employee2', manager: 'Manager2', owner: 'CompanyOwner2' }`)
   - The discriminator column is NOT defined as a regular `@Property()` — it is managed automatically
   - The discriminator value is NOT accessible as a property on entity instances (`(entity as any).type` should be `undefined`)

2. **Entity hierarchy**:
   - The root entity declares `discriminatorColumn` and `discriminatorMap`
   - Child entities use `@Entity()` without any special options and extend the parent class
   - Multi-level inheritance is supported (e.g., `CompanyOwner extends Manager extends BaseUser`)
   - All entities in the hierarchy share the same database table (named after the root entity)

3. **Automatic discriminator map generation**:
   - If no `discriminatorMap` is provided but `discriminatorColumn` is set with child entities that `extends` the root, the map is generated automatically using lowercased class names as discriminator values
   - The generated discriminator column property has `enum: true`, `type: 'string'`, `index: true`, and `items` containing all discriminator values

4. **Persistence and loading**:
   - When persisting, the correct discriminator value is written automatically
   - When loading from the base entity class, the ORM returns instances of the correct subclass based on the discriminator value
   - Finding `BaseUser` returns a mixed array of `Employee`, `Manager`, `CompanyOwner` instances
   - Finding a specific subclass (e.g., `CompanyOwner`) returns only entities of that subclass

5. **Identity map**: all STI entities share the identity map key based on the root entity name (e.g., `BaseUser2-{id}`). Note: the identity map should be implemented as a `Map<string, AnyEntity>` (rather than a plain object), so that standard `Map` methods such as `.keys()` and `.values()` are available.

6. **Lifecycle hooks**: hooks defined on parent classes are inherited by child classes. Child classes can add additional hooks that run after the parent hooks.

---

## Target 5: Computed Properties and Lazy Scalar Properties

Two enhancements to property definitions: SQL-computed formula properties for read-only derived values, and lazy scalar properties for selective loading of large columns.

### Requirements

1. **`@Formula()` decorator** — importable from `@mikro-orm/core`:
   - Accepts either a string SQL expression or a callback `(alias: string) => string`
   - Creates a read-only property that is automatically included in SELECT clauses
   - The property has `persist: false` (not written to database) and `reference: ReferenceType.SCALAR` in metadata. The SQL expression (string or resolved callback) is stored as the `formula` field in the property metadata.
   - Example: `@Formula('price * 1.19')` creates a `priceTaxed` property computed by the database
   - Example: `@Formula('(select 123)')` can use subselects
   - When using a callback form: `@Formula(alias => \`${alias}.price * 1.19\`)` receives the entity alias

2. **Lazy scalar properties**:
   - Any `@Property()` can be marked with `lazy: true`
   - Lazy properties are omitted from the default SELECT clause
   - To load a lazy property, use the `populate` option: `em.find(Entity, {}, { populate: ['text'] })`
   - If the entity is already loaded, use `refresh: true` in FindOptions to reload with the lazy property

---

## Target 6: Query Builder Enhancements

Several improvements to the query builder make it more expressive: raw SQL snippets can be used in expressions, subqueries can be composed from other query builders, ordering supports NULLS positioning, and a pagination flag enables proper count queries with complex joins.

### Requirements

1. **`qb.raw(sql)` method** — returns a raw SQL expression object that can be used in query builder operations:
   - Usable in update values: `qb.update({ price: qb.raw('price + 1') })`
   - The raw expression is embedded directly in the generated SQL without parameterization

2. **Subquery support via `qb.as(alias)`** — converts a query builder into a subquery that can be used as a select column:
   - `qb1.count('b.uuid', true).where({ author: qb1.ref('a.id') })` builds a correlated subquery
   - `qb2.select(['*', qb1.as('Author.booksTotal')])` adds the subquery as a computed column
   - `qb.ref(column)` creates a reference to another query's column

3. **`qb.withSubQuery(knexQuery, alias)`** — embeds a subquery in the WHERE clause:
   - The knex query is used as a subquery that can be filtered with operators
   - Example: `.withSubQuery(qb1, 'a.booksTotal').where({ 'a.booksTotal': { $in: [1, 2, 3] } })`

4. **`QueryOrder` NULLS positioning** — the `QueryOrder` enum includes NULLS ordering variants whose values are space-separated SQL fragments (not underscores):
   - `QueryOrder.ASC_NULLS_LAST = 'ASC NULLS LAST'`, `QueryOrder.ASC_NULLS_FIRST = 'ASC NULLS FIRST'`
   - `QueryOrder.DESC_NULLS_LAST = 'DESC NULLS LAST'`, `QueryOrder.DESC_NULLS_FIRST = 'DESC NULLS FIRST'`
   - Lowercase versions: `QueryOrder.asc_nulls_last = 'asc nulls last'`, `QueryOrder.asc_nulls_first = 'asc nulls first'`, `QueryOrder.desc_nulls_last = 'desc nulls last'`, `QueryOrder.desc_nulls_first = 'desc nulls first'`

5. **`QueryFlag.PAGINATE = 'PAGINATE'`** — a query flag that enables pagination-aware queries:
   - When set, the ORM uses a subquery for the primary key selection to handle pagination correctly with joins

6. **`QueryFlag.UPDATE_SUB_QUERY` and `QueryFlag.DELETE_SUB_QUERY`** — query flags used internally when generating subquery-based UPDATE/DELETE statements:
   - `QueryFlag.UPDATE_SUB_QUERY = 'UPDATE_SUB_QUERY'`
   - `QueryFlag.DELETE_SUB_QUERY = 'DELETE_SUB_QUERY'`

7. **`LoadStrategy` enum** — importable from `@mikro-orm/core`, defines loading strategies:
   - `LoadStrategy.SELECT_IN = 'select-in'` — default strategy, uses separate queries
   - `LoadStrategy.JOINED = 'joined'` — uses JOINs to load relations in a single query

---

## Target 7: Custom Driver Exceptions

A structured exception hierarchy replaces generic database errors with typed exceptions that allow applications to handle specific error conditions (unique constraint violations, foreign key errors, deadlocks) without parsing error messages.

### Requirements

1. **`DriverException`** — base class, extends `Error`, importable from `@mikro-orm/core`:
   - Constructor accepts a `previous: Error` and copies its properties
   - Sets `this.name` to the constructor name (e.g., `'UniqueConstraintViolationException'`)
   - Appends the previous error's stack to its own stack
   - Optional properties: `code?: string`, `errno?: number`, `sqlState?: string`, `sqlMessage?: string`, `errmsg?: string`

2. **Exception hierarchy** — all importable from `@mikro-orm/core`:
   - `ConnectionException extends DriverException` — connection-related errors
   - `ServerException extends DriverException` — server-related errors
   - `ConstraintViolationException extends ServerException`
   - `UniqueConstraintViolationException extends ConstraintViolationException`
   - `ForeignKeyConstraintViolationException extends ConstraintViolationException`
   - `NotNullConstraintViolationException extends ConstraintViolationException`
   - `DatabaseObjectExistsException extends ServerException`
   - `TableExistsException extends DatabaseObjectExistsException`
   - `DatabaseObjectNotFoundException extends ServerException`
   - `TableNotFoundException extends DatabaseObjectNotFoundException`
   - `DeadlockException extends ServerException`
   - `InvalidFieldNameException extends ServerException`
   - `LockWaitTimeoutException extends ServerException`
   - `NonUniqueFieldNameException extends ServerException`
   - `ReadOnlyException extends ServerException`
   - `SyntaxErrorException extends ServerException`

---

## Completion Criteria

- All new decorators (`@Filter`, `@Subscriber`, `@Embeddable`, `@Embedded`, `@Formula`) importable from `@mikro-orm/core`
- All new interfaces (`EventSubscriber`, `EventArgs`, `FlushEventArgs`) importable from `@mikro-orm/core`
- All exception classes importable from `@mikro-orm/core`
- `LoadStrategy` and `QueryFlag.PAGINATE` enums properly defined and exported
- `QueryOrder` enum includes NULLS ordering variants
- Existing EntityManager APIs remain backward compatible
- New features integrate properly with the SQLite driver via `@mikro-orm/sqlite`
