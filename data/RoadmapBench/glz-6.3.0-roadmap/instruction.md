# High-Performance Serialization Library Development Roadmap

## Overview

This library is a header-only C++ framework for high-performance JSON (and binary) serialization, leveraging C++23 compile-time reflection and template metaprogramming. Its development is expanding the library's standards compliance, type coverage, and streaming capabilities.

---

## Goals

Our primary goal for this release is to achieve full RFC compliance for document diffing and patching. We plan to implement both RFC 6902 (JSON Patch) and RFC 7386 (JSON Merge Patch) as first-class operations on the library's existing `generic` JSON type, providing compute-diff, apply-patch, and round-trip capabilities with atomic transaction semantics. These two features share the same header and complement each other: JSON Patch offers fine-grained, operation-level control, while JSON Merge Patch provides a simpler, intuitive merging model.

In parallel, we are introducing native `std::chrono` serialization — durations as numeric counts and `system_clock::time_point` as ISO 8601 UTC strings — along with epoch timestamp wrappers for Unix-style numeric formats. Additionally, we plan to add BEVE (Binary Efficient Value Encoding) delimiter-based streaming support, `std::u8string`/`std::u8string_view` serialization, and a `mimic` type concept in `glz::meta` for preventing double-quoting of custom types used as map keys.

The existing `generic` type in `include/glaze/json/generic.hpp` provides the dynamic JSON value representation (objects, arrays, strings, numbers, booleans, null) used by the patching APIs. The existing `include/glaze/beve/write.hpp` and `include/glaze/beve/read.hpp` provide the BEVE serialization infrastructure that the delimiter streaming will extend.

The following capabilities are planned for this release:

- **Target 1: JSON Patch (RFC 6902)** — Complete implementation of document diffing and patching with all six standard operations
- **Target 2: JSON Merge Patch (RFC 7386)** — Simpler merging model with null-removal semantics, supporting both generic JSON and C++ structs
- **Target 3: std::chrono JSON Support** — Zero-allocation serialization for duration, time_point, and epoch timestamp types
- **Target 4: BEVE Delimiter Streaming** — Streaming capabilities for writing and reading multiple BEVE values in a single buffer
- **Target 5: std::u8string and std::u8string_view Support** — Native UTF-8 string type serialization
- **Target 6: mimic Type in glz::meta** — Metadata concept to control map key serialization for custom types

---

## Target 1: JSON Patch (RFC 6902)

Applications that synchronize JSON documents across clients or maintain audit trails need a standardized way to compute and apply fine-grained differences. RFC 6902 defines exactly this: a JSON Patch is an array of operations (add, remove, replace, move, copy, test) that transforms one document into another. This target implements the full RFC, including diff generation, patch application with atomic rollback, and helper utilities.

A typical workflow: compute a patch between two documents with `glz::diff()`, serialize it, transmit it, then apply it on the receiving end with `glz::patch()`. If any operation fails, the entire transaction rolls back automatically.

### Requirements

1. **Data types** in `include/glaze/json/patch.hpp`:
   - `glz::patch_op_type` — an `enum struct` with six members: `add`, `remove`, `replace`, `move`, `copy`, `test`. Serializable via `glz::meta` with `enumerate()`.
   - `glz::patch_op` — a struct representing a single patch operation:
     - `patch_op_type op{}` — the operation type
     - `std::string path{}` — JSON Pointer (RFC 6901) target path
     - `std::optional<generic> value{}` — value for add/replace/test operations
     - `std::optional<std::string> from{}` — source path for move/copy operations
   - `glz::patch_document` — a type alias for `std::vector<patch_op>`
   - `glz::diff_opts` — options struct for diff generation with three boolean fields (all defaulting to `false`): `detect_moves`, `detect_copies`, `array_lcs` (reserved for future use; current implementation only generates add/remove/replace)
   - `glz::patch_opts` — options struct for patch application:
     - `bool create_intermediate = false` — when true, create intermediate objects for add operations on missing paths
     - `bool atomic = true` — when true, rollback all changes on any operation failure

2. **Error codes**: two new values in the `glz::error_code` enum:
   - `invalid_json_pointer` — malformed JSON Pointer syntax (e.g., unterminated tilde escape)
   - `patch_test_failed` — test operation value mismatch
   - Additionally, the existing error code `get_nonexistent_json_ptr` is renamed to `nonexistent_json_ptr`

3. **JSON Pointer helpers**:
   - `glz::escape_json_ptr(std::string_view token) -> std::string` — escapes `~` to `~0` and `/` to `~1` per RFC 6901
   - `glz::unescape_json_ptr(std::string_view token) -> expected<std::string, error_ctx>` — reverses escaping; returns error on malformed sequences (e.g., lone `~` at end, or `~2`)

4. **Deep equality** for the `generic` type:
   - `glz::equal(const generic& a, const generic& b) -> bool` — deep recursive comparison of two generic values. Compares primitives by value, arrays element-by-element, and objects key-by-key regardless of insertion order.

5. **Diff API**:
   - `glz::diff(const generic& source, const generic& target, diff_opts opts = {}) -> expected<patch_document, error_ctx>` — generates a minimal patch document that transforms source into target. Keys containing `~` or `/` must be properly escaped in generated paths via `escape_json_ptr`.
   - `glz::diff(std::string_view source_json, std::string_view target_json, diff_opts opts = {}) -> expected<patch_document, error_ctx>` — convenience overload parsing JSON strings first

6. **Patch API**:
   - `glz::patch(generic& document, const patch_document& ops, patch_opts opts = {}) -> error_ctx` — applies operations in-place. When `atomic` is true (default), any operation failure rolls back all changes so the document is unchanged. When `atomic` is false, applies operations sequentially and stops on first error (partial modifications persist).
   - `glz::patched(const generic& document, const patch_document& ops, patch_opts opts = {}) -> expected<generic, error_ctx>` — non-mutating: works on a copy, returns the result
   - `glz::patch_json(std::string_view document_json, std::string_view patch_json_str, patch_opts opts = {}) -> expected<std::string, error_ctx>` — convenience: parses inputs, applies patch, returns JSON string

7. **Operation semantics**:
   - **add**: For objects, sets the key. For arrays, inserts at the given index (shifting elements); path `/-` appends. Requires `value` field; missing value returns `missing_key` error.
   - **remove**: Removes the value at path. For arrays, removes element at index (shifting remaining). Nonexistent path returns `nonexistent_json_ptr` error.
   - **replace**: Replaces value at path. Path must exist. Path `""` (empty string) replaces the entire root document.
   - **move**: Removes value at `from`, adds it at `path`. Requires `from` field; missing returns `missing_key` error. If the `from` path does not exist, returns `nonexistent_json_ptr` error. Moving a value into its own subtree (e.g., from `/a` to `/a/b/c`) returns `syntax_error`.
   - **copy**: Copies value from `from` to `path`. Source must exist.
   - **test**: Verifies the value at `path` equals `value` (using deep equality). Mismatch returns `patch_test_failed` error.
   - Array index `01` (leading zeros) is treated as invalid and returns `nonexistent_json_ptr`.

8. **create_intermediate option**: When `patch_opts::create_intermediate` is `true`, add operations create missing intermediate objects along the path. For example, adding to `/a/b/c` on an empty document `{}` creates `{"a":{"b":{"c": value}}}`. When `false` (default), missing parents return `nonexistent_json_ptr`.

9. **Serialization**: `patch_op` and `patch_document` are serializable/deserializable via the library's standard `write_json`/`read_json`. A round-trip (write then read) preserves operation types, paths, values, and from fields.

---

## Target 2: JSON Merge Patch (RFC 7386)

While JSON Patch provides surgical precision with explicit operations, many use cases just need "here's what the document should look like now" — RFC 7386 JSON Merge Patch provides this simpler model. A merge patch is itself a JSON value: object keys present in the patch update the target, keys with `null` values remove from the target, and non-object patches replace the target entirely. This target supports both the dynamic `generic` type and strongly-typed C++ structs.

A typical usage: receive a partial update like `{"name": "new", "deleted_field": null}`, apply it to the current document, and the result has the name updated and the field removed.

### Requirements

1. **Generic merge patch API** in `include/glaze/json/patch.hpp`:
   - `glz::merge_patch(generic& target, const generic& patch) -> error_ctx` — applies merge patch in-place following RFC 7386 algorithm: if patch is an object, recursively merge into target (creating empty object if target is not an object); null values remove keys; non-object patches replace target entirely. The overload must not be ambiguous with the string_view overload below.
   - `glz::merge_patched(const generic& target, const generic& patch) -> expected<generic, error_ctx>` — non-mutating version, returns new value
   - `glz::merge_patch(generic& target, std::string_view patch_json) -> error_ctx` — convenience overload parsing patch from JSON string
   - `glz::merge_patch_json(std::string_view target_json, std::string_view patch_json) -> expected<std::string, error_ctx>` — string-in, string-out convenience
   - `glz::merge_patched(std::string_view target_json, std::string_view patch_json) -> expected<generic, error_ctx>` — string-in, generic-out convenience

2. **Merge diff API**:
   - `glz::merge_diff(const generic& source, const generic& target) -> expected<generic, error_ctx>` — generates a merge patch that transforms source into target. Removed keys get null values, added/changed keys get target values, unchanged keys are omitted. When both source and target are objects, the diff is recursive.
   - `glz::merge_diff_json(std::string_view source_json, std::string_view target_json) -> expected<std::string, error_ctx>` — convenience overload

3. **Struct-based merge patch** — for applying partial updates to C++ structs:
   - `glz::merge_patch(T& target, const generic& patch) -> error_ctx` — constrained to types satisfying `merge_patch_struct<T>` (not generic, not string-convertible, not array). Applies the patch by updating only the fields present in the patch JSON, leaving other fields unchanged.
   - `glz::merge_patch(T& target, std::string_view patch_json) -> error_ctx` — string overload for structs
   - `glz::merge_patched(const T& target, const generic& patch) -> expected<T, error_ctx>` — non-mutating struct version
   - `glz::merge_patched(const T& target, std::string_view patch_json) -> expected<T, error_ctx>` — non-mutating string version
   - `glz::merge_diff(const T& source, const T& target) -> expected<generic, error_ctx>` — diff between two structs (serializes both to JSON internally)
   - `glz::merge_diff_json(const T& source, const T& target) -> expected<std::string, error_ctx>` — struct diff as JSON string

4. **RFC 7386 semantics**: null values in the patch remove the corresponding key from the target; non-null values set/replace; the patch is applied recursively for nested objects; arrays are replaced entirely (not merged element-by-element); a non-object patch replaces the target entirely.

5. **Max depth protection**: recursive merge operations enforce a maximum depth limit; exceeding it returns `exceeded_max_recursive_depth` error.

---

## Target 3: std::chrono JSON Support

C++ applications working with timestamps and durations currently need custom serialization code for `std::chrono` types. This target adds native, zero-allocation serialization for the standard chrono types, using ISO 8601 for calendar time and numeric counts for durations and monotonic clocks.

After implementation, a `std::chrono::system_clock::time_point` serializes as `"2024-01-15T10:30:00Z"` and a `std::chrono::seconds{42}` serializes as `42`.

### Requirements

1. **Concepts** in `include/glaze/core/chrono.hpp`:
   - `glz::is_duration<T>` — matches any `std::chrono::duration<Rep, Period>`
   - `glz::is_time_point<T>` — matches any `std::chrono::time_point<Clock, Duration>`
   - `glz::is_system_time_point<T>` — matches time_points with `system_clock` (serialized as ISO 8601 string)
   - `glz::is_steady_time_point<T>` — matches time_points with `steady_clock` (serialized as numeric count)
   - `glz::is_epoch_time<T>` — detects `epoch_time` wrapper instances

2. **epoch_time wrapper** in `include/glaze/core/chrono.hpp`:
   - `glz::epoch_time<Duration>` — a template struct wrapping `std::chrono::system_clock::time_point`. The template parameter `Duration` controls the OUTPUT format precision (not storage).
     - Member: `std::chrono::system_clock::time_point value{}`
     - Default constructible; implicit conversion from/to `system_clock::time_point`
     - Supports `==` and `<=>` comparison operators
   - Convenience aliases: `glz::epoch_seconds`, `glz::epoch_millis`, `glz::epoch_micros`, `glz::epoch_nanos` — aliases for `epoch_time<std::chrono::seconds>`, `epoch_time<std::chrono::milliseconds>`, etc.

3. **Serialization rules** (in `include/glaze/json/write.hpp` and `include/glaze/json/read.hpp`):
   - **`std::chrono::duration<Rep, Period>`**: serialized as the numeric count value (e.g., `std::chrono::seconds{42}` → `42`, `std::chrono::milliseconds{1500}` → `1500`)
   - **`std::chrono::system_clock::time_point`**: serialized as ISO 8601 UTC string with precision matching the duration type — seconds → `"YYYY-MM-DDTHH:MM:SSZ"`, milliseconds → 3 fractional digits, microseconds → 6, nanoseconds → 9
   - **`std::chrono::steady_clock::time_point`**: serialized as the numeric count of the time_point's native duration since epoch
   - **`epoch_time<Duration>`**: serialized as the numeric Unix timestamp in the specified duration precision (e.g., `epoch_seconds` → seconds since epoch as integer, `epoch_millis` → milliseconds since epoch)

4. **Deserialization**: all types round-trip — writing then reading produces equivalent values. ISO 8601 parsing supports timezone offsets (e.g., `+05:30`, `-08:00`) which are converted to UTC. Malformed input (not following ISO 8601 format) and invalid dates or times (e.g., February 30, month 13, hour 25) return `parse_error`.

5. **Convenience header**: `include/glaze/chrono.hpp` includes `core/chrono.hpp`, `json/read.hpp`, and `json/write.hpp`.

---

## Target 4: BEVE Delimiter Streaming

BEVE (Binary Efficient Value Encoding) currently handles single values per buffer. For streaming scenarios (analogous to NDJSON for JSON), applications need to write and read multiple values in a single buffer separated by delimiters. This target adds delimiter-based streaming APIs.

After implementation, a vector of values can be serialized to a single buffer with `write_beve_delimited()`, and individual values can be read back with `read_beve_delimited()` or `read_beve_at()`.

### Requirements

1. **Delimiter constant**: the BEVE delimiter byte is `0x06`, defined as `glz::tag::delimiter`.

2. **Write APIs** in `include/glaze/beve/write.hpp`:
   - `glz::write_beve_delimiter(Buffer& buffer)` — appends the delimiter byte to the buffer
   - `glz::write_beve_append<Opts>(T&& value, Buffer& buffer) -> expected<size_t, error_ctx>` — appends a BEVE-encoded value to an existing buffer without clearing it. Returns the number of bytes written.
   - `glz::write_beve_append_with_delimiter<Opts>(T&& value, Buffer& buffer) -> expected<size_t, error_ctx>` — writes a delimiter byte first, then appends the value. Returns total bytes written (delimiter + value).
   - `glz::write_beve_delimited<Opts>(const Container& values, Buffer& buffer) -> error_ctx` — writes all values from a container to a buffer with delimiter bytes between them (no delimiter before first value or after last value)
   - `glz::write_beve_delimited<Opts>(const Container& values) -> expected<std::string, error_ctx>` — convenience overload returning a new string buffer

3. **Read APIs** in `include/glaze/beve/read.hpp`:
   - `glz::read_beve_delimited<Opts>(Container& values, Buffer&& buffer) -> error_ctx` — reads delimiter-separated BEVE values from a buffer into a container. Skips delimiters between values. Trailing delimiter bytes after the last value are tolerated (ignored without error). Empty buffer produces an empty container.
   - `glz::read_beve_delimited<Container, Opts>(Buffer&& buffer) -> expected<Container, error_ctx>` — convenience overload returning a new container
   - `glz::read_beve_at<Opts>(T& value, Buffer&& buffer, size_t offset = 0) -> expected<size_t, error_ctx>` — reads a single value at the given offset, automatically skipping a leading delimiter byte if present. Returns total bytes consumed (including any skipped delimiter), so the next read offset is `offset + *result`. If the offset points to a delimiter byte with no valid value following it (e.g., at the end of the buffer), returns an error.

---

## Target 5: std::u8string and std::u8string_view Support

C++20 introduced `char8_t` and `std::u8string` for type-safe UTF-8, but most serialization libraries still treat them as second-class citizens. This target adds native JSON serialization support so that `std::u8string` and `std::u8string_view` can be used interchangeably with `std::string` in serializable types.

### Requirements

1. **Concept** in `include/glaze/core/common.hpp`:
   - `glz::u8str_t<T>` — matches types where `T::value_type` is `char8_t` and T is either a `basic_string` or `string_view` variant

2. **Write support** in `include/glaze/json/write.hpp`: `std::u8string` and `std::u8string_view` values are serialized as JSON strings, producing the same output as the equivalent `std::string`. The existing `glz::str_t` concept now includes `u8str_t`.

3. **Read support** in `include/glaze/json/read.hpp`: JSON strings can be deserialized into `std::u8string` values (but not into `std::u8string_view`, since views cannot own data).

4. **Buffer usage**: `std::u8string` can also be used as the buffer type for `write_json` and `read_json` operations (not just as a struct member value).

---

## Target 6: mimic Type in glz::meta

When a custom type with custom serialization is used as a map key (e.g., `std::map<MyKey, int>`), the library currently double-quotes it because it doesn't know the type serializes as a bare string. The `mimic` concept solves this by declaring that a custom type's serialization behavior mimics another type.

After implementation, declaring `using mimic = std::string;` in `glz::meta<MyKey>` tells the library to treat `MyKey` as a string for map key serialization purposes, producing `{"key": value}` instead of `{"\"key\"": value}`.

### Requirements

1. **Concepts** in `include/glaze/core/meta.hpp`:
   - `glz::local_mimic_t<T>` — matches types with `T::glaze::mimic` defined
   - `glz::global_mimic_t<T>` — matches types with `glz::meta<T>::mimic` defined
   - `glz::has_mimic<T>` — `local_mimic_t<T> || global_mimic_t<T>`
   - `glz::mimic_type<T>` — extracts the mimic target type (prefers local over global)
   - `glz::mimics<T, Target>` — checks if T mimics a specific Target type
   - `glz::mimics_str_t<T>` — `has_mimic<T> && str_t<mimic_type<T>>` (defined in `common.hpp`)

2. **Map key behavior**:
   - **Write** in `include/glaze/json/write.hpp`: when writing map entries, if the key type satisfies `mimics_str_t`, it is serialized without extra quoting (same treatment as `str_t` and `glaze_enum_t` keys).
   - **Read** in `include/glaze/json/read.hpp`: when reading map entries, if the key type satisfies `mimics_str_t`, the key is parsed as a bare string (same treatment as `str_t` keys), rather than expecting a double-quoted key format.

3. **Usage pattern**: a custom key type declares mimic in its `glz::meta` specialization:
   ```cpp
   struct my_key {
      std::string value{};
      auto operator<=>(const my_key&) const = default;
   };
   template <> struct glz::meta<my_key> {
      using mimic = std::string;
      static constexpr auto value = &my_key::value;
   };
   ```
   Then `std::map<my_key, int>` serializes as `{"hello":42}` rather than `{"\"hello\"":42}`.

---

## Completion Criteria

- All new types, functions, and concepts importable from their documented header paths
- Existing serialization APIs remain unchanged (backward compatibility)
- JSON Patch operations conform to RFC 6902 semantics
- JSON Merge Patch operations conform to RFC 7386 semantics
- Chrono types round-trip correctly through JSON serialization
- BEVE delimiter streaming supports arbitrary serializable types
