# High-Performance Serialization Library Development Roadmap

## Overview

This library is a high-performance, header-only C++ serialization framework supporting JSON, BEVE, TOML, CSV, and other formats. It leverages C++23 features and compile-time reflection to achieve zero-overhead abstraction for struct-to-format mapping. Its development is focused on expanding format coverage, reducing binary footprint for embedded targets, and improving robustness of compile-time hashing utilities.

---

## Goals

Our primary goal for this release is to bring **full TOML support for dynamically-typed values** — `std::variant`, generic containers (`generic`, `generic_i64`, `generic_u64`), and standard map types (`std::map`, `std::unordered_map`). TOML reading currently handles only statically-typed structs; we plan to add type-detection logic that infers the correct variant alternative from TOML syntax at parse time, enabling round-trip serialization of heterogeneous data through TOML. This is the centerpiece of the release and touches both the read and write paths.

In parallel, we plan to address a **compile-time hashing failure for sparse enums** whose integer values share large common power-of-2 factors. The current modular perfect hash strategy fails to find collision-free seeds for such enums, producing a `static_assert` at compile time. We will add a shifted-modular hash strategy as a fallback.

Additionally, two **binary-size reduction** improvements are planned: (1) moving `std::error_code` integration out of the core header into an optional include — eliminating ~34KB of overhead from the global `error_category` vtable for users who don't need it; and (2) introducing a compact floating-point parsing and serialization module that avoids the large dragonbox/fast_float lookup tables, saving ~21–25KB when size-optimized builds are selected.

The following capabilities are planned for this release:

- **Target 1: TOML Variant and Generic Type Support** — Enable reading and writing `std::variant`, generic types, and map types in TOML format with automatic type detection
- **Target 2: Sparse Enum Perfect Hash Fix** — Add a shifted-modular hash strategy to handle enums with large values that share common power-of-2 factors
- **Target 3: Optional std::error_code Header** — Move `std::error_code` integration to a separate optional header for binary size reduction
- **Target 4: Size-Optimized Float Parsing Module** — Introduce a compact float parsing/serialization module for size-constrained environments

---

## Target 1: TOML Variant and Generic Type Support

The TOML format currently supports serialization of statically-typed structs and basic scalar types, but has no support for dynamically-typed values like `std::variant` or the library's generic container types. Users working with heterogeneous TOML documents — where values may be strings, integers, floats, booleans, arrays, or nested tables — cannot read them into a single flexible container. We plan to add full TOML read and write support for variants and generic types, with automatic type detection from TOML syntax.

A typical usage would look like: read a TOML document `name = "test"\ncount = 42\nenabled = true` into a `glz::generic_i64` value, then access `obj.at("name").get<std::string>()` to retrieve `"test"`, `obj.at("count").get<int64_t>()` to get `42`, etc. Similarly, writing a `std::variant<int, double, std::string, bool>` holding `3.14` to TOML should produce the string `"3.14"` (unquoted, as a TOML float).

### Requirements

1. **Variant TOML write support**: Add a `to<TOML, T>` specialization for `is_variant` types. When writing, visit the active alternative and delegate to the appropriate `to<TOML, V>` specialization for that alternative's type.
   - Also add a `to<TOML, std::nullptr_t>` specialization that writes `""` (empty quoted string) as a placeholder, since TOML has no native null type. This is needed when serializing variants like `glz::generic_json` that may contain null alternatives.

2. **Variant TOML read support**: Add a `from<TOML, T>` specialization for `is_variant` types that performs **automatic type detection** based on the first character(s) of the TOML value:
   - `"` or `'` → string alternative
   - `[` → array alternative
   - `{` → object/map alternative (inline table)
   - `true` or `false` (exact keywords, not identifiers starting with `t`/`f`) → bool alternative
   - Digits, `+`, `-`, or `inf`/`nan` keywords → numeric alternative; if the number contains `.`, `e`, or `E` it is a float, otherwise integer. For integers, negative values (`-`) should prefer `signed_int` alternative, positive values should prefer `unsigned_int` alternative when both are available in the variant.
   - Identifiers (`a-z`, `A-Z`, `_`) at document root → parse as a TOML document with key-value pairs into a map alternative (if one exists in the variant)
   - TOML number formats including hex (`0x`), octal (`0o`), and binary (`0b`) prefixed numbers must always be detected as integers (not floats), regardless of other characters.
   - The variant alternative selection uses the **first matching type** in the variant's type list for each category (string, array, object, bool, signed int, unsigned int, float).

3. **Map TOML read support**: Add a `from<TOML, T>` specialization for `readable_map_t` types (matching `std::map`, `std::unordered_map`, etc., but not `glaze_object_t` or `reflectable` types). This must handle:
   - **Inline tables**: `{ key = value, ... }` syntax
   - **Document-level key-value pairs**: `key = value` on separate lines
   - **Table sections**: `[section_name]` headers that set the current section path
   - **Dotted keys**: `a.b.c = value` creating nested map structures
   - Nested map resolution must work with variant-valued maps (e.g., `std::map<std::string, glz::generic_i64>`) — when navigating into a nested key, the variant must be emplaced with its map alternative.
   - When parsing at nested map levels, encountering a `[` at the beginning of a line (table header) should cause the map reader to return control to the root-level parser, so that table sections are handled by the top-level document parser.

4. **Generic type support**: The variant and map readers together enable full TOML support for:
   - `glz::generic` (f64 mode: all numbers stored as `double`)
   - `glz::generic_i64` (integers stored as `int64_t`, floats as `double`)
   - `glz::generic_u64` (positive integers stored as `uint64_t`, negative as `int64_t`, floats as `double`)
   - Direct `std::map<std::string, T>` and `std::unordered_map<std::string, T>` reading/writing where `T` can be a scalar type, a generic type, or any variant type.

---

## Target 2: Sparse Enum Perfect Hash Fix

The library uses compile-time perfect hashing to map enum integer values to indices for fast lookup during deserialization. The current implementation tries several strategies (sequential, power-of-two, small-range, modular) and triggers a `static_assert` failure when none finds a collision-free mapping. Enums whose values share large common power-of-2 factors — for example `{0, 400000000}` where both values are divisible by 2^10 — cause the modular strategy to produce collisions for all candidate seeds, resulting in a compilation error.

After this fix, defining an enum like `enum class SparseEnum : int { Zero = 0, FourHundredMillion = 400000000 };` with `glz::meta` registration should compile and serialize/deserialize correctly via JSON.

### Requirements

1. **New hash type `modular_shifted`**: Add a new entry `modular_shifted` to the `int_hash_type` enum (in the reflect header), after `modular`.

2. **Hash infrastructure extension**: The compile-time hash infrastructure must be extended to store the shift amount needed by the `modular_shifted` strategy. This shift value is derived from the common trailing zero bits shared by all enum values and must be persisted as part of the hash metadata so it can be applied during both hash construction and runtime lookup.

3. **Shifted-modular hash strategy**: When the standard modular hash fails to find a collision-free seed, a `modular_shifted` fallback strategy must be attempted. This strategy exploits the observation that sparse enum values often share common trailing zero bits — factoring these out can reveal a collision-free mapping where direct modular hashing cannot. If the shifted strategy also fails, a `static_assert` should be triggered. This fallback must apply to **both** the enum hash computation and the variant int-ID hash computation paths.

4. **Lookup function update**: The runtime lookup path must recognize and correctly dispatch the `modular_shifted` hash type, reversing the shift transformation applied during hash construction. This must work for both the enum lookup and the variant int-ID lookup paths.

---

## Target 3: Optional std::error_code Header

The core error handling header currently includes `<system_error>` and defines `glaze_error_category`, `error_category`, and `make_error_code()` inline. This pulls in the `std::error_category` vtable and forces a DATA segment with page alignment overhead, adding ~34KB to binary size even when unused. We plan to move this integration to a separate optional header so that users who don't need `std::error_code` compatibility can avoid the overhead.

After this change, code that uses `make_error_code()` or relies on implicit conversion from the library's error code to `std::error_code` should `#include` the new optional header `glaze/core/std_error_code.hpp`.

### Requirements

1. **Create `glaze/core/std_error_code.hpp`**: This new header must contain:
   - `#include <system_error>`
   - `#include "glaze/core/error_category.hpp"`
   - The `glz::glaze_error_category` struct (inheriting `std::error_category`, with `name()` returning `"glaze"` and `message(int ev)` returning the enum key string)
   - The `glz::error_category` inline global variable
   - The `glz::make_error_code(error_code e)` inline function
   - The `std::is_error_code_enum<glz::error_code>` specialization set to `true_type`

2. **Remove from `error_category.hpp`**: The `#include <system_error>` and the above declarations (struct, global, function, `std` specialization) must be removed from the existing `error_category.hpp` file. The rest of `error_category.hpp` (the `error_code` enum definition and its `glz::meta` specialization) must remain.

3. **Feature test macro**: Add `#define glaze_v7_0_1_std_error_code_header` to the feature test header (`glaze/core/feature_test.hpp`) to allow users to detect that the `std_error_code` header is available as a separate optional include.

---

## Target 4: Size-Optimized Float Parsing Module

For embedded and size-constrained targets, the full dragonbox (serialization) and fast_float (parsing) implementations add significant binary weight from their large lookup tables. We plan to introduce a compact alternative in a new header `glaze/util/simple_float.hpp` that provides JSON-compliant float-to-string and string-to-float conversion using smaller algorithms.

After implementation, calling `simple_float::to_chars(buffer, 3.14)` should produce the same string representation as the full implementation, and `simple_float::from_chars(str_begin, str_end, value)` should correctly parse any JSON-compliant floating-point string back. The module must maintain **strict roundtrip fidelity** with the library's existing algorithms — the same values serialized and parsed back should be bit-identical.

### Requirements

1. **`simple_float::to_chars(char* buffer, T value) -> char*`**: A function template for `float` and `double` that writes the shortest decimal representation to `buffer` and returns a pointer past the last written character. Must handle special values (infinity → `null`, NaN → `null` for JSON compatibility). Must produce output that roundtrips correctly through `simple_float::from_chars`.

2. **`simple_float::from_chars<bool NullTerminated>(const char* first, const char* last, T& value) -> from_chars_result_t`**: A function template that parses a decimal floating-point string into `float` or `double`. Must handle:
   - Standard decimal notation (e.g., `3.14`, `-0.001`)
   - Scientific notation (e.g., `1.5e10`, `2E-3`)
   - Integer-like inputs (e.g., `42` parsed as float)
   - Returns a `from_chars_result_t` with `.ptr` pointing past the consumed characters and `.ec` set to `std::errc{}` on success.

3. **Integration with the size-optimized code path**: The JSON read path (in the float parsing section) should use `simple_float::from_chars` instead of `glz::from_chars` when `is_size_optimized(Opts)` is true. Similarly, the write path should use `simple_float::to_chars` instead of `glz::to_chars` (replacing any previous `std::to_chars` fallback) when size-optimized and the type is `float` or `double`.

---

## Completion Criteria

- All new template specializations (`from<TOML, ...>`, `to<TOML, ...>`) compile and produce correct output
- Variant type detection correctly distinguishes strings, booleans, integers, floats, arrays, and objects from TOML syntax
- Sparse enums with large common-factor values compile without error and serialize/deserialize correctly
- `std::error_code` integration available only through the new optional header
- Size-optimized float module roundtrips correctly for all standard JSON floating-point inputs
- Existing APIs remain unchanged (backward compatibility for non-breaking changes)
