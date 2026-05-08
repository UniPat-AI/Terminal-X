# High-Performance Serialization Library Development Roadmap

## Overview

This library is a header-only C++23 serialization framework supporting multiple data formats (JSON, BEVE, TOML, MessagePack) with compile-time reflection and zero-overhead abstractions. Development is focused on expanding format capabilities, improving cross-format consistency, and strengthening parsing robustness.

---

## Goals

We plan to introduce flexible floating-point formatting control for JSON output, enabling users to specify precision and notation style through C++23 `std::format` specifiers. This capability operates at two levels: a global option that applies to all floating-point values in a serialization call, and a per-member wrapper that allows different fields within the same struct to use different format strings. This is the primary new capability for this release.

In parallel, we plan to extend TOML format support to handle enum types — both named enums (with string representation) and raw enums (with numeric representation), matching the existing JSON enum functionality. We also plan to broaden the `error_on_missing_keys` validation option, which currently only works with JSON, to cover BEVE and MessagePack binary formats. Finally, several correctness fixes need to land: BEVE format handling of `std::array<bool, N>` and typed array skipping, plus JSON parsing improvements for control character validation and tagged variant handling with empty struct types.

The following capabilities are planned for this release:

- **Target 1: Float Formatting Control** — Provides fine-grained control over floating-point precision in JSON output using `std::format` specifiers
- **Target 2: TOML Enum Serialization** — Extends TOML format to support enum type serialization and deserialization
- **Target 3: Binary Format Missing Keys Enforcement** — Extends `error_on_missing_keys` validation to BEVE and MessagePack formats, and adds a consistent API naming alias
- **Target 4: BEVE Binary Format Correctness** — Fixes boolean array serialization and typed array skip logic in the BEVE binary format
- **Target 5: JSON Parsing and Variant Robustness** — Fixes control character validation in JSON string parsing and tagged variant roundtrip for empty struct types

---

## Target 1: Float Formatting Control

Currently, all floating-point values are serialized using the library's default algorithm (Dragonbox) which outputs the shortest representation that roundtrips exactly. While this is ideal for machine-to-machine communication, many applications need human-readable output with controlled precision — for example, displaying coordinates with exactly 4 decimal places, or financial values with exactly 2.

This target introduces a `float_format` mechanism that leverages C++23 `std::format` specifiers to control floating-point output. It operates at two levels: a global option that formats all floats in a serialization call, and a per-member wrapper that allows different struct fields to use different format strings.

After implementation, a user could write `glz::write<my_opts{}>(3.14159)` with a custom opts struct specifying `"{:.2f}"` to get `"3.14"`, or annotate individual struct members with different format strings in their `glz::meta` specialization.

### Requirements

1. **Global `float_format` option**: A custom options struct that inherits from `glz::opts` may define a `static constexpr std::string_view float_format` member containing a C++23 `std::format` specifier (e.g., `"{:.2f}"`, `"{:.2e}"`, `"{:.6g}"`). When this member is present and non-empty, all floating-point values (`float` and `double`) in the serialization call use this format string instead of the default Dragonbox algorithm.
   - Supported format types: fixed-point (`f`/`F`), scientific (`e`/`E`), general (`g`/`G`)
   - Rounding follows `std::format` semantics (typically round-half-to-even)
   - Must work with: scalar values, `std::vector`, `std::array`, `std::map`, nested containers, and struct members
   - When the formatted output exceeds the pre-allocated buffer (e.g., a format string like `"{:.80f}"`), the buffer must be resized automatically
   - Integer and string members within objects are unaffected by the float format option

2. **Per-member `float_format` wrapper**: A new wrapper template, importable from `glaze/json/float_format.hpp`, that formats individual struct members with specific format strings.
   - Usage in `glz::meta`: `glz::float_format<&T::member, "{:.2f}">` produces a callable that wraps the member pointer
   - `float_format`-wrapped members format on write using the specified `std::format` string
   - Reading (`glz::read_json`) through a `float_format`-wrapped member works normally (reads the underlying float value)
   - Non-wrapped members in the same struct use the default serialization
   - The wrapper requires a compile-time format string (a string literal passed as a non-type template parameter) and a member pointer. The syntax in `glz::meta` is: `glz::float_format<&T::member, "{:.2f}">`

3. **Header inclusion**: The new header `glaze/json/float_format.hpp` must be included by `glaze/json.hpp` so that including the umbrella header makes the wrapper available. The header should define whatever supporting types are needed to make both the global option and per-member wrapper work with the existing serialization framework.

---

## Target 2: TOML Enum Serialization

The TOML format currently supports serialization of basic types (integers, floating-point, strings, booleans, dates) and structured types (tables, arrays). However, enum types are not supported — attempting to serialize an enum to TOML produces no output or an error. Since JSON already supports enums through `glz::meta`/`glz::enumerate`, extending the same capability to TOML is a natural step.

After implementation, a user could define `glz::meta<MyEnum>` with `glz::enumerate(...)` and then call `glz::write_toml(enum_value)` to get a quoted string representation, or `glz::read_toml(enum_var, input)` to parse it back.

### Requirements

1. **Named enum write**: For enum types that have a `glz::meta` specialization with `glz::enumerate(...)`, `glz::write_toml` serializes the enum as a quoted string matching the enumerate name. For example, if `Color::Green` is registered as `"Green"`, the TOML output is `"Green"` (with quotes).

2. **Named enum read**: `glz::read_toml` parses a quoted string and maps it back to the corresponding enum value using the names registered in `glz::meta`. The input must be quoted (e.g., `"Green"`). If the string does not match any registered name, the error code `glz::error_code::unexpected_enum` is returned. If the input is not quoted, the error code `glz::error_code::expected_quote` is returned. An empty quoted string (`""`) also returns `unexpected_enum`.

3. **Custom enum names**: When `glz::enumerate` is called with explicit string names (e.g., `glz::enumerate("debug", Debug, "info", Info, ...)`), the custom names are used for both serialization and deserialization. For example, `LogLevel::Warning` registered as `"warning"` serializes to `"warning"`.

4. **Raw enum (without `glz::meta`)**: Enum types without a `glz::meta` specialization serialize as their underlying numeric type. `glz::write_toml` outputs the integer value, and `glz::read_toml` reads an integer and casts it to the enum.

5. **Struct with enum members**: Enums work correctly as members of structs serialized to TOML. The enum field appears with its string (named) or numeric (raw) representation. The struct's TOML output uses `key = value` pairs separated by newlines (`\n`), with no trailing newline, and fields appear in the order they are declared in `glz::meta`.

6. **Roundtrip**: Write-then-read roundtrips must preserve the enum value for all named and raw enum types.

---

## Target 3: Binary Format Missing Keys Enforcement

The `error_on_missing_keys` option in `glz::opts` currently only works with JSON format. When enabled for JSON, deserialization fails if any required (non-nullable) field defined in `glz::meta` is absent from the input. This is essential for schema migration scenarios where a V2 reader processes V1 data and needs to detect that new required fields are missing.

This target extends the same validation to BEVE and MessagePack binary formats, and adds a naming consistency improvement.

After implementation, a user could set `error_on_missing_keys = true` in the read options for BEVE or MessagePack and get a `missing_key` error when deserializing data that lacks required fields.

### Requirements

1. **BEVE `error_on_missing_keys`**: When `glz::opts` has `.format = glz::BEVE` and `.error_on_missing_keys = true`, `glz::read<opts>(target, buffer)` returns an error with `ec == glz::error_code::missing_key` if the binary data does not contain all required (non-nullable) fields of the target type.
   - Fields with nullable types (`std::optional<T>`, `std::unique_ptr<T>`) are exempt — they may be absent without triggering an error
   - When `error_on_missing_keys = false` (default), missing keys are silently ignored and target fields retain their default values
   - When complete data is provided (all fields present), reading succeeds regardless of the option setting
   - Nested objects are also checked recursively — a missing key in an inner struct triggers the error
   - The error message (via `glz::format_error`) includes the name of the first missing key

2. **MessagePack `error_on_missing_keys`**: Identical behavior to BEVE, but with `.format = glz::MSGPACK`. All the same rules apply: nullable fields are exempt, nested objects are checked, and error messages include the missing key name.

3. **API naming consistency**: Add `glz::read_beve_untagged` as a new function, matching the existing `glz::write_beve_untagged` naming convention. The deprecated name `glz::read_binary_untagged` should remain functional but the new name should be the preferred API.

---

## Target 4: BEVE Binary Format Correctness

The BEVE binary format has two correctness issues affecting specific data patterns. First, serializing `std::array<bool, N>` with BEVE fails at compile time — the boolean array write path does not correctly handle static-size containers. Second, when a BEVE reader encounters an unknown key whose value is a typed array of booleans or strings, subsequent field reads produce corrupted data — the skip logic fails to advance past these specific array types correctly, breaking deserialization of later fields.

After fixing, `std::array<bool, N>` roundtrips correctly through BEVE, and reading a subset of fields from a BEVE buffer containing boolean or string array fields (as unknown keys) produces correct results for the known fields.

### Requirements

1. **`std::array<bool, N>` BEVE roundtrip**: Serialization and deserialization of `std::array<bool, N>` via `glz::write_beve`/`glz::read_beve` must work correctly for any N. The boolean values must roundtrip exactly, preserving each element's state. This includes arrays embedded in structs.

2. **BEVE typed array skip correctness**: When reading BEVE data with `error_on_unknown_keys = false`, encountering an unknown key whose value is a typed array must correctly skip over the array data without corrupting the parse state. This applies to:
   - `std::vector<bool>` arrays (including large arrays with 1000+ elements and empty arrays)
   - `std::vector<std::string>` arrays (including arrays with empty strings and many elements)
   - `std::vector<int>` and `std::vector<float>` arrays
   - When multiple typed array fields are unknown, they must all be skipped correctly
   - After skipping, the remaining known fields must be read with correct values

---

## Target 5: JSON Parsing and Variant Robustness

Two independent correctness issues affect JSON handling. First, the JSON string parser does not reject unescaped control characters (bytes 0x00–0x1F except valid escape sequences). Per RFC 8259 §7, these characters must be escaped; strings containing raw `\r`, `\n`, or other control codes within string literals should produce a parse error. Second, tagged variants containing empty struct types (structs with no fields, registered via `glz::meta` with `glz::object()`) fail to roundtrip: the writer produces incorrect output (extra blank lines in prettified mode) and the reader cannot parse the tag correctly when the variant alternative is an empty struct.

After fixing, strings with unescaped control characters are rejected during JSON parsing, and tagged variants with empty struct types can be written and read back correctly in both minified and prettified modes.

### Requirements

1. **Control character rejection**: `glz::read_json` must return an error when parsing a JSON string that contains unescaped control characters (bytes 0x00–0x1F that are not part of a valid JSON escape sequence such as `\n`, `\r`, `\t`, `\\`, `\"`, or `\uXXXX`). Per RFC 8259 §7, these characters must be escaped in JSON strings. This applies to:
   - `std::string` parsing
   - `std::u8string` parsing
   - `glz::generic` (generic JSON) parsing
   - Both null-terminated and non-null-terminated input modes

2. **Tagged variant empty struct roundtrip**: A `std::variant` with a `glz::meta` tag and one or more empty struct alternatives (registered with `glz::object()`) must roundtrip correctly through `glz::write_json`/`glz::read_json`.
   - Minified output: `{"v":{"tag":"A"}}` (no extra content after the tag)
   - Prettified output: properly indented using glaze's default indentation (3 spaces per level), without extra blank lines
   - Reading back the written JSON must produce the same variant state
   - Works with: single empty-struct variants, multiple empty-struct alternatives, mixed empty/non-empty variants, variants embedded in multi-field structs, and arrays of variant-containing structs
   - Field order in JSON input should not matter

---

## Completion Criteria

- All new types and functions are accessible from their documented header paths
- Existing APIs remain unchanged (backward compatibility)
- `std::format`-based float formatting produces output consistent with the C++23 `<format>` library
- TOML enum serialization is consistent with existing JSON enum behavior
- Binary format validation catches missing required keys while allowing nullable fields
- BEVE skip logic correctly handles all typed array variants
- JSON parser rejects unescaped control characters per RFC 8259
