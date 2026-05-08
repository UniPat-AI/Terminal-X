# Database Toolkit Client & Engine Infrastructure Modernization Roadmap

## Overview

This library is a full-stack database toolkit for TypeScript and Node.js, providing an ORM layer, schema management, and query engine infrastructure. Its architecture is built around a client-server model where a JavaScript/TypeScript client communicates with a native query engine via a wire protocol, and a migration engine handles schema evolution.

---

## Goals

Our primary goal is to consolidate the client-engine communication layer around a single JSON-based wire protocol. The existing architecture supports two protocol paths — a legacy GraphQL-like protocol and a newer JSON protocol — which creates unnecessary complexity, duplicated code, and maintenance burden. We plan to make the JSON protocol the sole communication channel by restructuring it into a dedicated, self-contained module with proper DataLoader batching support, while completely removing the GraphQL protocol infrastructure.

Alongside this core restructuring, we plan to modernize several other aspects of the codebase: cleaning up deprecated client options that have been superseded by better alternatives, renaming the migration engine to better reflect its broader responsibilities (schema management beyond just migrations), and removing legacy CLI commands and deprecated executables that are no longer needed.

The following capabilities are planned for this release:

- **Target 1: JSON Protocol Module Consolidation** — Restructure the JSON protocol into a self-contained module, add DataLoader batch support, and remove the legacy GraphQL protocol
- **Target 2: Client Validation & Error Handling Reform** — Remove deprecated client constructor options and restructure error classes for consistency
- **Target 3: Schema Engine Rename** — Rename the migration engine infrastructure to schema engine across the entire codebase
- **Target 4: CLI & Runtime Cleanup** — Remove deprecated CLI commands, legacy executables, and dead code paths

---

## Target 1: JSON Protocol Module Consolidation

The client currently houses two protocol implementations — a GraphQL-based encoder and a JSON-based encoder — behind a protocol abstraction layer (`protocol/common.ts`, `protocol/graphql.ts`, `protocol/json/`). This dual-protocol architecture was necessary during the transition period, but now that the JSON protocol is proven and stable, maintaining two code paths creates unnecessary complexity and prevents optimizations specific to the JSON protocol.

We plan to restructure the JSON protocol code into a dedicated top-level `jsonProtocol/` module under `packages/client/src/runtime/core/`, consolidate the serialization and deserialization logic there, and add two new utility functions that were previously inlined or handled at a higher level. The entire old `protocol/` directory and the massive GraphQL query builder (`query.ts`) will be removed.

### Requirements

1. **JSON Protocol module directory** — Create a new `jsonProtocol/` directory at `packages/client/src/runtime/core/jsonProtocol/` containing the following modules:

2. **Query serialization** (`serializeJsonQuery.ts`): Move and rename from `protocol/json/serialize.ts`. The module must export:
   - `serializeJsonQuery(params: SerializeParams): JsonQuery` — serializes a client query into the JSON wire format
   - `SerializeParams` interface — must include fields: `modelName` (optional string), `action` (a `JsonQueryAction`), `args` (optional query arguments object), `extensions` (a `MergedExtensionsList`), `clientMethod` (string), `datamodel` (a `RuntimeDataModel` object), `callsite` (optional)
   - The serialization must handle: field selections (scalars, composites, objects), nested includes with arguments, argument types (int, float, string, boolean, Date, BigInt, Buffer, Decimal, FieldRef, JSON null variants), undefined value stripping, and result extension needs/compute awareness

3. **Response deserialization** (`deserializeJsonResponse.ts`): Move and rename from `protocol/json/deserialize.ts`. The module must export:
   - `deserializeJsonResponse(result: unknown): unknown` — recursively deserializes a JSON response, converting tagged values back to JavaScript types
   - Tagged value handling: `$type: "DateTime"` → `Date`, `$type: "BigInt"` → `BigInt`, `$type: "Bytes"` → `Buffer` (base64 decoded), `$type: "Decimal"` → `Decimal` instance, `$type: "Json"` → parsed JSON object
   - Must handle nested objects and arrays recursively

4. **Batch ID generation** (`getBatchId.ts`): A **new** function for DataLoader-style query batching. Export:
   - `getBatchId(query: JsonQuery): string | undefined`
   - Returns `undefined` for any action other than `findUnique` or `findUniqueOrThrow` (these are the only batchable queries)
   - For batchable queries, generates a deterministic string key by concatenating: the model name (if present), a sorted-key representation of the query arguments, and a sorted-key representation of the query selection
   - The key format for each object is parenthesized sorted keys: e.g., for `{ where: { id: '123' } }` the key portion is `(where (id))`; for `{ $composites: true, $scalars: true }` it is `($composites $scalars)`
   - Nested objects produce nested parenthesized groups; scalar values are represented by their key name only (the value is not included)
   - Example: `getBatchId({ modelName: 'User', action: 'findUnique', query: { arguments: { where: { id: '123' } }, selection: { $composites: true, $scalars: true } } })` returns `"User((where (id)))($composites $scalars)"`

5. **Write classification** (`isWrite.ts`): A **new** utility for classifying query actions. Export:
   - `isWrite(action: JsonQueryAction): boolean`
   - Classification map: `aggregate` → false, `aggregateRaw` → false, `createMany` → true, `createOne` → true, `deleteMany` → true, `deleteOne` → true, `executeRaw` → true, `findFirst` → false, `findFirstOrThrow` → false, `findMany` → false, `findRaw` → false, `findUnique` → false, `findUniqueOrThrow` → false, `groupBy` → false, `queryRaw` → false, `runCommandRaw` → true, `updateMany` → true, `updateOne` → true, `upsertOne` → true

6. **Remove old protocol infrastructure**: Delete the entire `packages/client/src/runtime/core/protocol/` directory (including `common.ts`, `graphql.ts`, `json/` subdirectory) and the `packages/client/src/runtime/query.ts` file. Note: `query.ts` exports `PrismaClientConstructorValidationError`, which is still used by `validatePrismaClientOptions.ts` and other modules. After removing `query.ts`, this class must be relocated to its own module and all import references updated accordingly.

---

## Target 2: Client Validation & Error Handling Reform

The client constructor currently accepts a `rejectOnNotFound` option that was deprecated in a previous major version. This option provided per-query or per-client "not found" rejection, but has been superseded by dedicated `findUniqueOrThrow` and `findFirstOrThrow` methods that provide better type safety. Continuing to accept this option creates confusion and inconsistent behavior.

We plan to remove `rejectOnNotFound` from the set of recognized client options and restructure the `NotFoundError` class to live alongside other client error classes, with an updated constructor signature that takes the client version as a parameter for better error reporting.

### Requirements

1. **Remove `rejectOnNotFound` from client option validation** (`packages/client/src/runtime/utils/validatePrismaClientOptions.ts`):
   - Remove `'rejectOnNotFound'` from the `knownProperties` array, so it is now: `['datasources', 'errorFormat', 'log', '__internal']`
   - Remove the `rejectOnNotFound` validator function and any imports that become unused as a result
   - After this change, passing `rejectOnNotFound` to the client constructor should trigger a "Unknown property" validation error, suggesting the closest known property via Levenshtein distance

2. **Relocate and restructure `NotFoundError`** (`packages/client/src/runtime/core/errors/NotFoundError.ts`):
   - Create this file as a new module
   - `NotFoundError` must extend `PrismaClientKnownRequestError`
   - Constructor signature: `constructor(message: string, clientVersion: string)` — the error must carry error code `'P2025'` and make the `clientVersion` accessible as a property
   - Sets `this.name = 'NotFoundError'`

3. **Remove old `rejectOnNotFound` module**: Delete `packages/client/src/runtime/utils/rejectOnNotFound.ts` entirely (the old `NotFoundError` class, `getRejectOnNotFound`, and related types).

---

## Target 3: Schema Engine Rename

The migration engine binary and its supporting TypeScript infrastructure are named `migration-engine` / `MigrateEngine`, but this component now handles far more than just migrations — it drives introspection, schema validation, and other schema-level operations. The naming is misleading and should be updated to `schema-engine` / `SchemaEngine` to better reflect its actual responsibilities.

### Requirements

1. **Rename the engine commands module** (`packages/internals/src/`):
   - Rename `migrateEngineCommands.ts` → `schemaEngineCommands.ts`
   - Rename the exported enum `MigrateEngineExitCode` → `SchemaEngineExitCode` (values unchanged: `Success = 0`, `Error = 1`, `Panic = 101`)
   - Rename the exported interface `MigrateEngineLogLine` → `SchemaEngineLogLine` (fields unchanged)
   - All exported functions (`canConnectToDatabase`, `createDatabase`, `dropDatabase`) remain in this renamed module

2. **Rename the engine class** (`packages/migrate/src/`):
   - Rename `MigrateEngine.ts` → `SchemaEngine.ts`
   - Rename class `MigrateEngine` → `SchemaEngine`
   - Rename interface `MigrateEngineOptions` → `SchemaEngineOptions`
   - All method signatures and behaviors remain identical

3. **Update package exports** (`packages/internals/src/index.ts`):
   - Export `SchemaEngineExitCode` and `SchemaEngineLogLine` from `'./schemaEngineCommands'` (instead of old `MigrateEngineExitCode` / `MigrateEngineLogLine` from `'./migrateEngineCommands'`)
   - Remove the export of `getQueryEngineProtocol` and `QueryEngineProtocol` (the protocol selection is no longer needed since JSON is the only protocol)
   - Remove the export of `mapPreviewFeatures` (deprecated feature flag mapper no longer needed)
   - Rename export `plusX` → `chmodPlusX` (from `'./utils/chmodPlusX'` instead of `'./utils/plusX'`)

4. **Update the migrate package** (`packages/migrate/src/index.ts`):
   - Update exports to use `SchemaEngine` and `SchemaEngineOptions` instead of `MigrateEngine` and `MigrateEngineOptions`

---

## Target 4: CLI & Runtime Cleanup

The CLI still contains several deprecated commands and code paths that have been superseded: the `dev` command (a stub from the Prisma 1 era), the undocumented `doctor` command (a database health check that never left experimental status), and the `prisma2` executable (a compatibility alias from the Prisma 1 → 2 transition). Additionally, the library engine's `beforeExit` hook was removed in favor of native Node.js exit events, and the deprecated `runtime/index.js` bundle is no longer generated. These dead code paths add confusion and maintenance burden.

### Requirements

1. **Remove the `Dev` command**: Delete `packages/cli/src/Dev.ts` and remove its import and registration from `packages/cli/src/bin.ts`

2. **Remove the `Doctor` command**: Delete `packages/cli/src/Doctor.ts` and remove its import and registration from `packages/cli/src/bin.ts`

3. **Remove `prisma2` executable**: In `packages/cli/package.json`, remove the `"prisma2"` entry from the `"bin"` field (the `"prisma"` entry remains). Also remove the `prisma2` deprecation warning logic from `bin.ts` (the code that detected `prisma2` in `process.argv` and printed a migration message).

4. **Remove the library engine `beforeExit` hook infrastructure**: Delete `packages/client/src/runtime/core/engines/library/ExitHooks.ts` (the exit hook management class that is no longer needed).

5. **Remove deprecated runtime bundle**: Delete `packages/client/scripts/default-index.js` (the old CommonJS default index file). The import path `@prisma/client/runtime` is no longer supported; consumers should use `@prisma/client/runtime/library` instead.

6. **Remove deprecated preview feature mapper**: Delete `packages/internals/src/utils/mapPreviewFeatures.ts` (the deprecated feature flag mapper that translated old preview feature names to current names).

7. **Remove protocol selection utility**: Delete `packages/internals/src/client/getQueryEngineProtocol.ts` (the utility that previously selected between GraphQL and JSON protocols is now obsolete since only the JSON protocol is used).

---

## Completion Criteria

- All new modules in `jsonProtocol/` importable and functional with correct behavior
- `getBatchId` returns correct batch keys for `findUnique`/`findUniqueOrThrow` and `undefined` for all other actions
- `isWrite` correctly classifies all query actions as read or write
- `deserializeJsonResponse` correctly handles all tagged value types (`DateTime`, `BigInt`, `Bytes`, `Decimal`, `Json`) and nested structures
- `rejectOnNotFound` is rejected as an unknown client option
- `NotFoundError` class exists at `core/errors/NotFoundError.ts` with the correct constructor signature
- `SchemaEngine` class and `schemaEngineCommands` module exist with renamed types
- Deprecated CLI commands (`dev`, `doctor`) and `prisma2` executable are removed
- All existing APIs remain backward compatible (no changes to working public APIs)
