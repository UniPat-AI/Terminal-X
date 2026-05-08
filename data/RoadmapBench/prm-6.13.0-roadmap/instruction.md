# TypeScript ORM Configuration and Type System Development Roadmap

## Overview

This library is a full-featured TypeScript ORM that provides a declarative schema language, automated migrations, and type-safe database access. Its configuration system is evolving from a simple flag-based early-access model toward a production-ready, extensible configuration framework with granular feature gating.

---

## Goals

Our primary goal in this release is to graduate the project configuration file from early-access to general availability. This involves removing the blanket `earlyAccess` gate, replacing it with a granular `experimental` feature-flag object, and expanding the configuration surface to support new concepts like externally managed tables, seed commands, and multiple file formats. The configuration changes form a coherent whole: the new `experimental` object gates access to features that are not yet stable, while the core configuration API becomes the default way to configure the toolkit.

In parallel, we plan to introduce two new TypeScript type builders — `ConditionalType` and `IntersectionType` — that extend the library's internal type-generation infrastructure. These builders enable more expressive generated TypeScript types, particularly for enforcing argument-dependency constraints (e.g., requiring `orderBy` when `take` is used on SQL views). They are standalone, composable components that integrate with the existing type-builder hierarchy.

The following capabilities are planned for this release:

- **Target 1: Configuration API Modernization and File Resolution** — Graduate the config API to GA by removing `earlyAccess`, adding granular `experimental` flags, expanding file format support, and introducing package.json deprecation detection
- **Target 2: Externally Managed Tables Configuration** — Add config sections for declaring tables and enums as externally managed, gated behind the `experimental.externalTables` flag
- **Target 3: TypeScript Type Builders for Argument Dependencies** — Implement `ConditionalType` and `IntersectionType` builders that produce TypeScript conditional and intersection type expressions

---

## Target 1: Configuration API Modernization and File Resolution

The configuration file has been in early-access mode, requiring users to pass `earlyAccess: true` to `defineConfig`. As the configuration API stabilizes, we want to remove this blanket gate and replace it with a more granular system: an optional `experimental` object where individual unstable features can be explicitly opted into. This lets the core configuration API be used without any flags while still gating genuinely experimental functionality.

Additionally, the configuration file resolver currently only supports `.ts` files. We plan to support the full range of JavaScript/TypeScript module formats (`.js`, `.ts`, `.mjs`, `.cjs`, `.mts`, `.cts`) and the `.config/` directory convention, making the configuration file work naturally in any project setup. We also need to detect deprecated `package.json#prisma` configuration and surface it through a diagnostics system rather than writing directly to stdout.

A typical usage after this change: `defineConfig({})` works with no flags required. To opt into experimental features: `defineConfig({ experimental: { adapter: true } })`.

### Requirements

1. **Remove `earlyAccess` from config type**: The `PrismaConfig` type (the input to `defineConfig`) must no longer include or require the `earlyAccess` field. Calling `defineConfig({})` (an empty object) must succeed and return a valid configuration.

2. **Add `experimental` field to `PrismaConfig`**: An optional `experimental` property of type `ExperimentalConfig`:
   - `adapter?: boolean` — enables experimental driver adapter support
   - `studio?: boolean` — enables experimental Prisma Studio features
   - `externalTables?: boolean` — enables externally managed tables (Target 2 depends on this)
   - When provided, the `experimental` object is forwarded to the output config as-is
   - When omitted, `config.experimental` is `undefined`

3. **Feature gating validation in `defineConfig`**: Using certain features without their corresponding experimental flag must throw an error at runtime:
   - Using `adapter` without `experimental.adapter === true` must throw: `'The \`adapter\` configuration requires \`experimental.adapter\` to be set to \`true\`.'`
   - Using `studio` without `experimental.studio === true` must throw: `'The \`studio\` configuration requires \`experimental.studio\` to be set to \`true\`.'`
   - (External tables gating is covered in Target 2)

4. **Add `migrations.seed` field**: The `MigrationsConfigShape` type gains an optional `seed?: string` field. When provided via `defineConfig({ migrations: { seed: 'tsx seed.ts' } })`, it appears on `config.migrations.seed`.

5. **Update `defaultConfig` and `PrismaConfigInternal`**: 
   - `defaultConfig()` must return a config object that includes `deprecatedPackageJson: null` (a new field on `PrismaConfigInternal`)
   - The `PrismaConfigInternal` type gains: `deprecatedPackageJson: { config: { schema?: string; seed?: string }; loadedFromFile: string } | null`
   - The `earlyAccess` field is removed from `defaultConfig()` output

6. **Export `loadConfigFromPackageJson` function**: A new async function exported from the config package that reads `package.json#prisma` configuration:
   - Signature: `async function loadConfigFromPackageJson(cwd: string): Promise<{ config: { schema?: string; seed?: string }; loadedFromFile: string } | null>`
   - Returns `null` if no `package.json` is found, no `prisma` key exists, or the only key is `prismaCommit`
   - Returns the parsed config and the file path when found

7. **Export `ConfigDiagnostic` and `InjectFormatters` types**: Two new named type exports from the config package's public API.

---

## Target 2: Externally Managed Tables Configuration

In some deployments, certain database tables are managed by external services or other teams and should not be touched by the migration engine. We plan to add configuration sections that declare which tables and enums are externally managed. These sections are gated behind the `experimental.externalTables` flag since the feature is still being stabilized.

After this change, users can declare: `defineConfig({ experimental: { externalTables: true }, tables: { external: ['users'] } })` — and the migration engine will skip those tables.

### Requirements

1. **Add `tables` config section to `PrismaConfig`**: An optional `tables` property with shape `{ external?: string[] }`. Lists table names that should be treated as externally managed.
   - When provided with `experimental.externalTables === true`, the `tables` object appears on the output config

2. **Add `enums` config section to `PrismaConfig`**: An optional `enums` property with shape `{ external?: string[] }`. Lists enum names that should be treated as externally managed.
   - When provided, the `enums` object is forwarded to the output config. Unlike `tables`, `enums.external` does **not** require the `experimental.externalTables` flag — it is always accepted.

3. **Add `migrations.initShadowDb` field**: The `MigrationsConfigShape` type gains an optional `initShadowDb?: string` field. This holds a SQL script to be run on the shadow database before migration diffing, used to set up external table structures.

4. **Feature gating for external tables**: Using certain features without `experimental.externalTables === true` must throw:
   - `tables.external` without the flag: `'The \`tables.external\` configuration requires \`experimental.externalTables\` to be set to \`true\`.'`
   - `migrations.initShadowDb` without the flag: `'The \`migrations.initShadowDb\` configuration requires \`experimental.externalTables\` to be set to \`true\`.'`
   - Note: `enums.external` does not require gating — it is forwarded without requiring the experimental flag

5. **Schema validation integration**: The `PrismaConfig` shape definition must accept the new `tables`, `enums`, and `experimental` fields without rejecting them as excess properties.

---

## Target 3: TypeScript Type Builders for Argument Dependencies

The library's code generators produce TypeScript type definitions programmatically using a hierarchy of `TypeBuilder` classes. Currently, the type system supports unions, objects, functions, arrays, and other common constructs, but lacks conditional types (`T extends U ? A : B`) and intersection types (`A & B`). These are needed to generate dependency-aware method signatures — for example, making `orderBy` required when `take` is provided in a query method on SQL views.

After this change, developers can compose conditional and intersection types using the same fluent builder pattern as existing types: `conditionalType().check(T).extends(U).then(A).else(B)` and `intersectionType(A).addType(B)`.

### Requirements

1. **`ConditionalType` class** (in a new module `ConditionalType.ts`, re-exported from the package index):
   - Extends `TypeBuilder`
   - Constructor takes four `TypeBuilder` arguments: `checkType`, `extendsType`, `trueType`, `falseType`
   - Sets `needsParenthesisInUnion = true` and `needsParenthesisInIntersection = true` on the instance
   - `write(writer)` produces: `checkType extends extendsType ? trueType : falseType` (with appropriate spacing and nesting). Each of the four type positions is written by calling its own `write()` method directly — `ConditionalType` itself does not add any parentheses around them, even when the sub-type is a union or another conditional type.

2. **`conditionalType()` factory function and step-builder chain**: A fluent API that enforces construction order:
   - `conditionalType()` returns a builder with `.check(type)` method
   - `.check(type)` returns a builder with `.extends(type)` method
   - `.extends(type)` returns a builder with `.then(type)` method
   - `.then(type)` returns a builder with `.else(type)` method
   - `.else(type)` returns the final `ConditionalType` instance

3. **`IntersectionType<MemberType extends TypeBuilder>` class** (in a new module `IntersectionType.ts`, re-exported from the package index):
   - Extends `TypeBuilder`, generic over `MemberType`
   - Constructor takes a single `firstType: MemberType`
   - `addType(type: MemberType)`: adds one member, returns `this` for chaining
   - `addTypes(types: MemberType[])`: adds multiple members
   - `mapTypes<R extends TypeBuilder>(callback: (type: MemberType) => R)`: returns a new `IntersectionType<R>` with transformed members
   - `write(writer)`: joins members with ` & `, wrapping any member that has `needsParenthesisInIntersection === true` in parentheses

4. **`intersectionType()` factory function**: Accepts either a single `TypeBuilder` or an array of `TypeBuilder`s:
   - Single type: creates an `IntersectionType` with that type as the first member
   - Array: creates an `IntersectionType` from the first element, then adds the rest via `addTypes`
   - Empty array: throws `TypeError` with message `'Intersection types array can not be empty'`

5. **`TypeBuilder` base class change**: Add a new property `needsParenthesisInIntersection = false` to the `TypeBuilder` base class. This defaults to `false` and is overridden by types that need parenthesization when appearing inside an intersection.

6. **Update existing types for intersection parenthesization**:
   - `FunctionType`: set `needsParenthesisInIntersection = true` (function types need parens in intersections: `(x: string) => void` → `((x: string) => void)`)
   - `UnionType`: set `needsParenthesisInIntersection = true` (union types need parens in intersections: `A | B` → `(A | B)`)

7. **Re-export from package index**: Both `ConditionalType` and `IntersectionType` modules must be re-exported from the package's `index.ts` via `export * from './ConditionalType'` and `export * from './IntersectionType'`.

---

## Completion Criteria

- `defineConfig({})` works without any flags and returns a properly structured config
- All experimental feature gates enforce their constraints with descriptive error messages
- New config sections (`tables`, `enums`, `migrations.seed`, `migrations.initShadowDb`) are properly forwarded
- `SUPPORTED_EXTENSIONS` constant is available as a module-internal constant in the config file loader (not a public API export, but used internally by `loadConfigFromFile`)
- `loadConfigFromPackageJson` is importable from the config package
- `ConditionalType` and `IntersectionType` are importable from the type builders package and produce correct TypeScript type expressions
- Existing type builders and APIs remain backward compatible
