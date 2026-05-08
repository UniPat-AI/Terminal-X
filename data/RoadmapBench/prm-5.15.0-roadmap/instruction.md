# ORM Schema Tooling Development Roadmap

## Overview

This library is a TypeScript ORM toolkit that provides database access, migrations, and schema management. Its schema system is evolving from a single-file model to a multi-file architecture, allowing developers to organize large schema definitions across multiple files in a directory.

---

## Goals

Our primary goal for this release is to build the foundational infrastructure for multi-file schema support. This means upgrading the schema file loading system to handle recursive directory structures, creating utility functions that operate on collections of schema files rather than single files, and refactoring the internal type system to represent multi-file schemas as first-class data structures. These three capabilities are tightly coupled: the type system defines how multi-file schemas are represented, the loader discovers and reads them from disk, and the utilities manipulate them during operations like introspection and datasource management.

In parallel, we plan to improve the driver adapter layer by adding connection-level metadata that lets adapters communicate their capabilities (such as parameter limits) to the query engine. This addresses a class of failures where queries exceeded database-specific limits that the engine was unaware of.

The following capabilities are planned for this release:

- **Target 1: Recursive Schema File Loading** — Upgrade the schema file loader to discover `.prisma` files in nested subdirectories
- **Target 2: Schema Manipulation Utilities** — Create utility functions for operating on multi-file schema collections
- **Target 3: Schema Type System & Converters** — Refactor the internal type system and add converter functions for multi-file schema representations
- **Target 4: Driver Adapter Connection Info** — Extend the driver adapter interface with connection metadata and simplify JSON handling

---

## Target 1: Recursive Schema File Loading

Currently, the schema file loader (`loadSchemaFiles`) only discovers `.prisma` files in the immediate top-level directory it is given. To support the multi-file schema feature, users need to be able to organize their schema files in subdirectories within the schema folder. The loader must be upgraded to recursively traverse the directory tree, collecting all `.prisma` files from all levels.

After this change, calling `loadSchemaFiles('/path/to/schema')` on a directory containing both top-level `.prisma` files and `.prisma` files in nested subdirectories should return all of them as a flat list of `[filePath, content]` tuples, sorted naturally by the directory traversal order.

### Requirements

1. **Recursive directory traversal**: Modify `loadSchemaFiles` in `packages/schema-files-loader/src/loadSchemaFiles.ts` to recursively process entries. When an entry is a directory, the function should descend into it and process its contents. When an entry is a file with `.prisma` extension, it should be included in the results. The function should continue to handle symlinks by resolving them and processing the real path.

2. **Behavior**: The function must discover all `.prisma` files throughout the entire directory tree, including files in nested subdirectories. Symlinks should be resolved and followed if they point to files. Non-`.prisma` files and unrecognizable entries should be ignored.

3. **Backward compatibility**: The function signature and return type (`Promise<LoadedFile[]>`) remain unchanged. The implementation should use a clean recursive approach.

---

## Target 2: Schema Manipulation Utilities

With multi-file schema support, several operations that previously worked on single schema strings now need to work on collections of schema files. We need utility functions that can manipulate a `SchemasContainer` (a collection of `{path, content}` file records). These utilities support the introspection and migration workflows.

For example, after introspecting a database, the tooling needs to count how many models exist across all schema files, check whether the schema is empty, replace the datasource configuration, and print the schema content to a stream.

### Requirements

1. **`replaceOrAddDatasource(newDatasource, files)`** — importable from `packages/migrate/src/utils/replaceOrAddDatasource.ts`:
   - Takes a new datasource block string and a `MultipleSchemas` array (an array of `[path, content]` tuples)
   - Searches all files for an existing `datasource` block (identified by a line starting with `datasource` and ending with `{`, up to the matching `}`)
   - If found: replaces the datasource block with the new one in that file, preserving the rest of the content
   - If not found in any file: prepends the new datasource to the first file's content
   - Lines starting with `//` are not treated as closing braces when scanning for the end of a datasource block
   - Returns a new `MultipleSchemas` array with the modifications

2. **`countModelsAndTypes(schemas)`** — importable from `packages/migrate/src/utils/countModelsAndTypes.ts`:
   - Takes a `MigrateTypes.SchemasContainer` (an object with a `files` array of `{path, content}` records)
   - Counts `model` declarations and `type` declarations across all files' content
   - Returns `{ modelsCount: number, typesCount: number }`

3. **`isSchemaEmpty(schemas)`** — importable from `packages/migrate/src/utils/isSchemaEmpty.ts`:
   - Takes a `MigrateTypes.SchemasContainer | undefined`
   - Returns `true` if the input is `undefined` or if every file's content is empty after trimming whitespace
   - Returns `false` otherwise

4. **`printIntrospectedSchema(schema, out)`** — importable from `packages/migrate/src/utils/printIntrospectedSchema.ts`:
   - Takes a `MigrateTypes.SchemasContainer` and a `Writable` stream
   - If the schema has exactly one file: writes `content + '\n'` to the stream
   - If the schema has multiple files: sorts files by path (lexicographic), then for each file writes `// {relativePath}\n{content}\n` where `relativePath` is computed relative to `process.cwd()`

---

## Target 3: Schema Type System & Converters

The internal type system for schema representations needs to be refactored to support multi-file schemas as a first-class concept. Previously, the migrate types used tagged unions with string-based schemas (`SchemaString`). The new design introduces structured containers that hold arrays of file records, each with a path and content.

### Requirements

1. **Refactored `MigrateTypes` namespace** in `packages/internals/src/migrateTypes.ts`:
   - **`SchemaContainer`**: `{ path: string, content: string }` — represents a single schema file (replaces old `SchemaString` tag-based type)
   - **`SchemasContainer`**: `{ files: SchemaContainer[] }` — represents a collection of schema files
   - **`SchemasWithConfigDir`**: `{ files: SchemaContainer[], configDir: string }` — adds a config directory to the collection
   - **`UrlContainer`**: `{ url: string }` — simplified, no longer has a `tag` field
   - **`DatasourceParam`**: `Tagged<'ConnectionString', UrlContainer> | Tagged<'Schema', SchemasContainer>` — a tagged union for datasource parameters
   - **`GetDatabaseVersionParams`**: `{ datasource: MigrateTypes.DatasourceParam }` — now always an object (not `| undefined`)
   - **`Tagged<Tag, T>`**: helper type that computes `{ tag: Tag } & T` with a `Display` wrapper
   - **`Display<T>`**: helper type `{ [K in keyof T]: T[K] } & unknown` that forces TypeScript to display computed types
   - The old `PathContainer` type is removed entirely

2. **`toMultipleSchemas(input)`** — add to existing file `packages/internals/src/utils/schemaFileInput.ts`:
   - Takes `SchemaFileInput | undefined` (where `SchemaFileInput = string | MultipleSchemas`)
   - If `undefined`: returns `undefined`
   - If `string`: wraps it as `[['schema.prisma', input]]` and returns
   - If already `MultipleSchemas`: returns as-is

3. **`toSchemasContainer(schemas)`** — new file `packages/internals/src/utils/toSchemasContainer.ts`:
   - Takes a `MultipleSchemas` (array of `[path, content]` tuples)
   - Returns `MigrateTypes.SchemasContainer` by mapping each tuple to `{ path, content }`

4. **`toSchemasWithConfigDir(getSchemaResult)`** — same file:
   - Takes a `GetSchemaResult` (which has `schemas: MultipleSchemas` and `schemaPath: string`)
   - Returns `MigrateTypes.SchemasWithConfigDir` using the schemas and `path.dirname(getSchemaResult.schemaPath)` as `configDir`

5. **Exports**: Both `toSchemasContainer` and `toSchemasWithConfigDir` should be exported from `packages/internals/src/index.ts`. `toMultipleSchemas` should also be exported from the internals index.

---

## Target 4: Driver Adapter Connection Info

Database adapters need a way to communicate connection-level metadata to the query engine. Specifically, some databases (like Cloudflare D1) have lower limits on the number of bind parameters per query than standard SQLite. Without this metadata, the engine generates queries that exceed these limits and fail at runtime.

Additionally, the JSON handling in PostgreSQL adapters is being simplified — instead of parsing JSON values and using a special marker for JSON nulls, the adapters now pass raw JSON strings to the engine, which handles parsing internally.

### Requirements

1. **`ConnectionInfo` type extension** in `packages/driver-adapter-utils/src/types.ts`:
   - Add optional `maxBindValues?: number` field to the existing `ConnectionInfo` type
   - The existing `schemaName?: string` field remains unchanged

2. **`JsonNullMarker` removal** in `packages/driver-adapter-utils/src/const.ts`:
   - Remove the `JsonNullMarker` constant (`'$__prisma_null'`) entirely
   - Remove its export from `packages/driver-adapter-utils/src/index.ts`

3. **`PrismaD1.getConnectionInfo()` method** in `packages/adapter-d1/src/d1.ts`:
   - Add a `getConnectionInfo()` method to the `PrismaD1` class
   - It should return `ok({ maxBindValues: 98 })` using the `ok` result wrapper already imported in the file
   - Import `ConnectionInfo` from `@prisma/driver-adapter-utils`

---

## Completion Criteria

- All new functions importable from their documented file paths
- `loadSchemaFiles` correctly discovers `.prisma` files in nested subdirectories
- Schema manipulation utilities correctly operate on multi-file schema collections
- Type conversions between `MultipleSchemas` and `SchemasContainer` work correctly
- `ConnectionInfo` supports `maxBindValues` and the D1 adapter reports it
- Existing APIs remain backward compatible
