# High-Performance JSON Serialization Library Architecture Upgrade

## Overview

This library is a header-only C++ framework for ultra-fast JSON (and binary) serialization and deserialization. It uses compile-time reflection and template metaprogramming to generate optimal parsing and writing code with zero runtime overhead. Development is focused on reducing compile times, improving runtime performance through better hash algorithms, and cleaning up the metadata model.

---

## Goals

Our primary goal is to overhaul the core reflection and metadata architecture. The current system uses raw tuple indexing mixed with inline schema annotations and comment metadata — this creates unnecessary template instantiations, bloats compile times, and couples schema logic with serialization logic. We plan to introduce a unified `refl_info` struct template that provides a clean, filtered view of an object's registered members, keys, and types at compile time. This new reflection layer will serve as the foundation for a new compile-time perfect hashing system that builds optimal jump tables for JSON key lookup.

Alongside this architectural change, we are tightening the key registration model. JSON keys containing escape characters (backslashes, quotes) must now be registered in their JSON-escaped form, allowing the parser to compare against raw JSON bytes without an unescaping step — a direct performance win. Similarly, escaped unicode key matching (`\u...` sequences) will become opt-in rather than automatic, since most real-world JSON uses unescaped UTF-8 keys and the conversion step is wasted work.

The following capabilities are planned for this release:

- **Target 1: Unified Reflection Architecture** — Replace the scattered tuple-based metadata access with a single `refl_info` struct that filters, indexes, and exposes object metadata through a clean compile-time API
- **Target 2: Escaped Key Registration** — Require JSON-escaped forms for keys containing backslashes or quotes, enabling direct byte-level comparison during parsing
- **Target 3: Escaped Unicode Key Conversion Option** — Make escaped-to-unescaped unicode key matching opt-in via a new serialization option

---

## Target 1: Unified Reflection Architecture

The current metadata access pattern scatters key extraction, value access, type resolution, and serialization analysis across multiple helper functions and meta-templates in `core/common.hpp`. This causes excessive template instantiation depth and makes it hard to reason about what the library "knows" about a type at compile time.

This target introduces `refl_info<T>` — a single struct template that provides a complete, filtered view of a type's registered metadata. Instead of manually indexing into raw metadata tuples (which may contain non-member elements like string keys), `refl_info` automatically filters to just the value elements, extracts keys, and exposes typed access. This consolidation enables the downstream hash map and serialization code to work with a uniform interface.

A typical usage after this target: given a struct `MyType` registered with `glz::meta<MyType>`, one can query `glz::refl<MyType>.N` for the member count, `glz::refl<MyType>.keys` for key names, and `glz::refl_t<MyType, I>` for the type of the I-th member — all at compile time.

### Requirements

1. **`refl_info<T>` struct template** — define in a new header `glaze/core/refl.hpp` (included by `glaze/core/common.hpp` or the main header chain). Provide the following specializations:

   - For types satisfying `glaze_object_t<T>` or `glaze_flags_t<T>` or `glaze_enum_t<T>` with non-empty metadata tuples:
     - `value_indices`: a `constexpr` array of indices into the raw `meta_v<T>` tuple, selecting only elements that are NOT convertible to `std::string_view` (i.e., filtering out key strings, keeping member pointers / lambdas)
     - `values`: a `constexpr` tuple containing only the filtered value elements
     - `N`: a `static constexpr` size equal to the number of filtered value elements
     - `keys`: a `static constexpr std::array<std::string_view, N>` containing the key name for each member, extracted from the metadata tuple element immediately preceding each value element
     - `elem<I>`: a type alias for `decltype(get<I>(values))` — the raw metadata element type at position I
     - `type<I>`: a type alias resolving to the actual member type of `T` at position I (through the `member_t` utility)

   - For types with empty metadata tuples (N=0): `N = 0`, `values` is an empty tuple, `keys` is `std::array<sv, 0>{}`, `type<I>` aliases to `std::nullptr_t`

   - For types satisfying `glaze_array_t<T>`: expose `values = meta_v<V>`, `N` = tuple size, and `elem<I>` / `type<I>` aliases but no `keys` (arrays have no string keys)

   - For types satisfying `reflectable<T>` (aggregate-based reflection): expose `keys = member_names<V>`, `N = keys.size()`, and `elem<I>` / `type<I>` based on the aggregate decomposition tuple

   - For types satisfying `readable_map_t<T>`: `N = 0` (maps have dynamic keys, not compile-time metadata)

2. **`refl<T>` variable template** — `template <class T> constexpr auto refl = refl_info<T>{};` as convenience access

3. **`elem_t<T, I>` and `refl_t<T, I>` aliases** — shorthand for `refl_info<T>::template elem<I>` and `refl_info<T>::template type<I>` respectively

4. **`object_info<Opts, T>` struct template** — a compile-time analysis of serialization behavior for object type `T` under options `Opts`:
   - `first_will_be_written`: `static constexpr bool` — true if the first member will always be written (not a null-type with skip_null_members, not a hidden/skip/includer type)
   - `maybe_skipped`: `static constexpr bool` — true if any member might be skipped during serialization (e.g., optional types with `skip_null_members`)
   - Specialize for `refl<T>.N == 0` case: both are `false`

5. **Compile-time hash infrastructure** — within `glz::detail`, provide a compile-time perfect hash mechanism for object keys:
   - `hash_type`: an enum classifying the hashing strategy used (e.g., unique single-character index, front-bytes hash, etc.)
   - `hash_info<T>`: a `constexpr` variable template that computes the optimal hash analysis for type T's keys, exposing at minimum a `.type` member of `hash_type` indicating the strategy selected
   - The hash infrastructure must select a valid (non-default) strategy for types with distinct registered keys

6. **Remove superseded metadata utilities from `common.hpp`** — with `refl_info` providing a unified reflection API, the older tuple-based metadata access helpers in `common.hpp` are no longer needed. Remove all meta-templates, type generators, and runtime dispatch helpers whose purpose was to: (a) extract keys from raw metadata tuples, (b) create type variants or runtime dispatch tables from metadata, or (c) build compile-time maps from metadata tuples — these are all superseded by `refl_info`'s filtered views.

7. **Remove inline schema and comment metadata from `glz::object()` registration** — `refl_info` only processes non-key value elements in metadata tuples, making inline schema annotations and machine-generated comments in `glz::object()` tuples unsupported. Remove these features and any associated types and headers. JSON Schema generation should use the reflection API (`refl<T>.keys`, `refl_t<T, I>`) instead of raw tuple indexing.

8. **Remove experimental polymorphism utilities** — `glz::poly` and `glz::any` are experimental types that are no longer maintained as part of the core library. Remove them and their supporting headers.

---

## Target 2: Escaped Key Registration

When registering JSON keys that contain characters requiring JSON escaping (backslashes `\` and double-quotes `"`), the current library expects the unescaped form in the `glz::object()` registration. The parser then unescapes JSON keys before comparison, which adds overhead for every key lookup.

This target changes the convention: keys must be registered in their JSON-escaped form. The parser can then compare the registered key directly against the raw JSON byte stream, skipping the unescaping step entirely. For example, a key that appears in JSON as `escaped\"key` (a key containing a literal double-quote) should be registered as `R"(escaped\"key)"` rather than the previous `R"(escaped"key)"`.

### Requirements

1. **Escaped key registration convention** — in `glz::object()` metadata definitions, keys containing `\` or `"` must be provided in their JSON-escaped form:
   - A key that appears in JSON as `"escaped\"key"` (containing a literal `"`) is registered as `R"(escaped\"key)"`
   - A key that appears in JSON as `"escaped\"\"key2"` (containing two literal `"`) is registered as `R"(escaped\"\"key2)"`
   - Keys without special characters are unaffected

2. **Write behavior** — `glz::write_json` must output the registered key directly as-is within JSON string delimiters. For a key registered as `R"(escaped\"key)"`, the JSON output must contain `"escaped\"key"` (not double-escaped)

3. **Read behavior** — `glz::read_json` must match the registered escaped key against the raw JSON byte stream. Reading `{"escaped\"key": 5}` with a key registered as `R"(escaped\"key)"` must succeed and populate the correct member

4. **Roundtrip** — write followed by read must preserve all values for structs with escaped keys

5. **Backward compatibility** — existing JSON escape handling for string values (control characters `\b`, `\f`, `\n`, `\r`, `\t`, unicode `\uXXXX` sequences including surrogate pairs) and character type read/write must continue to work correctly. The escaped key registration changes only affect key comparison, not value serialization or deserialization.

---

## Target 3: Escaped Unicode Key Conversion Option

By default, the library now treats escaped unicode sequences (`\uXXXX`) in JSON keys as opaque — they are not automatically converted to UTF-8 for matching against registered keys. This is a performance optimization for the common case where keys use unescaped UTF-8 directly.

For applications that need escaped unicode keys to match their unescaped equivalents (e.g., `"\u11FF"` matching `"ᇿ"`), a new serialization option enables this conversion.

### Requirements

1. **New option `escaped_unicode_key_conversion`** — add a boolean member `escaped_unicode_key_conversion` to `glz::opts` (the serialization options struct), defaulting to `false`

2. **Default behavior (option = false)** — when reading JSON with escaped unicode keys (`\uXXXX`) where the registered key uses unescaped UTF-8, the match should fail. For example, reading `{"\u11FF": "value"}` against a key registered as `"ᇿ"` should produce an error (or skip the key if `error_on_unknown_keys` is false)

3. **Enabled behavior (option = true)** — when `escaped_unicode_key_conversion` is set to `true` via `glz::read<glz::opts{.escaped_unicode_key_conversion = true}>()`, escaped unicode keys are converted to UTF-8 before matching. Reading `{"\u11FF": "\u11FF"}` against a key registered as `"ᇿ"` should succeed, and the value should be the UTF-8 string `"ᇿ"`

4. **Unescaped keys unaffected** — reading `{"ᇿ": "ᇿ"}` (with unescaped UTF-8 keys) should always succeed regardless of the option setting

5. **Backward compatibility** — existing unicode handling in string values (BMP characters via `\uXXXX`, supplementary plane characters via surrogate pairs `\uD800\uDC00`–`\uDBFF\uDFFF`, mixed escaped and literal UTF-8, and roundtrip preservation) must continue to work correctly. The `escaped_unicode_key_conversion` option only affects key matching, not value deserialization.

---

## Completion Criteria

- `glz::refl<T>` provides correct compile-time reflection for all supported type categories
- `glz::object_info<Opts, T>` correctly analyzes serialization behavior at compile time
- Hash infrastructure (`hash_type`, `hash_info`) provides valid compile-time hash analysis for registered types
- Escaped keys registered in JSON-escaped form produce correct write and read behavior
- `escaped_unicode_key_conversion` option controls unicode key matching as specified
- Superseded metadata utilities, inline schema/comment support, and experimental polymorphism types are removed
- Existing serialization/deserialization for standard types (primitives, containers, variants, enums) remains fully functional
