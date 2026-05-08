# High-Performance JSON Serialization Library Development Roadmap

## Overview

This library is a header-only C++ JSON serialization/deserialization framework optimized for compile-time reflection and zero-overhead abstraction. It supports multiple binary formats (JSON, BEVE, CSV) and provides type-safe, high-performance data interchange for C++ applications, leveraging C++23 features for maximum expressiveness.

---

## Goals

Our primary goal for this release is to overhaul the integer parsing subsystem. The current parser silently truncates decimal values when reading into integer types (e.g., `1.37` would become `1`), causing implicit data loss. We plan to introduce a strict integer parser that rejects decimals and negative exponents outright, returning a `parse_number_failure` error instead. This change also lays the groundwork for future variant type deduction between integers and floating-point values. Positive exponents (e.g., `1e9`) will continue to be supported for integer parsing as they represent exact integer values.

Alongside the integer parsing changes, we are addressing two breaking changes to improve roundtrip fidelity. First, `std::array<char, N>` will be treated as a native string type rather than an array of individual characters — enabling null-terminated fixed-size string buffers to serialize naturally as JSON strings. Second, `std::vector<std::pair<K,V>>` will gain full roundtrip support with proper distinction between concatenated map format (the default) and array-of-objects format (via the `concatenate` option), in both JSON and BEVE formats.

Several independent improvements round out this release: the generic JSON container (`json_t`) gains direct assignment operators and a `std::string_view` constructor for more ergonomic programmatic JSON construction; transparent `std::atomic<T>` serialization support is added so concurrent data structures can be serialized without manual unwrapping; empty NDJSON input handling is fixed; and several edge-case parsing bugs are resolved for unknown fields with null objects, const pointer members, and custom struct sets.

The following capabilities are planned for this release:

- **Target 1: Strict Integer Parsing** — Reject decimal values and negative exponents when parsing integer types, preventing implicit data loss
- **Target 2: Fixed-Size Character Array String Support** — Treat `std::array<char, N>` as a string type for natural JSON string serialization
- **Target 3: Pair Range Roundtrip with Concatenation Control** — Full roundtrip support for `std::vector<std::pair<K,V>>` with configurable concatenation in JSON and BEVE
- **Target 4: Generic JSON Container Enhancement** — Add direct assignment operators and `std::string_view` constructor to `json_t`
- **Target 5: Atomic Type Serialization and Parsing Fixes** — Transparent `std::atomic<T>` support plus edge-case parsing fixes

---

## Target 1: Strict Integer Parsing

The current integer parser accepts decimal values like `1.37` or `0.5` when reading into integer types (e.g., `uint16_t`, `int64_t`), silently truncating the fractional part. This causes implicit data loss that can be difficult to detect. Similarly, values with negative exponents (e.g., `1e-1`) are silently converted, even though they represent non-integer quantities.

This target introduces a strict integer parsing algorithm that rejects any input containing a decimal point or negative exponent, returning `parse_number_failure`. Positive exponents (e.g., `1e9`, `25e1`) are still accepted as they always represent exact integer values. Leading zeros (e.g., `00`, `01`) are also rejected as invalid. This change applies uniformly to all integer types: `uint8_t`, `int8_t`, `uint16_t`, `int16_t`, `uint32_t`, `int32_t`, `uint64_t`, `int64_t`.

A typical usage scenario: `glz::read_json(value, "42")` succeeds, `glz::read_json(value, "1e3")` succeeds (value becomes 1000), but `glz::read_json(value, "1.5")` now returns an error instead of silently truncating to 1.

### Requirements

1. **Decimal rejection**: When parsing into any integer type, input containing a decimal point (e.g., `"1.0"`, `"0.1"`, `"122.2345678910"`) must produce `glz::error_code::parse_number_failure`. Previously these were silently truncated. The rejection is purely character-level: the presence of a `.` in the input string is sufficient to reject, regardless of whether a trailing exponent could mathematically produce an integer result (e.g., `"100000.300e7"` and `"1002.34e+9"` must both be rejected because they contain a decimal point).

2. **Negative exponent rejection**: Input with negative exponents (e.g., `"1e-1"`, `"0.1e-999999999999999999"`) must produce `parse_number_failure` for integer types.

3. **Positive exponent support**: Input with positive exponents (e.g., `"1e0"`, `"25e1"`, `"1e9"`, `"12e7"`) must continue to be accepted and parsed correctly (e.g., `"25e1"` → 250). The exponent form `"XeY"` means `X * 10^Y`.

4. **Leading zero rejection**: Input with leading zeros (e.g., `"00"`, `"01"`, `"-00"`) must produce `parse_number_failure`.

5. **Overflow rejection**: Input exceeding the range of the target type must produce an error. For example, `"256"` into `uint8_t`, `"128"` into `int8_t`, `"65536"` into `uint16_t`, and exponent forms that overflow (e.g., `"1e3"` into `int8_t` since 1000 > 127).

6. **Boundary values**: Minimum and maximum values for each type must parse correctly: `uint8_t` [0, 255], `int8_t` [-128, 127], `uint16_t` [0, 65535], `int16_t` [-32768, 32767], `uint32_t` [0, 4294967295], `int32_t` [-2147483648, 2147483647], `uint64_t` [0, 18446744073709551615], `int64_t` [-9223372036854775808, 9223372036854775807].

7. **Signed integer support**: Negative values with positive exponents (e.g., `"-2e1"` → -20, `"-3e0"` → -3) must parse correctly for signed types.

8. **No effect on serialization**: Integer write (serialization) behavior is unchanged. Round-tripping of pure integer values continues to work.

---

## Target 2: Fixed-Size Character Array String Support

Currently, `std::array<char, N>` is serialized as a JSON array of individual character strings (e.g., `["h","e","l","l","o"]`). This is rarely the intended behavior — developers typically use fixed-size character arrays as bounded string buffers. This target changes `std::array<char, N>` to be treated as a native string type, so it serializes to and from a JSON string value (e.g., `"hello"`).

After this change, a `std::array<char, 8>` containing `"hello"` would serialize to `"hello"` and deserialize from `"hello"` back to the array with a null terminator.

### Requirements

1. **String serialization**: `std::array<char, N>` writes as a JSON string. The output is the null-terminated content of the array. An array whose first element is `'\0'` serializes as `""`.

2. **String deserialization**: Reading a JSON string into `std::array<char, N>` copies the string content into the array and appends a null terminator. For example, reading `"hello"` into `std::array<char, 8>` sets `value[0..4]` to `"hello"` and `value[5]` to `'\0'`.

3. **Overflow handling**: If the input string (plus null terminator) exceeds the array capacity, the read operation must return an error. For example, reading `"hello---too long"` (16 chars + null = 17) into `std::array<char, 8>` must fail.

4. **Roundtrip**: Writing then reading an `std::array<char, N>` must produce the same string content.

---

## Target 3: Pair Range Roundtrip with Concatenation Control

`std::vector<std::pair<K,V>>` currently has inconsistent roundtrip behavior. The `concatenate` option (default `true`) controls write format but reading always expects one specific format, breaking roundtrip for certain configurations. This target makes both read and write respect the `concatenate` option symmetrically, enabling full roundtrip in both modes.

After this change, a `std::vector<std::pair<int,int>>` containing `{{1,2},{3,4}}` can be written and read back in either format depending on the `concatenate` option.

### Requirements

1. **Concatenated mode (default, `concatenate = true`)**: Both read and write use map format.
   - Write: `{{1,2},{3,4}}` → `{"1":2,"3":4}`
   - Read: `{"1":2,"3":4}` → `{{1,2},{3,4}}`
   - `glz::read_json(v, R"({"1":2,"3":4})")` must succeed (this is the default read path).
   - `glz::write_json(v)` produces `{"1":2,"3":4}`.
   - Prettified write produces the same structure with indentation.

2. **Non-concatenated mode (`concatenate = false`)**: Both read and write use array-of-objects format.
   - Write: `{{1,2},{3,4}}` → `[{"1":2},{"3":4}]`
   - Read: `[{"1":2},{"3":4}]` → `{{1,2},{3,4}}`
   - `glz::read<glz::opts{.concatenate = false}>(v, R"([{"1":2},{"3":4}])")` must succeed.
   - `glz::write<glz::opts{.concatenate = false}>(v)` produces `[{"1":2},{"3":4}]`.
   - Prettified non-concatenated write produces an array of individual objects with indentation.

3. **Full roundtrip**: For both modes, writing then reading with the same options must reproduce the original data exactly.

4. **BEVE format support**: The same concatenation distinction must work for BEVE (binary) format:
   - `glz::write_beve(v)` (default concatenate=true) then `glz::beve_to_json` produces map format `{"1":2,"3":4}`.
   - `glz::write<glz::opts{.format = glz::BEVE, .concatenate = false}>(v)` then `glz::beve_to_json` produces array-of-objects format `[{"1":2},{"3":4}]`.
   - Both modes roundtrip correctly via `glz::read_beve` / `glz::read<opts{.format = glz::BEVE, .concatenate = false}>`.

---

## Target 4: Generic JSON Container Enhancement

The `json_t` type is a generic JSON value container (backed by `std::variant<null_t, double, std::string, bool, array_t, object_t>`). Currently, modifying a `json_t` value requires going through the underlying variant directly. This target adds direct assignment operators and a `std::string_view` constructor so that common JSON values can be assigned naturally.

After this change, `json_t j; j = 3.14;` or `json_t j = std::string_view{"hello"};` work without explicit variant manipulation.

### Requirements

1. **Assignment operators**: `json_t` must support direct assignment from the following types, each setting the internal variant to the corresponding alternative:
   - `std::nullptr_t` → sets to null
   - `double` → sets to number
   - `const std::string&` → sets to string
   - `std::string_view` → sets to string (converts to `std::string` internally)
   - `bool` → sets to boolean
   - `json_t::array_t` (`std::vector<json_t>`) → sets to array
   - `json_t::object_t` (`std::map<std::string, json_t, std::less<>>`) → sets to object

2. **`std::string_view` constructor**: `json_t` must be constructible from `std::string_view`, converting to an internal `std::string`. For example, `json_t j = std::string_view{"Hello"};` then `glz::write_json(j)` produces `"Hello"`.

3. **Serialization correctness**: After assignment, `glz::write_json(json)` must produce the expected JSON output corresponding to the assigned value.

---

## Target 5: Atomic Type Serialization and Parsing Fixes

This target adds transparent serialization support for `std::atomic<T>` and fixes several edge-case parsing bugs.

### Requirements

1. **`std::atomic<T>` serialization**: Any `std::atomic<T>` where `T` is a serializable type must be transparently serializable and deserializable. The atomic should behave as if it holds a plain value of type `T` for serialization purposes — reading a JSON value populates the atomic, and writing the atomic produces the JSON representation of its stored value.
   - For example, `std::atomic<int> i{}; glz::read_json(i, "55");` results in `i.load() == 55`. Writing `i` produces `"55"`. `std::atomic<bool>` must also work (e.g., reading `"true"` sets the atomic to `true`).
   - The support should be defined under the `thread/` header directory and included from the main library header.

2. **Empty NDJSON input**: `glz::write_ndjson` of an empty vector must produce an empty string. `glz::read_ndjson` of an empty string into a non-empty vector must succeed and clear the vector to size 0.

3. **Unknown fields with null-valued shared_ptr members**: When reading JSON with `error_on_unknown_keys = false` into a struct where all known members are `std::shared_ptr` types and the input contains only unknown fields (none of the known members appear in the JSON), the read must succeed and the unknown fields must be captured correctly. Writing back must produce the captured unknown fields.

---

## Completion Criteria

- All integer types reject decimal values and negative exponents, accepting only pure integers and positive exponent forms
- `std::array<char, N>` serializes as a JSON string with null termination and overflow detection
- `std::vector<std::pair<K,V>>` roundtrips correctly in both concatenated and non-concatenated modes for JSON and BEVE
- `json_t` supports direct assignment from all JSON-compatible types and construction from `std::string_view`
- `std::atomic<T>` transparently serializes/deserializes for any supported value type
- Empty NDJSON input is handled correctly
- Unknown fields work correctly when all known members are null shared_ptrs
- Existing APIs remain backward compatible (except the documented breaking changes)
