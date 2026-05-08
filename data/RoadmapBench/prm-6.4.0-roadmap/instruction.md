# ORM Configuration System Development Roadmap

## Overview

This library is a TypeScript-based Object-Relational Mapping (ORM) toolkit that provides a type-safe database client, schema definition language, and migration tooling. Its configuration has historically relied on environment variables and `package.json` entries, but the project is moving toward a centralized, programmatic configuration system using native TypeScript files.

---

## Goals

Our primary goal for this release is to introduce a TypeScript-based configuration file (`prisma.config.ts`) that serves as a centralized configuration point for the ORM. This configuration system will allow users to run arbitrary TypeScript code to compute values (e.g., fetching database URLs from secret stores), replace implicit `.env` file loading with explicit control, and specify schema file locations programmatically. The system comprises three layers: a type-safe configuration definition API, a file loading mechanism that compiles and validates TypeScript config files at runtime, and integration with the existing schema resolution pipeline.

The configuration package is the foundation — it defines the config shape, provides a `defineConfig` helper, and exposes a file loader. Once configs can be loaded, the schema resolution system needs to honor config-specified schema paths, respecting a clear priority order alongside existing resolution methods (CLI arguments, `package.json` entries, default locations).

The following capabilities are planned for this release:

- **Target 1: Configuration Type System and defineConfig** — Establish the core config package with type-safe schema validation and a configuration definition API
- **Target 2: Configuration File Loading** — Implement runtime discovery, compilation, and validation of TypeScript configuration files
- **Target 3: Schema Path Resolution via Configuration** — Integrate config-specified schema paths into the existing schema lookup pipeline

---

## Target 1: Configuration Type System and defineConfig

The ORM currently has no unified, type-safe configuration mechanism. Settings are scattered across environment variables, `package.json` fields, and CLI arguments. We need a dedicated configuration package that defines what a valid configuration looks like and provides a function for users to construct validated configurations programmatically.

A typical usage looks like: the user creates a config file that calls `defineConfig({ earlyAccess: true, schema: { kind: 'single', filePath: './prisma/schema.prisma' } })`, and the system validates and processes it into an internal representation with resolved defaults and metadata.

### Requirements

1. **Configuration types using schema validation** — Create a new package `@prisma/config` (under `packages/config/`) that defines the configuration shape with schema validation. The configuration must support:
   - `earlyAccess`: a required literal `true` field (while in Early Access)
   - `schema`: an optional field that is a union of two shapes:
     - Single-file mode: `{ kind: 'single', filePath: string }`
     - Multi-file mode: `{ kind: 'multi', folderPath: string }`
   - The public type is `PrismaConfig` (the input shape) and `PrismaConfigInternal` (the processed shape, which adds a `loadedFromFile: string | null` field and is branded to prevent direct structural construction)
   - Export `createPrismaConfigShape()` and `createPrismaConfigInternalShape()` factory functions that return the respective schema definitions
   - Export `parsePrismaConfigShape(input: unknown)` and `parsePrismaConfigInternalShape(input: unknown)` parsing functions that validate input and reject unknown/excess fields

2. **`defineConfig` function** — Export a `defineConfig(configInput: PrismaConfig): PrismaConfigInternal` function from `packages/config/src/defineConfig.ts`:
   - Processes the input config, merging it with defaults, and returns a validated `PrismaConfigInternal`
   - If the input includes a `schema` field, it must be preserved in the output
   - If no `schema` is provided, the output should not include one

3. **Default configurations** — Provide two factory functions:
   - `defaultConfig()`: returns a default `PrismaConfigInternal` with `earlyAccess: true` and `loadedFromFile: null`
   - `defaultTestConfig()`: identical behavior, intended for use in unit/integration tests

4. **Package exports** — The package index (`packages/config/src/index.ts`) must re-export:
   - `defaultConfig` from `./defaultConfig`
   - `defaultTestConfig` from `./defaultTestConfig`
   - `defineConfig` from `./defineConfig`
   - `type ConfigFromFile`, `loadConfigFromFile`, `type LoadConfigFromFileError` from `./loadConfigFromFile`
   - `type PrismaConfig`, `type PrismaConfigInternal` from `./PrismaConfig`
   - `type Brand` (re-exported from the branding library to ensure consumers of `defineConfig` can resolve the branded return type)

5. **Package infrastructure** — The package needs:
   - `package.json` with name `@prisma/config`, with appropriate runtime and dev dependencies for TypeScript compilation, schema validation, and testing
   - Jest configuration using the shared monorepo test preset
   - TypeScript configs (tsconfig.json, tsconfig.build.json) following the same pattern as sibling packages

---

## Target 2: Configuration File Loading

With the config type system in place, we need a mechanism to discover, compile, and validate TypeScript configuration files at runtime. The loader must handle the full lifecycle: find the file, compile TypeScript to JavaScript, import it, validate the exported shape, transform relative paths to absolute, and report errors without throwing.

A typical flow: calling `loadConfigFromFile({})` in a project root containing `prisma.config.ts` will compile the TypeScript file, check that it has a valid default export (either a raw config object or one processed by `defineConfig`), resolve any relative schema paths to absolute paths, and return the validated config along with the file path it was loaded from.

### Requirements

1. **`loadConfigFromFile` function** — Export an async function `loadConfigFromFile({ configFile?, configRoot? }): Promise<ConfigFromFile>` from `packages/config/src/loadConfigFromFile.ts`:
   - `configFile` (optional): explicit path to a config file (relative to `configRoot`)
   - `configRoot` (optional): directory to search in, defaults to `process.cwd()`

2. **File discovery logic**:
   - If `configFile` is provided: resolve it against `configRoot`. If the file does not exist, return `{ resolvedPath, error: { _tag: 'ConfigFileNotFound' } }`
   - If `configFile` is not provided: look for `prisma.config.ts` in `configRoot`. If not found, return `{ resolvedPath: null }` (no error — absence of config is not an error)

3. **TypeScript compilation** — Compile and load the TypeScript config file at runtime. If the import or compilation fails, return `{ resolvedPath, error: { _tag: 'TypeScriptImportFailed', error } }`

4. **Config validation** — After loading, validate the default export:
   - The loader should accept both raw config objects conforming to `PrismaConfig` (processing them through `defineConfig`) and pre-processed `PrismaConfigInternal` objects
   - Validation must be strict: config objects with unrecognized properties must be rejected (not silently passed through)
   - If validation fails for both shapes, return `{ resolvedPath, error: { _tag: 'ConfigFileParseError', error: parseError } }`

5. **Path transformation** — Before returning a successful config, transform relative schema paths to absolute:
   - For `schema.kind === 'single'`: resolve `filePath` relative to the config file's directory
   - For `schema.kind === 'multi'`: resolve `folderPath` relative to the config file's directory

6. **Success output** — On success, return `{ config: { ...prismaConfig, loadedFromFile: resolvedPath }, resolvedPath }`

7. **Return type `ConfigFromFile`** — A discriminated union with three variants:
   - Success: `{ resolvedPath: string, config: PrismaConfigInternal }`
   - Error: `{ resolvedPath: string, error: LoadConfigFromFileError }`
   - Not found (no config file, no error): `{ resolvedPath: null }`

8. **Error type `LoadConfigFromFileError`** — A tagged union with four variants:
   - `{ _tag: 'ConfigFileNotFound' }`
   - `{ _tag: 'TypeScriptImportFailed', error: Error }`
   - `{ _tag: 'ConfigFileParseError', error: ParseError }`
   - `{ _tag: 'UnknownError', error: Error }`

---

## Target 3: Schema Path Resolution via Configuration

Currently, the ORM resolves schema file locations through a fixed priority chain: CLI `--schema` argument, then `package.json` `prisma.schema` field, then default locations. With `prisma.config.ts` providing a schema path, we need to insert it into this priority chain so that config-specified paths take precedence over `package.json` and default locations, but CLI arguments still win.

After this change, calling `getSchemaWithPath(undefined, { kind: 'single', filePath: '/abs/path/schema.prisma' })` will load the schema from the config-specified path, while `getSchemaWithPath('--schema-arg-path')` will still prefer the CLI argument.

### Requirements

1. **Schema lookup types in `@prisma/schema-files-loader`** — Add new type definitions in `packages/schema-files-loader/src/types.ts` and export them from the package index:
   - `GetSchemaResult`: `{ schemaPath: string, schemaRootDir: string, schemas: Array<LoadedFile> }` — where `LoadedFile` is imported from `./loadSchemaFiles`
   - `PathType`: `'file' | 'directory'`
   - `SuccessfulLookupResult`: `{ ok: true, schema: GetSchemaResult }`
   - `NonFatalLookupError`: a union of `{ kind: 'NotFound', expectedType?: PathType, path: string }`, `{ kind: 'WrongType', path: string, expectedTypes: PathType[] }`, and `{ kind: 'FolderPreviewNotEnabled', path: string }`
   - `LookupResult`: `SuccessfulLookupResult | { ok: false, error: NonFatalLookupError }`

2. **`ensureType` utility** — Add `packages/schema-files-loader/src/utils/ensureType.ts` and export it from the package index:
   - `async function ensureType(entryPath: string, expectedType: PathType): Promise<NonFatalLookupError | undefined>`
   - Uses `fs.stat` to check: if file/directory matches `expectedType`, return `undefined` (no error)
   - If exists but wrong type: return `{ kind: 'WrongType', path, expectedTypes: [expectedType] }`
   - If `ENOENT`: return `{ kind: 'NotFound', path, expectedType }`
   - Other errors: rethrow

3. **Type consolidation in `@prisma/internals`** — In `packages/internals/src/cli/getSchema.ts`, use the types (`PathType`, `SuccessfulLookupResult`, `NonFatalLookupError`, `LookupResult`, `GetSchemaResult`) and the `ensureType` function from `@prisma/schema-files-loader` rather than maintaining local copies.

4. **`SchemaPathFromConfig` type** — Add a new exported type in `getSchema.ts`:
   - A union of `{ kind: 'single', filePath: string }` and `{ kind: 'multi', folderPath: string }`

5. **Updated `getSchemaWithPath` signature** — Add `schemaPathFromConfig?: SchemaPathFromConfig` as the second parameter (between `schemaPathFromArgs` and `opts`). Similarly update `getSchemaWithPathOptional` and `getSchema`.

6. **Config-based schema resolution** — Add a new internal function `readSchemaFromPrismaConfigBasedLocation(schemaPathFromConfig)`:
   - If `schemaPathFromConfig` is undefined, return `{ ok: false, error: { kind: 'PrismaConfigNotConfigured' } }`
   - If `kind === 'single'`: call `readSchemaFromSingleFile(filePath)`. If it fails, throw an Error with message including `"provided by \"prisma.config.ts\""`
   - If `kind === 'multi'`: call `readSchemaFromDirectory(folderPath)`. If it fails, throw similarly

7. **Updated lookup priority** — In `getSchemaWithPathInternal`, the resolution order becomes:
   1. User-provided `--schema` argument (existing)
   2. Schema from `prisma.config.ts` config (NEW — call `readSchemaFromPrismaConfigBasedLocation`)
   3. `package.json` `prisma.schema` field (existing)
   4. Default locations (existing)

---

## Completion Criteria

- The `@prisma/config` package is created with all types, functions, and exports as specified
- `defineConfig` correctly processes input configs into branded internal configs
- `loadConfigFromFile` discovers, compiles, validates, and returns TypeScript config files with proper error handling
- Schema path resolution honors the new priority order: CLI args > config file > package.json > defaults
- All new types and functions are importable from their documented paths
- Existing schema resolution behavior remains unchanged when no config file is present (backward compatibility)
