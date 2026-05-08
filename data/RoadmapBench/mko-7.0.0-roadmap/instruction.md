# TypeScript ORM Data Mapper Framework Development Roadmap

## Overview

This library is a TypeScript ORM built on the Data Mapper, Unit of Work, and Identity Map patterns. It supports multiple SQL databases (PostgreSQL, MySQL, MariaDB, SQLite, MSSQL) and MongoDB, providing a schema-first entity definition API (`defineEntity`) alongside traditional decorator-based definitions. The framework is evolving toward richer relational modeling, more powerful query building, and stronger runtime capabilities.

---

## Goals

Our primary goal for this release is to dramatically expand the relational modeling capabilities of the ORM. We plan to introduce **polymorphic relations** — allowing a single property to reference entities of multiple types, each in its own table — and **Table-Per-Type (TPT) inheritance** — an alternative to Single Table Inheritance where each entity in a hierarchy gets a dedicated table with foreign-key linking. Together, these features let users model complex domain hierarchies that were previously impossible without manual workarounds.

Building on the richer entity model, we also plan to add **view entities** — database-managed views defined as entity schemas, created and dropped by the schema generator — and **non-primary-key foreign key targets** via a `targetKey` option, so relations can point to any unique column rather than only the primary key.

On the query side, the `QueryBuilder` will gain **Common Table Expressions (CTEs)** via `with()` and `withRecursive()` methods, **UNION-based where clauses** as an index-friendly alternative to complex `$or` queries, a **`$size` operator** for querying by the count of to-many relations, and a **`$elemMatch` operator** for filtering JSON array properties with element-level conditions. We also plan first-class **streaming support** through `em.stream()` and `qb.stream()` for memory-efficient processing of large result sets.

Finally, several independent improvements round out the release: the `defineEntity` API gains a **`.class` getter** to support extending auto-generated classes with custom methods, entities can declare a **default `orderBy`** that is automatically applied across queries and population, and each of these features can be implemented independently of the others.

In addition, the `SchemaGenerator` API is being simplified as a cross-cutting change in this release. The `ISchemaGenerator` interface and its implementation in `AbstractSchemaGenerator` must rename the following methods:

- `createSchema()` → `create()`
- `clearDatabase()` → `clear()`
- `dropSchema()` → `drop()`
- `updateSchema()` → `update()`
- `refreshDatabase()` → `refresh()`

The `get*SQL` methods (`getCreateSchemaSQL`, `getDropSchemaSQL`, `getUpdateSchemaSQL`) retain their existing names. Internal callers of the renamed methods must be updated accordingly.

The following capabilities are planned for this release:

- **Target 1: Polymorphic Relations** — Allow a single relation property to reference entities of multiple types, using automatic discriminator columns
- **Target 2: Table-Per-Type (TPT) Inheritance** — Add an inheritance strategy where each entity type gets its own database table, linked by FK to its parent
- **Target 3: View Entities** — Support defining entities backed by database views rather than tables
- **Target 4: Common Table Expressions (CTEs)** — Add `with()` and `withRecursive()` to the QueryBuilder for composable, reusable subqueries
- **Target 5: Native Streaming** — Add `em.stream()` and `qb.stream()` for async iteration over large query results
- **Target 6: UNION-based Where Clauses** — Provide `unionWhere` as an index-friendly alternative to `$or` in find operations
- **Target 7: defineEntity Custom Classes** — Expose a `.class` getter on schemas to allow extending auto-generated entity classes with custom methods
- **Target 8: Entity-Level Default Ordering** — Allow entities to declare a default `orderBy` applied automatically to queries and population
- **Target 9: `$elemMatch` for JSON Array Properties** — Add an operator for element-level filtering within JSON array columns
- **Target 10: `$size` Collection Operator** — Add an operator for querying by the count of to-many relation collections
- **Target 11: Non-PK Foreign Key Targets** — Allow to-one relations to target unique columns other than the primary key

---

## Target 1: Polymorphic Relations

Polymorphic relations have been one of the most requested modeling features. Currently, a to-one relation can only reference a single entity type. Many real-world domains need a relation that can point to one of several entity types — for example, a "like" that can be associated with either a "post" or a "comment", where posts and comments live in separate tables.

This target introduces polymorphic M:1 and M:N relations. When defined, the ORM automatically manages a discriminator column (storing the target entity type) alongside the FK column. Querying, populating, and persisting work naturally — the correct entity type is resolved based on the discriminator value.

A typical usage: define a `Rating` entity with a `ratable` property that can point to either `Article` or `Video`. Creating `em.create(Rating, { ratable: someArticle })` automatically sets the discriminator to the Article type. Populating `rating.ratable` returns the correct entity instance.

### Requirements

1. **Polymorphic M:1 relations via `defineEntity`**: The `p.manyToOne()` property builder must accept an array of entity schema references (e.g., `p.manyToOne([Article, Video])`) to define a polymorphic relation. This must be usable from `defineEntity()`.
   - The ORM must automatically create two database columns for each polymorphic relation: a discriminator column (`{propertyName}_type`) storing a short string identifying the target entity type, and a FK column (`{propertyName}_id`) storing the referenced entity's primary key.
   - A `discriminatorMap` option must be supported on the polymorphic property to specify custom short-form discriminator values (e.g., `{ art: 'Article', vid: 'Video' }`). The discriminator values in the database are the **keys** of this map (e.g., `'art'`, `'vid'`), not the entity names.
   - When persisting, the discriminator column must be set automatically based on the entity type being assigned.
   - When populating, the correct entity type must be resolved and returned based on the discriminator value.

2. **Inverse side of polymorphic relations**: Each target entity in a polymorphic relation must be able to declare an inverse `oneToMany` collection mapped by the polymorphic property. For example, `Article` can have a `ratings` collection of type `Collection<Rating>` mapped by `'ratable'`. Populating this collection returns only ratings that point to that specific entity type.

3. **Polymorphic M:N relations**: The `p.manyToMany()` builder must also support polymorphic targets via a `.discriminator(columnPrefix)` method and `.discriminatorMap(map)`. The `.discriminator('categorizable')` call specifies the name prefix for the discriminator column in the pivot table — the resulting column name is `{columnPrefix}_type` (e.g., `categorizable_type`). Multiple entity types share the same pivot table, distinguished by this discriminator column. The inverse side on each target entity uses `mappedBy` referencing the polymorphic property.
   - Example M:N builder usage: `p.manyToMany(Category).mappedBy('posts').pivotTable('categorizables').discriminator('categorizable').discriminatorMap({ post: 'Post', prod: 'Product' }).owner()`

4. **Querying**: Polymorphic relations must be queryable. For M:1, `em.find(Rating, { ratable: someArticle })` must correctly filter by both discriminator type and FK value. For the inverse side, `em.find(Article, { ratings: { $some: { ... } } })` must correctly scope to ratings pointing at articles.

5. **Metadata**: The polymorphic relation must expose metadata accessible via `em.getMetadata().get('Rating')`. The property metadata must include:
   - `polymorphic: true` — a boolean flag identifying the relation as polymorphic.
   - `discriminatorMap: Record<string, EntityClass>` — a dictionary where keys are the discriminator DB values (e.g., `'art'`, `'vid'`) and values are the resolved entity constructor classes (e.g., `Article.meta.class`, `Video.meta.class`).
   - For M:N polymorphic relations, each entity's property metadata on the inverse/owner side must include a `discriminatorValue` field set to that entity's key in the `discriminatorMap` (e.g., `'post'` for `Post`, `'prod'` for `Product`).

---

## Target 2: Table-Per-Type (TPT) Inheritance

The existing Single Table Inheritance (STI) strategy stores all entities in one table with nullable columns. For hierarchies with many child-specific properties, this wastes space and makes constraints awkward. Table-Per-Type (TPT) inheritance gives each entity its own dedicated table — child tables reference the parent table's PK via a foreign key with `ON DELETE CASCADE`.

When querying a specific child type, the ORM automatically inner-joins the parent table. When querying the abstract base class, left-joins across all children resolve the correct concrete type via a computed discriminator.

A typical usage: define an abstract `Integration` entity with `inheritance: 'tpt'`, then concrete `FooIntegration` and `BarIntegration` with their own specific properties. Querying `em.find(Integration, {})` returns a mixed array of `FooIntegration` and `BarIntegration` instances, each with its type-specific properties accessible.

### Requirements

1. **TPT declaration via decorators**: An entity decorated with `@Entity({ inheritance: 'tpt' })` (or the defineEntity equivalent `inheritance: 'tpt'`) becomes the TPT root. Child entities extend this root class and add their own properties. The root can be `abstract: true`.
   - Each entity (root and children) gets its own database table.
   - Child tables have a primary key column that is also a foreign key referencing the parent table's PK, with `ON DELETE CASCADE`.

2. **Schema generation**: The schema generator must produce correct `CREATE TABLE` statements:
   - Root table: contains the root's own columns (PK + root-level properties).
   - Child tables: contain only the child's own columns plus a PK that references the root table.
   - Foreign key from child PK to parent PK with `ON DELETE CASCADE`.

3. **Metadata**: TPT entities must be correctly registered in the ORM metadata so that CRUD operations, querying, and schema generation work across the full inheritance hierarchy.

4. **CRUD operations**:
   - **Insert**: Creating a child entity must insert rows into both the parent and child tables (multi-table INSERT).
   - **Update**: Updating a child entity must only touch tables with changed properties.
   - **Delete**: Deleting a child entity must delete from the child table; the parent row is removed by cascade.
   - **Query child type**: `em.find(ChildEntity, { ... })` must automatically inner-join the parent table to access inherited properties.
   - **Query base type**: `em.find(BaseEntity, {})` must left-join all children and return the correct concrete type for each row.

5. **Multi-level hierarchies**: A grandchild entity (extends a child which extends the root) must be fully supported. The grandchild table has a FK to the child table (not directly to root). Querying the root returns correctly typed grandchild instances.

6. **Relations to TPT entities**: Other entities can have relations (`ManyToOne`, `OneToMany`) targeting TPT base classes. Populating such relations must return the correct concrete type.

---

## Target 3: View Entities

Currently, "virtual entities" are defined with an `expression` evaluated at query time but have no database-level presence. View entities are different — they create actual `CREATE VIEW` (or `CREATE MATERIALIZED VIEW` on PostgreSQL) statements managed by the schema generator. Views can have a primary key, can be queried like regular entities, and can serve as relation targets (without FK constraints).

A typical usage: define a `AuthorStats` view entity with an SQL expression aggregating data from `author` and `book` tables. After `orm.schema.create()`, the view exists in the database and can be queried via `em.find(AuthorStats, {})`.

### Requirements

1. **View entity declaration via `defineEntity`**: The `defineEntity()` helper must accept a `view: true` option alongside an `expression` property (a SQL string or a callback receiving a `QueryBuilder`).
   - `expression` as a string: raw SQL that defines the view's SELECT statement.
   - `expression` as a callback: receives an `em` and returns a `QueryBuilder` whose generated SQL becomes the view definition.

2. **Schema generation**: The schema generator must:
   - Create views with `CREATE VIEW <name> AS <expression>`.
   - Drop views with `DROP VIEW IF EXISTS <name>`.
   - Respect dependency ordering: if view B references view A, A must be created before B and dropped after B.

3. **Querying**: View entities are queryable via `em.find()`, `em.findOne()`, etc. They behave like regular read-only entities.

4. **Read-only enforcement**: Attempting to persist (insert/update) a view entity must throw an error (views are inherently read-only).

5. **View entity properties**: Properties defined on a view entity map to columns of the view's SELECT output. A primary key property is required.

---

## Target 4: Common Table Expressions (CTEs)

Many complex queries benefit from CTEs — named temporary result sets defined with `WITH` clauses. Currently, users must drop to raw SQL for CTEs. This target adds native CTE support to the QueryBuilder.

A typical usage: build a sub-query selecting authors over 40, define it as a CTE named `'older_authors'`, then query from that CTE in the outer query.

### Requirements

1. **`with(name, queryBuilder)` method**: The `SelectQueryBuilder` must expose a `with()` method that accepts a CTE name (string) and a source `QueryBuilder`. The CTE appears as a `WITH <name> AS (...)` clause prepended to the main query.
   - The outer query can then use `.from(cteName, alias)` to query from the CTE instead of a regular table.
   - Multiple CTEs can be chained: `qb.with('a', qbA).with('b', qbB)`.

2. **`withRecursive(name, expression)` method**: A `withRecursive()` method must support recursive CTEs. It accepts a CTE name and either a `QueryBuilder` or a `raw()` SQL expression. The generated SQL uses `WITH RECURSIVE`.

3. **CTE column lists**: The `with()` method must optionally accept a `columns` array specifying column names for the CTE. When provided, the SQL becomes `WITH <name>(<col1>, <col2>) AS (...)`.

4. **Duplicate detection**: Attempting to register two CTEs with the same name must throw a validation error.

5. **CTE with `getCount()`**: When a CTE is defined and the outer query uses `getCount()`, the CTE clause must be included in the count query.

---

## Target 5: Native Streaming

Processing large result sets by loading everything into memory is impractical for batch jobs and data migrations. This target adds first-class streaming support that yields entities one at a time (or in batches) via async iterators.

A typical usage: `for await (const author of em.stream(Author, { where: { age: { $gt: 18 } } })) { ... }` processes each author without loading the full result set.

### Requirements

1. **`em.stream(entity, options)` method**: The `EntityManager` must expose a `stream()` method that returns an `AsyncIterable` of entity instances. The method accepts an entity class/schema and standard find options (`where`, `orderBy`, `populate`, `limit`, `offset`).

2. **`qb.stream(options?)` method**: The `SelectQueryBuilder` must expose a `stream()` method returning an `AsyncIterable`. By default, it returns hydrated entity instances.

3. **Row-by-row streaming**: When `mergeResults: false` is passed as a streaming option, entities are yielded row-by-row without aggregating relations. Each yielded entity represents a single database row.

4. **Populated streaming**: Streaming must support `populate` hints. When streaming entities with to-many relations, the stream aggregates rows belonging to the same root entity and yields complete entity graphs (with populated collections).

5. **Compatibility**: Streaming must work across SQL drivers (SQLite, PostgreSQL, MySQL, etc.). The underlying implementation uses the driver's native cursor/streaming mechanism.

---

## Target 6: UNION-based Where Clauses

Complex `$or` queries often defeat the SQL query planner because it can't use per-table indexes across OR branches. `unionWhere` provides an alternative: each OR branch becomes a separate sub-query combined via `UNION ALL`, allowing the planner to optimize each branch independently.

A typical usage: `em.find(Employee, {}, { unionWhere: [{ department: 'engineering' }, { salary: { $gt: 100000 } }] })` generates two sub-queries UNIONed together instead of a single query with OR.

### Requirements

1. **`unionWhere` option in `em.find()`**: The `FindOptions` type must accept a `unionWhere` property — an array of where conditions. Each condition becomes a separate sub-query. The sub-queries are combined with `UNION ALL` by default.

2. **`unionWhereStrategy` option**: A `unionWhereStrategy: 'union'` option must switch from `UNION ALL` (keeps duplicates) to `UNION` (deduplicates).

3. **QueryBuilder `union()` and `unionAll()` methods**: The `SelectQueryBuilder` must expose `union(other)` and `unionAll(other)` methods that combine two query builders via UNION. The result can be used as a sub-query (e.g., in `{ $in: qb1.unionAll(qb2) }`).

4. **Relation auto-joining**: If a `unionWhere` condition references a relation property (e.g., `{ books: { title: 'x' } }`), the sub-query must automatically join the related table.

5. **Composition with pagination**: `unionWhere` must compose correctly with `limit`, `offset`, and `orderBy` applied to the outer query.

6. **`findAndCount` support**: When using `em.findAndCount()` with `unionWhere`, both the data query and count query must apply the same union logic.

---

## Target 7: defineEntity Custom Classes

The `defineEntity()` API auto-generates an internal entity class. Currently there's no supported way to add custom domain methods to this class without duplicating property definitions. This target exposes a `.class` getter on the schema object so users can extend the auto-generated class.

A typical usage: `const AuthorSchema = defineEntity({...}); class Author extends AuthorSchema.class { fullName() { return ...; } }; AuthorSchema.setClass(Author);`

### Requirements

1. **`.class` getter on EntitySchema**: Each `EntitySchema` instance (returned by `defineEntity()`) must expose a `.class` getter that returns the auto-generated entity class constructor. This class has all properties defined by the schema.

2. **Class extension**: Users can `extends Schema.class` to create a subclass with custom methods and getters. The subclass inherits all schema-defined properties.

3. **`setClass(cls)` registration**: After extending, users call `Schema.setClass(CustomClass)` to register their custom class. After registration, the ORM must use the custom class for all entity operations. This registration must happen before `MikroORM.init()`.

4. **Instance creation**: After `setClass()`, all entity instances created by the ORM (via `em.create()`, `em.getReference()`, query results, population) must be instances of the custom class. `user instanceof User` must return `true`.

5. **Custom getters**: Custom classes can define getters with the `Opt` type annotation to indicate computed properties that are not database columns. These getters should work correctly on loaded entities.

6. **Relations**: Relations defined in the schema must work correctly with extended classes. Populating a relation should yield instances of the registered custom class.

---

## Target 8: Entity-Level Default Ordering

Users frequently want a consistent default ordering for certain entities (e.g., comments always sorted by creation date descending). Currently, `orderBy` must be specified on every query or on the relation definition. This target adds an entity-level `orderBy` option that is automatically applied as a fallback.

A typical usage: `defineEntity({ name: 'Comment', orderBy: { createdAt: 'DESC', id: 'DESC' }, properties: { ... } })`. All `em.find(Comment, {})` calls automatically apply this ordering unless overridden.

### Requirements

1. **`orderBy` option in `defineEntity`**: The `defineEntity()` helper must accept an `orderBy` property at the entity level. The value is an object mapping property names to sort directions (`QueryOrder.ASC`, `QueryOrder.DESC`, or string equivalents `'asc'`/`'desc'`).

2. **Automatic application**: When querying an entity with a default `orderBy` and no explicit `orderBy` is provided in `FindOptions`, the entity's default ordering must be applied automatically.

3. **Override precedence**: The ordering precedence must be (highest wins):
   - Runtime `FindOptions.orderBy` (explicit per-query)
   - Relation-level `orderBy` (on `@OneToMany`, `@ManyToMany`)
   - Entity-level `orderBy` (this feature)

4. **Deduplication**: If the runtime `orderBy` already contains keys from the entity default, the entity default keys must not be duplicated. Instead, the entity defaults for those keys are silently dropped. Any remaining entity default keys are appended as a tiebreaker.

5. **Population**: The entity-level `orderBy` must also apply when the entity is populated as a relation of another entity (e.g., `em.find(Author, 1, { populate: ['comments'] })` should yield comments in their default order).

6. **QueryBuilder**: The entity-level `orderBy` must be applied when using `em.createQueryBuilder(Entity)` with no explicit ordering.

---

## Target 9: `$elemMatch` for JSON Array Properties

Querying inside JSON array properties has historically required raw queries or the `$contains` operator (which checks array-level containment). `$elemMatch` provides element-level filtering — conditions inside `$elemMatch` must all match the **same** array element, generating an `EXISTS` subquery with platform-specific JSON array iteration.

A typical usage: `em.find(Event, { tags: { $elemMatch: { name: 'typescript', priority: { $gte: 8 } } } })` finds events that have a tag where name is 'typescript' AND priority >= 8 in the same element.

### Requirements

1. **`$elemMatch` operator**: The `em.find()` query conditions must accept `$elemMatch` on JSON-typed properties. The value is an object of conditions that must all match the same array element.

2. **SQL generation**: For SQL drivers, `$elemMatch` must generate an `EXISTS` subquery that iterates over the JSON array elements and applies the conditions to each element. The subquery mechanism must use the appropriate platform-specific JSON array iteration approach for each supported database.

3. **Type casting**: Numeric and boolean values within `$elemMatch` conditions must be automatically cast to the correct type per platform (e.g., `CAST(... AS integer)` for SQLite numeric comparisons).

4. **Multiple conditions**: Multiple conditions within a single `$elemMatch` must target the **same** array element (conjunctive, same-element semantics).

5. **Logical operators**: `$or`, `$and`, and `$not` must work within `$elemMatch`:
   - `$or`: at least one branch matches the same element.
   - `$not`: uses `NOT EXISTS` — no element matches the condition. When the column is null or an empty array, `NOT EXISTS` returns true (no element satisfies the condition), so such rows are included in the `$not` result.
   - `$and`: all conditions match the same element (default behavior).

6. **Null/empty handling**: `$elemMatch` on null or empty array columns must return no matches (the EXISTS subquery finds no rows).

---

## Target 10: `$size` Collection Operator

Querying entities based on the count of related entities (e.g., "authors with exactly 3 books" or "books with at least 2 tags") currently requires manual sub-queries. The `$size` operator provides a declarative way to filter by collection size.

A typical usage: `em.find(Author, { books: { $size: 3 } })` finds authors with exactly 3 books. `em.find(Author, { books: { $size: { $gte: 2 } } })` finds authors with 2 or more books.

### Requirements

1. **`$size` operator on to-many relations**: The query conditions must accept `$size` on properties that represent 1:M or M:N collections. The value can be:
   - A number: exact count match (e.g., `{ $size: 3 }`).
   - A comparison object: `{ $size: { $gte: 2 } }`, `{ $size: { $gt: 0, $lte: 5 } }`, etc.

2. **Correct counting**: The count of related entities must work correctly for both 1:M (direct foreign key) and M:N (pivot table) relations, including entities with zero related items.

3. **Comparison operators**: The `$size` value must support standard comparison operators: `$eq`, `$ne`, `$gt`, `$gte`, `$lt`, `$lte`.

4. **Combinability**: `$size` must be combinable with other query conditions on the same entity (e.g., `{ name: 'John', books: { $size: { $gte: 2 } } }`).

---

## Target 11: Non-PK Foreign Key Targets

To-one relations have historically targeted only the primary key of the related entity. Many database schemas use alternate unique keys as FK targets (e.g., referencing a user by email instead of by numeric ID). The `targetKey` option enables this.

A typical usage: `@ManyToOne(() => User, { targetKey: 'email' })` on a `Token` entity creates a FK column that references `user.email` instead of `user.id`. The referenced column must be unique.

### Requirements

1. **`targetKey` option**: The `@ManyToOne()` decorator and `p.manyToOne().targetKey(propName)` builder must accept a `targetKey` string specifying which unique property of the target entity the FK references.

2. **Schema generation**: The generated FK column must reference the target's specified unique column, not the PK. The FK column name is derived from the relation property name and the targetKey name: for example, a relation property `author` with `targetKey: 'uuid'` generates a column named `author_uuid` (replacing the default `_id` suffix with `_{targetKey}`).

3. **Identity map integration**: Entities loaded via non-PK targetKey relations must be correctly tracked in the identity map. The same target entity referenced by different relations must resolve to the same identity map entry.

4. **`getReference` with alternate key**: `em.getReference(Entity, value, { key: 'propertyName' })` must support creating references by the alternate key, not just by PK.

5. **Population**: Populating non-PK targetKey relations must work correctly with both `select-in` and `joined` strategies. The generated SQL must join on the correct column.

6. **Querying**: Querying by the relation property (e.g., `em.find(Token, { user: someUser })`) must produce the correct WHERE clause referencing the targetKey column.

---

## Completion Criteria

- All new entity options (`view`, `inheritance: 'tpt'`, polymorphic relations, `orderBy`, `targetKey`) work correctly with `defineEntity()` and decorator-based definitions
- All new QueryBuilder methods (`with()`, `withRecursive()`, `union()`, `unionAll()`, `stream()`) produce correct SQL and return expected results
- All new query operators (`$elemMatch`, `$size`, `unionWhere`) generate correct SQL across supported SQL drivers
- Schema generation for views and TPT produces correct DDL
- Existing APIs remain unchanged (backward compatibility), except for the SchemaGenerator method renames listed above
