# TypeScript ORM Enhancement Development Roadmap

## Overview

This library is a TypeScript ORM for Node.js based on Data Mapper, Unit of Work, and Identity Map patterns. It supports multiple database backends and focuses on type safety, developer ergonomics, and flexible entity definition. The current development direction emphasizes providing more declarative, type-safe APIs for entity definition and improving transaction management granularity.

---

## Goals

Our primary goal this release is to introduce two foundational capabilities: a new declarative entity definition API (`defineEntity`) that infers entity types from property metadata, and a comprehensive transaction propagation system that gives developers fine-grained control over transaction boundaries. The `defineEntity` helper builds on the existing `EntitySchema` infrastructure but offers a fluent, composable property builder pattern that eliminates the need to write separate interface definitions. The transaction propagation system extracts transaction management into a dedicated `TransactionManager` class with seven propagation modes, mirroring patterns familiar from Java's Spring framework.

Alongside these two headline features, we plan to deliver three complementary improvements. First, a new `balanced` loading strategy that hybridizes the `joined` and `select-in` approaches — joining to-one relations while issuing separate queries for to-many relations — to avoid cartesian product explosion without the extra round-trips of pure `select-in`. Second, a reworking of how filters interact with relation loading, ensuring that filters on to-one relations correctly influence query generation across all loading strategies. Third, an option to trigger property `onCreate` hooks early during `em.create()` rather than deferring them to flush, which is useful for generating timestamps or default values at entity creation time.

The following capabilities are planned for this release:

- **Target 1: Declarative Entity Definition** — A new `defineEntity` helper with fluent property builders that infers entity types without separate interface definitions
- **Target 2: Transaction Propagation** — A `TransactionManager` with seven propagation modes for fine-grained transaction boundary control
- **Target 3: Balanced Loading Strategy** — A hybrid loading strategy that joins to-one relations but issues separate queries for to-many relations
- **Target 4: Relation Filter Improvements** — Correct handling of entity filters when loading relations across all strategies
- **Target 5: Early onCreate Hook Processing** — An option to trigger property `onCreate` hooks during `em.create()` instead of waiting for flush

---

## Target 1: Declarative Entity Definition

The existing `EntitySchema` API requires developers to first define a TypeScript interface for their entity, then separately write the schema configuration referencing that interface. This duplication is tedious and error-prone. We want a new `defineEntity` helper that accepts property definitions via a fluent builder API and automatically infers the entity type from the builder metadata — no separate interface needed.

The helper should produce an `EntitySchema` instance (the same type the ORM already understands), so it integrates seamlessly with existing discovery, hydration, and query infrastructure. Developers should be able to use `InferEntity<typeof MyEntity>` to extract the TypeScript type when they need it as a standalone interface.

A typical usage looks like:

```typescript
const p = defineEntity.properties;
const Book = defineEntity({
  name: 'Book',
  properties: p => ({
    id: p.integer().primary(),
    title: p.string(),
    author: () => p.manyToOne(Author).inversedBy('books'),
  }),
});
interface IBook extends InferEntity<typeof Book> {}
```

### Requirements

1. **`defineEntity` function** — importable from `@mikro-orm/core`. Accepts an options object with:
   - `name` (required string): the entity name
   - `properties`: either a static object of property builders, or a callback `(p) => ({...})` where `p` is the set of property builder factories
   - All other `EntityMetadata` fields are optional (e.g., `embeddable`, `tableName`)
   - Returns an `EntitySchema` instance
   - The `properties` callback form provides convenient access to property builder factories without importing them separately

2. **`defineEntity.properties` static property** — exposes the property builder factories so they can be used outside the callback (e.g., for reusable base property sets that are spread into multiple entities)

3. **Scalar property builders** — each returns a `PropertyOptionsBuilder` with fluent chainable methods. Available factories:
   - `string()`, `integer()`, `float()`, `smallint()`, `tinyint()`, `bigint()`, `double()`, `boolean()`, `datetime()`, `date()`, `time()`, `text()`, `blob()`, `array()`, `uuid()`, `uint8array()` — each infers the appropriate TypeScript type
   - `json<T>()` — generic type parameter for the JSON shape
   - `formula<T>(formulaString)` — virtual/computed property
   - `type<T>(typeClassOrString)` — explicit type specification
   - `enum(items?)` — accepts an array of literal values or a `() => EnumType` function

4. **PropertyOptionsBuilder chainable methods** — each returns a new builder instance (immutable pattern). The complete set of methods:
   - Column mapping: `name()`, `fieldName()`, `fieldNames()`, `columnType()`, `columnTypes()`
   - Type control: `type()`, `runtimeType()`, `$type<T>()` (type-level only override)
   - Schema constraints: `length()`, `precision()`, `scale()`, `nullable()`, `unsigned()`, `unique()`, `index()`, `check()`, `comment()`, `extra()`, `ignoreSchemaChanges(...changes)` (variadic, accepts individual change type strings)
   - Primary key: `primary()`, `autoincrement()`, `serializedPrimaryKey()`
   - Lifecycle: `onCreate()`, `onUpdate()`, `default()`, `defaultRaw()`, `generated()`, `returning()`
   - Serialization: `hidden()`, `serializer()`, `serializedName()`, `groups()`
   - Behavior: `persist()`, `hydrate()`, `trackChanges()`, `lazy()`, `ref()`, `version()`, `concurrencyCheck()`
   - Accessors: `setter()`, `getter()`, `getterName()`
   - Virtual: `formula()`
   - Ordering: `customOrder(...values)` (variadic, accepts individual order values)

5. **Relation builders** — each returns a specialized options builder:
   - `manyToOne(target)` → `ManyToOneOptionsBuilder` — automatically sets `ref: true`. Additional methods: `inversedBy()`, `primary()`, `mapToPk()`, `joinColumn()`, `joinColumns()`, `ownColumns()`, `referenceColumnName()`, `referencedColumnNames()`, `deleteRule()`, `updateRule()`, `deferMode()`
   - `oneToMany(target)` → initially exposes **only** `.mappedBy()`, which then returns a `OneToManyOptionsBuilder` with: `orphanRemoval()`, `orderBy()`, `where()`, `joinColumn()`, `joinColumns()`, `inverseJoinColumn()`, `inverseJoinColumns()`, `referenceColumnName()`, `referencedColumnNames()`
   - `manyToMany(target)` → `ManyToManyOptionsBuilder` — additional methods: `owner()`, `inversedBy()`, `mappedBy()`, `where()`, `orderBy()`, `fixedOrder()`, `fixedOrderColumn()`, `pivotTable()`, `pivotEntity()`, `joinColumn()`, `joinColumns()`, `inverseJoinColumn()`, `inverseJoinColumns()`, `referenceColumnName()`, `referencedColumnNames()`, `deleteRule()`, `updateRule()`
   - `oneToOne(target)` → `OneToOneOptionsBuilder` — automatically sets `ref: true`. Additional methods: `owner()`, `inversedBy()`, `primary()`, `mapToPk()`, `ownColumns()`, `deleteRule()`, `updateRule()`, `deferMode()`
   - All relation builders inherit `ReferenceOptionsBuilder` methods: `cascade()`, `eager()`, `strategy()`

6. **Embedded builder** — `embedded(target)` → `EmbeddedOptionsBuilder` — additional methods: `prefix()`, `prefixMode()`, `object()`, `array()`

7. **Enum builder** — `enum(items?)` → `EnumOptionsBuilder` — additional methods: `array()`, `nativeEnumName()`

8. **Lazy/self-referencing properties** — when a property value is a function (arrow function returning a builder), it must be lazily evaluated to support circular references (e.g., `friend: () => p.manyToOne(Foo)` where `Foo` references itself). The closure should only be evaluated when the property metadata is first accessed, not at definition time.

9. **Type inference** — `InferEntity<typeof MySchema>` must correctly infer the entity type from the builder metadata. Key type transformations:
   - `.nullable()` adds `| null | undefined` to the type
   - `.hidden()` wraps in `Hidden<T>` (excluded from `EntityDTO`)
   - `.onCreate()` and `.default()` wrap in `Opt<T>` (optional for creation)
   - `.ref()` wraps scalar in `ScalarReference<T>`; `.ref(false)` unwraps
   - `.lazy()` wraps in `ScalarReference<T>`
   - Relation builders: `manyToOne`/`oneToOne` infer `Reference<T>`, `oneToMany`/`manyToMany` infer `Collection<T>`

10. **Metadata parity** — an entity defined via `defineEntity` must produce identical `EntityMetadata` (accessible via `.meta`) as an equivalent entity defined via `new EntitySchema(...)` with the same options. The only difference should be internal IDs.

---

## Target 2: Transaction Propagation

Currently, nested `em.transactional()` calls always create savepoints. We want to support configurable transaction propagation modes so developers can control how nested transactional boundaries interact — whether they join the existing transaction, create a new independent one, require an existing one, etc.

For example, with `REQUIRED` propagation, an inner transactional call joins the outer transaction rather than creating a savepoint:

```typescript
await em.transactional(async (outerEm) => {
  // outer transaction
  await outerEm.transactional(async (innerEm) => {
    // innerEm shares the same transaction as outerEm
  }, { propagation: TransactionPropagation.REQUIRED });
});
```

### Requirements

1. **`TransactionPropagation` enum** — importable from `@mikro-orm/core`, with seven values:
   - `REQUIRED = 'required'` — join existing transaction or create new one
   - `REQUIRES_NEW = 'requires_new'` — always create independent transaction
   - `NESTED = 'nested'` — create savepoint if transaction exists, otherwise new transaction
   - `NOT_SUPPORTED = 'not_supported'` — suspend existing transaction and execute without transaction
   - `SUPPORTS = 'supports'` — use transaction if available, otherwise execute non-transactionally
   - `MANDATORY = 'mandatory'` — require existing transaction, throw error if none exists
   - `NEVER = 'never'` — must execute without transaction, throw error if one exists

2. **`TransactionOptions` extension** — the existing `TransactionOptions` interface gains a new optional `propagation?: TransactionPropagation` field

3. **`TransactionManager` class** — importable from `@mikro-orm/core`. Constructor takes an `EntityManager` instance. Public method:
   - `handle<T>(cb: (em: EntityManager) => T | Promise<T>, options?: TransactionOptions): Promise<T>` — dispatches to the appropriate propagation handler based on `options.propagation` (defaults to `NESTED`)

4. **`TransactionStateError` class** — importable from `@mikro-orm/core`, extends `ValidationError`. Static factory methods:
   - `requiredTransactionNotFound(propagation: string)` — message: `'No existing transaction found for transaction marked with propagation "{propagation}"'`
   - `transactionNotAllowed(propagation: string)` — message: `'Existing transaction found for transaction marked with propagation "{propagation}"'`
   - `invalidPropagation(propagation: string)` — message: `'Unsupported transaction propagation type: {propagation}'`

5. **`em.transactional()` integration** — the `propagation` option must be respected when passed to `em.transactional()`. The existing behavior (always creating savepoints for nested calls) corresponds to `NESTED` and should remain the default.

6. **Propagation behavior**:
   - `REQUIRED`: when an existing transaction is present, the callback runs within it (no savepoint, no new transaction); when no transaction exists, a new one is created
   - `NESTED`: when an existing transaction is present, a savepoint is created; when no transaction exists, a new transaction is created. This is the current default behavior.
   - `SUPPORTS`: when a transaction is present, join it; when none exists, execute without transaction
   - `MANDATORY`: when a transaction is present, join it; when none exists, throw `TransactionStateError.requiredTransactionNotFound`
   - `NEVER`: when no transaction exists, execute normally; when one exists, throw `TransactionStateError.transactionNotAllowed`. The error is thrown before the callback executes, so the outer transaction is not affected and can continue to commit normally.
   - `REQUIRES_NEW`: suspend existing transaction, create a new independent one
   - `NOT_SUPPORTED`: suspend existing transaction and execute without any transaction

7. **`@Transactional` decorator extension** — the decorator's options type gains a new optional `contextName?: string` property for specifying which EntityManager context to resolve from `TransactionContext` or `RequestContext`

---

## Target 3: Balanced Loading Strategy

The existing `joined` strategy loads all relations via SQL JOINs (risking cartesian product explosion with to-many relations), while `select-in` issues separate queries for every relation level (potentially causing many round-trips for deep to-one chains). We want a `balanced` strategy that joins to-one relations but issues separate queries for to-many relations, getting the best of both worlds.

For example, loading `Book.author.favoriteBook.tags.favoriteAuthor.test` with balanced strategy should produce just 2 queries: one joining the to-one chain (`book -> author -> favoriteBook`), and one for the to-many boundary (`tags`) that also joins the subsequent to-one relations (`favoriteAuthor -> test`).

### Requirements

1. **`LoadStrategy.BALANCED` enum value** — add `BALANCED = 'balanced'` to the `LoadStrategy` enum in `@mikro-orm/core`

2. **Strategy behavior** — when `loadStrategy: 'balanced'` is configured (globally or per-query):
   - To-one relations (`ManyToOne`, `OneToOne`) are loaded via SQL JOINs in the same query as their parent
   - To-many relations (`OneToMany`, `ManyToMany`) trigger a new separate query (like `select-in`), but within that query, subsequent to-one relations are again joined
   - The result is fewer queries than `select-in` (no extra query per to-one hop) while avoiding the cartesian explosion of `joined` (no multiplication of rows from to-many joins)
   - When multiple populate paths are requested, each distinct to-many relation level produces exactly one separate query (deduplicated across paths). For example, populating both `'author.favoriteBook.tags.favoriteAuthor'` and `'tags.favoriteAuthor.tests.parent'` on `Book` should produce 4 queries total: 1 main query joining all to-one chains, plus 3 separate queries for the distinct to-many collection groups encountered across all paths

3. **Configuration** — `'balanced'` can be set:
   - Globally via ORM config: `loadStrategy: 'balanced'`
   - Per-query via `find`/`findOne` options: `{ strategy: 'balanced' }`

---

## Target 4: Relation Filter Improvements

When an entity has a filter defined on it (e.g., a soft-delete filter `{ deletedAt: null }`), and that entity is loaded as a to-one relation, the filter condition should be applied as a JOIN condition — not just silently ignored. Previously, this worked inconsistently: only for not-null columns, only via filters (not `populateWhere`), and sometimes generated unused joins.

The improvement ensures that:
- Both filters and explicit `populateWhere` conditions produce correct JOIN conditions on to-one relations
- Not-null relations use `INNER JOIN` with the filter condition
- Nullable relations use `LEFT JOIN` with an additional `WHERE` condition that discards rows when the FK is present but the related entity is filtered out
- This works across all loading strategies (`select-in`, `joined`, `balanced`)

### Requirements

1. **Filter interaction with `populateWhere`** — when a filter is defined on a related entity (e.g., `@Filter({ name: 'notDeleted', cond: { deletedAt: null }, default: true })`) and a `populateWhere` condition is specified on a relation, both conditions must be applied correctly when populating that relation

2. **Cross-strategy consistency** — the filter behavior must work identically across all three loading strategies (`select-in`, `joined`, `balanced`). Specifically:
   - Entities that should be excluded by a filter must not appear in populated collections
   - The count returned by `findAndCount` must be consistent with the actual rows returned

3. **Runtime filter support** — filters added at runtime via `em.addFilter()` must also be correctly applied when populating relations, across all loading strategies

---

## Target 5: Early onCreate Hook Processing

Property `onCreate` hooks (e.g., `@Property({ onCreate: () => new Date() })`) are normally executed during the `flush()` operation. We want an option to trigger them early during `em.create()`, so that generated values (like timestamps) are available immediately after entity creation without waiting for a flush.

For example:

```typescript
const orm = await MikroORM.init({
  processOnCreateHooksEarly: true,
  // ...
});
const entity = em.create(MyEntity, { name: 'test' });
// entity.createdAt is already populated with a Date
```

### Requirements

1. **Global config option** — `processOnCreateHooksEarly: boolean` (default: `false`) in the ORM configuration

2. **Per-call option** — `em.create(Type, data, { processOnCreateHooksEarly: true })` overrides the global setting for that specific call

3. **Behavior** — when enabled, properties with an `onCreate` hook are automatically populated during `em.create()` if no explicit value was provided. Explicit values take precedence over hook-generated values (nullish coalescing semantics — only set if the property is `null` or `undefined`)

4. **Scope** — this option affects only `em.create()`. Entities created explicitly via constructor will still have their `onCreate` hooks processed during flush regardless of this option.

---

## Completion Criteria

- All new classes, functions, enums, and types importable from their documented paths (`@mikro-orm/core`)
- Existing APIs remain unchanged (backward compatibility)
- `defineEntity` produces metadata identical to equivalent `EntitySchema` definitions
- Transaction propagation modes behave as specified for all seven types
- Balanced loading strategy correctly splits queries at to-many boundaries
- Filters interact correctly with all three loading strategies
- `processOnCreateHooksEarly` fires hooks during `em.create()` when enabled
