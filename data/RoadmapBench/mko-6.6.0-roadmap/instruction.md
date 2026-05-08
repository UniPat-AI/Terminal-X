# TypeScript ORM Enhancement Development Roadmap

## Overview

This library is a TypeScript-first Object-Relational Mapping framework for SQL and NoSQL databases, built around the Data Mapper, Unit of Work, and Identity Map patterns. Its development is progressively enhancing entity lifecycle management, code generation flexibility, and query composition capabilities.

---

## Goals

Our primary goal for this release is to **overhaul the filter system for relations**. Currently, filters can only be configured globally or at query time. We plan to allow filter configuration directly on relation property definitions, giving developers fine-grained control over which filters apply to each relation and with what parameters. This includes the ability to disable filters per-relation, provide default filter arguments at the entity definition level, and introduce a `strict` mode for filters on nullable relations. Together, these changes make the filter system more composable and predictable when working with soft-delete patterns, multi-tenancy, and other common filter use cases.

In parallel, several independent improvements are ready to land:
- **Private property accessors**: Support for `accessor` option on property decorators, enabling private backing fields with public getter/setter pairs while letting the ORM bypass or use these accessors as configured.
- **Entity generator enhancements**: New output modes for the entity generator — `defineEntity()` definitions and configurable enum generation styles (TypeScript enum, union type, or dictionary constant).
- **Raw query helper enhancement**: The `raw()` helper re-exported from SQL driver packages now accepts `QueryBuilder` and `Knex.QueryBuilder` instances, enabling their use in strictly-typed query contexts.
- **Core bug fixes**: Corrections to embedded property null assignment, single-table inheritance property discovery, and entity data shape preservation after merging.

The following capabilities are planned for this release:

- **Target 1: Filter Control on Relation Properties** — Allow configuring filter behavior directly on relation property definitions
- **Target 2: Strict Relation Filters** — Add a `strict` mode for filters on nullable relations that discards the owning entity instead of hydrating to `null`
- **Target 3: Private Property Accessors** — Support private backing fields with public get/set accessors via the `accessor` option
- **Target 4: Entity Generator Definition Modes and Enum Styles** — Add `defineEntity()` output mode, inferred entity types, and configurable enum generation
- **Target 5: Raw Helper with QueryBuilder Support** — Extend the `raw()` helper to accept QueryBuilder instances
- **Target 6: Core Bug Fixes** — Fix embedded null assignment, STI property inheritance, and entity data merge shape

---

## Target 1: Filter Control on Relation Properties

Filters are a powerful mechanism for automatically scoping queries (e.g., soft-delete, multi-tenancy). However, they currently apply uniformly — there is no way to specify that a particular relation should use different filter parameters than the global defaults, or that a specific relation should have certain filters disabled. This forces developers to manually manage filter state at query time for every relation that needs different behavior.

We plan to introduce per-relation filter configuration. When defining a relation property, developers will be able to specify which filters should be active and with what arguments. These per-property filter settings serve as defaults that are merged with (and can be overridden by) query-level filter options.

Additionally, when a nullable to-one relation targets an entity that is discarded by a filter (e.g., soft-deleted), and the `select-in` loading strategy is used, the relation should be hydrated to `null` rather than remaining as an uninitialized reference. This ensures consistent behavior across loading strategies.

### Requirements

1. **`filters` option on relation property builders**: The `defineEntity()` property builder API (`p.manyToOne()`, `p.oneToMany()`, `p.manyToMany()`) must support a `.filters()` method that accepts a `FilterOptions` value. `FilterOptions` is defined as `Dictionary<boolean | Dictionary> | string[] | boolean`:
   - A **string array** (e.g., `['status']`) enables the named filters with no arguments — arguments must be provided at query time or via `em.fork()`.
   - A **dictionary** (e.g., `{ status: { status: 'A' } }`) enables the named filters AND provides default arguments.
   - A **dictionary with `false`** (e.g., `{ filterName: false }`) disables a specific filter for this relation.
   - `false` disables all filters for this relation.
   - These per-property values are **merged** with query-level `filters` options. Query-level values take precedence when both specify the same filter.

2. **`Collection.load()` and `Ref.load()` respect property-level filters**: When loading a relation via `collection.loadItems()` or `ref.load()`, the property-level filter configuration is applied. Callers can override by passing their own `filters` option (e.g., `ref.load({ filters: false })` to bypass all filters).

3. **Select-in strategy: nullable to-one hydration**: When a to-one relation (ManyToOne or OneToOne) is nullable, and the target entity is discarded by a filter (e.g., soft-deleted), the relation must be hydrated to `null` rather than remaining as an uninitialized reference. This applies to all load strategies, including `select-in`. After this hydration, calling `em.flush()` must not produce any update queries (the `null` state is treated as authoritative).

4. **`FilterOptions` type**: This type must be exported from the core package. It is `Dictionary<boolean | Dictionary> | string[] | boolean`.

---

## Target 2: Strict Relation Filters

With filters applied to relations, nullable to-one relations present a design choice: when a filter discards the target entity, should the owning entity keep the relation as `null` (preserving the owning entity in results), or should the owning entity itself be discarded from results?

The default behavior (and the correct one for soft-deletes) is to hydrate the relation to `null` — a soft-deleted related entity should not cause the owning entity to disappear. However, for multi-tenancy filters, the opposite is desired: if a nullable relation points to a different tenant's entity, the entire owning entity should be discarded.

We plan to add a `strict` option to filter definitions. When `strict: true`, a filter that discards a nullable relation's target will also discard the owning entity from results.

### Requirements

1. **`strict` option on `FilterDef`**: The `@Filter()` decorator and `em.addFilter()` method must accept a `strict?: boolean` option. When `strict` is `true` and the filter discards a nullable relation target, the owning entity is removed from results rather than having the relation set to `null`.

2. **Default behavior preserved (non-strict)**: Without the `strict` option (or with `strict: false`), the existing behavior continues — filtered nullable relations are hydrated to `null`, and the owning entity remains in results. This is the correct behavior for soft-delete patterns.

3. **Interaction with `select-in` loading strategy**: When using `select-in` strategy with a non-eager nullable relation:
   - If the related entity is filtered out and the filter is **not strict**, the owning entity should still be returned (the relation stays uninitialized or null).
   - If the filter is **strict**, the owning entity would be discarded.
   - The key scenario: A `User` with a non-eager `lastDocument` relation (where `Document` has a soft-delete filter that is NOT strict) — populating `lastDocument` when the document is soft-deleted must NOT cause the `User` to be returned as `null`.

---

## Target 3: Private Property Accessors

Some applications need to intercept property reads and writes — for example, to deep-clone JSON data on get/set to prevent accidental mutation. TypeScript supports this via private backing fields with public getter/setter pairs. However, the ORM currently has no way to know about this pattern, and will try to work directly with the getter/setter, which may have unintended side effects during hydration and change tracking.

We plan to introduce an `accessor` option on property definitions that tells the ORM about the relationship between a backing field and its public accessor.

### Requirements

1. **`accessor` option on `@Property()` decorator**: Accepts either a `string` (the name of the public accessor) or `boolean`:
   - **`accessor: 'publicName'`** on the **backing property** (e.g., `@Property({ accessor: 'foo' }) private _foo`): The ORM uses the backing field (`_foo`) directly for reads/writes, bypassing the getter/setter. The `fieldName` is inferred from the accessor name (`foo`) unless specified explicitly.
   - **`accessor: true`** on the **getter/setter property** (e.g., `@Property({ accessor: true }) get foo()`): The ORM uses the getter/setter for all internal operations (hydration, change tracking, serialization). This is useful when the backing field is a native private (`#field`) that cannot be accessed externally.

2. **`accessor()` method on `defineEntity()` property builder**: The `p.json()` (and other property type builders) must support an `.accessor()` method:
   - `.accessor('_backingFieldName')`: Points to the backing property name, ORM uses it directly.
   - `.accessor()` (no argument, defaults to `true`): ORM uses the getter/setter.

3. **Schema generation**: The `accessor` option must not affect the generated database schema — the column name is always derived from the public accessor name (or explicit `fieldName`), not the backing field name.

4. **Backing field bypass mode** (`accessor: 'publicName'` or `.accessor('_field')`):
   - During `em.create()`, the ORM writes directly to the backing field, not through the setter.
   - During hydration (loading from DB), the ORM writes directly to the backing field.
   - During `em.flush()` change detection, the ORM reads directly from the backing field.
   - The getter/setter is NOT invoked for any ORM internal operations.
   - `JSON.stringify()` and `serialize()` should produce correct output using the public accessor name (not the backing field name), showing the backing field's value.

5. **Accessor passthrough mode** (`accessor: true` or `.accessor()`):
   - During `em.create()`, the ORM writes through the setter.
   - During hydration, the ORM writes through the setter.
   - During change detection, the ORM reads through the getter.
   - All ORM internal operations go through the getter/setter.
   - The entity class must use `forceConstructor: true` when the backing field is a native private (`#field`), since the ORM cannot assign to native privates directly.

---

## Target 4: Entity Generator Definition Modes and Enum Styles

The entity generator currently produces decorator-based entity definitions only. As the `defineEntity()` API matures, and as some teams prefer alternatives to TypeScript enums, the generator should support multiple output formats.

### Requirements

1. **`entityDefinition` option**: A new option for `orm.entityGenerator.generate()` that controls the output style. Accepted values:
   - `'decorators'` (default): The existing behavior — class with `@Entity()`, `@Property()`, etc.
   - `'defineEntity'`: Class definition plus a `defineEntity()` schema export using the property builder API (`p.integer()`, `p.string()`, `p.manyToOne()`, etc.).
   - `'entitySchema'`: `EntitySchema.create()` based definitions (the existing `entitySchema: true` option, which is now deprecated in favor of this).

2. **`inferEntityType` option**: When `true` and `entityDefinition` is `'defineEntity'`, instead of emitting a full class definition, emit the schema only and derive the entity type using `InferEntity<typeof SchemaConst>`. The generated interface name should follow the pattern `I{EntityName}` (e.g., `IAuthor2`).

3. **`enumMode` option**: Controls how database enum columns are represented in generated code. Accepted values:
   - `'ts-enum'` (default): Standard TypeScript `export enum { ... }`.
   - `'dictionary'`: JavaScript object constant with `as const` assertion, plus a type alias. The type name is generated by the naming strategy's `getEnumTypeName()` method (see below).
   - `'union-type'`: TypeScript union type of string literals. The type name is also generated by `getEnumTypeName()`.

4. **`getEnumTypeName()` naming strategy method**: A new method on the `NamingStrategy` interface:
   - Signature: `getEnumTypeName(columnName: string, tableName: string | undefined, schemaName?: string): string`
   - Default implementation: Prepend `'T'` to the result of `getEnumClassName(columnName, tableName, schemaName)` — e.g., if `getEnumClassName` returns `'UserRole'`, then `getEnumTypeName` returns `'TUserRole'`.
   - Used when `enumMode` is `'dictionary'` or `'union-type'` to name the generated type.

5. **Backward compatibility**: The old `entitySchema: boolean` option in `GenerateOptions` must still work — when `entitySchema: true`, it behaves as `entityDefinition: 'entitySchema'`.

---

## Target 5: Raw Helper with QueryBuilder Support

The core `raw()` helper creates raw SQL fragments for use in queries. However, there are places in the API that accept raw SQL but not `QueryBuilder` instances directly (e.g., strictly-typed `em.find()` conditions). The SQL driver packages should re-export an enhanced version of `raw()` that also accepts `QueryBuilder` and `Knex.QueryBuilder` instances.

### Requirements

1. **Enhanced `raw()` function in the knex package**: An extended version of `raw()` with additional overloads:
   - `raw(qb: QueryBuilder<any>)`: Accepts a MikroORM `QueryBuilder` instance and returns a `RawQueryFragment` containing the equivalent SQL.
   - `raw(knexQb: Knex.QueryBuilder | Knex.Raw)`: Accepts a Knex `QueryBuilder` or `Knex.Raw` instance and returns a `RawQueryFragment`.
   - For all other signatures (string + bindings), delegates to the core `raw()` function.

2. **Re-export as `raw`**: The knex package must export this enhanced function as `raw` (replacing the core `raw` in the re-export). SQL driver packages that re-export from the knex package will automatically pick up the enhanced version.

---

## Target 6: Core Bug Fixes

Several correctness issues need to be addressed in the core ORM behavior.

### Requirements

1. **Embedded property null assignment**: When a nullable embedded property (using `@Embedded(() => Type, { nullable: true })`) is set to `null` after being loaded with partial fields (e.g., `em.findOneOrFail(Entity, id, { fields: ['name'] })`), the `null` value must be correctly persisted to the database. Currently, the `null` assignment is silently ignored in this scenario, and the embedded property retains its previous value after flush.

2. **STI base property inheritance**: In Single Table Inheritance (STI), when a child entity (e.g., `Akuma`) overrides a base class property (e.g., `data` with a more specific type), other child entities (e.g., `Oni`) that do NOT override the property must still inherit it from the base class and be able to use it normally. Currently, sibling entities that do not override the property may lose access to it, resulting in updates to that property being silently ignored.

3. **Entity data merge shape**: When an entity with composite primary keys (including shared foreign key columns like `org_id`) is loaded multiple times with `populate`, the internal `__originalEntityData` must maintain a consistent shape across queries. The composite foreign key should be stored as an array (e.g., `[orgId, userId]`) in both the first and subsequent loads. Previously, the second load could alter the shape, causing false change detection and spurious flush queries.

---

## Completion Criteria

- All new options (`filters`, `accessor`, `strict`, `entityDefinition`, `enumMode`, `inferEntityType`) are functional and correctly affect ORM behavior
- The `raw()` helper from SQL driver packages accepts QueryBuilder instances
- `getEnumTypeName()` is available on the `NamingStrategy` interface with a default implementation
- `FilterOptions` type is exported from the core package
- Existing APIs remain unchanged (backward compatibility)
- The `defineEntity()` property builder API supports `.filters()` and `.accessor()` methods
- `Collection.load()` and `Ref.load()` respect property-level filter configuration
- Nullable to-one relations hydrate to `null` when target is filtered, across all load strategies
