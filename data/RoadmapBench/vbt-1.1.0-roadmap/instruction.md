# Modular Schema Validation Library Development Roadmap

## Overview

This library is a modular, type-safe schema validation library for TypeScript that validates structural data at runtime while providing full type inference. Its architecture is built around composable pipelines: schemas define data shapes, actions transform or validate within pipelines, and methods operate on schemas at a higher level.

---

## Goals

Our goal for this release is to improve the developer experience around error handling and schema introspection. We plan to introduce a `message` method for bulk error message overrides and a `summarize` method for pretty-printing validation errors — both addressing common pain points when working with complex validation pipelines. Alongside these, we are adding metadata extraction methods (`getTitle`, `getDescription`, `getMetadata`) that let developers pull structured metadata out of schemas with a single call, completing the metadata story that began with `title()`, `description()`, and `metadata()` actions.

In parallel, we are expanding the library's transformation and validation capabilities. Two new JSON transformation actions (`parseJson` and `stringifyJson`) will allow JSON parsing and stringification directly within pipelines. A new family of object entries validation actions (`entries`, `notEntries`, `minEntries`, `maxEntries`) will validate the number of keys in record-like objects. Finally, we plan to add a `flavor` transformation action for nominal typing and extend `multipleOf` to support bigint inputs.

The following capabilities are planned for this release:

- **Target 1: Custom Error Message Override** — A method to apply a single error message across all schemas and actions in a pipeline
- **Target 2: Validation Error Summarization** — A method to format validation issues into a human-readable multi-line string
- **Target 3: Schema Metadata Extraction** — Methods to extract title, description, and arbitrary metadata from schemas, including nested pipelines
- **Target 4: JSON Pipeline Transformations** — Transformation actions for parsing JSON strings and stringifying values within pipelines
- **Target 5: Object Entries Validation** — Validation actions to constrain the number of entries (keys) in record-like objects
- **Target 6: Type System Extensions** — A nominal typing action and bigint support for the multiple-of validator

---

## Target 1: Custom Error Message Override

When building complex validation pipelines with many schemas and actions, developers often want a single error message to apply to all validation failures within a pipeline — for example, "The email is not in the required format" for an entire email validation chain. Currently this requires either repeating the message on every action or using the global `config` method, which affects all schemas. We need a targeted solution that applies a message to a specific schema and all its nested validations.

The `message` method should wrap any schema (sync or async) and override the `message` field in the config passed to the schema's internal `~run` method, without modifying other config properties. The returned schema must be a shallow copy of the original with the same shape and properties.

### Requirements

1. **`message` method**: A function exported from `library/src/methods/message/` (and re-exported through `library/src/methods/index.ts`).
   - Signature: `message(schema, message)` where `schema` is any `BaseSchema` or `BaseSchemaAsync`, and `message` is an `ErrorMessage`.
   - Returns a copy of the passed schema with the same `kind`, `type`, `reference`, `expects`, `async`, and `message` properties.
   - The returned schema's `~run` method must call the original schema's `~run` with a modified config that sets `message` to the provided error message, while preserving all other config properties (like `abortPipeEarly`).
   - The returned schema must include a `'~standard'` getter that provides the standard schema properties (version, vendor, and validate function).
   - Must work with both synchronous schemas (e.g., `string()`) and asynchronous schemas (e.g., `objectAsync()`).

---

## Target 2: Validation Error Summarization

When validation fails with multiple issues, developers need a quick way to see all errors at a glance — for debugging, logging, or displaying to users. Currently they must manually iterate over the issues array and format each message. We need a built-in method that produces a clean, human-readable summary.

Given a list of validation issues, the `summarize` method should produce a multi-line string where each issue's message is prefixed with `×` (the multiplication sign character, Unicode U+00D7), and if the issue has a path, the dot-notation path is shown on the next line prefixed with `→`. For example, an email validation error at the `email` field would produce:
```
× Invalid email: Received "jane@example"
  → at email
```

### Requirements

1. **`summarize` method**: A function exported from `library/src/methods/summarize/` (and re-exported through `library/src/methods/index.ts`).
   - Signature: `summarize(issues)` where `issues` is a non-empty tuple `[BaseIssue<unknown>, ...BaseIssue<unknown>[]]`.
   - Returns a `string`.
   - For each issue, output `× {issue.message}`.
   - If the issue has a path (retrieved via the existing `getDotPath` utility), append `\n  → at {dotPath}` on the next line.
   - Multiple issues are separated by `\n` (newline between the last line of one issue and the `×` of the next).
   - Issues without a path have no `→ at ...` line.

---

## Target 3: Schema Metadata Extraction

The library already provides `title()`, `description()`, and `metadata()` actions for attaching metadata to schemas within pipelines. However, there is no built-in way to *read* that metadata back out. Developers building tools on top of the library (like ORMs, form generators, or JSON Schema converters) need to extract metadata programmatically.

We plan three extraction methods, each with a different search strategy suited to its metadata type:

- `getTitle` and `getDescription` return a single string (or `undefined`), using a **reverse breadth-first search**: scan the pipeline from last to first at the current level, and only recurse into nested pipelines if no match is found at the current level. This means the last top-level occurrence wins.
- `getMetadata` returns a merged object, using a **depth-first search**: walk all pipeline items recursively, shallow-merging all `metadata()` entries in order. Later entries overwrite earlier keys.

### Requirements

1. **`getTitle` method**: Exported from `library/src/methods/getTitle/` (and re-exported through `library/src/methods/index.ts`).
   - Signature: `getTitle(schema)` — accepts any schema (with or without a pipe).
   - Returns `string | undefined`.
   - Returns `undefined` if the schema has no pipeline, an empty pipeline, or no `title` actions.
   - When multiple `title()` actions exist, returns the last one at the highest pipeline level (reverse breadth-first: top-level items scanned last-to-first, nested schemas only searched if no top-level match found).
   - Example: `getTitle(pipe(string(), title('foo'), pipe(string(), title('bar'))))` returns `'foo'` (top-level `title('foo')` is found before recursing into the nested pipe).

2. **`getDescription` method**: Exported from `library/src/methods/getDescription/` (and re-exported through `library/src/methods/index.ts`).
   - Same signature and semantics as `getTitle`, but for `description()` actions.
   - Returns `string | undefined`.

3. **`getMetadata` method**: Exported from `library/src/methods/getMetadata/` (and re-exported through `library/src/methods/index.ts`).
   - Signature: `getMetadata(schema)` — accepts any schema (with or without a pipe).
   - Returns an object (empty `{}` if no metadata is found).
   - Uses depth-first search: walks the pipeline items in order, recursing into nested piped schemas before continuing to the next sibling item.
   - When a `metadata()` action is found, its entries are shallow-merged (via `Object.assign`) into the result.
   - Later `metadata()` entries overwrite earlier keys with the same name.
   - Recognizes `metadata()` actions by checking `item.kind === 'metadata'` and `item.type === 'metadata'`.
   - Example: Given `pipe(string(), metadata({ key1: 'foo', key2: 'bar' }), metadata({ key2: 'baz', key3: 'qux' }))`, returns `{ key1: 'foo', key2: 'baz', key3: 'qux' }`.

---

## Target 4: JSON Pipeline Transformations

A frequently requested feature is the ability to parse and stringify JSON directly within validation pipelines. Currently developers must parse JSON outside the pipeline and then validate the result, losing the composability that makes pipelines powerful. We need transformation actions that handle JSON parsing/stringification inline, including proper error handling.

Both actions follow the standard transformation action pattern: they have a `kind` of `'transformation'`, accept an optional config object as the first parameter and an optional error message as the second, and implement `~run` to transform the dataset value.

### Requirements

1. **`parseJson` action**: Exported from `library/src/actions/parseJson/` (and re-exported through `library/src/actions/index.ts`).
   - Factory function with three overload signatures:
     - `parseJson()` — no config, no message
     - `parseJson(config)` — with config, no message
     - `parseJson(config, message)` — with config and message
   - Config interface `ParseJsonConfig`: optional `reviver` property (a JSON reviver function).
   - Returns a `ParseJsonAction` object with:
     - `kind: 'transformation'`, `type: 'parse_json'`, `reference: parseJson`, `async: false`
     - `config` and `message` properties matching the arguments
   - `~run` behavior: parses the input string as JSON (with optional `reviver` from config) and sets `dataset.value` to the result. On parse failure, produces a `ParseJsonIssue` with `received` set to the quoted error message (e.g., `'"Unexpected token..."'`), and sets `dataset.typed = false`. Non-`Error` exceptions are re-thrown.
   - Issue interface `ParseJsonIssue`: `kind: 'transformation'`, `type: 'parse_json'`, `expected: null`.

2. **`stringifyJson` action**: Exported from `library/src/actions/stringifyJson/` (and re-exported through `library/src/actions/index.ts`).
   - Factory function with three overload signatures (same pattern as `parseJson`).
   - Config interface `StringifyJsonConfig`: optional `replacer` property (function or array), optional `space` property (string or number).
   - Returns a `StringifyJsonAction` object with:
     - `kind: 'transformation'`, `type: 'stringify_json'`, `reference: stringifyJson`, `async: false`
     - `config` and `message` properties
   - `~run` behavior: stringifies the input value as JSON (with optional `replacer` and `space` from config). If stringification produces `undefined` (e.g., for bare `undefined` or bare function inputs), produces a `StringifyJsonIssue` and sets `dataset.typed = false`. On error (for `Error` instances), produces a `StringifyJsonIssue` with `received` set to the quoted error message, and sets `dataset.typed = false`. Non-`Error` exceptions are re-thrown. On success, sets `dataset.value` to the resulting JSON string.
   - Issue interface `StringifyJsonIssue`: `kind: 'transformation'`, `type: 'stringify_json'`, `expected: null`.

---

## Target 5: Object Entries Validation

When validating record-like objects (e.g., `Record<string, number>`), developers need to constrain the number of keys. The library has `minLength`/`maxLength` for arrays and strings but nothing equivalent for object entries. We need a family of validation actions that count `Object.keys(dataset.value).length` and compare against a requirement.

All four actions follow the standard validation action pattern: `kind: 'validation'`, with a `requirement` property and an optional error `message`. They count the number of keys using `Object.keys(value).length` and produce validation issues when the count violates the constraint. Untyped datasets (where prior schema validation already failed) should pass through unchanged.

### Requirements

1. **`EntriesInput` type**: Add `EntriesInput = Record<string | number, unknown>` to `library/src/actions/types.ts`.

2. **`entries` action**: Exported from `library/src/actions/entries/` (and re-exported through `library/src/actions/index.ts`).
   - `entries(requirement)` or `entries(requirement, message)`.
   - `type: 'entries'`, `expects: '${requirement}'` (the exact count as a string).
   - Fails when `Object.keys(value).length !== requirement`.

3. **`maxEntries` action**: Exported from `library/src/actions/maxEntries/`.
   - `maxEntries(requirement)` or `maxEntries(requirement, message)`.
   - `type: 'max_entries'`, `expects: '<=${requirement}'`.
   - Fails when `Object.keys(value).length > requirement`.

4. **`minEntries` action**: Exported from `library/src/actions/minEntries/`.
   - `minEntries(requirement)` or `minEntries(requirement, message)`.
   - `type: 'min_entries'`, `expects: '>=${requirement}'`.
   - Fails when `Object.keys(value).length < requirement`.

5. **`notEntries` action**: Exported from `library/src/actions/notEntries/`.
   - `notEntries(requirement)` or `notEntries(requirement, message)`.
   - `type: 'not_entries'`, `expects: '!${requirement}'`.
   - Fails when `Object.keys(value).length === requirement`.

---

## Target 6: Type System Extensions

Two independent improvements to the type and validation system:

**Flavor (Nominal Typing)**: The library already has `brand()` for strict nominal typing. We want a lighter alternative — `flavor` — that adds a type-level tag without preventing assignment from unflavored values. This enables distinguishing structurally identical types (e.g., `UserId` vs `PostId`, both strings) at the type level while keeping runtime behavior as a pure passthrough.

**Bigint support for `multipleOf`**: The existing `multipleOf` validation action only works with `number` inputs. We need to extend it to also accept `bigint` inputs and `bigint` divisors, using the modulo operator (`%`) for both types.

### Requirements

1. **`flavor` action**: Exported from `library/src/actions/flavor/` (and re-exported through `library/src/actions/index.ts`).
   - `flavor(name)` where `name` is a `FlavorName` (`string | number | symbol`).
   - Returns a `FlavorAction` object with `kind: 'transformation'`, `type: 'flavor'`, `reference: flavor`, `async: false`, and a `name` property.
   - `~run` is a passthrough: returns the dataset unchanged (the typing effect is purely at the type level via the `Flavor<TName>` intersection).
   - Export a `FlavorName` type alias for `string | number | symbol`.
   - Export a `Flavor<TName>` interface using a declared unique symbol `FlavorSymbol`.

2. **Bigint `multipleOf`**: Extend the existing `multipleOf` action in `library/src/actions/multipleOf/`.
   - Add new overload signatures that accept `TInput extends bigint` and `TRequirement extends bigint`.
   - The internal input type should be `number | bigint`.
   - The `~run` comparison should use loose inequality for the modulo check to correctly handle both number and bigint result types.

---

## Completion Criteria

- All new methods and actions importable from their documented module paths and from the library's main `index.ts`
- All new modules re-exported through their respective barrel files (`library/src/actions/index.ts`, `library/src/methods/index.ts`)
- Existing APIs remain unchanged (backward compatibility)
- All actions follow the established pattern: factory function with overloads (no-message and with-message variants), returning an action object with `kind`, `type`, `reference`, `async`, `message`, and `~run` properties
