# TypeScript ORM Transaction and Query Enhancement Roadmap

## Overview

This library is a TypeScript ORM for Node.js based on the Data Mapper, Unit of Work, and Identity Map patterns. It supports multiple SQL databases and MongoDB. Its development focuses on improving developer experience through better type safety, richer configuration options, and first-class transaction support.

---

## Goals

Our primary goal for this release is to introduce a `@Transactional()` method decorator that gives developers a declarative way to wrap any async method in an explicit database transaction, complementing the existing imperative `em.transactional()` API and the `@CreateRequestContext()` decorator. This new decorator will share a common context-resolution mechanism with the existing request-context decorators.

Alongside the transactional decorator, we plan to deliver several independent improvements: a new `prefixMode` option for embedded properties that corrects nested prefix calculation, an `onQuery` hook for global query interception, a behavioral change to upsert semantics for already-managed entities, new `andHaving()` / `orHaving()` methods on the query builder, a new validation for non-persistent composite relations during metadata discovery, and a formal deprecation warnings system with a renamed configuration option.

The following capabilities are planned for this release:

- **Target 1: Transactional method decorator** — Declarative transaction management via a `@Transactional()` decorator
- **Target 2: Embeddable prefix modes** — Correct nested prefix behavior for embedded properties with `prefixMode` option
- **Target 3: Query interception hook** — An `onQuery` configuration callback to modify SQL before execution
- **Target 4: Upsert managed entities** — Always issue the upsert query even for already-managed entities
- **Target 5: Query builder HAVING clause composition** — `andHaving()` and `orHaving()` methods for composable HAVING conditions
- **Target 6: Non-persistent composite relation validation** — Reject non-persistent relations targeting composite primary keys during discovery
- **Target 7: Deprecation warnings system** — Formal deprecation logging namespace with configurable suppression

---

## Target 1: Transactional Method Decorator

First-class support for transactions is one of the ORM's key strengths. Currently, transactions must be managed imperatively via `em.transactional(callback)` or by using `@CreateRequestContext()` with manual flushes. Developers want a decorator that wraps any async service method in an explicit transaction — the method body runs inside a transaction, and `flush` is called automatically before the promise resolves.

This target introduces a `@Transactional()` decorator. When applied to an async method, the decorator forks the caller's `EntityManager`, wraps the method execution in `em.transactional()`, and auto-flushes on resolution. The decorator shares its context resolution logic with the existing `@CreateRequestContext()` decorator via a common utility.

**Typical usage:** A service class has an `EntityManager` as a property. Decorating an async method with `@Transactional()` means any entities persisted inside that method are automatically committed when the method's promise resolves, or rolled back if it throws.

### Requirements

1. **`Transactional` decorator function**, exported from `@mikro-orm/core` (via `packages/core/src/decorators/Transactional.ts` and re-exported through `packages/core/src/decorators/index.ts`):
   - Signature: `function Transactional<T extends object>(options?: TransactionalOptions<T>): MethodDecorator`
   - `TransactionalOptions<T>` extends `TransactionOptions` with an optional `context` property of type `ContextProvider<T>`
   - Must only be applied to async methods; if the decorated method does not return a Promise, throw an error with the message: `'@Transactional() decorator can only be applied to async methods'`
   - The decorator resolves an `EntityManager` from the decorated class instance using the same resolution logic as `@CreateRequestContext()`. Resolution priority: the provided `context` option, then the instance's `em` property, then `TransactionContext.getEntityManager()`, then `RequestContext.currentRequestContext()?.em`
   - If no `EntityManager` can be resolved, throw an error: `'@Transactional() decorator can only be applied to methods of classes with \'orm: MikroORM\' or \'em: EntityManager\' property, or with a parameter for one of them'`
   - The resolved `EntityManager` is forked and `em.transactional()` is called with the original method as the callback, passing through any `TransactionOptions` (such as `isolationLevel`, `ctx`, etc.)

2. **`ContextProvider<T>` type**, exported from `@mikro-orm/core`:
   - Definition: `type ContextProvider<T> = MaybePromise<MikroORM> | ((type: T) => MaybePromise<MikroORM | EntityManager | EntityRepository<any> | { getEntityManager(): EntityManager }>)`
   - This type is used by both `@Transactional()` and the refactored `@CreateRequestContext()` / `@EnsureRequestContext()`

3. **`resolveContextProvider` utility function** in `packages/core/src/utils/resolveContextProvider.ts`:
   - Signature: `async function resolveContextProvider<T>(caller: T & { orm?: MaybePromise<MikroORM>; em?: MaybePromise<EntityManager> }, provider?: ContextProvider<T>): Promise<EntityManager | undefined>`
   - Centralizes the EntityManager resolution logic shared by all three decorators
   - Resolution chain: if `provider` is given, resolve it (supporting MikroORM, EntityManager, EntityRepository, or `{ getEntityManager() }` return values); otherwise fall back to the caller's `em` or `orm` properties

4. **Refactor `CreateRequestContext` and `EnsureRequestContext`**: These existing decorators must share the same `ContextProvider<T>` type and context resolution logic as `@Transactional()`, ensuring a consistent API across all three decorators. Their external behavior must remain backward-compatible.

---

## Target 2: Embeddable Prefix Modes

When using nested embeddable entities, the ORM prefixes column names based on the embedded property names. However, when a custom `prefix` is set on an embedded property, the behavior for nested embeddables was incorrect: the prefix override was treated as absolute regardless of nesting depth. This meant that a nested embedded's custom prefix would replace rather than concatenate with its parent's prefix.

This target introduces a `prefixMode` option that controls how embedded property prefixes interact with nesting. Two modes are available: `'absolute'` (the current default, prefix replaces the parent chain) and `'relative'` (prefix concatenates with parent prefixes, which will become the default in a future major version).

**Typical usage:** Given an entity `User` with an embedded `Contact` (default prefix `contact_`) that itself has an embedded `Address` (custom prefix `addr_`), in `absolute` mode the column for `Address.city` is `addr_city`, but in `relative` mode it becomes `contact_addr_city`.

### Requirements

1. **`EmbeddedPrefixMode` type**, exported from `packages/core/src/decorators/Embedded.ts`:
   - Definition: `type EmbeddedPrefixMode = 'absolute' | 'relative'`
   - Added as an optional `prefixMode` property on the `EmbeddedOptions` interface

2. **Per-property `prefixMode`**: The `@Embedded()` decorator accepts `prefixMode` in its options object, controlling this specific embedded property's prefix behavior.

3. **Global `embeddables.prefixMode` configuration**: A new ORM config section `embeddables: { prefixMode: 'absolute' | 'relative' }` sets the default mode for all embedded properties. The default is `'absolute'`.

4. **Prefix calculation behavior**: The final column prefix for each embedded property follows these rules:
   - If `prefix` is `true` (the default): the column name is the concatenation of all parent embedded property names separated by `_`
   - If `prefix` is `false`: the column name inherits the parent's prefix without adding a new segment
   - If `prefix` is a custom string: in `'absolute'` mode, the custom prefix replaces the entire parent chain; in `'relative'` mode, the custom prefix is concatenated after the parent's computed prefix

5. **`EntityProperty.prefixMode`**: The `EntityProperty` interface in `typings.ts` gains an optional `prefixMode?: EmbeddedPrefixMode` property that stores the resolved prefix mode for each embedded property.

---

## Target 3: Query Interception Hook

Sometimes developers need to modify generated SQL queries before execution — for example, to add observability hints, tenant filters, or custom comments. Currently there is no built-in way to intercept all queries.

This target adds an `onQuery` configuration callback that is invoked before every SQL query is executed, allowing the developer to transform the SQL string.

**Typical usage:** Set `onQuery: (sql, params) => sql + ' /* app_context */'` in the ORM configuration, and every query will have the comment appended.

### Requirements

1. **`onQuery` configuration option**:
   - Type: `(sql: string, params: unknown[]) => string`
   - Default: identity function `sql => sql`
   - Added to the ORM config options interface and default configuration
   - The callback receives the SQL string and parameter array, and must return the (possibly modified) SQL string

2. **Query interception point**: The `onQuery` callback must be invoked for every SQL query before execution. It receives the SQL string and parameter array, and the returned string replaces the original SQL both for logging and for sending to the database driver.

---

## Target 4: Upsert Managed Entities

Previously, calling `em.upsert()` on an entity that was already loaded into the current identity map (a "managed" entity) was silently treated as `em.assign()` — the upsert query was never fired, and an explicit `flush` was required to persist changes. This confused developers who expected every `upsert` call to issue a database query.

This target changes the default behavior so that the upsert query is always fired regardless of whether the entity is managed. A new configuration option allows opting back into the old behavior.

**Typical usage:** Load a user with `em.findOne(User, 123)`, then call `em.upsert(User, { id: 123, name: 'NewName' })` — the ORM now fires the `INSERT ... ON CONFLICT` query instead of silently merging.

### Requirements

1. **`upsertManaged` configuration option**:
   - Type: `boolean`
   - Default: `true` (new behavior enabled by default)
   - When `true`: `em.upsert()` and `em.upsertMany()` always fire the upsert query, even for managed entities
   - When `false`: revert to the old behavior where managed entities are handled via `em.assign()`

2. **EntityManager behavior changes**:
   - When `upsertManaged` is `true`, `em.upsert()` and `em.upsertMany()` always fire the upsert query to the database, even for entities already present in the identity map
   - The upserted entity maintains identity: if a managed entity already exists, it is updated in place and the same reference is returned

---

## Target 5: Query Builder HAVING Clause Composition

The query builder's `having()` method currently replaces any existing HAVING condition. Developers who need to compose multiple HAVING conditions (e.g., `tags > 0 AND tags < 100`) must build a single complex expression upfront.

This target adds `andHaving()` and `orHaving()` methods that compose HAVING conditions incrementally, analogous to how `andWhere()` / `orWhere()` work for WHERE clauses.

**Typical usage:** `qb.having('count > ?', [0]).andHaving('count < ?', [100]).orHaving('count = ?', [999])` produces `HAVING (((count > 0) AND (count < 100)) OR (count = 999))`.

### Requirements

1. **`andHaving()` method** on `SelectQueryBuilder`:
   - Signature: `andHaving(cond?: QBFilterQuery | string, params?: any[]): SelectQueryBuilder<Entity, ...>`
   - Appends the condition to the existing HAVING clause using `$and` operator
   - Returns `this` for chaining

2. **`orHaving()` method** on `SelectQueryBuilder`:
   - Signature: `orHaving(cond?: QBFilterQuery | string, params?: any[]): SelectQueryBuilder<Entity, ...>`
   - Appends the condition to the existing HAVING clause using `$or` operator
   - Returns `this` for chaining

3. **Composition semantics**: `andHaving()` and `orHaving()` compose with any previously set HAVING condition using `$and` or `$or` respectively. If no previous HAVING condition exists, they behave like a plain `having()` call. The existing `having()` method continues to replace any existing HAVING condition when called directly.

---

## Target 6: Non-Persistent Composite Relation Validation

Using `persist: false` on a to-one relation that targets an entity with a composite primary key causes runtime issues: the ORM internally rewrites such properties to `formula`, which only supports a single column. This silently breaks queries that involve the remaining columns.

This target adds a validation during metadata discovery that throws an error if a non-persistent relation targets a composite primary key.

**Typical usage:** Defining `@ManyToOne(() => User, { persist: false })` where `User` has a composite PK will now throw during discovery, guiding the developer to put `persist: false` on the scalar column properties instead.

### Requirements

1. **New validation in `MetadataValidator`**:
   - During `validateEntityDefinition`, check all `ManyToOne` and `OneToOne` properties
   - If a property has `persist: false` AND the target entity has `compositePK === true` AND the discovery option `checkNonPersistentCompositeProps` is `true`, throw a `MetadataError`
   - Error message format: `'{EntityName}.{propName} is non-persistent relation which targets composite primary key. This is not supported and will cause issues, \'persist: false\' should be added to the properties representing single columns instead.'`

2. **`checkNonPersistentCompositeProps` discovery option**:
   - Type: `boolean`
   - Default: `true`
   - Part of the `MetadataDiscoveryOptions` interface
   - When `false`, the validation is skipped

3. **`MetadataError.nonPersistentCompositeProp` static method** (in `packages/core/src/errors.ts`):
   - Generates the error with the message pattern described above

---

## Target 7: Deprecation Warnings System

The ORM currently has no formal way to communicate upcoming breaking changes to developers before they happen. When behaviors will change in a future major version, developers should receive advance warning.

This target introduces a `'deprecated'` logger namespace and an `ignoreDeprecations` configuration option, enabling the ORM to emit labeled deprecation warnings that developers can suppress individually or globally. Additionally, the `tsNode` configuration option is renamed to `preferTs` to better reflect its purpose (it controls TypeScript path preference, not ts-node enablement).

**Typical usage:** When a deprecated feature is used, the ORM logs a warning like `[deprecated] (D0001) Path for config file was inferred...`. Developers can suppress all warnings with `ignoreDeprecations: true` or suppress specific ones with `ignoreDeprecations: ['D0001']`.

### Requirements

1. **`'deprecated'` logger namespace**:
   - Add `'deprecated'` to the `LoggerNamespace` union type (in `packages/core/src/logging/Logger.ts`)
   - The `LoggerNamespace` type becomes: `'query' | 'query-params' | 'schema' | 'discovery' | 'info' | 'deprecated'`

2. **`ignoreDeprecations` option on `LoggerOptions`**:
   - Type: `boolean | string[]`
   - Default: `false` (not set in LoggerOptions, handled as `false` in logic)
   - When `true`: all deprecation warnings are suppressed
   - When an array of strings: warnings whose `context.label` matches any string in the array are suppressed; others are still shown
   - When `false` (default): all deprecation warnings are shown

3. **Deprecation namespace behavior**:
   - Deprecation messages are always visible regardless of `debugMode` setting — they are not gated behind debug mode like other namespaces
   - The only way to suppress deprecation messages is through the `ignoreDeprecations` option: when set to `true`, all deprecation messages are hidden; when set to an array, only messages whose label matches an entry in the array are hidden

4. **`ignoreDeprecations` ORM config option**:
   - Type: `boolean | string[]`
   - Default: `false`
   - Passed through to the logger during initialization

5. **`preferTs` configuration option**:
   - The existing `tsNode` option is renamed to `preferTs` to better reflect its purpose (controlling TypeScript path preference, not ts-node enablement)
   - For backward compatibility, if `tsNode` is provided in the configuration, its value should be used as the default for `preferTs`
   - All internal usages of the old option name must be updated to use the new name

---

## Completion Criteria

- All new decorators, types, and functions are importable from their documented module paths
- The `@Transactional()` decorator correctly wraps async methods in database transactions
- Embedded property prefix calculation respects the `prefixMode` option for nested embeddables
- The `onQuery` hook intercepts all SQL queries before execution
- `em.upsert()` fires the actual database query for managed entities by default
- `andHaving()` and `orHaving()` correctly compose HAVING conditions with proper operator precedence
- Non-persistent composite relation validation fires during metadata discovery
- The deprecation logging system supports global and per-label suppression
- All existing public APIs remain backward-compatible
