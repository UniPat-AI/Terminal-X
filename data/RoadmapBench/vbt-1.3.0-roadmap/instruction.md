# Schema Validation Pipeline Toolkit Development Roadmap

## Overview

This library is a modular, type-safe schema validation and parsing toolkit for TypeScript. Its core design pattern is the composable `pipe()` call: every validator, transformer, and schema can be chained together to progressively narrow and transform data. The library is evolving to provide richer pipeline primitives, schema-level performance tooling, and broader coverage of real-world string formats.

---

## Goals

Our plan for this release centres on making pipelines smarter and faster. We are introducing two new transformation actions — `guard` for type predicate narrowing and `parseBoolean` for converting boolish input to a real boolean — so that data can be progressively narrowed and coerced entirely within a single `pipe()` call, without splitting logic into external helpers.

The headline feature is `cache` and `cacheAsync`: new schema wrapper methods that memoize a schema's output for repeated identical inputs. This is especially valuable in hot paths and async workflows where the same value is validated repeatedly. `cacheAsync` goes further by deduplicating matching concurrent calls, avoiding redundant network requests. The cache is backed by an internal LRU data structure with configurable size and age limits, and exposes a `clear()` method for manual invalidation.

In parallel, we plan to add three new string validation actions — `domain`, `jwsCompact`, and `isrc` — expanding coverage for common real-world formats (host names, authentication tokens, recording codes). Additionally, two targeted compatibility fixes to existing validators (`creditCard` and `isoTimestamp`) will widen their acceptance of valid real-world data. The existing validation actions (e.g. `url`, `email`, `uuid`) in `library/src/actions/` follow the same structural pattern and serve as good references.

The following capabilities are planned for this release:

- **Target 1: `guard` action** — Narrow a value's type using an arbitrary type predicate within a pipeline.
- **Target 2: `parseBoolean` action** — Convert boolish strings, numbers, and booleans to a real boolean.
- **Target 3: `cache` and `cacheAsync` methods** — Cache schema output by input to avoid repeated validation work.
- **Target 4: New string validators** — Three new validation actions for domain names, JWS compact tokens, and ISRC codes.
- **Target 5: Compatibility fixes** — Widen `creditCard` and `isoTimestamp` acceptance for valid real-world formats.

---

## Target 1: `guard` Transformation Action

Users often need to narrow a broad input type to a more specific subtype inside a `pipe()`. Today the only way to do this is with an external helper function that runs outside the schema. We plan to introduce `guard`, a transformation action that wraps an existing type predicate function so it can be used inline in a pipeline. If the predicate returns `false`, the dataset is marked as invalid and an issue is added.

A typical use case: given a string schema, narrow it to only accept pixel values like `"320px"`:

```typescript
const SizeSchema = v.pipe(
  v.string(),
  v.guard((input): input is PixelString => /^\d+px$/u.test(input))
);
// v.parse(SizeSchema, '320px') → '320px'
// v.parse(SizeSchema, 'hello') → throws
```

### Requirements

1. **`guard` function**, exported through `library/src/actions/index.ts`:
   - Signature: `guard(requirement, message?)` where `requirement` is a type predicate function `(input: TInput) => input is TOutput` and `message` is an optional string or function error message.
   - Returns an action object with:
     - `kind: 'transformation'`
     - `type: 'guard'`
     - `reference`: the `guard` function itself
     - `async: false`
     - `requirement`: the predicate function passed in
     - `message`: the provided message (or `undefined`)
   - The internal `~run` method: if the dataset is typed and the predicate returns `false` for the current value, adds an issue to the dataset and sets `typed = false`. If the predicate returns `true`, the dataset passes through unchanged.

2. **Exported types**: `GuardFunction<TInput>`, `InferGuardOutput<TGuard>`, `GuardIssue<TInput, TGuard>`, `GuardAction<TInput, TGuard, TMessage>`.

---

## Target 2: `parseBoolean` Transformation Action

Environment variables, query strings, and form fields frequently carry boolean intent as strings like `"true"`, `"1"`, `"yes"`, or `"on"`. `parseBoolean` is a transformation action that recognises these boolish values and converts them to a real `boolean`. If the input does not match any truthy or falsy value, the action adds an issue and sets `typed = false`.

A typical use case:

```typescript
const EnvSchema = v.object({
  PROD: v.pipe(v.string(), v.parseBoolean()),
  LOG_MODE: v.pipe(v.string(), v.parseBoolean({ truthy: ['verbose'], falsy: ['silent'] })),
});
```

### Requirements

1. **`parseBoolean` function**, exported through `library/src/actions/index.ts`:
   - Signature: `parseBoolean(config?, message?)` where:
     - `config` is an optional `ParseBooleanConfig` object with optional `truthy` and `falsy` arrays of accepted values.
     - `message` is an optional string or function error message.
   - Default truthy values (when `config` is `undefined` or `config.truthy` is unset): `true`, `1`, `"true"`, `"1"`, `"yes"`, `"y"`, `"on"`, `"enabled"`.
   - Default falsy values (when `config` is `undefined` or `config.falsy` is unset): `false`, `0`, `"false"`, `"0"`, `"no"`, `"n"`, `"off"`, `"disabled"`.
   - String matching is **case-insensitive**: `"TRUE"`, `"True"`, `"true"` all match. When custom values are provided, case-insensitive comparison is also applied to strings in the custom arrays.
   - When a custom `config` provides only `truthy`, the default falsy set is used (and vice versa).
   - Returns an action object with:
     - `kind: 'transformation'`
     - `type: 'parse_boolean'`
     - `reference`: the `parseBoolean` function itself
     - `async: false`
     - `expects`: a string `'(v1 | v2 | ...)'` listing all accepted truthy and falsy values. String values are quoted (`"true"`), non-string values are unquoted (`true`, `1`). Uses the raw config values (before lowercasing) for display.
     - `config`: the provided config (or `undefined`)
     - `message`: the provided message (or `undefined`)
   - The `~run` method: if the input matches a truthy value, sets `dataset.value = true`; if it matches a falsy value, sets `dataset.value = false`; otherwise adds an issue and sets `typed = false`. String matching is case-insensitive as described above.

2. **Exported types**: `ParseBooleanConfig`, `ParseBooleanIssue<TInput>`, `ParseBooleanAction<TInput, TConfig, TMessage>`.

---

## Target 3: `cache` and `cacheAsync` Methods

Validating the same input repeatedly wastes work, especially in hot paths or async flows involving network requests. We plan to introduce `cache` and `cacheAsync` as schema wrapper functions that memoize a schema's output for a given input and configuration combination.

A typical use case:

```typescript
const CachedString = v.cache(v.string());
// Second parse with the same input returns a cached result without re-running the schema
v.parse(CachedString, 'foo'); // runs schema
v.parse(CachedString, 'foo'); // returns cached copy
```

### Requirements

1. **`cache(schema, cacheConfig?)` function**, exported through `library/src/methods/index.ts`:
   - Wraps any synchronous `BaseSchema`. Returns a `SchemaWithCache` object that has all properties of the wrapped schema plus:
     - `cacheConfig`: the provided `CacheConfig` (or `undefined`)
     - `cache`: a `Cache` object with `key()`, `get()`, `set()`, and `clear()` methods
   - The overridden `~run` method:
     - Generates a cache key from the input value and the run config.
     - On cache hit, returns a copy of the cached dataset. The cached original is never returned directly, so downstream pipeline items cannot mutate the cache.
     - On cache miss, invokes the wrapped schema's `~run`, stores the result, and returns a copy.
   - Different config values (e.g. different `lang` or `abortEarly`) produce different cache entries.
   - Calling `cache.clear()` invalidates all entries so the next `~run` re-invokes the schema.

2. **`cacheAsync(schema, cacheConfig?)` function**, exported through `library/src/methods/index.ts`:
   - Same semantics as `cache` but wraps both sync and async schemas. Returns a `SchemaWithCacheAsync` with `async: true`.
   - Additionally **deduplicates concurrent calls**: if `~run` is called with the same cache key while a previous call is still in-flight, the second call awaits the first's promise rather than triggering a separate schema run.
   - If the underlying schema rejects, the error propagates to all concurrent callers that share the same in-flight promise. A subsequent call (after the rejection resolves) retries the schema normally — rejected results are not cached.

3. **`CacheConfig` interface**, exported from the cache module:
   - `maxSize?: number` — maximum number of entries; default `1000`. When exceeded, the least-recently-used entry is evicted.
   - `maxAge?: number` — maximum age of an entry in milliseconds; default `Infinity`. Expired entries are evicted on next `get()`.

4. **`Cache<TValue>` interface** — the public surface of the cache instance:
   - `key(input, config?)` — generates a string key
   - `get(key)` — returns cached value or `undefined`
   - `set(key, value)` — stores a value
   - `clear()` — removes all entries

5. **Exported types**: `SchemaWithCache<TSchema, TCacheConfig>`, `SchemaWithCacheAsync<TSchema, TCacheConfig>`, `CacheConfig`, `Cache<TValue>`.

---

## Target 4: New String Validators

We plan to add three new validation actions that expand the library's coverage of common real-world string formats. They all follow the same pattern as existing validators like `url`, `email`, and `uuid`: a regex constant exported from `library/src/regex.ts`, an action factory function, and corresponding types.

### 4a. `domain` — Domain Name Validation

When collecting host names from configuration forms, a URL validator is too permissive — it also accepts protocols, paths, and query strings. The `domain` action validates bare ASCII domain names only.

Validation rules:
- Must have at least two labels separated by dots (e.g. `example.com`)
- Each label: 1–63 alphanumeric or hyphen characters, must not start or end with a hyphen
- TLD: 2–63 characters, alphabetic only (no digits)
- Total length must not exceed 253 characters
- Case-insensitive (`EXAMPLE.COM` is valid)
- Internationalized domain names (IDNs) and Punycode-encoded labels (`xn--...`) are explicitly **rejected**
- IP addresses, single labels (e.g. `localhost`), trailing dots, and strings containing protocols/paths are all invalid

**Requirements:**

1. **`domain(message?)` function**, exported through `library/src/actions/index.ts`:
   - Returns a validation action object with `kind: 'validation'`, `type: 'domain'`, `reference: domain`, `expects: null`, `async: false`, and `requirement: DOMAIN_REGEX`.
2. **`DOMAIN_REGEX`** constant exported from `library/src/regex.ts`.
3. **Exported types**: `DomainIssue<TInput>`, `DomainAction<TInput, TMessage>`.

### 4b. `jwsCompact` — JWS Compact Serialization Validation

Authentication pipelines often need to verify that a token has the structure of a JWS Compact Serialization before forwarding it — a lightweight structural check to catch format errors before decoding.

Format: three segments separated by dots (`header.payload.signature`). Each segment uses unpadded Base64URL characters (`A-Z`, `a-z`, `0-9`, `-`, `_`). The header segment must be non-empty (≥2 characters). The payload and signature segments may be empty (empty string). Non-empty segments must be valid Base64URL: length is either 2–3 characters, or a multiple of 4 optionally followed by a 2–3 character remainder. No padding (`=`) is allowed.

**Requirements:**

1. **`jwsCompact(message?)` function**, exported through `library/src/actions/index.ts`:
   - Returns a validation action with `kind: 'validation'`, `type: 'jws_compact'`, `reference: jwsCompact`, `expects: null`, `async: false`, and `requirement: JWS_COMPACT_REGEX`.
2. **`JWS_COMPACT_REGEX`** constant exported from `library/src/regex.ts`.
3. **Exported types**: `JwsCompactIssue<TInput>`, `JwsCompactAction<TInput, TMessage>`.

### 4c. `isrc` — International Standard Recording Code Validation

Music applications and recording registries deal with ISRC identifiers. The `isrc` action validates both the compact form and the hyphenated form.

Format: `{CC}{XXX}{YY}{NNNNN}` where:
- `CC` = 2 uppercase ASCII letters (country code)
- `XXX` = 3 characters: uppercase letters or digits (registrant code)
- `YY` = 2 digits (year of reference)
- `NNNNN` = 5 digits (designation code)

Compact form: `USRC17607839` (12 characters, no separators)
Hyphenated form: `US-RC1-76-07839` (hyphens between each segment)

Mixed separators (some hyphens present, some absent) are **not** accepted. Double hyphens, spaces, slashes, underscores, and en-dashes are invalid separators. Leading/trailing whitespace is invalid.

**Requirements:**

1. **`isrc(message?)` function**, exported through `library/src/actions/index.ts`:
   - Returns a validation action with `kind: 'validation'`, `type: 'isrc'`, `reference: isrc`, `expects: null`, `async: false`, and `requirement: ISRC_REGEX`.
2. **`ISRC_REGEX`** constant exported from `library/src/regex.ts`.
3. **Exported types**: `IsrcIssue<TInput>`, `IsrcAction<TInput, TMessage>`.

---

## Target 5: Compatibility Fixes

Two existing validators have compatibility issues with valid real-world data.

**`creditCard`**: The existing implementation rejects 13-digit card numbers, but some legacy Visa cards use exactly 13 digits and are still valid. The minimum number of digits for an unformatted (plain digit sequence) card number should be lowered from 14 to **13**. The valid unformatted digit count range becomes `13–19`. Formatted variants (with space or hyphen dividers) should also accept the shorter numbers naturally.

**`isoTimestamp`**: PostgreSQL's `timestamptz` output can include a space before the UTC offset, e.g. `2025-05-13 14:15:41.123904 +00:00`. The existing regex rejects this format. An **optional single space** should be permitted between the date-time body and the UTC offset sign (`+` or `-`). Two or more consecutive spaces before the offset must still be rejected.

### Requirements

1. **`creditCard` fix**: Update the credit card validation in `library/src/actions/creditCard/creditCard.ts` so that a plain digit sequence as short as 13 digits is accepted (previously the minimum was 14 digits).

2. **`isoTimestamp` fix**: Update the ISO timestamp regex (in `library/src/regex.ts` or inline in `library/src/actions/isoTimestamp/isoTimestamp.ts`) so that one optional space is permitted immediately before a UTC offset sign. The pattern ` +00:00` (single space before `+`) should pass, while `  +00:00` (double space) should fail.

---

## Completion Criteria

- All new actions (`guard`, `parseBoolean`, `domain`, `jwsCompact`, `isrc`) are exported through `library/src/actions/index.ts`
- `cache` and `cacheAsync` are exported through `library/src/methods/index.ts`
- `DOMAIN_REGEX`, `JWS_COMPACT_REGEX`, and `ISRC_REGEX` are exported from `library/src/regex.ts`
- All existing APIs remain unchanged (backward compatibility)
- The `creditCard` action accepts 13-digit card numbers
- The `isoTimestamp` action accepts a single optional space before the UTC offset
