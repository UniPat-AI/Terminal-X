# High-Performance Serialization Library Development Roadmap

## Overview

This library is a high-performance, header-only C++23 serialization framework supporting JSON, BEVE, CBOR, MessagePack, TOML, and CSV formats. Its development focuses on extending format support, improving I/O capabilities, and providing compile-time optimization controls for resource-constrained environments.

---

## Goals

Our primary goal for this release is to introduce **streaming I/O support** — enabling serialization and deserialization directly to and from byte streams (files, network sockets, pipes) with bounded memory usage. Currently, the library requires the entire input or output to fit in a contiguous in-memory buffer. Streaming support will lift this limitation by introducing output buffering with incremental flush, input buffering with incremental refill, and a high-level stream reader for processing sequences of JSON/NDJSON values one at a time. These three capabilities build on a shared abstraction layer (`buffer_traits`) that lets the existing read/write machinery work uniformly across resizable containers, fixed arrays, spans, raw pointers, and the new streaming buffers.

In parallel, we plan to extend the TOML format with **datetime type support** (all four TOML v1.1.0 datetime formats mapped to `std::chrono` types) and **set-like container support** (`std::set`, `std::unordered_set`). These are independent of streaming and can be implemented in any order.

Additionally, we will introduce a **linear key search** compile-time option that trades O(1) hash lookup for O(N) linear search during JSON deserialization — eliminating per-type 256-byte hash tables for binary size reduction in embedded systems.

The following capabilities are planned for this release:

- **Target 1: Output Streaming Buffer** — Enables writing serialized data directly to output streams with incremental flushing
- **Target 2: Input Streaming Buffer** — Enables reading and parsing data directly from input streams with incremental refilling
- **Target 3: JSON/NDJSON Stream Reader** — High-level API for consuming sequences of JSON values from a stream, one at a time
- **Target 4: TOML Datetime and Set Support** — Native TOML datetime parsing/writing for `std::chrono` types, plus set container support
- **Target 5: Linear Search Option** — Compile-time option for linear key lookup to reduce binary size

---

## Target 1: Output Streaming Buffer

The library currently serializes to in-memory buffers (strings, vectors, arrays, spans). For large outputs — multi-megabyte JSON responses, log streams, or file-based serialization — this requires allocating the entire output in memory before writing. We need an output buffer adapter that wraps any byte-oriented output stream and presents a resizable-buffer interface to the serializer, automatically flushing data to the stream when the internal buffer reaches capacity.

This target introduces a `buffer_traits` abstraction layer that lets the write machinery work uniformly across all buffer types, plus a concrete `basic_ostream_buffer` class for streaming output. After implementation, users can write `glz::write_json(obj, buffer)` where `buffer` is an `ostream_buffer` wrapping any `std::ostream`, and the data flows incrementally to the stream.

### Requirements

1. **Buffer traits abstraction** (`glaze/core/buffer_traits.hpp`): A traits-based abstraction that provides uniform access to different buffer types. The primary template `buffer_traits<Buffer>` must expose:
   - `static constexpr bool is_resizable` — true for `std::string`, `std::vector<char>`, and streaming output buffers
   - `static constexpr bool has_bounded_capacity` — true for `std::array`, `std::span`
   - `static constexpr bool is_output_streaming` — true only for streaming output buffers
   - `static constexpr bool is_input_streaming` — false (true only for input streaming buffers, see Target 2)
   - `static constexpr size_t capacity(const Buffer& b)` — returns available capacity
   - `static bool ensure_capacity(Buffer& b, size_t needed)` — ensures buffer has room; returns false for bounded buffers that can't grow
   - `static void finalize(Buffer& b, size_t written)` — called at end of serialization (resizes string/vector to `written`, flushes streaming buffers)
   - `static void flush(Buffer& b, size_t written)` — incremental flush for streaming buffers (no-op for non-streaming)
   - Specializations for: `std::string`, `std::vector<char>` (resizable), `std::array<T, N>` (bounded, with `static_capacity = N`), `std::span<T, Extent>` (bounded), `char*` (unbounded, trust-the-caller)
   - Concept `is_output_streaming<B>` that checks `buffer_traits<B>::is_output_streaming`
   - Helper functions: `flush_buffer(B&& b, size_t written)` calls `buffer_traits<B>::flush()`

2. **Byte output stream concept**: `byte_output_stream<S>` — requires `s.write(data, n)` where `data` is `const char*` and `n` is `std::streamsize`. Must accept `std::ostream`, `std::ofstream`, `std::ostringstream`; must reject wide-char stream types (`std::wostream`, `std::wofstream`, `std::wostringstream`).

3. **Output streaming buffer class** (`glaze/core/ostream_buffer.hpp`): `basic_ostream_buffer<Stream, DefaultCapacity>` where `Stream` satisfies `byte_output_stream` and `DefaultCapacity >= 512` (enforced by `requires` clause; the minimum is exposed as `inline constexpr size_t min_ostream_buffer_size = 512`).
   - **Constructor**: `explicit basic_ostream_buffer(Stream& stream, size_t initial_capacity = DefaultCapacity)` — takes a reference to the output stream
   - **Move-only**: copy operations deleted, move operations defaulted
   - **Type aliases**: `value_type = char`, `size_type = size_t`, `iterator = char*`, `stream_type = Stream`
   - **Element access**: `operator[](size_t ix)` maps logical indices to physical buffer positions (accounting for data already flushed)
   - **Size**: `size() const` returns logical size, `resize(size_t)` grows internal vector
   - **Streaming operations**:
     - `finalize(size_t total_written)` — flushes remaining buffered data to stream
     - `flush(size_t written_so_far)` — incrementally flushes when unflushed data exceeds threshold
     - `reset()` — resets state for reuse (clears `bytes_flushed` to 0)
   - **State queries**: `good() const`, `fail() const`, `stream() const` (returns pointer to underlying stream), `bytes_flushed() const` (initially 0 upon construction), `buffer_capacity() const` (returns `DefaultCapacity`)
   - **Iterators**: `begin()`, `end()`, `data()`
   - **buffer_traits specialization**: `is_resizable = true`, `is_output_streaming = true`, `has_bounded_capacity = false`

4. **Convenience alias**: `template <size_t DefaultCapacity = 65536> using ostream_buffer = basic_ostream_buffer<std::ostream, DefaultCapacity>` — polymorphic alias for any `std::ostream`.

5. **Write integration**: The existing `write()` and `write_json()` functions must work transparently with `ostream_buffer` as the output buffer — `glz::write_json(obj, buffer)` where `buffer` is an `ostream_buffer` should serialize to the underlying stream with correct finalization.

---

## Target 2: Input Streaming Buffer

Symmetric to Target 1, the library needs an input buffer adapter for reading from byte streams. The adapter wraps any byte-oriented input stream, maintains an internal buffer of unconsumed data, and transparently refills from the stream when the parser needs more data.

This target introduces `basic_istream_buffer`, a type-erased `streaming_state` mechanism for the parser to trigger refills without knowing the concrete buffer type, and a `read_streaming()` function that bridges the streaming buffer into the existing parse machinery. After implementation, users can write `glz::read_json(obj, buffer)` where `buffer` is an `istream_buffer` wrapping any `std::istream`.

### Requirements

1. **Byte input stream concept**: `byte_input_stream<S>` — requires `s.read(data, n)` returning a reference convertible to `std::istream&`, `s.gcount()` returning a value convertible to `std::streamsize`, and `s.eof()` returning a value convertible to `bool`. Must accept `std::istream`, `std::ifstream`, `std::istringstream`; must reject wide-char variants.

2. **Input streaming buffer class** (`glaze/core/istream_buffer.hpp`): `basic_istream_buffer<Stream, DefaultCapacity>` where `Stream` satisfies `byte_input_stream` and `DefaultCapacity >= 512` (minimum exposed as `inline constexpr size_t min_streaming_buffer_size = 512`).
   - **Constructor**: `explicit basic_istream_buffer(Stream& stream, size_t initial_capacity = DefaultCapacity)` — immediately performs initial read to fill the buffer
   - **Move-only**: copy deleted, move defaulted
   - **Type aliases**: `value_type = char`, `size_type = size_t`, `const_iterator = const char*`, `stream_type = Stream`
   - **Data access**: `data() const` returns pointer to unconsumed data; `size() const` returns number of unread bytes; `empty() const`
   - **Streaming operations**:
     - `refill()` — makes room for new data and reads more from the stream; returns true if data is available after refill
     - `consume(size_t bytes)` — marks bytes as consumed, advances read position
     - `bytes_consumed() const` — total bytes consumed across all refills
     - `eof() const` — true when stream exhausted AND buffer empty
     - `reset()` — resets state and re-reads from stream
   - **State queries**: `good() const`, `fail() const`, `stream() const` (returns `Stream*`, pointer to the underlying stream), `buffer_capacity() const`
   - **Iterators**: `begin() const`, `end() const`
   - **buffer_traits specialization**: `is_resizable = false`, `has_bounded_capacity = false`, `is_input_streaming = true`, `is_output_streaming = false`

3. **Convenience alias**: `template <size_t DefaultCapacity = 65536> using istream_buffer = basic_istream_buffer<std::istream, DefaultCapacity>`.

4. **Concept**: `is_input_streaming<B>` — checks `buffer_traits<B>::is_input_streaming`.

5. **Streaming state** (`glaze/core/streaming_state.hpp`): A type-erased interface that lets the parser trigger refill/consume operations without knowing the concrete buffer type.
   - `struct streaming_state` providing methods: `enabled()`, `data()`, `size()`, `consume_bytes(n)`, `refill_buffer()`, `at_eof()`, and `consume_and_refill(consumed_bytes, new_it, new_end)` — the type erasure mechanism is an implementation choice
   - Factory: `template <class Buffer> streaming_state make_streaming_state(Buffer& buffer)`
   - `struct streaming_context` inheriting from `context` (note: `context` must no longer be `final`), adding a `streaming_state stream` member
   - Concept `has_streaming_state<T>` checking for the `stream` member

6. **Read integration** (`glaze/core/read.hpp`): New function `read_streaming<Opts, T, Buffer>(T& value, Buffer&& buffer)` that parses a value from a streaming input buffer. Must handle `end_reached` at depth 0 as success. The existing `read_json(T&, Buffer&)` must transparently detect `is_input_streaming<Buffer>` and route to `read_streaming`.

7. **Infrastructure changes**: `error_ctx` must be updated to include a `size_t count` field tracking bytes processed and an `operator==(error_code) const` method for convenient error checking. `streaming_context` must be usable as a `context` (i.e., it must inherit from `context`); the `is_context` concept must be relaxed to also accept types derived from `context`. New error code `error_code::buffer_overflow` for fixed-capacity buffer write errors.

---

## Target 3: JSON/NDJSON Stream Reader

With the input streaming buffer in place (Target 2), users still need to write boilerplate to parse sequences of JSON objects from a stream — skip whitespace between values, detect EOF, handle errors. We need a high-level stream reader that encapsulates this pattern, supporting both JSON arrays and NDJSON (newline-delimited JSON) formats.

After implementation, a user can iterate over values in a stream with `for (auto&& event : glz::json_stream_reader<Event>(file)) { process(event); }` — the reader handles buffering, refilling, whitespace skipping, and EOF detection automatically.

### Requirements

1. **JSON stream reader class** (`glaze/json/json_stream.hpp`): `json_stream_reader<T, Stream, BufferCapacity>` where `T` is the value type, `Stream` defaults to `std::istream`, and `BufferCapacity` defaults to `65536`.
   - **Constructor**: `explicit json_stream_reader(Stream& stream)` — creates an internal `basic_istream_buffer`
   - **Reading**: `error_ctx read_next(T& value)` — skips whitespace/newlines, parses one complete JSON value from the streaming buffer; returns `error_code::none` on success, `error_code::end_reached` at EOF, or the underlying parse error on malformed input
   - **State**: `has_more() const`, `eof() const`, `last_error() const`, `bytes_consumed() const` (returns total bytes consumed, equivalent to `buffer().bytes_consumed()`)
   - **Buffer access**: `buffer()` returns reference to internal `basic_istream_buffer`
   - **Iterator support** (C++20 input iterator with `std::default_sentinel_t`):
     - Nested `class iterator` with `iterator_category = std::input_iterator_tag`, `value_type = T`
     - `operator*()` and `operator->()` returning `const T&` / `const T*`
     - `operator++()` (pre and post increment) reads the next value
     - `operator==(std::default_sentinel_t)` and `operator!=(std::default_sentinel_t)` for end detection
     - Dereferencing the iterator multiple times between increments yields the same value
   - `begin()` returns an iterator that reads the first value; `end()` returns `std::default_sentinel_t{}`

2. **Convenience alias**: `template <class T, byte_input_stream Stream = std::istream> using ndjson_stream = json_stream_reader<T, Stream>`.

3. **Convenience function**: `template <class T, byte_input_stream Stream> [[nodiscard]] error_ctx read_json_stream(std::vector<T>& values, Stream& stream)` — reads all values into a vector; treats `end_reached` as success.

---

## Target 4: TOML Datetime and Set Support

The library's TOML format currently handles basic types (integers, floats, strings, booleans, arrays, tables) but lacks support for the four native datetime types defined in the TOML v1.1.0 specification: Offset Date-Time, Local Date-Time, Local Date, and Local Time. Additionally, set-like containers (`std::set`, `std::unordered_set`) cannot currently be deserialized from TOML arrays.

After implementation, users can serialize and deserialize `std::chrono` calendar types natively in TOML (without quoting, as true TOML datetime values), and round-trip set containers through TOML arrays.

### Requirements

1. **Chrono concepts** (`glaze/core/chrono.hpp`): Add concepts `is_year_month_day` (checks `std::is_same_v` with `std::chrono::year_month_day`) and `is_hh_mm_ss` (structural concept requiring `precision` typedef, `hours()`, `minutes()`, `seconds()`, `subseconds()`, `is_negative()` members).

2. **TOML `std::chrono::duration` support**: Durations serialize as their plain numeric `count()` value (e.g., `std::chrono::seconds{42}` writes `42`). Reading parses the numeric value and constructs the duration from that count.

3. **TOML `std::chrono::system_clock::time_point` support** (Offset Date-Time):
   - **Write format**: `YYYY-MM-DDTHH:MM:SS[.fraction]Z` — always UTC with trailing `Z`, no quotes
   - Fractional seconds precision depends on the time_point's Duration: seconds precision → no fraction; milliseconds → 3 digits; microseconds → 6 digits; sub-microsecond → 9 digits
   - **Read format**: `YYYY-MM-DD(T|t| )HH:MM[:SS[.fraction]][Z|z|+HH:MM|-HH:MM]`
   - Seconds are optional (minimum valid input: `YYYY-MM-DDTHH:MM`)
   - Timezone: `Z`/`z` → UTC; `+HH:MM` → positive offset (subtracted to convert to UTC); `-HH:MM` → negative offset (added); no suffix → treated as UTC
   - Date-time delimiter accepts `T`, `t`, or space
   - Validates: month 1-12, day 1-31, hour 0-23, minute 0-59, second 0-59, `ymd.ok()` for calendar validity
   - **Reading a date-only string** (e.g., `"2024-06-15"` without time) into a `time_point` must produce a parse error — `time_point` requires both date and time components

4. **TOML `std::chrono::year_month_day` support** (Local Date):
   - **Write format**: `YYYY-MM-DD` (10 characters, zero-padded, no quotes)
   - **Read format**: parses `YYYY-MM-DD`, validates ranges, checks `ymd.ok()` — invalid dates like `2024-02-30` must produce a parse error; valid leap years like `2024-02-29` must succeed

5. **TOML `std::chrono::hh_mm_ss<Duration>` support** (Local Time):
   - **Write format**: `HH:MM:SS[.fraction]` — fractional precision follows the same rules as time_point (seconds precision → no fraction, milliseconds → 3 digits, etc.), no quotes
   - **Read format**: `HH:MM[:SS[.fraction]]` — seconds are optional, fractional seconds up to 9 digits scaled to nanoseconds then `duration_cast` to the `hh_mm_ss`'s precision
   - Validates: hour 0-23, minute 0-59, second 0-59 — invalid values (e.g., hour 25, minute 60) must produce parse errors

6. **TOML set container support**: `std::set<T>` and `std::unordered_set<T>` must be deserializable from TOML arrays. Reading a TOML array with duplicates into a `std::set` should deduplicate (e.g., `[1, 2, 2, 3]` → set of size 3). Write side: sets serialize as TOML arrays using the same format as `std::vector` — elements separated by `", "` (comma followed by a space), e.g., `[1, 2, 3]`. `std::set` elements are written in their natural iteration order (ascending). Reading `[]` into a pre-populated set must clear it.

---

## Target 5: Linear Search Option

For embedded systems and binary-size-sensitive environments, the per-type 256-byte hash tables used for JSON field lookup contribute significant binary bloat. We need a compile-time option that replaces hash-based lookup with a simple O(N) linear search through known keys — faster for small structs (< ~8 fields) due to cache effects, and much smaller in binary size.

After implementation, users can define a custom options struct inheriting from `glz::opts` with `bool linear_search = true` and pass it to `glz::read<my_opts{}>()` to use linear search for all struct field and enum lookups.

### Requirements

1. **Compile-time option detection** (`glaze/core/opts.hpp`): A `consteval bool check_linear_search(auto&& Opts)` function that checks if the given opts struct has a `linear_search` field (via `requires { Opts.linear_search; }`) and returns its value if present, otherwise `false`. This follows the same pattern used for other custom options in glaze.

2. **Linear key decode**: When `check_linear_search(Opts)` is true, JSON object field lookup must use an alternative to hash-based lookup that does not require per-type hash tables. The alternative must correctly match JSON key strings to the type's known fields and return the matching field index, or signal "not found" if no key matches.

3. **Field dispatch integration**: The linear search path must integrate into the existing JSON object parser so that field values are dispatched to the correct member. When linear search is active, the binary size overhead of per-type hash infrastructure must be eliminated.

4. **Enum linear search**: Enum deserialization must also support the linear search path — when active, enum key lookup uses the same linear scan approach. An unrecognized enum string must produce `error_code::unexpected_enum`.

5. **Compatibility**: Linear search must produce identical parse results as the default hash-based lookup for all valid inputs. Unknown key handling (`error_on_unknown_keys`) must work correctly — when `error_on_unknown_keys` is true and an unknown key is encountered, it must produce `error_code::unknown_key`, consistent with the default behavior. Const field handling, meta skip functions, and partial read must all work correctly with linear search enabled.

6. **Custom opts pattern**: The option is not a field in `glz::opts` itself — users define a custom struct inheriting from `glz::opts` with the field:
   ```cpp
   struct my_opts : glz::opts {
      bool linear_search = true;
   };
   glz::read<my_opts{}>(obj, json);
   ```

---

## Completion Criteria

- All new classes and functions importable from their documented header paths
- Existing serialization/deserialization APIs remain backward compatible
- `write_json`, `read_json` transparently support streaming buffers alongside existing buffer types
- TOML datetime values written without quotes (native TOML format)
- Linear search produces identical results to hash-based lookup for valid inputs
