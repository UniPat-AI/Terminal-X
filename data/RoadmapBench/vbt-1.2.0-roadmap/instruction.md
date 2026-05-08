# Modular Schema Validation Library Development Roadmap

## Overview

This library is a modular, type-safe schema validation library for TypeScript that emphasizes minimal bundle size through tree-shakable actions and composable pipelines. Its development is progressively enriching both its transformation capabilities and metadata ecosystem to serve a wider range of use cases — from form handling to AI tool integration.

---

## Goals

We plan to introduce a suite of **type coercion transformation actions** that convert incoming values to target primitive types using JavaScript's native coercion functions, with proper error handling for invalid conversions. These actions address a common pain point when working with HTML forms, query parameters, and external APIs where all values arrive as strings. By placing coercion actions inside pipelines, users gain precise control over when and how type transformations occur — unlike monolithic coercion approaches that apply transformations eagerly at the schema level.

In parallel, we are adding two independent capabilities: a **schema examples metadata system** that lets users attach and extract example values from schemas (useful for AI tool integration, documentation generation, and test fixture creation), and an **ISBN validation action** for verifying book identifiers in both ISBN-10 and ISBN-13 formats with full checksum verification.

The following capabilities are planned for this release:

- **Target 1: Type Coercion Actions** — Five new transformation actions for converting values to bigint, boolean, Date, number, and string types with error handling
- **Target 2: Schema Examples and Metadata Extraction** — A metadata action for attaching example values to schemas and a method for extracting them via depth-first traversal
- **Target 3: ISBN Validation** — A validation action for ISBN-10 and ISBN-13 strings with separator handling and checksum verification

---

## Target 1: Type Coercion Actions

HTML forms, URL query parameters, and many APIs deliver data as strings. Currently, users must manually convert these strings to the correct types before validation. We plan to introduce five transformation actions — `toBigint`, `toBoolean`, `toDate`, `toNumber`, and `toString` — that perform type coercion within a pipeline, giving users full control over placement and composition.

A typical usage looks like: define a schema with `pipe(string(), toNumber(), integer(), minValue(1))` to coerce a string to a number and then validate it. If coercion fails (e.g., the string cannot be parsed as a valid number), the action produces a transformation issue rather than silently passing through an invalid value.

### Requirements

1. **`toBigint` action** — a transformation action that converts input values to `bigint` using JavaScript's `BigInt()` constructor, importable from `library/src/actions/toBigint/toBigint.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `toBigint()` with an optional `message` parameter for custom error messages.
   - Action object properties: `kind: 'transformation'`, `type: 'to_bigint'`, `reference` pointing to the `toBigint` function, `message` storing the provided message (or `undefined`), `async: false`.
   - On success: converts the input value to `bigint` (e.g., `'123'` → `123n`, `true` → `1n`, `false` → `0n`, `123` → `123n`).
   - On failure: when `BigInt()` throws (e.g., for `null`, `undefined`, decimal numbers like `123.45`, `NaN`, `Infinity`, symbols, non-numeric strings, objects, functions), the action uses the library's `_addIssue` utility (from `utils/_addIssue`) with label `'bigint'` to add a transformation issue and marks the dataset as untyped. The issue has `kind: 'transformation'`, `type: 'to_bigint'`, `expected: null`.

2. **`toBoolean` action** — a transformation action that converts input values to `boolean` using JavaScript's `Boolean()` function, importable from `library/src/actions/toBoolean/toBoolean.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `toBoolean()` with **no parameters** (no custom message support, since this action never fails).
   - Action object properties: `kind: 'transformation'`, `type: 'to_boolean'`, `reference` pointing to the `toBoolean` function, `async: false`.
   - Behavior: always succeeds. Converts falsy values (`''`, `0`, `-0`, `0n`, `NaN`, `false`, `null`, `undefined`) to `false` and all truthy values to `true`. Never produces issues.

3. **`toDate` action** — a transformation action that converts input values to `Date` using `new Date()`, importable from `library/src/actions/toDate/toDate.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `toDate()` with an optional `message` parameter for custom error messages.
   - Action object properties: `kind: 'transformation'`, `type: 'to_date'`, `reference` pointing to the `toDate` function, `message` storing the provided message (or `undefined`), `async: false`.
   - On success: converts valid inputs to `Date` objects (e.g., ISO date strings like `'2024-05-06'`, numeric timestamps).
   - On failure: produces issues in two cases — (a) when `new Date()` throws (e.g., for bigints, symbols), and (b) when the resulting `Date` is invalid (detected via `isNaN()` check, e.g., for strings like `'invalid'`, objects, functions). In path (b), the action first assigns `dataset.value = new Date(input)` and then detects the invalid date, so the dataset value and issue `input` both reference the resulting invalid `Date` object; the received value in the issue should be `'"Invalid Date"'`. In path (a), the original input value is preserved. Uses `_addIssue` with label `'date'`. The issue has `kind: 'transformation'`, `type: 'to_date'`, `expected: null`.

4. **`toNumber` action** — a transformation action that converts input values to `number` using JavaScript's `Number()` function, importable from `library/src/actions/toNumber/toNumber.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `toNumber()` with an optional `message` parameter for custom error messages.
   - Action object properties: `kind: 'transformation'`, `type: 'to_number'`, `reference` pointing to the `toNumber` function, `message` storing the provided message (or `undefined`), `async: false`.
   - On success: converts valid inputs to numbers (e.g., `'123'` → `123`, `true` → `1`, `false` → `0`, `123n` → `123`, `null` → `0`).
   - On failure: when `Number()` throws (e.g., for symbols) or when the result is `NaN` (e.g., for `undefined`, non-numeric strings like `'abc'`, objects, functions), the action uses `_addIssue` with label `'number'` to add a transformation issue and marks the dataset as untyped. When `Number()` returns `NaN`, the dataset value is updated to `NaN` (since the assignment `dataset.value = Number(input)` executes before the check). When `Number()` throws, the original input value is preserved. The issue has `kind: 'transformation'`, `type: 'to_number'`, `expected: null`.

5. **`toString` action** — a transformation action that converts input values to `string` using JavaScript's `String()` function, importable from `library/src/actions/toString/toString.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `toString()` with an optional `message` parameter for custom error messages.
   - Action object properties: `kind: 'transformation'`, `type: 'to_string'`, `reference` pointing to the `toString` function, `message` storing the provided message (or `undefined`), `async: false`.
   - On success: converts inputs to strings (e.g., `123` → `'123'`, `123n` → `'123'`, `true` → `'true'`, `null` → `'null'`, `undefined` → `'undefined'`, `Symbol('foo')` → `'Symbol(foo)'`).
   - On failure: only fails when `String()` throws (e.g., objects with a faulty `toString()` method that throws an error). Uses `_addIssue` with label `'string'`. The issue has `kind: 'transformation'`, `type: 'to_string'`, `expected: null`.

6. **Type interfaces** — each action must export corresponding TypeScript interfaces:
   - `ToBigintAction`, `ToBigintIssue`
   - `ToBooleanAction` (no issue type — never fails)
   - `ToDateAction`, `ToDateIssue`
   - `ToNumberAction`, `ToNumberIssue`
   - `ToStringAction`, `ToStringIssue`

---

## Target 2: Schema Examples and Metadata Extraction

As AI-powered applications become standard, providing machine-readable metadata about schemas is increasingly important. We plan to add an `examples` metadata action that attaches example values to any schema, and a `getExamples` method that extracts all examples from a schema tree using depth-first traversal. Together, these enable richer AI tool integration, automated documentation, and test fixture generation.

A typical usage: apply `examples(['alice@example.com', 'bob@example.com'])` to an email schema in a pipeline, then call `getExamples(schema)` to retrieve all attached examples. When multiple `examples()` actions appear in nested pipelines, `getExamples` concatenates them in depth-first order.

### Requirements

1. **`examples` action** — a metadata action that attaches example values to a schema, importable from `library/src/actions/examples/examples.ts` and exported via `library/src/actions/index.ts`.
   - Factory function: `examples(examples_)` where `examples_` is a readonly array of example values matching the schema's input type.
   - Action object properties: `kind: 'metadata'`, `type: 'examples'`, `reference` pointing to the `examples` function, `examples` storing the provided array.
   - This is a metadata action — it does not transform or validate values, never produces issues, and the output type equals the input type.
   - Export the `ExamplesAction` type interface.

2. **`getExamples` method** — a function that extracts all example values from a schema, importable from `library/src/methods/getExamples/getExamples.ts` and exported via `library/src/methods/index.ts`.
   - Signature: `getExamples(schema)` — takes a schema (with or without a pipe, including async schemas built with `pipeAsync`) and returns an array of all examples found.
   - **Traversal behavior**: performs depth-first traversal of the schema's pipe structure. Examples from nested pipe schemas are collected before examples from items at the outer level. All discovered examples are concatenated in depth-first traversal order.
   - Returns an empty array `[]` if the schema has no pipe or no examples in the pipe.
   - When multiple `examples()` actions appear (including in nested pipes), they are concatenated in depth-first order. For example, `pipe(pipe(string(), examples(['a'])), examples(['b']))` returns `['a', 'b']` — the nested examples come first.
   - Export the `InferExamples` type.

---

## Target 3: ISBN Validation

Library management systems, bookstores, and publishing applications need reliable ISBN validation. We plan to add an `isbn` validation action that validates both ISBN-10 and ISBN-13 formats, including checksum verification, with support for common separator characters (hyphens and spaces).

A typical usage: `pipe(string(), isbn())` validates that a string is a properly formatted ISBN with a correct checksum. The action accepts strings like `'978-0-306-40615-7'` (ISBN-13 with hyphens), `'0306406152'` (ISBN-10 without separators), and `'0 306 40615 2'` (ISBN-10 with spaces).

### Requirements

1. **`isbn` validation action** — importable from `library/src/actions/isbn/isbn.ts` and exported via `library/src/actions/isbn/index.ts`. Also add the export to `library/src/actions/index.ts`.
   - Factory function: `isbn()` with an optional `message` parameter for custom error messages.
   - Action object properties: `kind: 'validation'`, `type: 'isbn'`, `reference` pointing to the `isbn` function, `expects: null`, `requirement` (a function), `async: false`, `message` storing the provided message (or `undefined`).
   - Export the `IsbnAction` and `IsbnIssue` type interfaces. `IsbnIssue` has `kind: 'validation'`, `type: 'isbn'`, `expected: null`.

2. **Separator handling** — the action must strip hyphens (`-`) and spaces (` `) from the input before format detection and checksum validation. Mixed separators (e.g., `'978-0 306 40615-7'`) are allowed.

3. **ISBN-10 validation**:
   - After stripping separators, detect ISBN-10 format: exactly 9 digits followed by a digit or uppercase `X` (as check digit).
   - Lowercase `x` is NOT accepted.
   - `X` is only valid as the last (10th) character.
   - Checksum: weighted sum where each digit is multiplied by a weight decreasing from 10 to 1 (the `X` check digit has value 10). The sum must be divisible by 11.
   - Implement the ISBN-10 check logic in a private utility `_isIsbn10` in `library/src/actions/isbn/utils/`.

4. **ISBN-13 validation**:
   - After stripping separators, detect ISBN-13 format: exactly 13 digits.
   - `X` is not allowed anywhere in ISBN-13.
   - The first three digits must be `978` or `979` (valid ISBN-13 prefixes).
   - Checksum: alternating weights of 1 and 3 (positions 0,2,4,... get weight 1; positions 1,3,5,... get weight 3). The weighted sum must be divisible by 10.
   - Implement the ISBN-13 check logic in a private utility `_isIsbn13` in `library/src/actions/isbn/utils/`.

5. **Invalid inputs** — the action should produce a validation issue for: empty strings, whitespace-only strings, strings with non-digit characters (after separator stripping), strings that are too short or too long for either format, strings with correct format but invalid checksums, and ISBN-13 strings with invalid prefixes (not 978 or 979).

---

## Completion Criteria

- All new actions and methods are importable from their documented paths
- Each action is exported from `library/src/actions/index.ts`; `getExamples` is exported from `library/src/methods/index.ts`
- All transformation actions follow the existing library pattern: action factory returning an action object with `kind`, `type`, `reference`, `async`, `message`, and `'~run'` method
- Existing APIs remain unchanged (backward compatibility)
- Type interfaces are exported alongside their action implementations
