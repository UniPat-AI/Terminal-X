# Type-Safe SQL Code Generation Infrastructure Development Roadmap

## Overview

This project is a TypeScript-based ORM framework whose client library includes a sophisticated code generation pipeline. The framework progressively enhances its type safety story, and the current evolution focuses on bridging raw SQL queries with the full power of the TypeScript type system.

---

## Goals

We plan to introduce a complete code generation infrastructure that transforms introspected SQL query metadata into fully typed TypeScript modules. This infrastructure requires several foundational pieces: new TypeScript AST builder primitives (tuple types, file builders, namespace declarations), a refactored import/export system that supports the fluent builder pattern, and a runtime class that encapsulates typed SQL queries with their parameter and result types.

Once these foundations are in place, we will build the core type mapping engine that translates database column types (integers, strings, dates, decimals, JSON, etc.) into appropriate TypeScript types — with distinct input and output variants where semantics differ (e.g., bigint inputs accept `number | bigint` but outputs are strictly `bigint`). The final step is the code generation pipeline itself: given a list of introspected SQL queries, generate TypeScript declaration files (`.d.ts`), CommonJS modules (`.js`), and ES modules (`.mjs`) for each query, plus index files that re-export all queries.

The following capabilities are planned for this release:

- **Target 1: TypeScript Code Builder Foundations** — New AST builder primitives needed for generating typed SQL module declarations
- **Target 2: Module Import/Export Pattern Refactoring** — Refactored import/export builders with fluent API, plus enhanced property key support
- **Target 3: Typed SQL Runtime Types** — Runtime class for wrapping typed SQL queries and JSON type definitions
- **Target 4: SQL-to-TypeScript Type Mapping** — Engine that maps database introspection types to TypeScript types
- **Target 5: Typed Query Code Generation** — Complete pipeline for generating typed query modules from SQL metadata

---

## Target 1: TypeScript Code Builder Foundations

The code generation pipeline requires several new AST builder primitives that don't exist yet: tuple types for representing query parameter lists, a file-level builder for organizing imports and declarations, namespace declarations for grouping related types, and well-known symbol support for special property keys like `Symbol.toStringTag`.

These builders follow the project's existing pattern: each is a class implementing `BasicBuilder` (with a `write(writer: Writer)` method), accompanied by a lowercase factory function. The existing `Writer` class handles string construction with indentation support, and `TypeBuilder` extends `BasicBuilder` for type-level constructs.

A typical usage: construct a tuple type representing `[id: number, name: string]`, wrap it in a namespace, add imports at the top, and serialize the whole file to a string using `stringify()`.

### Requirements

1. **`TupleType` and `TupleItem`** — importable from `packages/client/src/generation/ts-builders/TupleType`
   - `TupleItem` implements `BasicBuilder`; wraps a `TypeBuilder` with an optional name
     - `setName(name: string): TupleItem` — sets the label; returns `this`
     - `write(writer)` — writes `name: Type` when named, otherwise just `Type`
   - `TupleType` extends `TypeBuilder`; holds an array of `TupleItem`s
     - `add(item: TypeBuilder | TupleItem): TupleType` — if given a plain `TypeBuilder`, wraps it in a `TupleItem` automatically; returns `this`
     - `write(writer)` — writes `[item1, item2, ...]`; empty tuple writes `[]`
   - Factory functions: `tupleType(): TupleType`, `tupleItem(type: TypeBuilder): TupleItem`

2. **`File`** — importable from `packages/client/src/generation/ts-builders/File`
   - Implements `BasicBuilder`; represents a complete TypeScript source file
   - `addImport(moduleImport: Import): File` — adds an import at the top; returns `this`
   - `add(declaration: FileItem): void` — adds a declaration (exports, type declarations, etc.)
   - `write(writer)` — writes all imports first, then a blank line (if imports exist), then declarations with blank lines between them
   - `FileItem` type = `AnyDeclarationBuilder | Export<any> | ExportFrom`
   - Factory function: `file(): File`

3. **`NamespaceDeclaration`** — importable from `packages/client/src/generation/ts-builders/NamespaceDeclaration`
   - Implements `BasicBuilder`; constructor takes `name: string`
   - `add(declaration: NamespaceItem): void` — adds a declaration to the namespace body
   - `write(writer)` — writes `namespace {name} {\n  {declarations}\n}`; body is indented
   - `NamespaceItem` type = `AnyDeclarationBuilder | Export<AnyDeclarationBuilder>`
   - Factory function: `namespace(name: string): NamespaceDeclaration`

4. **`WellKnownSymbol`** — importable from `packages/client/src/generation/ts-builders/WellKnownSymbol`
   - Implements `BasicBuilder`; constructor takes `name: string`
   - `write(writer)` — writes `Symbol.{name}`
   - Factory function: `wellKnownSymbol(name: string): WellKnownSymbol`
   - Pre-built constant: `toStringTag` = `wellKnownSymbol('toStringTag')`

5. **Re-export all new builders** from `packages/client/src/generation/ts-builders/index.ts` — add `export *` entries for `File`, `NamespaceDeclaration`, `TupleType`, and `WellKnownSymbol`.

---

## Target 2: Module Import/Export Pattern Refactoring

The existing import and export builders need to be refactored to support a fluent builder pattern that enables clean composition of import styles (namespace, default, named with aliases) and re-export styles (namespace export, named export, wildcard). The current implementation does not support alias renaming or the full range of import/export syntax needed for the code generation pipeline.

Additionally, the `Property` builder needs to support well-known symbols (like `Symbol.toStringTag`) as property keys, and non-identifier strings should use computed property syntax (`["key with spaces"]` instead of bare `key with spaces`).

### Requirements

1. **`Import` module refactoring** — `packages/client/src/generation/ts-builders/Import.ts`
   - **`ModuleImport`** class (implements `BasicBuilder`): fluent entry point; constructor takes `from: string`
     - `asNamespace(alias: string): NamespaceImport`
     - `default(alias: string): BindingsImport` — returns a `BindingsImport` with default set
     - `named(namedImport: string | NamedImport): BindingsImport` — returns a `BindingsImport` with the named import added
     - `write(writer)` — writes `import "{from}"` (side-effect import)
   - **`NamespaceImport`** class: constructor `(alias: string, from: string)`; writes `import * as {alias} from "{from}"`
   - **`BindingsImport`** class: constructor `(from: string)`
     - `default(name: string): this` — sets default import name
     - `named(namedImport: string | NamedImport): this` — adds a named import; returns `this` for chaining
     - `write(writer)` — writes combinations: `import default from "..."`, `import { named } from "..."`, `import default, { named } from "..."`
   - **`NamedImport`** class: constructor `(name: string)`
     - `as(alias: string): this` — sets alias; writes `name as alias`
   - `Import` type = `NamespaceImport | BindingsImport | ModuleImport`
   - Factory: `moduleImport(from: string): ModuleImport`, `namedImport(name: string): NamedImport`

2. **`ExportFrom` module refactoring** — `packages/client/src/generation/ts-builders/ExportFrom.ts`
   - **`ExportAllFrom`** class (implements `BasicBuilder`): fluent entry point; constructor takes `from: string`
     - `asNamespace(namespace: string): NamespaceExport`
     - `named(binding: string | NamedExport): BindingsExport`
     - `write(writer)` — writes `export * from "{from}"`
   - **`NamespaceExport`** class: constructor `(from: string, namespace: string)`; writes `export * as {namespace} from '{from}'`
   - **`BindingsExport`** class: constructor `(from: string)`
     - `named(namedExport: string | NamedExport): this` — adds a named export; returns `this`
     - `write(writer)` — writes `export { name1, name2 as alias } from "{from}"`
   - **`NamedExport`** class: constructor `(name: string)`
     - `as(alias: string): this` — sets alias
   - `ExportFrom` type = `NamespaceExport | BindingsExport | ExportAllFrom`
   - Factory: `moduleExportFrom(from: string): ExportAllFrom`, `namedExport(name: string): NamedExport`

3. **`Property` enhancement** — `packages/client/src/generation/ts-builders/Property.ts`
   - Constructor signature changes to accept `name: string | WellKnownSymbol`
   - When name is a `WellKnownSymbol`, write as `[Symbol.name]: Type`
   - When name is a string that is not a valid JavaScript identifier, write as `["name"]: Type` (JSON-escaped)
   - When name is a valid JS identifier, write as `name: Type` (current behavior)
   - For identifier validation, a utility `isValidJsIdentifier(str: string): boolean` is needed in `packages/internals/src/utils/isValidJsIdentifier.ts`, exported from the internals package index
   - Factory: `property(name: string | WellKnownSymbol, type: TypeBuilder): Property`

---

## Target 3: Typed SQL Runtime Types

The code generation pipeline produces modules that import a runtime class for wrapping SQL queries with their parameter and result types. This class stores the SQL string and parameter values as non-enumerable private state, and carries a phantom type parameter for the result type. The class is accompanied by a factory function used in generated code, and a set of JSON type definitions needed for JSON column type mapping.

### Requirements

1. **`TypedSql` class** — `packages/client/src/runtime/core/types/exported/TypedSql.ts`
   - Generic class `TypedSql<Values extends readonly unknown[], Result>`
   - Constructor: `(sql: string, values: Values)`
   - `get sql(): string` — returns the SQL string passed to the constructor
   - `get values(): Values` — returns the values passed to the constructor
   - `sql` and `values` must NOT be enumerable own properties of the instance (i.e., `Object.keys(instance)` must not contain them); use a private storage mechanism of your choice
   - Declares a phantom property `[PrivateResultType]: Result` (for type-level result inference only)
   - `PrivateResultType` — a `declare`d unique symbol exported from the module
   - `UnknownTypedSql` type alias = `TypedSql<unknown[], unknown>`

2. **`makeTypedQueryFactory(sql: string)`** — same file
   - Returns `(...values) => new TypedSql(sql, values)`
   - Used in generated CJS/ESM modules to create query factories from SQL strings

3. **JSON types** — `packages/client/src/runtime/core/types/exported/Json.ts`
   - `JsonObject` = `{ [Key in string]?: JsonValue }`
   - `JsonArray` extends `Array<JsonValue>`
   - `JsonValue` = `string | number | boolean | JsonObject | JsonArray | null`
   - `InputJsonObject` = `{ readonly [Key in string]?: InputJsonValue | null }`
   - `InputJsonArray` extends `ReadonlyArray<InputJsonValue | null>`
   - `InputJsonValue` = `string | number | boolean | InputJsonObject | InputJsonArray | { toJSON(): unknown }`

4. **Re-export** — export `TypedSql`, `UnknownTypedSql`, `PrivateResultType`, `makeTypedQueryFactory` from `packages/client/src/runtime/core/types/exported/index.ts` and `packages/client/src/runtime/core/types/index.ts`, and re-export `makeTypedQueryFactory` from `packages/client/src/runtime/index.ts`.

---

## Target 4: SQL-to-TypeScript Type Mapping

Database column types (from SQL introspection) need to be mapped to TypeScript types. This mapping has distinct input and output variants for types where the TypeScript representation differs depending on direction: for example, a `bigint` column accepts `number | bigint` as input but produces strict `bigint` as output; a `decimal` column accepts `number | Decimal` as input but produces `Decimal` as output; a `json` column accepts `InputJsonObject` as input but produces `JsonValue` as output.

This module also needs supporting type definitions in the generator-helper package to represent SQL query introspection results.

### Requirements

1. **SQL query types** — add to `packages/generator-helper/src/types.ts`:
   - `SqlQueryOutput` = `{ name: string, source: string, documentation: string | null, parameters: SqlQueryParameterOutput[], resultColumns: SqlQueryColumnOutput[] }`
   - `SqlQueryParameterOutput` = `{ name: string, query: string, typ: QueryIntrospectionType, documentation: string | null, nullable: boolean }`
   - `SqlQueryColumnOutput` = `{ name: string, typ: QueryIntrospectionType, nullable: boolean }`
   - `QueryIntrospectionType` = `QueryIntrospectionBuiltinType | (string & {})` (allows user-defined enum names)
   - `QueryIntrospectionBuiltinType` = union of: `'int' | 'bigint' | 'float' | 'double' | 'string' | 'enum' | 'bytes' | 'bool' | 'char' | 'decimal' | 'json' | 'xml' | 'uuid' | 'datetime' | 'date' | 'time' | 'int-array' | 'bigint-array' | 'float-array' | 'double-array' | 'string-array' | 'char-array' | 'bytes-array' | 'bool-array' | 'decimal-array' | 'json-array' | 'xml-array' | 'uuid-array' | 'datetime-array' | 'date-array' | 'time-array' | 'null' | 'unknown'`

2. **Type mapping functions** — `packages/client/src/generation/typedSql/mapTypes.ts`
   - `getInputType(introspectionType: QueryIntrospectionType, nullable: boolean, enums: DbEnumsList): TypeBuilder`
   - `getOutputType(introspectionType: QueryIntrospectionType, nullable: boolean, enums: DbEnumsList): TypeBuilder`
   - When `nullable` is true, wraps the result in a union with `null`
   - Type mapping rules (using ts-builder named types with `$runtime.` prefix for runtime types):

     | DB Type | Input TS Type | Output TS Type |
     |---------|--------------|----------------|
     | `int`, `float`, `double` | `number` | `number` |
     | `bigint` | `number \| bigint` | `bigint` |
     | `decimal` | `number \| $runtime.Decimal` | `$runtime.Decimal` |
     | `string`, `char`, `xml`, `uuid` | `string` | `string` |
     | `bool` | `boolean` | `boolean` |
     | `bytes` | `Buffer` | `Buffer` |
     | `json` | `$runtime.InputJsonObject` | `$runtime.JsonValue` |
     | `date`, `datetime`, `time` | `Date` | `Date` |
     | `null` | `null` | `null` |
     | `unknown` | `unknown` | `unknown` |
     | `enum` | `string` | `string` |
     | `{type}-array` | `{corresponding scalar}[]` | `{corresponding scalar}[]` |
     | user-defined enum name | `$DbEnums.{name}` | `$DbEnums.{name}` |

   - For user-defined enums: when the introspection type is not in the built-in mapping but exists in `DbEnumsList`, return `$DbEnums.{name}` as a named type
   - Throw `Error('Unknown type')` for types that are neither built-in nor known enums

---

## Target 5: Typed Query Code Generation

This is the main code generation pipeline. Given a list of introspected SQL queries (each with parameter and result column metadata), generate a complete set of TypeScript declaration files, CommonJS modules, and ES modules — one per query plus index files.

Each query module has three variants: `.d.ts` (type declarations), `.js` (CommonJS), and `.mjs` (ESM). Additionally, edge runtime variants are generated for both CJS and ESM. Index files re-export all query modules.

### Requirements

1. **`DbEnumsList` class** — `packages/client/src/generation/typedSql/buildDbEnums.ts`
   - Constructor: `(enums: readonly DMMF.DatamodelEnum[])` — maps each enum's `dbName ?? name` and its values' `dbName ?? name`
   - `isEmpty(): boolean`
   - `hasEnum(name: string): boolean`
   - `[Symbol.iterator]()` — yields `{ name: string, values: string[] }` objects
   - `buildDbEnums(list: DbEnumsList): string` — generates a TypeScript file with `export type {EnumName} = "val1" | "val2" | ...` for each enum
   - `queryUsesEnums(query: SqlQueryOutput, enums: DbEnumsList): boolean` — returns true if any parameter or result column type matches an enum name

2. **`buildTypedQueryTs(options): string`** — `packages/client/src/generation/typedSql/buildTypedQuery.ts`
   - Input: `{ query: SqlQueryOutput, runtimeBase: string, runtimeName: string, enums: DbEnumsList }`
   - Generates a `.d.ts` file containing:
     - Import: `import * as $runtime from "{runtimeBase}/{runtimeName}"`
     - If query uses enums: `import * as $DbEnums from "./$DbEnums"`
     - A const export with a function type: parameters map to input types, return type is `$runtime.TypedSql<{name}.Parameters, {name}.Result>`
     - A namespace export `{name}` containing:
       - `type Parameters` = a named tuple of input types
       - `type Result` = an object type mapping result column names to output types
     - JSDoc comment on the const with `@param` tags for each parameter

3. **`buildTypedQueryCjs(options): string`** — same file
   - Generates a `.js` CommonJS module:
     ```
     "use strict"
     const { makeTypedQueryFactory: $mkFactory } = require("{runtimeBase}/{runtimeName}")
     exports.{name} = /*#__PURE__*/ $mkFactory({JSON.stringify(source)})
     ```

4. **`buildTypedQueryEsm(options): string`** — same file
   - Generates a `.mjs` ES module:
     ```
     import { makeTypedQueryFactory as $mkFactory } from "{runtimeBase}/{runtimeName}"
     export const {name} = /*#__PURE__*/ $mkFactory({JSON.stringify(source)})
     ```

5. **`buildIndexTs(queries, enums): string`** — `packages/client/src/generation/typedSql/buildIndex.ts`
   - Generates an index `.d.ts` that re-exports all query modules using `export * from "./{name}"`
   - If enums are non-empty, also exports `$DbEnums` namespace: `export * as $DbEnums from "./$DbEnums"`

6. **`buildIndexCjs(queries, edgeRuntimeSuffix?): string`** — same file
   - Generates a CommonJS index: `"use strict"` header, then `exports.{name} = require("./{fileName}.js").{name}` for each query
   - When `edgeRuntimeSuffix` is provided (e.g., `'wasm'`), the file name becomes `{name}.{suffix}` instead of `{name}`

7. **`buildIndexEsm(queries, edgeRuntimeSuffix?): string`** — same file
   - Generates an ESM index: `export * from "./{fileName}.mjs"` for each query
   - Same suffix logic as CJS

8. **`buildTypedSql(options): FileMap`** — `packages/client/src/generation/typedSql/typedSql.ts`
   - Input: `{ queries: SqlQueryOutput[], runtimeBase: string, mainRuntimeName: string, edgeRuntimeName: 'wasm' | 'edge', dmmf: DMMF.Document }`
   - Output: `FileMap` (a record mapping file names to file content strings)
   - For each query, generates 5 files: `.d.ts`, `.js`, `.{edgeRuntimeName}.js`, `.mjs`, `.edge.mjs`
   - For enums: if non-empty, generates `$DbEnums.d.ts`
   - Generates 5 index files: `index.d.ts`, `index.js`, `index.mjs`, `index.{edgeRuntimeName}.mjs`, `index.{edgeRuntimeName}.js`

---

## Completion Criteria

- All new classes, functions, and types importable from their documented paths
- TypeScript AST builders serialize correctly via `stringify()` for all supported syntax forms
- Type mapping correctly handles all built-in SQL types with distinct input/output variants
- Code generation produces valid TypeScript declaration files and JavaScript modules
- Existing APIs and tests remain unchanged (backward compatibility)
