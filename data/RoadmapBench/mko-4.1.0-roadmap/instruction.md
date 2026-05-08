# TypeScript ORM Performance & API Enhancement Roadmap

## Overview

This library is a TypeScript data-mapper ORM built around the Unit of Work and Identity Map patterns, targeting Node.js with support for SQL and NoSQL databases. Its architecture allows transparent change-tracking, automatic batching, and rich metadata-driven entity lifecycle management.

---

## Goals

Our primary goal for this release is a comprehensive performance overhaul. The current entity comparison, hydration, and persistence paths rely on generic runtime logic that walks entity metadata dynamically on every operation. We plan to introduce **JIT (Just-In-Time) compilation** for entity snapshot generation and change detection — generating specialized, pre-compiled functions tailored to each entity's metadata at initialization time, so that hot paths access properties directly rather than through dynamic lookups. Alongside JIT compilation, we will introduce a **dedicated identity map** that partitions entities by class for faster lookups, and a **type comparison strategy** that lets custom types declare how their database values should be compared.

In parallel, we plan to expose a **batch update infrastructure** at the driver and platform level — new methods and configuration options that enable the Unit of Work to batch UPDATE operations (complementing the existing batch INSERT support). Finally, we will add a convenience `merge()` method to the entity repository class, completing the repository API surface.

The following capabilities are planned for this release:

- **Target 1: EntityRepository.merge()** — Add a convenience method for merging entity data through the repository
- **Target 2: JIT Entity Comparison Infrastructure** — Replace dynamic entity diffing and snapshotting with JIT-compiled functions
- **Target 3: Type Comparison Strategy** — Allow custom types to declare their comparison semantics for the JIT comparator
- **Target 4: Dedicated IdentityMap** — Replace the flat identity map with a class-partitioned registry for faster lookups
- **Target 5: Batch Operation Infrastructure** — Expose batch update capabilities at the driver and platform level

---

## Target 1: EntityRepository.merge()

The `EntityManager` already provides a `merge()` method that incorporates external entity data into the managed context of the Unit of Work. However, when working through an `EntityRepository<T>`, users must break out of the repository pattern and call `em.merge(entityName, data, ...)` directly, passing the entity name manually. This is inconsistent with other repository methods like `persist()`, `find()`, and `assign()` which all scope operations to the repository's entity type automatically.

We plan to add a `merge()` method to `EntityRepository` so users can merge entity data directly through the repository, consistent with other repository methods like `persist()` and `find()`. Users should be able to write `repo.merge(data)` instead of `em.merge('MyEntity', data)`.

### Requirements

1. **`EntityRepository.merge()` method**: Add a `merge` method to the `EntityRepository` class (in `packages/core/src/entity/EntityRepository.ts`).
   - Signature: `merge(data: T | EntityData<T>, refresh?: boolean, convertCustomTypes?: boolean): T`
   - Returns the managed entity instance
   - When `refresh` is false (default), already-loaded entities are returned without modification
   - When `refresh` is true, existing entities are refreshed with the provided data

---

## Target 2: JIT Entity Comparison Infrastructure

The entity comparator is responsible for two performance-critical operations: **snapshotting** (converting a live entity to a plain data object for change tracking) and **diffing** (comparing two snapshots to detect what changed). Currently both operations walk entity metadata at runtime, dynamically checking property types and applying the appropriate conversion for each field. This dynamic dispatch is a bottleneck when processing thousands of entities.

We plan to replace this runtime logic with pre-compiled, specialized functions. At metadata initialization time, the comparator will generate optimized functions tailored to each entity class's specific set of properties. These functions are cached by entity name and reused on every subsequent call.

After setup, consumers would interact with this as:

```typescript
const comparator = orm.em.getComparator();
const snapshot = comparator.getSnapshotGenerator('Author');
const data = snapshot(authorEntity); // pre-compiled snapshot function
```

### Requirements

1. **`getSnapshotGenerator<T>(entityName: string)` method**: Add to the `EntityComparator` class. Returns a cached function of type `SnapshotGenerator<T>` (signature: `(entity: T) => EntityData<T>`) that converts a live entity into a comparable plain object snapshot.
   - Must handle scalar properties, date properties, custom types, entity references (must extract primary key values), and embedded entities
   - Version properties (marked with `version: true` in the entity metadata) must be excluded from the snapshot
   - Collection relationships (`OneToMany`, `ManyToMany`) must be excluded from snapshots and diffs
   - Date properties must be deep-copied (cloned) in the snapshot, so that mutations to the original entity do not affect the stored snapshot

2. **`getEntityComparator<T>(entityName: string)` method**: Add to the `EntityComparator` class. Returns a cached function of type `Comparator<T>` (signature: `(last: T, current: T) => EntityData<T>`) that computes the diff between two entity snapshots.
   - The generated comparator should produce correct diffs for all property types. When properties are equal, they should be omitted from the result. When properties differ, the diff should contain the current value.
   - When a property uses a custom type, the comparator should use the comparison strategy indicated by that type's `compareAsType()` method (see Target 3)

3. **`diffEntities<T>(entityName: string, a: T, b: T)` signature change**: Update the `diffEntities` method to accept `entityName` as its first parameter (the current signature takes only `(a, b)`). The method should return an object containing only the changed properties between snapshots `a` and `b`.

---

## Target 3: Type Comparison Strategy

The JIT comparator (Target 2) needs to know how to compare database values for each property type. Currently there is no way for custom types to declare their comparison semantics — the comparator must guess based on property metadata, which is fragile and incorrect for types like `DateType` (which stores strings in the database but should be compared as dates).

We plan to add a `compareAsType()` method to the base `Type` class that returns a string hint indicating which comparison strategy to use. Each built-in type will override this with the appropriate value, and user-defined custom types can do the same:

```typescript
class MoneyType extends Type<Money, string> {
  compareAsType(): string {
    return 'string'; // compare serialized string values
  }
}
```

### Requirements

1. **`Type.compareAsType()` base method**: Add a `compareAsType(): string` method to the abstract `Type` class (in `packages/core/src/types/Type.ts`).
   - Default return value: `'any'` (triggers deep object comparison)
   - This method is called by the JIT comparator to determine the comparison strategy for properties using this type

2. **Built-in type overrides**: The following built-in types must override `compareAsType()`:
   - `DateType` → returns `'date'` (compare via `.valueOf()`)
   - `ArrayType` → returns `'array'` (use array comparison utility)
   - `TimeType` → returns `'string'` (simple string inequality)
   - `BlobType` → returns `'buffer'` (use buffer comparison utility)

---

## Target 4: Dedicated IdentityMap

The current identity map is a single flat `Map<string, AnyEntity>` keyed by `"ClassName-serializedPK"`. As the number of managed entities grows, operations like "find all entities of type X" require scanning the entire map. This is inefficient for targeted lookups.

We plan to replace this with a dedicated `IdentityMap` class that partitions entities by their class for faster targeted lookups. The class provides convenience methods for iteration and backward-compatible hash-based lookup.

After replacing the flat map, typical usage looks like:

```typescript
const uow = orm.em.getUnitOfWork();
const idMap = uow.getIdentityMap(); // returns IdentityMap
const entity = idMap.get('Author-1'); // backward-compatible lookup
```

### Requirements

1. **`IdentityMap` class**: Create a new class in `packages/core/src/unit-of-work/IdentityMap.ts`, exported from `@mikro-orm/core`.

2. **Core methods**:
   - `store<T>(item: T)`: Stores a managed entity in the registry, indexed by its entity class and serialized primary key
   - `delete<T>(item: T)`: Removes an entity from its class store
   - `getByHash<T>(meta: EntityMetadata, hash: string): T | undefined`: Retrieves an entity from a specific class store by its PK hash
   - `getStore<T>(meta: EntityMetadata): Map<string, T>`: Returns the entire entity store for a given class (lazy-creates if not present)
   - `clear()`: Clears all entity stores
   - `values()`: Returns all managed entities across all class stores as a flat array
   - `keys()`: Returns all registry keys in `"ClassName-hash"` format

3. **Backward-compatible lookup**: `get<T>(hash: string): T | undefined` — accepts a legacy-format key (`"ClassName-hash"`) and returns the corresponding entity. This allows gradual migration from the flat map API.

4. **Export**: The class must be exported from `packages/core/src/unit-of-work/index.ts` so it is available as `import { IdentityMap } from '@mikro-orm/core'`.

5. **UnitOfWork integration**: Replace the UnitOfWork's internal flat `Map` with the new `IdentityMap` class so that `UnitOfWork.getIdentityMap()` returns an `IdentityMap` instance.

---

## Target 5: Batch Operation Infrastructure

The batch INSERT path is already functional, but batch UPDATE has no infrastructure at the driver or platform level. Currently, each entity update generates a separate SQL query. For workloads that modify many entities of the same type in a single flush, this means N round-trips to the database.

We plan to expose batch update capabilities by adding a `nativeUpdateMany()` method to the driver interface and implementing it in SQL drivers, plus new platform methods that drivers and the Unit of Work can query to determine batch support. A new `useBatchUpdates` configuration option will control whether the Unit of Work uses the batch path.

With these building blocks, the Unit of Work can query capabilities at flush time:

```typescript
if (platform.usesBatchUpdates()) {
  await driver.nativeUpdateMany(entityName, conditions, dataArray);
}
```

### Requirements

1. **`DatabaseDriver.nativeUpdateMany()` method**: Add a default implementation to the abstract `DatabaseDriver` class that throws an error indicating batch updates are not supported by the base driver.
   - Signature: `nativeUpdateMany<T>(entityName: string, where: FilterQuery<T>[], data: EntityData<T>[], ctx?: Transaction, processCollections?: boolean): Promise<QueryResult>`
   - Default behavior: `throw new Error('Batch updates are not supported by {DriverClassName} driver')` (where `{DriverClassName}` is `this.constructor.name`)
   - Also add the method to the `IDatabaseDriver` interface

2. **`Platform.usesBatchInserts()` method**: Add a `usesBatchInserts()` method to the `Platform` class. The default implementation returns `true`.

3. **`Platform.usesBatchUpdates()` method**: Add a new method that returns `true` by default, indicating the platform supports batch updates.

4. **`Platform.setConfig(config)` method**: Add a method that allows the platform to receive and store the ORM configuration object.

5. **`Platform.quoteVersionValue(value, prop)` method**: Add a method for quoting version column values in queries. The default implementation returns the value unchanged. Platform-specific implementations may convert Date values to appropriate SQL representations.

6. **`Platform.requiresValuesKeyword()` method**: Add a method that returns `false` by default. When `true`, indicates the platform requires a `VALUES` keyword in multi-insert statements.

7. **Configuration changes**:
   - Add `useBatchUpdates?: boolean` option to `MikroORMOptions`
   - Change `useBatchInserts` from required `boolean` to optional `boolean?`
   - Change the default `batchSize` from `1000` to `300`

---

## Completion Criteria

- All new methods and classes importable from their documented paths
- JIT compilation functions are generated and cached per entity class
- `IdentityMap` properly partitions entities by class
- Batch update infrastructure is available at the driver and platform level
- Existing APIs remain unchanged (backward compatibility)
