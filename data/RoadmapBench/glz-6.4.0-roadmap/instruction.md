# High-Performance C++ Serialization Library Development Roadmap

## Overview

This library is a header-only C++ serialization framework that provides high-performance, compile-time-reflection-based serialization for JSON, BEVE, and other data formats. Targeting C++23, it emphasizes zero-overhead abstractions and supports both structured type serialization (via explicit `glz::meta` metadata or automatic compiler reflection) and generic runtime JSON manipulation.

---

## Goals

We plan to introduce two major new binary serialization formats: **CBOR** (Concise Binary Object Representation, RFC 8949) and **MessagePack** (Spec 2.0). These formats transform the library from a JSON-centric tool into a multi-format serialization platform, enabling interoperability with non-C++ systems while maintaining the same ergonomic `read`/`write` API pattern. CBOR is the more comprehensive addition—it includes half-precision float support, RFC 8746 typed arrays for bulk numeric data, a direct CBOR-to-JSON transcoder, and complex number tags—while MessagePack provides a complementary binary format with its own extension type system and timestamp protocol.

In parallel, we are introducing **precision-preserving generic JSON types** (`generic_i64` and `generic_u64`) that faithfully represent 64-bit integer values beyond the 2^53 safe range of `double`. We are also building a suite of **runtime JSON manipulation APIs** for navigating JSON documents by runtime-determined paths, selectively serializing struct fields, and excluding fields at runtime—all capabilities that currently require compile-time specification.

Finally, the HTTP router component will be **modernized as a class template** parameterized on the handler type, enabling users to substitute function pointers, coroutine handlers, or custom callable types for the default `std::function` wrapper, with async capabilities conditionally available based on the handler's type-erasure support.

The following capabilities are planned for this release:

- **Target 1: CBOR Binary Format** — A comprehensive CBOR serialization backend implementing RFC 8949 with typed arrays, half-precision floats, and direct JSON transcoding
- **Target 2: MessagePack Binary Format** — A MessagePack serialization backend implementing Spec 2.0 with extension types, timestamps, and chrono integration
- **Target 3: Generic JSON Integer Precision** — New generic JSON container variants that preserve full 64-bit integer precision
- **Target 4: Runtime JSON Manipulation** — Runtime JSON pointer navigation, in-place mutation, and selective field serialization/exclusion
- **Target 5: Templated HTTP Router** — Generalize the HTTP router as a class template supporting custom handler types with conditional async capabilities

---

## Target 1: CBOR Binary Format

CBOR (Concise Binary Object Representation) is an IETF-standard binary format (RFC 8949) designed for small message sizes and extensibility. The library currently serializes to JSON and BEVE; adding CBOR enables interoperability with systems that speak CBOR natively—IoT devices, constrained environments, and cross-language RPC. The goal is a complete CBOR backend that follows the same `read`/`write` API pattern established by existing formats.

A typical usage after implementation:
```cpp
#include "glaze/cbor.hpp"
my_struct s{42, 3.14, "hello"};
std::string buffer{};
glz::write_cbor(s, buffer);   // serialize to CBOR binary

my_struct result{};
glz::read_cbor(result, buffer);  // deserialize back
// result == s
```

### Requirements

1. **Core header infrastructure** (`glaze/cbor/header.hpp`): Implement all CBOR protocol constants and utility functions needed by the read/write backends.

   - **Major type constants** in namespace `glz::cbor::major` (all `inline constexpr uint8_t`): `uint` (0), `nint` (1), `bstr` (2), `tstr` (3), `array` (4), `map` (5), `tag` (6), `simple` (7).

   - **Additional info constants** in `glz::cbor::info`: `uint8_follows` (24), `uint16_follows` (25), `uint32_follows` (26), `uint64_follows` (27), `indefinite` (31).

   - **Simple value constants** in `glz::cbor::simple`: `false_value` (20), `true_value` (21), `null_value` (22), `undefined` (23), `float16` (25), `float32` (26), `float64` (27), `break_code` (31).

   - **Semantic tag constants** in `glz::cbor::semantic_tag` (all `inline constexpr uint64_t`): `self_described` (55799), `multi_dim_array` (40), `multi_dim_array_col_major` (1040), `complex_number` (43000), `complex_array` (43001), and RFC 8746 typed array tags including `ta_uint8` (64), `ta_uint16_le` (69), `ta_int32_le` (74), `ta_float32_le` (85), `ta_float64_le` (86).

   - **Utility functions** in namespace `glz::cbor`:
     - `initial_byte(uint8_t major_type, uint8_t additional_info)` → `constexpr uint8_t`: Construct a CBOR initial byte as `(major_type << 5) | additional_info`.
     - `get_major_type(uint8_t initial)` → `constexpr uint8_t`: Extract the major type (upper 3 bits).
     - `get_additional_info(uint8_t initial)` → `constexpr uint8_t`: Extract the additional info (lower 5 bits).
     - `decode_half(uint16_t half)` → `double`: Decode an IEEE 754 half-precision (16-bit) float to double.
     - `encode_half(double value)` → `uint16_t`: Encode a double to IEEE 754 half-precision.
     - `can_encode_half(double value)` → `bool`: Return true if the value can be exactly represented in half-precision without loss. IEEE 754 special values (`infinity` and `NaN`) are considered representable in half-precision and should return `true`.
     - `can_encode_float(double value)` → `bool`: Return true if the value can be exactly represented in single-precision (float32). IEEE 754 special values (`infinity` and `NaN`) are considered representable in single-precision and should return `true`.

   - **Typed array support** in `glz::cbor::typed_array`:
     - `native_tag<T>()` → `consteval uint64_t`: Return the RFC 8746 typed array tag for numeric type T using native endianness.
     - `typed_array_info` struct with fields: `bool valid`, `size_t element_size`, `bool is_little_endian`, `bool is_signed`, `bool is_float`.
     - `get_info(uint64_t tag)` → `constexpr typed_array_info`: Decode a typed array tag into element metadata.
     - `needs_byteswap(uint64_t tag)` → `constexpr bool`: Return true if byte-swapping is needed for the current platform.

2. **CBOR write backend** (`glaze/cbor/write.hpp`):

   - `glz::write_cbor(T&& value, Buffer&& buffer)` → `error_ctx`: Write CBOR into a provided growable buffer.
   - `glz::write_cbor(T&& value)` → `expected<std::string, error_ctx>`: Write CBOR, returning a new string.
   - `glz::write_file_cbor(T&& value, sv file_name, auto&& buffer)` → `error_code`: Write CBOR directly to a file.
   - Must support: all integer sizes (uint8 through uint64, negative integers via major type 1), floating-point with **preferred serialization** (automatically choosing the smallest exact representation among half/single/double), strings, byte strings, arrays, maps, structs (serialized as CBOR maps), enums, variants, optional/nullable types, pairs, tuples, `std::complex`, and `std::bitset`.
   - **Typed arrays (RFC 8746)**: Contiguous numeric containers (e.g., `std::vector<float>`, `std::array<int32_t, N>`) should use tagged typed arrays for bulk memory operations.

3. **CBOR read backend** (`glaze/cbor/read.hpp`):

   - `glz::read_cbor(T&& value, Buffer&& buffer)` → `error_ctx`: Read CBOR from buffer into existing value.
   - `glz::read_cbor<T>(Buffer&& buffer)` → `expected<T, error_ctx>`: Read CBOR, returning a newly constructed T.
   - `glz::read_file_cbor(T& value, sv file_name, auto&& buffer)` → `error_ctx`: Read from file.
   - Must handle all types supported by the writer, including typed arrays with potential byte-swapping.

4. **CBOR-to-JSON transcoding** (`glaze/cbor/cbor_to_json.hpp`): A direct binary-to-text transcoder that walks the CBOR wire format and emits JSON without deserializing into intermediate C++ types.

   - `glz::cbor_to_json(const CBORBuffer& cbor, JSONBuffer& out)` → `error_ctx`.
   - `glz::cbor_to_json(const CBORBuffer& cbor)` → `expected<std::string, error_ctx>`: Convenience overload returning a string.
   - The output must be compact JSON with no extraneous whitespace (e.g., arrays as `[1,2,3]`, objects as `{"key":value}`).
   - Must handle all CBOR major types; typed array tags should emit as JSON arrays of numbers.

5. **Format enumeration**: Add a `CBOR` constant to the format enumeration (alongside existing `JSON` and `BEVE`). Read/write support should be detectable via `glz::write_supported<T, glz::CBOR>` and `glz::read_supported<T, glz::CBOR>`.

6. **Include header**: Provide `glaze/cbor.hpp` as the single-include entry point aggregating write, read, header, and cbor_to_json headers.

---

## Target 2: MessagePack Binary Format

MessagePack is a widely-used binary serialization format with mature libraries across many languages. Adding MessagePack broadens interoperability—particularly with dynamically-typed languages (Python, Ruby, JavaScript) that have first-class MessagePack support. The implementation should cover Spec 2.0, including the timestamp extension type and `std::chrono` integration.

A typical usage after implementation:
```cpp
#include "glaze/msgpack.hpp"
my_struct s{42, 3.14, "hello"};
std::string buffer{};
glz::write_msgpack(s, buffer);

my_struct result{};
glz::read_msgpack(result, buffer);
// result == s
```

### Requirements

1. **Protocol constants** (`glaze/msgpack/common.hpp`): Define all MessagePack wire format constants in namespace `glz::msgpack`.

   - **Type tags** (all `inline constexpr uint8_t`): `nil` (0xC0), `bool_false` (0xC2), `bool_true` (0xC3), binary (`bin8`=0xC4, `bin16`=0xC5, `bin32`=0xC6), extension (`ext8`=0xC7, `ext16`=0xC8, `ext32`=0xC9), float (`float32`=0xCA, `float64`=0xCB), unsigned int (`uint8`=0xCC through `uint64`=0xCF), signed int (`int8`=0xD0 through `int64`=0xD3), fixed extension (`fixext1`=0xD4 through `fixext16`=0xD8), string (`str8`=0xD9, `str16`=0xDA, `str32`=0xDB), array (`array16`=0xDC, `array32`=0xDD), map (`map16`=0xDE, `map32`=0xDF).
   - **Bitmasks**: `positive_fixint_mask` (0x80), `negative_fixint_mask` (0xE0), `fixmap_mask` (0xF0), `fixmap_bits` (0x80), `fixarray_mask` (0xF0), `fixarray_bits` (0x90), `fixstr_mask` (0xE0), `fixstr_bits` (0xA0).
   - **Tag classification functions** (all constexpr → bool): `is_positive_fixint(tag)`, `is_negative_fixint(tag)`, `is_fixmap(tag)`, `is_fixarray(tag)`, `is_fixstr(tag)`.

2. **Extension type** (`glz::msgpack::ext`):

   - A struct with members: `int8_t type{}`, `std::vector<std::byte> data{}`.
   - Constructors: default, `ext(int8_t t, std::vector<std::byte> payload)`, `ext(int8_t t, std::initializer_list<std::byte> payload)`.
   - `bool empty() const noexcept` — returns true when `data` is empty.
   - Default `operator==`.

3. **Timestamp type** (`glz::msgpack::timestamp`): MessagePack's standard timestamp extension (type -1).

   - Members: `int64_t seconds{}`, `uint32_t nanoseconds{}`.
   - Constructors: default, `timestamp(int64_t sec, uint32_t nsec = 0)`.
   - Default `operator==` and `operator<=>` (supports equality and ordering comparisons).
   - The constant `glz::msgpack::timestamp_type` equals `-1` (`int8_t`).
   - **Three wire formats** per the MessagePack timestamp spec:
     - Timestamp 32 (fixext 4): seconds-only when nanoseconds == 0 and seconds fits uint32.
     - Timestamp 64 (fixext 8): nanoseconds (30-bit) + seconds (34-bit) when seconds fits 34 bits.
     - Timestamp 96 (ext 8 with 12 bytes): nanoseconds (uint32) + seconds (int64) for negative or very large values.

4. **MessagePack write backend** (`glaze/msgpack/write.hpp`):

   - `glz::write_msgpack(T&& value, Buffer&& buffer)` → `error_ctx`: Write into growable buffer.
   - `glz::write_msgpack(T&& value, Buffer&& buffer)` → `expected<size_t, error_ctx>`: Write into raw/fixed-size buffer, returning bytes written.
   - `glz::write_msgpack(T&& value)` → `expected<std::string, error_ctx>`: Write returning string.
   - `glz::write_file_msgpack(T&& value, sv file_name, auto&& buffer)` → `error_ctx`: Write to file.
   - Compile-time partial write overloads with `auto& Partial` template parameter.
   - Must support: all primitive types, strings, binary buffers (`std::vector<std::byte>`, `std::vector<uint8_t>` using `bin*` tags), arrays, maps, structs, enums, variants, optional, pairs, tuples, `std::bitset`, ext, and timestamp.
   - `glz::opts::structs_as_arrays = true` must be supported: when enabled, struct fields are serialized as a MessagePack array (by position) rather than a map (by key).

5. **MessagePack read backend** (`glaze/msgpack/read.hpp`):

   - `glz::read_msgpack(T& value, Buffer&& buffer)` → `error_ctx`.
   - `glz::read_msgpack<T>(Buffer&& buffer)` → `expected<T, error_ctx>`.
   - `glz::read_file_msgpack(T& value, sv file_name, Buffer&& buffer)` → `error_ctx`.
   - Must handle all types supported by the writer, including proper timestamp format detection and decoding.
   - The reader must respect `glz::opts::error_on_unknown_keys` (default `true`): encountering an unknown map key should result in `error_code::unknown_key` when this option is enabled.
   - The reader must support `glz::opts::partial_read = true`, which allows reading a valid object from the beginning of a buffer even when trailing bytes are present.
   - `glz::opts::structs_as_arrays = true` must be supported for reading: struct fields are deserialized from a MessagePack array (by position) rather than a map (by key).

6. **`std::chrono::system_clock::time_point` integration**: `system_clock::time_point` values should serialize to/from MessagePack timestamps automatically, using the appropriate format based on the time point's precision and range.

7. **Format enumeration**: Add a `MSGPACK` constant to the format enumeration. Support detection via `glz::write_supported<T, glz::MSGPACK>` and `glz::read_supported<T, glz::MSGPACK>`.

8. **Include header**: Provide `glaze/msgpack.hpp` as the single-include entry point.

---

## Target 3: Generic JSON Integer Precision

The existing `glz::generic` type stores all JSON numbers as `double`, which silently loses precision for integers larger than 2^53. Many real-world JSON payloads contain 64-bit identifiers, database keys, or counters that must survive a parse-serialize roundtrip exactly. The goal is to introduce two new generic JSON variants that use integer storage when appropriate, while remaining API-compatible with the existing `generic` type.

A typical usage after implementation:
```cpp
glz::generic_u64 json{};
std::string buffer = R"({"big_id": 18446744073709551615})";
glz::read_json(json, buffer);
auto val = json["big_id"].get<uint64_t>();  // 18446744073709551615 — max uint64, preserved exactly
```

### Requirements

1. **Number mode enumeration** (`glz::num_mode`): An `enum class` with three values:
   - `f64` — double only (fast, JavaScript-compatible; the current default behavior)
   - `i64` — int64_t then double (signed integer precision up to 2^63-1)
   - `u64` — uint64_t then int64_t then double (full unsigned 64-bit range)

2. **Templatize the generic JSON class**: The existing concrete `generic` class becomes `generic_json<num_mode Mode>`, parameterized on number storage mode. The internal variant (`val_t`) includes additional integer alternatives based on Mode:
   - `f64`: `variant<null_t, double, string, bool, array_t, object_t>` (unchanged from current)
   - `i64`: `variant<null_t, int64_t, double, string, bool, array_t, object_t>`
   - `u64`: `variant<null_t, uint64_t, int64_t, double, string, bool, array_t, object_t>`

3. **Type aliases** for backward compatibility:
   - `glz::generic` = `generic_json<num_mode::f64>` (identical to current behavior)
   - `glz::generic_i64` = `generic_json<num_mode::i64>`
   - `glz::generic_u64` = `generic_json<num_mode::u64>`

4. **Mode-aware type checking methods** on `generic_json<Mode>`:
   - `is_number()` — true for any numeric variant member (double, int64_t, uint64_t as applicable)
   - `is_int64()` — true when the value holds `int64_t` (only meaningful in i64/u64 modes)
   - `is_uint64()` — true when the value holds `uint64_t` (only meaningful in u64 mode)
   - `is_double()` — true when the value holds `double`
   - These must be mutually exclusive for numeric values: a value stored as `int64_t` has `is_int64()` true and `is_double()` false.

5. **Mode-aware `as<T>()` conversion**: Convert the stored numeric value to the requested type regardless of internal storage. For example, `as<double>()` works whether the value is internally `int64_t` or `uint64_t`. An `as_number()` convenience method returns the value as `double`.

6. **Mode-aware assignment operators**: When assigning an integer value:
   - In `u64` mode: unsigned integers → stored as `uint64_t`; signed integers → stored as `int64_t`
   - In `i64` mode: all integers → stored as `int64_t`
   - In `f64` mode: all integers → stored as `double` (existing behavior)

7. **Mode-aware JSON parsing**: When reading JSON via `glz::read_json`, integer literals (no decimal point, no exponent) should be stored in the highest-precision integer type available for the mode, falling back to `double` for floating-point literals.

8. **`convert_from_generic` function overloads**: Mode-aware conversion from a `generic_json<Mode>` value to a concrete C++ type (`int`, `int64_t`, `uint64_t`, `double`, `std::string`, containers, maps). The `uint64_t` overload should only be available in `u64` mode; `int64_t` overload available in `i64` and `u64` modes. All numeric conversions must work regardless of the internal storage type: for example, `convert_from_generic<double>` must succeed when the stored value is `int64_t` or `uint64_t` (performing `static_cast<double>`), and `convert_from_generic<int>` must succeed when the stored value is `int64_t` (performing `static_cast<int>`).

9. **Roundtrip fidelity**: A `generic_i64` or `generic_u64` value read from JSON and written back must produce identical text for integer values — no floating-point artifacts like `9007199254740993.0` for values beyond 2^53.

---

## Target 4: Runtime JSON Manipulation

Currently, JSON pointer paths (`/a/b/c`) and field selection for partial serialization must be specified at compile time via template parameters. Users working with dynamic configurations, API gateways, or user-defined schemas need to navigate and manipulate JSON documents using paths and field names determined at runtime. This target introduces four runtime APIs that complement the existing compile-time facilities.

### Requirements

1. **Runtime JSON pointer navigation** (`glz::get_view_json`): Navigate a raw JSON buffer using an RFC 6901 JSON pointer path provided as a runtime string.

   - Signature: `template <auto Opts = opts{}> auto get_view_json(sv json_ptr, contiguous auto&& buffer)` — returns `expected<span_t, error_ctx>` where the span points to the matched JSON value within the buffer.
   - Support object key lookup and array index access (integer indices into JSON arrays).
   - Handle RFC 6901 escape sequences: `~0` decodes to `~`, `~1` decodes to `/`.
   - Empty pointer (`""`) returns a span over the entire document.
   - Error conditions: return appropriate error codes for non-existent keys (`key_not_found`), out-of-bounds array indices (`array_element_not_found`), path into non-container types, non-numeric array indices, and malformed pointer syntax (e.g., missing leading `/`).

2. **Runtime JSON pointer mutation** (`glz::write_at`): Locate a value in a JSON buffer by runtime pointer path and replace it in-place.

   - Signature: `template <auto Opts = opts{}> error_ctx write_at(sv json_ptr, sv value, contiguous auto&& buffer)`.
   - The replacement is a raw splice: erase the old value span and insert the new `value` string. The buffer size may change.
   - Must work correctly when the new value is larger or smaller than the old one, or when the value type changes (e.g., string → number, object → primitive).
   - Error conditions are the same as `get_view_json`: if the pointer path does not resolve (non-existent key, out-of-bounds index, etc.), return an error via `error_ctx`.

3. **Runtime partial write** (`glz::write_json_partial`): Serialize only the specified fields of a struct, in the order given by the runtime key container.

   - Three overloads:
     - `write_json_partial(T&& value, const Keys& keys, Buffer&& buffer)` → `error_ctx` (growable buffer)
     - `write_json_partial(T&& value, const Keys& keys, Buffer&& buffer)` → `expected<size_t, error_ctx>` (raw buffer, returns bytes written)
     - `write_json_partial(T&& value, const Keys& keys)` → `expected<std::string, error_ctx>` (returns string)
   - `Keys` is any range of string-like types (e.g., `std::vector<std::string>`, `std::array<std::string_view, N>`).
   - **Output key order matches the order of the input `keys` container**, not the struct definition order.
   - Return `error_code::unknown_key` if any key does not exist in the struct's metadata.
   - When `keys` is empty, output is `{}` (no fields are included).
   - Works with both `glz::meta`-annotated types and auto-reflectable types.
   - Supports standard options like `prettify`.

4. **Runtime exclude write** (`glz::write_json_exclude`): Serialize all fields of a struct except the specified exclusion list.

   - Three overloads (same pattern as `write_json_partial`):
     - `write_json_exclude(T&& value, const Keys& exclude_keys, Buffer&& buffer)` → `error_ctx`
     - `write_json_exclude(T&& value, const Keys& exclude_keys, Buffer&& buffer)` → `expected<size_t, error_ctx>`
     - `write_json_exclude(T&& value, const Keys& exclude_keys)` → `expected<std::string, error_ctx>`
   - **Output key order follows the struct definition order**, skipping excluded keys.
   - Return `error_code::unknown_key` if any exclude key does not exist in the struct's metadata.
   - When the exclude list is empty, serialize all fields (equivalent to full `write_json`).
   - When all keys are excluded, output is `{}`.
   - Works with both `glz::meta`-annotated types and auto-reflectable types.

---

## Target 5: Templated HTTP Router

The current HTTP router uses a hardcoded `std::function<void(const request&, response&)>` as the handler type. This works for basic use cases but prevents users from using lighter-weight handler types (function pointers for zero-overhead routing), coroutine-based handlers, or custom callable wrappers. The goal is to generalize the router as a class template while maintaining full backward compatibility.

After implementation, users can customize the handler type:
```cpp
// Default usage (unchanged)
glz::http_router router;
router.get("/hello", handler_fn);

// Custom handler type (new)
using fn_router = glz::basic_http_router<void(*)(const glz::request&, glz::response&)>;
fn_router fast_router;
fast_router.get("/hello", &my_handler);
```

### Requirements

1. **Class template** `glz::basic_http_router<Handler>`:
   - Template parameter `Handler` with default `std::function<void(const request&, response&)>`.
   - Constrained with `requires std::invocable<Handler, const request&, response&>`.
   - Member type alias `using handler = Handler;`.

2. **Compile-time async capability detection** via `static constexpr bool is_async_enabled`:
   - Defined as `std::is_constructible_v<Handler, std::function<void(const request&, response&)>>`.
   - When `is_async_enabled` is true: async route registration methods (`route_async`, `get_async`, `post_async`, `put_async`, `del_async`, `patch_async`) are available.
   - When `is_async_enabled` is false: these async methods are constrained away via `requires is_async_enabled`.
   - Using `async_handler = std::function<std::future<void>(const request&, response&)>`.

3. **Route registration methods** (all return `basic_http_router&` for chaining): `route`, `get`, `post`, `put`, `del`, `patch`, plus their `*_async` variants (when `is_async_enabled`).

4. **Backward-compatible alias**: `using http_router = basic_http_router<>;` so that existing code using `glz::http_router` continues to compile unchanged.

5. **Custom handler type support**: When `Handler` is a function pointer type (e.g., `void(*)(const request&, response&)`), the router should work for synchronous routing. `is_async_enabled` should evaluate to `false` for function pointer types, and async methods should not be available.

6. **Route matching precedence**: When both a static route and a parameterized route could match the same path (e.g., static `/users/admin` and parameterized `/users/:id`), static (literal) segments must take priority over parameterized segments. This existing behavior from the original `http_router` must be preserved in `basic_http_router<Handler>`.

---

## Completion Criteria

- All new headers importable from their documented paths (`glaze/cbor.hpp`, `glaze/msgpack.hpp`)
- Existing JSON and BEVE APIs remain unchanged (backward compatibility)
- `glz::generic` behavior is identical to before (`f64` mode is the default)
- `glz::http_router` continues to work as before (alias for `basic_http_router<>`)
- All read/write APIs follow the established error-returning pattern
- CBOR and MessagePack support the same type universe as JSON (structs, containers, variants, enums, optionals, complex numbers)
