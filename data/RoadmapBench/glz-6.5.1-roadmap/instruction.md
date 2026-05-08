# High-Performance Serialization Library Security and Safety Hardening Roadmap

## Overview

This library is a header-only C++ serialization framework supporting multiple formats (JSON, BEVE, CBOR, MessagePack, CSV, TOML). It focuses on compile-time reflection, zero-overhead abstractions, and high throughput for structured data. The current evolution is strengthening its safety and security posture — ensuring that serialization to bounded buffers is safe, binary format deserialization resists malicious input, and users have fine-grained control over memory allocation during parsing.

---

## Goals

Our primary goal for this release is to harden the library against two classes of safety issues. First, **write-side safety**: the library currently only handles resizable output buffers (like `std::string`); writing to fixed-capacity buffers (like `std::array` or `std::span`) can silently write past the end. We plan to introduce bounded buffer detection and overflow protection across all serialization formats. Second, **read-side security**: binary formats (BEVE, CBOR) encode length headers that a malicious actor can inflate to trigger enormous memory allocations. We plan to add pre-allocation validation and user-configurable size limits to prevent denial-of-service attacks.

In parallel, a smaller independent improvement will land: a new option to allow allocating memory for null raw pointers during deserialization, which is currently refused by default to prevent memory leaks.

The following capabilities are planned for this release:

- **Target 1: Bounded Buffer Overflow Detection** — Safely write to fixed-capacity buffers with proper error reporting instead of undefined behavior
- **Target 2: Binary Format DoS Prevention** — Validate binary format length headers against remaining buffer before allocating memory
- **Target 3: User-Configurable Allocation Limits** — Global and per-field limits on string lengths, array sizes, and map sizes during deserialization
- **Target 4: Raw Pointer Allocation Option** — Opt-in support for allocating memory for null raw pointers during deserialization

---

## Target 1: Bounded Buffer Overflow Detection

The library's write operations currently assume the output buffer is resizable — when more space is needed, the buffer grows via `resize()`. But users working with embedded systems, network protocols, or performance-critical paths often write into fixed-capacity buffers like `std::array<char, N>` or `std::span<char>`. On these buffers, writing past the end is undefined behavior. We need the library to detect bounded buffers at compile time and return a proper error when capacity is exceeded, instead of silently corrupting memory.

A typical usage after this change: serialize an object into a `std::array<char, 512>` buffer; if the serialized data fits, the operation succeeds and reports the number of bytes written; if it does not fit, the operation fails with a `buffer_overflow` error code and no data is written past the buffer boundary.

### Requirements

1. **New error code `buffer_overflow`**: Add `buffer_overflow` to the `error_code` enumeration (in `glaze/core/context.hpp`). This error code indicates that a write operation would exceed the fixed capacity of a bounded buffer. Also register its string name `"buffer_overflow"` in the error code metadata (in `glaze/core/error_category.hpp`).

2. **New error code `invalid_length`**: Add `invalid_length` to the `error_code` enumeration (in `glaze/core/context.hpp`). This error code indicates that a length value exceeds allowed limits (either the remaining buffer size or a user-configured maximum). Also register its string name `"invalid_length"` in the error code metadata.

3. **Bounded capacity detection concept `has_bounded_capacity`**: Define a concept `has_bounded_capacity<B>` (in `glaze/core/buffer_traits.hpp`) that identifies buffer types with fixed capacity (like `std::array` and `std::span`) as distinct from resizable buffers (like `std::string` or `std::vector<char>`).

4. **Unified write-side capacity checking**: All write operations must check whether the target buffer has sufficient remaining space before writing. For resizable buffers (like `std::string`), grow the buffer as needed. For bounded-capacity buffers, return `error_code::buffer_overflow` if the required space exceeds the remaining capacity. For buffer types without a known capacity (e.g., raw pointers), assume sufficient space. This checking logic must be used consistently across all serialization formats.

5. **All write paths updated**: All serialization operations across all formats (JSON, BEVE, CBOR, CSV, TOML, MessagePack) must correctly handle bounded-capacity buffers. Any write operation that could exceed the buffer's fixed capacity must detect the overflow and return `error_code::buffer_overflow` instead of writing past the buffer boundary. This applies to all data types and serialization modes (including prettified output).

6. **Behavior contracts**:
   - Writing to a `std::array<char, N>` or `std::span<char>` that has sufficient capacity succeeds and produces the same output as writing to a resizable buffer. The `error_ctx.count` field reflects the number of bytes written.
   - Writing to a bounded buffer with insufficient capacity returns `error_code::buffer_overflow` in the error context. The `error_ctx.count` field reflects the number of bytes actually written before the overflow was detected. The buffer contents up to the overflow point may contain partial data.
   - Writing to resizable buffers (`std::string`, `std::vector<char>`) continues to work exactly as before (backward compatibility).
   - Round-trip correctness: data written to a bounded buffer with sufficient capacity can be deserialized back to an equal object.

---

## Target 2: Binary Format DoS Prevention

Binary formats like BEVE and CBOR encode length headers indicating how many elements follow in a container (string length, array count, map entry count). A malicious actor can craft a minimal-size buffer that claims to contain billions of elements — the reader would then attempt to allocate enormous amounts of memory based on the claimed count, causing memory exhaustion (out-of-memory crash) before discovering the data is truncated.

We need the binary format readers to validate that the claimed element count is plausible given the remaining bytes in the buffer, **before** any memory allocation occurs. If the count is implausible, the reader should return an error immediately.

A typical scenario: a crafted BEVE buffer claims to contain 1 billion strings but is only a few bytes long. After this change, reading such a buffer returns an error without allocating any memory.

### Requirements

1. **BEVE read-side length validation**: In the BEVE reader (`glaze/beve/read.hpp`), add pre-allocation validation at every point where a length/count header is decoded and used for memory allocation. Before allocating memory based on a decoded length, verify that the claimed size is plausible given the remaining bytes in the buffer. This applies to all container and string types: strings, boolean arrays, typed numeric arrays, string arrays, generic arrays, and maps/objects. If the claimed length cannot be satisfied by the remaining buffer data, set an appropriate error code (`error_code::unexpected_end` or `error_code::invalid_length`) and return without allocating.

2. **CBOR read-side length validation**: In the CBOR reader (`glaze/cbor/read.hpp`), add analogous pre-allocation validation for arrays, maps, and strings. Before allocating based on a decoded count or length, verify that the count is plausible given the remaining buffer size, accounting for the minimum bytes needed per element (for arrays/maps) or the claimed byte length (for strings).

3. **Error reporting**: The error code to use depends on the validation stage. When the raw header bytes cannot be read (e.g., the buffer is too short to decode the length/count header itself), use `error_code::unexpected_end`. When the header is successfully decoded but the claimed count exceeds what the remaining buffer can plausibly hold, use `error_code::invalid_length`. In Target 3, the same `error_code::invalid_length` is reused when a user-configured limit is exceeded.

---

## Target 3: User-Configurable Allocation Limits

While Target 2 prevents attacks from truncated buffers, a well-formed but enormous message can still exhaust memory if the data is legitimate but larger than expected. Users need compile-time controls to cap the maximum size of strings, arrays, and maps during deserialization — both as global options and as per-field constraints.

A typical usage: define a custom options struct inheriting from the base options with `max_string_length = 1024`, then read data using those options. Any string longer than 1024 bytes will be rejected with `error_code::invalid_length`. For per-field control, annotate individual struct fields with maximum lengths in the metadata definition.

### Requirements

1. **Global limit options**: Add three new fields as documented options (accessible via `consteval` helper functions) in `glaze/core/opts.hpp`:
   - `max_string_length` (type `size_t`, default `0` meaning no limit): Maximum length for string allocations when reading. Strings exceeding this length fail with `error_code::invalid_length`.
   - `max_array_size` (type `size_t`, default `0` meaning no limit): Maximum size for array/vector allocations when reading. Arrays exceeding this size fail with `error_code::invalid_length`.
   - `max_map_size` (type `size_t`, default `0` meaning no limit): Maximum size for map allocations when reading. Maps exceeding this size fail with `error_code::invalid_length`.
   - These are implemented as user-extensible options: users create a struct inheriting from the base options, add the field, and pass it as a template parameter. The library detects the field's presence via `consteval` helper functions:
     - `check_max_string_length(Opts)`: returns `Opts.max_string_length` if the field exists, otherwise `0`.
     - `check_max_array_size(Opts)`: returns `Opts.max_array_size` if the field exists, otherwise `0`.
     - `check_max_map_size(Opts)`: returns `Opts.max_map_size` if the field exists, otherwise `0`.

2. **Enforcement in BEVE reader**: In `glaze/beve/read.hpp`, after each length/count is decoded, check against the corresponding limit if it is non-zero (i.e., `check_max_string_length(Opts) > 0`). If exceeded, set `error_code::invalid_length` and return. This applies to:
   - String reads (check `max_string_length`)
   - Array/vector reads including typed arrays, boolean arrays, generic arrays, and string arrays (check `max_array_size`)
   - Individual strings within string arrays (check `max_string_length`)
   - Map reads (check `max_map_size`)
   - Note: `max_array_size` does not affect maps, and `max_map_size` does not affect arrays — they are independent limits.

3. **Enforcement in CBOR reader**: In `glaze/cbor/read.hpp`, apply the same limit checks after length decoding:
   - String reads (check `max_string_length`)
   - Byte string reads (check `max_string_length`)
   - Typed array reads (check `max_array_size`)
   - Complex typed array reads (check `max_array_size`)
   - Generic array reads (check `max_array_size`)
   - Map reads (check `max_map_size`)

4. **Per-field `max_length` wrapper**: Define `glz::max_length<MemPtr, MaxLen>` (in `glaze/core/wrappers.hpp`) as a wrapper that can be used in `glz::meta` specializations to apply per-field length limits:
   - Usage in `glz::meta`:
     ```
     "fieldname", glz::max_length<&T::fieldname, 64>
     ```
   - For string fields, the limit applies to string length. For array/vector fields, the limit applies to element count.
   - When the limit is exceeded during deserialization, the error is `error_code::invalid_length`.

5. **BEVE and CBOR wrapper support**: Add reader specializations for `max_length_t` in `glaze/beve/wrappers.hpp` and `glaze/cbor/wrappers.hpp` that enforce the per-field limit during deserialization by converting the `max_len` into the appropriate opts field override.

---

## Target 4: Raw Pointer Allocation Option

By default, the library refuses to deserialize data into null raw pointers because it would have to call `new` without any known way to `delete` the memory, making memory leaks easy. However, some users need this capability and are prepared to manage the allocated memory manually.

A typical usage: define a custom options struct with `allocate_raw_pointers = true`, then deserialize JSON containing a struct pointer field. The library allocates memory via `new` for any null raw pointer encountered during deserialization and populates it from the input data. The caller is responsible for eventually deleting the allocated memory.

### Requirements

1. **New option `allocate_raw_pointers`**: Add a new documented option (accessible via a `consteval` helper function) in `glaze/core/opts.hpp`:
   - `allocate_raw_pointers` (type `bool`, default `false`): When `true`, allows the library to allocate memory for null raw pointers during deserialization using `new`.
   - Detected via `check_allocate_raw_pointers(Opts)`: returns `Opts.allocate_raw_pointers` if the field exists, otherwise `false`.

2. **JSON reader support**: In `glaze/json/read.hpp`, when the `allocate_raw_pointers` option is enabled, null raw pointers encountered during deserialization should be allocated and populated from the input data instead of returning `error_code::invalid_nullable_read`.

3. **BEVE reader support**: Same pattern in `glaze/beve/read.hpp` — for nullable reads of raw pointers, allocate when the option is enabled.

4. **CBOR reader support**: Same pattern in `glaze/cbor/read.hpp`.

5. **MessagePack reader support**: Same pattern in the MessagePack reader — when the option is enabled, null raw pointers should be allocated and populated. The MessagePack reader must handle three cases: (a) null raw pointer with option disabled → return `error_code::invalid_nullable_read`; (b) null raw pointer with option enabled → allocate via `new` and read into it; (c) non-null raw pointer → read into the existing object.

6. **Behavior contracts**:
   - With `allocate_raw_pointers = false` (default): attempting to read into a null raw pointer returns `error_code::invalid_nullable_read`. No memory is allocated.
   - With `allocate_raw_pointers = true`: null raw pointers are allocated via `new` and populated from the input. The caller must `delete` them.
   - Pre-allocated (non-null) raw pointers work regardless of this option — data is deserialized into the existing object.
   - JSON `null` values leave the pointer as `nullptr` even with the option enabled — no allocation occurs for explicit nulls.
   - Works with: primitive types (`int*`, `double*`, `bool*`, `std::string*`), struct pointers, `std::vector<T*>`, `std::map<K, V*>`, nested pointer structs.

---

## Completion Criteria

- New error codes `buffer_overflow` and `invalid_length` are defined and registered in the error metadata
- All serialization formats support writing to bounded buffers (std::array, std::span) with proper overflow detection
- Binary format readers (BEVE, CBOR) validate length headers before memory allocation
- User-configurable allocation limits are enforced during deserialization in BEVE and CBOR
- Per-field `max_length` wrapper is functional in BEVE and CBOR
- Raw pointer allocation option works across JSON, BEVE, CBOR, and MessagePack
- Existing APIs remain unchanged (backward compatibility) — default behavior is preserved when no new options are set
