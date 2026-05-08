# High-Performance JSON Serialization Library Development Roadmap

## Overview

This library is a header-only, high-performance C++23 JSON serialization framework designed for compile-time reflection, zero-overhead abstraction, and broad type support. Its development focuses on extending type coverage, improving correctness guarantees, and providing fine-grained customization points for serialization behavior.

---

## Goals

Our primary goal for this release is to expand the library's type system coverage and customization capabilities. We plan to introduce a new byte-level escape wrapper for binary data serialization, integrate the `requires_key` customization point into JSON field validation, and add an optimized UTF-8 validation utility. These core additions strengthen the library's ability to handle diverse data types with correctness guarantees.

In parallel, several targeted improvements are ready to land: JMESPath slicing support for tuple types, enum-to-name reflection that correctly handles non-monotonic enum values, a refactored options system that moves rarely-used flags out of the core `opts` struct into extensible tag-based options, and variant reading that supports move-only types through runtime emplacement. These are self-contained enhancements that improve correctness and flexibility across the type system.

The following capabilities are planned for this release:

- **Target 1: Byte Escape Wrapper** — A new wrapper type for serializing binary data (including null bytes) as fully-escaped JSON strings
- **Target 2: Field Requirement Customization** — Integrate the `requires_key` meta customization point into JSON field validation
- **Target 3: UTF-8 Validation Utility** — A standalone optimized function for validating UTF-8 byte sequences
- **Target 4: JMESPath Tuple Slicing** — Extend JMESPath array slicing to work with tuple types
- **Target 5: Non-Monotonic Enum Reflection** — Fix enum-to-name reflection to handle non-contiguous enum values
- **Target 6: Extensible Options Architecture** — Move `bools_as_numbers` from core opts to tag-based extensible options
- **Target 7: Move-Only Variant Support** — Enable variant reading for types containing non-copyable alternatives

---

## Target 1: Byte Escape Wrapper

When serializing char arrays or byte vectors to JSON, the default behavior treats them as null-terminated C strings — any null byte truncates the output. Applications working with binary protocols, embedded null bytes, or raw byte buffers need a way to serialize the complete byte content with proper JSON escape sequences (e.g., `\u0000` for null bytes, `\n` for newlines).

This target introduces a wrapper type that treats its underlying storage as a raw byte sequence, serializing every byte with full control-character escaping rather than stopping at the first null. A typical usage: wrap a `char[4]` containing `{0, 0, 1, 0}` and serialize it to produce `"\u0000\u0000\u0001\u0000"` — all four bytes preserved. Deserialization reverses the process, filling the target buffer and zero-padding any remaining space for fixed-size arrays.

### Requirements

1. **`escape_bytes_t<T>` wrapper struct** in `glaze/core/wrappers.hpp`:
   - Template parameter `T` is the underlying storage type (e.g., `char[N]`, `std::vector<char>`)
   - Has a `static constexpr bool glaze_wrapper = true` member
   - Has a `using value_type = T` alias
   - Has a `T& val` reference member
   - Provide a deduction guide: `escape_bytes_t(T&) -> escape_bytes_t<T>`

2. **`escape_bytes<MemPtr>` member pointer helper** in `glaze/core/wrappers.hpp`:
   - A `constexpr auto` variable template that takes a member pointer and produces an `escape_bytes_t` wrapper for that member
   - Usable in `glz::meta` specializations: `glz::object("field", glz::escape_bytes<&T::field>)`

3. **JSON write specialization** (`to<JSON, escape_bytes_t<T>>`) in `glaze/json/wrappers.hpp`:
   - Serializes the full extent of the underlying storage (not stopping at null bytes)
   - All bytes are written with control-character escaping enabled, using the standard JSON short escape forms where available (`\b`, `\t`, `\n`, `\f`, `\r`) and `\uXXXX` for all other control characters (e.g., `\u0000` for null, `\u0001` for SOH)
   - For C-style arrays, the full `std::extent_v<V>` bytes are serialized; for resizable containers, the full `data()`/`size()` content is serialized
4. **JSON read specialization** (`from<JSON, escape_bytes_t<T>>`) in `glaze/json/wrappers.hpp`:
   - Deserializes a JSON escaped string back into the underlying storage
   - For C-style arrays: fills the array from the decoded content, zero-pads remaining bytes if content is shorter; returns `exceeded_static_array_size` error if content is longer than the array extent
   - For resizable containers: resizes to match the decoded content length

---

## Target 2: Field Requirement Customization

When using `error_on_missing_keys` mode, the JSON reader requires all non-nullable fields to be present in the input. Some applications need finer control — making certain non-nullable fields optional or reserving internal fields that should not trigger errors when absent.

This target integrates the existing `meta_has_requires_key` concept into the field validation initialization in the reflection system. When a type's `glz::meta` specialization defines a static `requires_key(std::string_view key, bool is_nullable) -> bool` function, the field requirement logic should consult it instead of using the default nullable-based rule. A typical usage: define a struct with four fields, make two of them optional via `requires_key` returning `false`, and successfully parse JSON that omits those fields while still erroring on missing required ones.

### Requirements

1. **Integration in field initialization** (in `glaze/core/reflect.hpp`):
   - When `error_on_missing_keys` is enabled and the type satisfies `meta_has_requires_key<T>`, the field validation should consult `meta<T>::requires_key(key, is_nullable)` to determine whether each field is required
   - When `meta_has_requires_key<T>` is NOT satisfied, the existing field requirement logic applies unchanged

2. **Expected behavior**:
   - With `error_on_missing_keys` enabled and `requires_key` defined:
     - Fields where `requires_key` returns `false` can be absent without error (they keep their default value)
     - Fields where `requires_key` returns `true` must be present
   - Without `requires_key` defined: existing behavior unchanged (all non-nullable fields required)

---

## Target 3: UTF-8 Validation Utility

The library needs a standalone UTF-8 validation function for use in WebSocket frame validation, input sanitization, and general text processing. The function should be optimized for common ASCII-heavy data while maintaining full RFC 3629 conformance for multi-byte sequences.

This target adds a single validation function optimized for ASCII-heavy data with byte-by-byte validation for multi-byte sequences. A typical usage: pass a `const char*` and size, receive `true` if the entire buffer is valid UTF-8, `false` if any encoding violation is found.

### Requirements

1. **`validate_utf8` function** in `glaze/util/parse.hpp`:
   - Signature: `inline bool validate_utf8(const auto* str, const size_t size) noexcept`
   - Returns `true` if the entire byte sequence is valid UTF-8, `false` otherwise

2. **ASCII fast-path**:
   - For pure-ASCII input, the function should avoid unnecessary per-byte overhead (e.g., by processing multiple bytes at once when all have their high bit clear)

3. **Multi-byte validation** (per RFC 3629):
   - 1-byte (0x00–0x7F): valid ASCII
   - 2-byte (0xC2–0xDF, 10xxxxxx): reject overlong sequences (lead byte < 0xC2)
   - 3-byte (0xE0–0xEF, 10xxxxxx, 10xxxxxx): reject overlong (0xE0 + second < 0xA0), reject surrogates (0xED + second >= 0xA0)
   - 4-byte (0xF0–0xF4, 10xxxxxx, 10xxxxxx, 10xxxxxx): reject overlong (0xF0 + second < 0x90), reject > U+10FFFF (0xF4 + second >= 0x90, or lead > 0xF4)
   - Any other lead byte: invalid

---

## Target 4: JMESPath Tuple Slicing

JMESPath array slicing (`[start:end]`) currently works only on runtime-sized array-like containers. When the target type is a `std::tuple` or `glz::tuple`, the slicer should be able to extract elements into the corresponding tuple positions, enabling heterogeneous-type extraction from JSON arrays.

This target adds a new `handle_slice` overload for tuple types. A typical usage: given JSON `[1, "a", "b", {"c": 1}]` and a JMESPath expression `[0:2]`, deserialize into a `std::tuple<int, std::string>` yielding `(1, "a")`.

### Requirements

1. **New `handle_slice` overload** in `glaze/json/jmespath.hpp`:
   - Template constraint: `Opts.format == JSON && (tuple_t<std::decay_t<T>> || is_std_tuple<std::decay_t<T>>)`
   - The existing non-array overload must be further constrained to exclude tuple types (add `not(tuple_t<...> || is_std_tuple<...>)`)

2. **Slice parameter handling**:
   - `step` defaults to 1; only `step == 1` is supported — other values set `error_code::syntax_error`
   - Negative indices are not supported — if start or end is negative, set `error_code::syntax_error`
   - `start` defaults to 0; `end` defaults to `std::numeric_limits<int32_t>::max()`

3. **Element iteration**:
   - Tuple elements are filled sequentially from the JSON array, starting at index `start` up to (but not including) `end`
   - Each tuple position receives the JSON element at the corresponding array index
   - Tuple positions beyond the slice range are left unchanged (they retain their default-initialized values)
   - Both `std::tuple` and `glz::tuple` must be supported

---

## Target 5: Non-Monotonic Enum Reflection

The `get_enum_name(enum_value)` function currently uses direct array indexing with the enum's underlying value. This fails for enums with non-contiguous values (e.g., `{A=1, B=10, C=100}`) or large values (e.g., `{A=0xFF}`), because the array index may be out of bounds.

This target replaces array indexing with map-based lookup that handles arbitrary enum values safely. A typical usage: `get_enum_name(NonMonotonic::B)` returns `"B"` even when `B=10` and the enum array only has 3 entries.

### Requirements

1. **Change `get_enum_name` implementation** in `glaze/core/reflect.hpp`:
   - The lookup mechanism must handle arbitrary underlying enum values (non-contiguous, large values) without out-of-bounds access
   - For known enum values, return the corresponding name as a `std::string_view`
   - For unknown values (not registered in `glz::meta`), return an empty `std::string_view{}`

---

## Target 6: Extensible Options Architecture

The core `glz::opts` struct carries every serialization flag as a direct member. Rarely-used flags like `bools_as_numbers` inflate compilation error messages and increase the struct's footprint. A tag-based extensibility mechanism allows these flags to live outside the core struct while remaining accessible through the same template machinery.

This target removes `bools_as_numbers` from `glz::opts` and introduces tag types and consteval checkers that enable custom option structs to add it back via inheritance. A typical usage: define `struct my_opts : glz::opts { bool bools_as_numbers = true; };` and pass it as a template parameter — the library's `check_bools_as_numbers()` function detects and uses the field.

### Requirements

1. **Remove `bools_as_numbers` from `glz::opts`** in `glaze/core/opts.hpp`:
   - Delete the `bool bools_as_numbers = false;` member from the `opts` struct

2. **Add tag types and concepts** in `glaze/core/opts.hpp`:
   - `struct bools_as_numbers_opt_tag {};`
   - `struct escape_control_characters_opt_tag {};`
   - `concept is_bools_as_numbers_tag<auto member_ptr>` — true when `member_ptr` is a `bools_as_numbers_opt_tag`
   - `concept is_escape_control_characters_tag<auto member_ptr>` — true when `member_ptr` is a `escape_control_characters_opt_tag`

3. **Add `check_bools_as_numbers` consteval function** in `glaze/core/opts.hpp`:
   - Signature: `consteval bool check_bools_as_numbers(auto&& Opts)`
   - If `Opts` has a `bools_as_numbers` member (detected via `requires`), return its value
   - Otherwise return `false`

4. **Update `set_opt`, `opt_on`, `opt_off`** to handle tag-based options:
   - These functions must recognize tag-based option types (e.g., `bools_as_numbers_opt_tag{}`, `escape_control_characters_opt_tag{}`) in addition to traditional member pointers
   - When a tag type is used and the Opts struct **has** the corresponding member (detected via `requires`), set/modify it directly
   - When a tag type is used but the Opts struct **does not** have the corresponding member (e.g., base `glz::opts` after removing `bools_as_numbers`): `opt_on` and `set_opt` must still return an opts struct that carries the enabled option — achieve this by producing a new type that inherits from the original Opts and adds the missing member. `opt_off` should return the original Opts unchanged (the option is already absent/defaulted to false)
   - For non-tag member pointers: existing behavior unchanged

5. **Update `bools_as_numbers` wrapper** in `glaze/core/wrappers.hpp`:
   - The wrapper should use the tag-based mechanism (`bools_as_numbers_opt_tag{}`) instead of a direct member pointer

6. **Update reading/writing code** (e.g., `glaze/json/read.hpp`, `glaze/json/write.hpp`):
   - All code paths that check whether `bools_as_numbers` is enabled must use the `check_bools_as_numbers()` consteval function instead of direct member access

7. **Feature test macro** in `glaze/core/feature_test.hpp`:
   - Define `glaze_v6_1_0_bools_as_numbers_opt`

---

## Target 7: Move-Only Variant Support

The variant reading code currently constructs a static array of default-constructed variant alternatives to select the target type at runtime. This approach requires all alternatives to be copyable, which excludes `std::unique_ptr` and other move-only types.

This target replaces the static array approach with runtime emplacement that only requires default-constructibility (not copyability). A typical usage: read JSON into a `std::variant<std::unique_ptr<Data>, SharedData>` where the tag determines which alternative to emplace.

### Requirements

1. **`variant_alternatives_default_constructible` concept** in `glaze/util/variant.hpp`:
   - True when all alternatives of a variant type are default-constructible

2. **`emplace_runtime_variant` function** in `glaze/util/variant.hpp`:
   - Signature: `template <is_variant T> requires variant_alternatives_default_constructible<T> GLZ_ALWAYS_INLINE void emplace_runtime_variant(T& variant, size_t index)`
   - Default-constructs the variant alternative at the given runtime `index`
   - Only requires default-constructibility, not copyability — this replaces the previous approach that required all alternatives to be copyable

3. **Update all variant reading call sites** in `glaze/json/read.hpp`:
   - All places that select a variant alternative by runtime index must use `emplace_runtime_variant` instead of the previous copy-based approach

---

## Completion Criteria

- All new types, functions, and specializations are defined in their documented header paths
- Existing serialization and deserialization APIs remain unchanged (backward compatibility)
- The `bools_as_numbers` flag is accessible only through custom opts structs inheriting from `glz::opts`, not through the base struct directly
- Enum reflection handles arbitrary underlying values without out-of-bounds access
- Variant reading works with move-only types that are default-constructible
- UTF-8 validation correctly rejects overlong encodings, surrogates, and codepoints above U+10FFFF
