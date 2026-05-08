# TypeScript ORM Enhancement Development Roadmap

## Overview

This library is a TypeScript ORM for Node.js based on the Data Mapper, Unit of Work, and Identity Map patterns. It supports multiple SQL and NoSQL databases and is progressively enhancing its type safety, query expressiveness, and developer experience across its modular package ecosystem.

---

## Goals

We plan to introduce **cursor-based pagination** as a first-class primitive for navigating large result sets, alongside a new **raw SQL fragment system** that provides explicit, safe handling of raw queries throughout the ORM. These two capabilities form the query-level foundation for this release — cursor pagination replaces fragile offset-based approaches, while the raw fragment system closes a long-standing gap in query expressiveness.

Building on the query layer, we are adding **subquery collection operators** (`$some`, `$none`, `$every`) that translate collection-level predicates into efficient subquery conditions. On the serialization side, a new `forceObject` option ensures that unpopulated relations serialize as `{ id: ... }` objects rather than bare foreign key values, with a type-level `Config` symbol for global configuration.

Several infrastructure improvements are also planned: a `GeneratedCacheAdapter` for production-ready metadata caching without runtime TypeScript dependencies, a synchronous `initSync()` initialization path, extensible `EntityManager` via configuration, and enhanced logging with per-fork logger context, query labels, and per-query debug control. The `@EnsureRequestContext` decorator provides a cleaner pattern for ensuring methods execute within a request context.

The following capabilities are planned for this release:

- **Target 1: Cursor-based Pagination** — Introduce opaque-cursor navigation for ordered entity graphs, replacing offset-based pagination
- **Target 2: Raw SQL Fragments** — Provide explicit raw query helpers and SQL template functions for safe fragment embedding
- **Target 3: Subquery Collection Operators** — Add `$some`, `$none`, and `$every` operators for collection-level filtering via subqueries
- **Target 4: Serialization: forceObject** — Serialize unpopulated relations as objects rather than bare foreign keys
- **Target 5: ORM Infrastructure Enhancements** — Add production cache adapter, synchronous initialization, and extensible EntityManager
- **Target 6: Logging & Context Management** — Enhance logging with fork-level context, query labels, and add the `@EnsureRequestContext` decorator

---

## Target 1: Cursor-based Pagination

Offset-based pagination (`limit`/`offset`) degrades on large datasets — rows can be skipped or duplicated when the underlying data changes between page fetches. Cursor-based pagination solves this by encoding the position within an ordered result set as an opaque cursor string. Each page fetch requests items relative to a cursor rather than an absolute offset, making pagination stable under concurrent writes.

This target introduces `em.findByCursor()` and a `Cursor` result object. A typical usage: call `em.findByCursor(Entity, {}, { first: 10, orderBy: { id: 'asc' } })` to get the first page, then pass the returned cursor as `after` to fetch subsequent pages. Backward pagination uses `last` and `before`.

### Requirements

1. **`em.findByCursor()` method** — importable from `@mikro-orm/core` (and re-exported from driver packages). Signature:
   - `em.findByCursor(entityName, where, options)` where `options` accepts:
     - `first: number` — forward page size (number of items from the start)
     - `after: Cursor | object` — forward cursor position (a `Cursor` instance or entity-like POJO with primary key fields)
     - `last: number` — backward page size (number of items from the end)
     - `before: Cursor | object` — backward cursor position
     - `orderBy: object` — **required**; explicit ordering definition. Calling without `orderBy` must throw with message `'Explicit \`orderBy\` option required'`
   - Returns: `Promise<Cursor<Entity>>`
   - Both `before` and `after` can be used together to define a window; combined with `first` or `last` to limit within that window

2. **`Cursor` class** — importable from `@mikro-orm/core`:
   - `items: Entity[]` — the loaded entities for the current page
   - `totalCount: number` — total number of matching entities across all pages
   - `length: number` — number of items in the current page (i.e., `items.length`)
   - `startCursor: string | null` — opaque base64url-encoded cursor for the first item; `null` when page is empty
   - `endCursor: string | null` — opaque cursor for the last item; `null` when page is empty
   - `hasNextPage: boolean` — whether there are more items after this page
   - `hasPrevPage: boolean` — whether there are items before this page
   - Implements `Symbol.iterator` — spreading `[...cursor]` yields `items`
   - Cursor encoding: JSON-stringify the ordering field values of an entity into an array, then base64url-encode (standard base64 with `+/` replaced by `-_`, padding stripped). For a single-field `orderBy: { id: 'asc' }`, entity with `id=1` produces cursor `'WzFd'` (which is `btoa('[1]')` with url-safe chars).

3. **Cursor options on `em.find()`** — the `before`, `after`, `first`, and `last` options are also available directly on `em.find()`, returning a plain entity array (not a `Cursor` object). This allows cursor-style filtering without the full `Cursor` wrapper.

---

## Target 2: Raw SQL Fragments

Previously, raw SQL fragments in query conditions were detected by heuristic string inspection, which was imprecise and error-prone. This target introduces an explicit `raw()` helper and `sql` tagged template for safe raw SQL embedding. Without wrapping in `raw()`, string values are treated as regular string parameters (quoted), not SQL fragments.

A typical usage: `em.find(User, { [raw('lower(email)')]: 'foo@bar.baz' })` produces a `WHERE lower(email) = 'foo@bar.baz'` clause. The `sql` tagged template provides an alternative syntax: `` em.find(User, { [sql`lower(email)`]: 'foo@bar.baz' }) ``.

### Requirements

1. **`raw()` function** — importable from `@mikro-orm/core`:
   - `raw(sql: string, params?: unknown[])` — creates a `RawQueryFragment` that can be used as a computed property key in filter objects, or as a value in entity assignments
   - `raw(callback: (alias: string) => string)` — callback form receives the current SQL alias for dynamic fragment construction
   - Parametric queries: `?` for value placeholders, `??` for key (identifier) placeholders. Example: `raw('lower(??)', ['email'])` quotes `email` as an identifier
   - When used as an entity property value (e.g., `author.age = raw('age * 2')`), it enables atomic SQL updates — the fragment is embedded directly in the UPDATE statement
   - `RawQueryFragment` instances are **single-use**: calling `.use()` a second time throws an error to prevent accidental reuse
   - `RawQueryFragment` prevents serialization: calling `JSON.stringify()` on an entity with a raw fragment value throws an error
   - Incrementing a raw fragment property (e.g., `author.age++`) throws an error

2. **`sql` tagged template** — importable from `@mikro-orm/core`:
   - `` sql`lower(email)` `` is equivalent to `raw('lower(email)')`
   - Can be used in entity property definitions for raw database defaults: `@Property({ default: sql`now()` })`

3. **`sql` helper functions** — static methods on the `sql` function (all return a `RawQueryFragment` instance):
   - `sql.ref(propertyName: string)` — creates a reference to a database column by property name; returns a `RawQueryFragment`
   - `sql.now()` — produces a `now()` SQL fragment (current timestamp); returns a `RawQueryFragment`
   - `sql.lower(value: string)` — produces a `lower(...)` SQL fragment; returns a `RawQueryFragment`
   - `sql.upper(value: string)` — produces an `upper(...)` SQL fragment; returns a `RawQueryFragment`

---

## Target 3: Subquery Collection Operators

When querying entities by their related collections, existing operators require manual subquery construction. This target adds three collection-level operators that automatically translate to correlated subquery conditions, providing a declarative way to filter by collection membership.

A typical usage: `em.find(Author, { books: { $some: { title: 'Foo' } } })` finds authors who have at least one book titled "Foo". The condition translates to `WHERE author.id IN (SELECT ... FROM book WHERE title = 'Foo')`.

### Requirements

1. **`$some` operator** — matches entities whose related collection contains **at least one** record satisfying the condition:
   - `{ books: { $some: { title: 'Foo' } } }` — authors with at least one book titled 'Foo'
   - `{ books: { $some: {} } }` — authors with at least one book (non-empty collection)
   - Translates to: `WHERE id IN (SELECT ... WHERE condition)`

2. **`$none` operator** — matches entities whose related collection contains **no** records satisfying the condition:
   - `{ books: { $none: { title: 'Foo' } } }` — authors with no books titled 'Foo'
   - `{ books: { $none: {} } }` — authors with no books at all
   - Translates to: `WHERE id NOT IN (SELECT ... WHERE condition)`

3. **`$every` operator** — matches entities where **every** record in the collection satisfies the condition:
   - `{ books: { $every: { title: 'Foo' } } }` — authors where all books are titled 'Foo' (includes authors with no books)
   - Translates to: `WHERE id NOT IN (SELECT ... WHERE NOT condition)`

4. **Applicability**:
   - Works on both 1:M (`@OneToMany`) and M:N (`@ManyToMany`) relations
   - Can be used in `em.find()`, `em.nativeUpdate()`, and query builder contexts
   - Multiple operators can be combined on the same collection level (e.g., `{ $some: ..., $none: ... }` — treated as AND)
   - **Mixing restriction**: collection operators (`$some`/`$none`/`$every`) cannot be mixed with regular property filters at the same level. Attempting `{ books: { $none: { title: 'Foo' }, title: 'bar' } }` must throw with message `'Mixing collection operators with other filters is not allowed.'`

---

## Target 4: Serialization: forceObject

When serializing an entity with an unpopulated relation, the default behavior is to output only the foreign key value (e.g., `book.author` serializes as `1`). This can be inconvenient for API consumers who always expect object shapes. The `forceObject` option changes this behavior so that unpopulated relations serialize as `{ id: 1 }` instead of bare `1`.

A typical usage: call `serialize(entity, { forceObject: true })` or configure it globally via `MikroORM.init({ serialization: { forceObject: true } })`. For type-level configuration, use the `Config` symbol with `DefineConfig` in a base entity class.

### Requirements

1. **`forceObject` in `serialize()` options** — when `forceObject: true` is passed to the `serialize()` helper, unpopulated relations are serialized as objects containing at least the primary key, rather than bare FK values.

2. **`forceObject` in ORM configuration** — setting `serialization: { forceObject: true }` in `MikroORM.init()` options applies the behavior globally to all serialization (both `serialize()` and `wrap(entity).toObject()`).

3. **`Config` symbol and `DefineConfig` type** — importable from `@mikro-orm/core`:
   - `Config` is a runtime Symbol (exported as `const Config = Symbol('Config')`) used as a property key in entity classes to define type-level serialization configuration
   - `DefineConfig<{ forceObject: true }>` is a TypeScript type alias (type-only export) used with the `Config` symbol
   - When an entity (or base entity) declares `[Config]?: DefineConfig<{ forceObject: true }>`, it affects the typing of serialized output for that entity hierarchy

4. **`exclude` option in `FindOptions`** — a new option that allows excluding specific fields from query results (complement of `fields`):
   - `em.find(User, {}, { exclude: ['email'] })` — loads all fields except `email`

---

## Target 5: ORM Infrastructure Enhancements

Several infrastructure primitives make the ORM more suitable for production deployment, bundling, and customization. A production-ready cache adapter eliminates the need for runtime TypeScript dependencies; synchronous initialization simplifies startup in certain deployment scenarios; and EntityManager extensibility allows domain-specific query methods.

### Requirements

1. **`GeneratedCacheAdapter`** — importable from `@mikro-orm/core`:
   - Constructor: `new GeneratedCacheAdapter({ data: Dictionary })` where `data` is a pre-generated metadata cache object (typically loaded from a JSON file)
   - All methods (`get`, `set`, `remove`, `clear`) are **synchronous** (not async) — `GeneratedCacheAdapter` is designed for pre-generated static data and does not need async I/O
   - `get(name: string)` — synchronously returns `{ data: T }` if the entry exists, or `undefined` if not found. Strips `.js` and `.ts` file extensions from the lookup key
   - `set(name: string, data: any, origin: string)` — synchronously stores an entry
   - `remove(name: string)` — synchronously removes an entry
   - `clear()` — synchronously removes all entries

2. **`MikroORM.initSync()` method** — a synchronous alternative to `MikroORM.init()`:
   - Used in combination with `GeneratedCacheAdapter` to eliminate async metadata discovery
   - Returns a `MikroORM` instance synchronously
   - Requires that metadata is provided via cache (no async discovery)

3. **Extending `EntityManager`** — the ORM now accepts a custom `EntityManager` subclass via the `entityManager` configuration option:
   - Define a class extending `EntityManager` (or `SqlEntityManager` from a driver package) with custom methods
   - Pass it as `entityManager: MyEntityManager` in `MikroORM.init()` options
   - `orm.em` will be an instance of the custom class, and `orm.em instanceof MyEntityManager` returns `true`
   - Forked entity managers (`em.fork()`) also use the custom class

4. **`em.findAll()` convenience method** — signature: `em.findAll(entityName, options?)` where `options` is an object that can optionally include a `where` field (e.g., `{ where: { name: 'Alice' } }`). When `options` or `options.where` is omitted, defaults to `{}`. This allows `em.findAll(Entity)` without requiring an explicit empty filter, and `em.findAll(Entity, { where: { name: 'Alice' } })` for filtered queries.

---

## Target 6: Logging & Context Management

The logging system gains fork-level context, query labeling, and per-query debug control. Additionally, a new decorator ensures methods execute within a request context.

### Requirements

1. **Logger context on `EntityManager`** — each EM fork can carry a logger context dictionary:
   - `em.fork({ loggerContext: { meaningOfLife: 42 } })` — sets initial context on the fork
   - `em.setLoggerContext(context: Dictionary)` — updates the context
   - `em.getLoggerContext()` — retrieves the current context
   - The context is automatically merged with the EM's `id` and passed to the logger on every query

2. **Query labels** — a `logging.label` option in `FindOptions` sets a human-readable label that appears in log output:
   - `em.findOne(Entity, { id: 1 }, { logging: { label: 'Author Retrieval' } })`
   - The label appears in the log line, e.g., `[query] (Author Retrieval) select ...`

3. **Per-query logging control** — `FindOptions` accepts a `logging` object:
   - `logging: { enabled: true }` — enables logging for this query regardless of global config
   - `logging: { enabled: false }` — disables logging for this query regardless of global config
   - `logging: { debugMode: ['query'] }` — overrides the global debug mode for this query

4. **`@EnsureRequestContext()` decorator** — importable from `@mikro-orm/core`:
   - Applied to class methods to ensure they run inside a `RequestContext`
   - If the method is already executing within a `RequestContext`, it reuses the existing one
   - If not, it creates a new context using the `orm` property of the class instance
   - Accepts an optional callback parameter: `@EnsureRequestContext(() => orm)` to resolve the ORM instance dynamically
   - If no ORM instance can be resolved and the method is called outside a context, it throws with message: `'@EnsureRequestContext() decorator can only be applied to methods of classes with \`orm: MikroORM\` property, or with a callback parameter like \`@EnsureRequestContext(() => orm)\`'`

---

## Completion Criteria

- All new classes and functions importable from `@mikro-orm/core` (or re-exported from driver packages)
- `Cursor`, `raw`, `sql`, `GeneratedCacheAdapter`, `EnsureRequestContext`, `Config`, `DefineConfig` are public exports
- `em.findByCursor()`, `em.findAll()`, `MikroORM.initSync()` methods are available
- `$some`, `$none`, `$every` operators work in `em.find()` filter queries
- `forceObject` option works in both `serialize()` and ORM configuration
- `entityManager` configuration option creates instances of the specified custom class
- Logger context, query labels, and per-query logging control are functional
- Existing APIs remain unchanged (backward compatibility within the scope of these additions)
