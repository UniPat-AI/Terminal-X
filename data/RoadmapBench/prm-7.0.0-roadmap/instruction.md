# ORM Toolkit Data Model and Configuration Modernization Roadmap

## Overview

This project is an ORM (Object-Relational Mapping) toolkit that provides type-safe database access for TypeScript applications. Its architecture centers on a data model metadata format (DMMF) that describes database schemas, a code generation pipeline that produces typed client code from DMMF, a configuration system for project setup, and a set of runtime utility packages shared across the client ecosystem.

---

## Goals

Our primary goal for this release is to introduce **mapped enum support** throughout the data model pipeline. Currently, enum types in the data model only carry their programmatic names — there is no mechanism to associate an enum member's TypeScript identifier with a different database-level value. We plan to restructure the core enum representation from a flat list of strings to a key-value data structure, then propagate this change through the code generation layer so that generated enum constants reflect the mapped database values.

In parallel, we are modernizing two foundational areas: First, we will extract runtime utilities (error classes, null-type singletons, and type guards) into a dedicated centralized package, replacing the scattered definitions that exist today. Second, we will simplify the configuration API by removing the engine-mode abstraction layer, flattening the datasource configuration to a top-level property, and stripping out deprecated experimental feature gates — making the config surface smaller and easier to reason about.

The following capabilities are planned for this release:

- **Target 1: DMMF Mapped Enum Data Model** — Restructure enum type representations to carry both programmatic keys and database-mapped values
- **Target 2: Client Runtime Utilities Package** — Centralize error classes, null-type singletons, and type guard functions into a new dedicated package
- **Target 3: Configuration API Simplification** — Flatten datasource config, remove engine-mode abstraction, and streamline experimental feature gates
- **Target 4: Enum Code Generation Update** — Update the TypeScript code generator to consume the new key-value enum format and modernize null-type references

---

## Target 1: DMMF Mapped Enum Data Model

The data model metadata format (DMMF) is the canonical intermediate representation that bridges schema definitions and client code generation. Currently, the `SchemaEnum` type stores enum values as a flat array of strings (`values: string[]`), which means the TypeScript enum name is always identical to the database value. Users who need database values that differ from their programmatic identifiers (e.g., an enum member `MixplatSMS` that maps to the database string `"mixplat/sms"`) have no way to express this.

This target restructures `SchemaEnum` to carry explicit key-value pairs, where `key` is the TypeScript identifier and `value` is the database-level string. It also introduces a separate `DatamodelSchemaEnum` type for contexts where the simpler flat-list representation is still appropriate (schema-level enum type references), and adds conversion functions to transform between these representations.

A typical usage after implementation: the DMMF converter receives a `DatamodelEnum` with entries like `{name: 'Red', dbName: 'red'}` and `{name: 'Green', dbName: null}`, and produces a `SchemaEnum` where `data` contains `{key: 'Red', value: 'red'}` and `{key: 'Green', value: 'Green'}` (falling back to the name when no explicit mapping exists).

### Requirements

1. **`SchemaEnum` type restructure** — The `SchemaEnum` type, defined in the DMMF type definitions module, must change its shape:
   - Remove the `values: string[]` property
   - Add a `data` property that is an array of objects, each with:
     - `key`: `string` — the TypeScript enum member name
     - `value`: `string` — the database-mapped value
   - The type must remain wrapped in `ReadonlyDeep<...>` (the existing deep-readonly utility)
   - The `name: string` property is unchanged

2. **New `DatamodelSchemaEnum` type** — Add a new type `DatamodelSchemaEnum` to the DMMF type definitions:
   - Shape: `{ name: string; values: string[] }` wrapped in `ReadonlyDeep<...>`
   - This type represents enum type references at the schema level (used in `Schema.enumTypes`)
   - Purpose: schema-level enum type lists (like those in input/output type references) only need the flat list of value names, not the key-value mapping

3. **`Schema.enumTypes` field update** — Update the `Schema` type so that the `enumTypes` field uses `DatamodelSchemaEnum[]` instead of `SchemaEnum[]`:
   - `enumTypes.model?: DatamodelSchemaEnum[]`
   - `enumTypes.prisma: DatamodelSchemaEnum[]`

4. **Updated `datamodelEnumToSchemaEnum()` conversion** — Modify the existing conversion function:
   - Input: `DatamodelEnum` (unchanged — contains `values: EnumValue[]` where each `EnumValue` has `name: string` and `dbName: string | null`)
   - Output: `SchemaEnum` with the new `data` format
   - Mapping logic: for each enum value, `key` is `v.name`; `value` is `v.dbName` if it is not null, otherwise falls back to `v.name`
   - Import `DatamodelSchemaEnum` alongside existing imports from the types module

5. **New `datamodelSchemaEnumToSchemaEnum()` conversion** — Add a new conversion function:
   - Input: `DatamodelSchemaEnum` (the new type with flat `values: string[]`)
   - Output: `SchemaEnum` with `data` format
   - Mapping logic: for each string value `v`, produce `{key: v, value: v}` (identity mapping — schema-level enums have no database name override)
   - Export this function from the conversion module

6. **Export `ReadonlyDeep` utility** — The DMMF package index must add `export * from './util'` so that the `ReadonlyDeep` type utility is publicly accessible to downstream consumers.

---

## Target 2: Client Runtime Utilities Package

The ORM client ecosystem currently scatters its runtime error classes and null-type definitions across multiple internal packages. This creates maintenance burden and makes it difficult for downstream packages (like the client-js generator output) to depend on these shared types without pulling in heavy internal packages.

This target populates the `client-runtime-utils` package (which currently exists as an empty placeholder in the workspace) with centralized implementations of: error classes used throughout the client runtime, the null-type singleton system used for JSON field filtering, and associated type guard functions.

After implementation, consumer code can `import { PrismaClientKnownRequestError, DbNull, isDbNull } from '@prisma/client-runtime-utils'` to access all runtime utilities from a single package.

### Requirements

1. **Error class: `PrismaClientInitializationError`** — in the errors submodule (`src/errors/PrismaClientInitializationError.ts`), exportable from the package root:
   - Extends `Error`
   - Constructor: `(message: string, clientVersion: string, errorCode?: string)`
   - Properties: `clientVersion: string`, `errorCode?: string`, `retryable?: boolean`
   - Sets `this.name = 'PrismaClientInitializationError'`
   - Implements `Symbol.toStringTag` getter returning `'PrismaClientInitializationError'`
   - Uses `setClassName` utility (see requirement 7) to preserve class name

2. **Error class: `PrismaClientKnownRequestError`** — in `src/errors/PrismaClientKnownRequestError.ts`:
   - Extends `Error`, implements `ErrorWithBatchIndex` interface
   - Constructor: `(message: string, { code, clientVersion, meta?, batchRequestIdx? }: KnownErrorParams)` where `KnownErrorParams` is `{ code: string; clientVersion: string; meta?: Record<string, unknown>; batchRequestIdx?: number }`
   - Properties: `code: string`, `meta?: Record<string, unknown>`, `clientVersion: string`, `batchRequestIdx?: number`
   - Sets `this.name = 'PrismaClientKnownRequestError'`
   - `batchRequestIdx` must be defined as non-enumerable via `Object.defineProperty` with `enumerable: false, writable: true`
   - Implements `Symbol.toStringTag` getter returning `'PrismaClientKnownRequestError'`

3. **Error class: `PrismaClientValidationError`** — in `src/errors/PrismaClientValidationError.ts`:
   - Extends `Error`
   - Constructor: `(message: string, { clientVersion }: { clientVersion: string })`
   - Properties: `name = 'PrismaClientValidationError'`, `clientVersion: string`
   - Implements `Symbol.toStringTag` getter returning `'PrismaClientValidationError'`

4. **Error class: `PrismaClientUnknownRequestError`** — in `src/errors/PrismaClientUnknownRequestError.ts`:
   - Extends `Error`, implements `ErrorWithBatchIndex`
   - Constructor: `(message: string, { clientVersion, batchRequestIdx? }: { clientVersion: string; batchRequestIdx?: number })`
   - Sets `this.name = 'PrismaClientUnknownRequestError'`
   - `batchRequestIdx` non-enumerable (same pattern as `PrismaClientKnownRequestError`)

5. **Error class: `PrismaClientRustPanicError`** — in `src/errors/PrismaClientRustPanicError.ts`:
   - Extends `Error`
   - Constructor: `(message: string, clientVersion: string)`
   - Properties: `clientVersion: string`
   - Sets `this.name = 'PrismaClientRustPanicError'`
   - Implements `Symbol.toStringTag` getter returning `'PrismaClientRustPanicError'`

6. **`ErrorWithBatchIndex` interface and `hasBatchIndex` guard** — in `src/errors/ErrorWithBatchIndex.ts`:
   - Interface: `ErrorWithBatchIndex { batchRequestIdx?: number }`
   - Function: `hasBatchIndex(value: object): value is Required<ErrorWithBatchIndex>` — returns `true` if `value['batchRequestIdx']` is a number

7. **`setClassName` utility** — in `src/errors/setClassName.ts`:
   - Function: `setClassName(classObject: Function, name: string): void`
   - Ensures the class's `.name` property is set to the given name string, so that class identity is preserved in minified builds
   - Every error class must call `setClassName(ClassName, 'ClassName')` after its class declaration

8. **Null-type singleton system** — in `src/nullTypes.ts`:
   - Abstract base class `ObjectEnumValue`:
     - Constructor accepts an optional `symbol` argument; when it matches a module-private secret symbol, the `toString()` representation is `'Prisma.{ClassName}'`; otherwise `'new Prisma.{namespace}.{ClassName}()'`
     - Abstract method: `_getNamespace(): string`
     - Method: `_getName(): string` — returns `this.constructor.name`
     - Method: `toString(): string` — returns the stored representation string
   - Concrete subclasses `DbNullClass`, `JsonNullClass`, `AnyNullClass`:
     - Each belongs to the `'NullTypes'` namespace (i.e., `_getNamespace()` returns `'NullTypes'`)
     - Each must be a structurally distinct type (TypeScript must not allow assigning one null-type to a variable of another)
     - Each must have its class name preserved (e.g., `DbNullClass.name === 'DbNull'`)
   - Singleton instances: `DbNull`, `JsonNull`, `AnyNull` — constructed with the secret symbol
   - Class collection: `NullTypes = { DbNull: DbNullClass, JsonNull: JsonNullClass, AnyNull: AnyNullClass }`
   - Type guard functions: `isDbNull(value: unknown)`, `isJsonNull(value: unknown)`, `isAnyNull(value: unknown)` — each checks reference equality against the corresponding singleton
   - All concrete subclasses (`DbNullClass`, `JsonNullClass`, `AnyNullClass`) and the `ObjectEnumValue` base class must be exported as named exports from `nullTypes.ts`, so that downstream consumers can perform `instanceof` checks and access class references via the `NullTypes` collection

9. **Package index** — `src/index.ts` must re-export:
   - `export * from './errors'` (which re-exports all error classes plus `ErrorWithBatchIndex` and `hasBatchIndex`)
   - `export * from './nullTypes'`
   - `export { Decimal } from 'decimal.js'`
   - `export { empty, join, raw, type RawValue, Sql, default as sql, type Value } from 'sql-template-tag'`

10. **Errors index** — `src/errors/index.ts` must re-export from all error files:
    - `ErrorWithBatchIndex`, `PrismaClientInitializationError`, `PrismaClientKnownRequestError`, `PrismaClientRustError`, `PrismaClientRustPanicError`, `PrismaClientUnknownRequestError`, `PrismaClientValidationError`

---

## Target 3: Configuration API Simplification

The current configuration system (`defineConfig` and its associated types) carries complexity from historical engine-mode switching. Users must wrap their datasource under `engine: 'classic'` or `engine: 'js'`, and the experimental feature gates include `adapter` and `studio` flags that guard features no longer part of the config package. This indirection adds no value and confuses the configuration surface.

This target flattens the datasource to a top-level config property, removes the engine-mode abstraction, strips out the studio configuration, and simplifies the experimental feature gates to only the gates that still have corresponding config sections.

After simplification, a typical config becomes: `defineConfig({ schema: 'prisma/schema.prisma', datasource: { url: process.env.DATABASE_URL } })` — with no engine wrapper, no adapter option, and no studio block.

### Requirements

1. **Simplified `Datasource` type** — Replace the old engine-mode config with a flat datasource type:
   - Shape: `{ url: string; shadowDatabaseUrl?: string }`
   - The `directUrl` property must be removed entirely (no longer supported)
   - This type must be exported from the config package as `Datasource`

2. **Simplified `ExperimentalConfig` type** — The experimental feature gates must only include:
   - `externalTables?: boolean`
   - `extensions?: boolean`
   - Remove: `adapter?: boolean` and `studio?: boolean` (these feature gates no longer have corresponding config sections)

3. **`PrismaConfig` type simplification** — The user-facing config type must:
   - Have `datasource?: Datasource` as a top-level optional property (not nested under `engine`)
   - Not include `engine`, `adapter`, or `studio` properties
   - Retain: `experimental?`, `schema?`, `migrations?`, `tables?`, `enums?`, `views?`, `typedSql?`

4. **`defineConfig` function update** — The implementation must:
   - Accept `datasource` as a direct top-level property of the config input and pass it through to the config output
   - No longer process or validate any engine-mode configuration (remove all engine-related logic)
   - No longer process or validate studio configuration
   - Retain validation for `tables.external` requiring `experimental.externalTables`, `migrations.initShadowDb` requiring `experimental.externalTables`, and `extensions` requiring `experimental.extensions`

5. **Client config streamlining** — The `GetPrismaClientConfig` type (in the client-common package) must be simplified to contain only:
   - `runtimeDataModel: RuntimeDataModel`
   - `previewFeatures: string[]`
   - `clientVersion: string`
   - `engineVersion: string`
   - `activeProvider: ActiveConnectorType`
   - `inlineSchema: string`
   - `compilerWasm?: CompilerWasmLoadingConfig`
   - Remove all other properties: `generator`, `relativeEnvPaths`, `relativePath`, `dirname`, `datasourceNames`, `inlineDatasources`, `inlineSchemaHash`, `postinstall`, `ciName`, `isBundled`, `copyEngine`, `engineWasm`, `injectableEdgeEnv`

6. **QueryEngine interface cleanup** — Remove the `metrics?()` and `applyPendingMigrations?()` methods from the `QueryEngine` interface in client-common.

---

## Target 4: Enum Code Generation Update

The TypeScript code generator produces client-side enum constants from DMMF `SchemaEnum` objects. With the Target 1 restructuring of `SchemaEnum` from a flat `values: string[]` to `data: {key, value}[]`, the generator must be updated to consume the new format. Additionally, the null-type code generation (which produces references to runtime null-type singletons) must be updated to use the new flattened API paths introduced in Target 2.

After this update, an enum like `{ name: 'PaymentProvider', data: [{key: 'MixplatSMS', value: 'mixplat/sms'}, {key: 'Offline', value: 'offline'}] }` generates: `export const PaymentProvider = { MixplatSMS: 'mixplat/sms', Offline: 'offline' } as const`.

### Requirements

1. **Enum generation update** — In the `Enum` class (located in the TSClient subdirectory of the client-generator-ts package):
   - Change the `toTS()` method to iterate over `type.data` (array of `{key, value}` objects) instead of `type.values` (array of strings)
   - Each enum member line should use `v.key` as the property name and `this.getValue(v.value)` as the property value
   - The `getValue(value: string)` method remains unchanged (wraps in quotes for normal enums, passes through for object enums)

2. **NullTypes code generation update** — The `nullTypes` constant string (in `NullTypes.ts` of the same package) must update all runtime references:
   - Class references: change from `runtime.objectEnumValues.classes.{Name}` to `runtime.NullTypes.{Name}` (for `DbNull`, `JsonNull`, `AnyNull`)
   - Instance references: change from `runtime.objectEnumValues.instances.{Name}` to `runtime.{Name}` (for `DbNull`, `JsonNull`, `AnyNull`)
   - This applies to both the `NullTypes` object definition and the individual `DbNull`, `JsonNull`, `AnyNull` export constants

---

## Completion Criteria

- All DMMF types (`SchemaEnum`, `DatamodelSchemaEnum`) and conversion functions correctly handle mapped enum values
- The client-runtime-utils package exports all error classes, null-type singletons, and type guards from a single entry point
- `defineConfig` accepts the simplified flat-datasource format without engine-mode wrappers
- The enum code generator produces correct TypeScript code using key-value pairs from the new DMMF format
- Existing APIs not mentioned above remain unchanged (backward compatibility for unmodified interfaces)
