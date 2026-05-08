# High-Performance Serialization Library RPC and Serialization Enhancement Roadmap

## Overview

This library is a header-only C++23 framework for extremely fast JSON (and binary) serialization and deserialization, with built-in support for RPC protocols and compile-time reflection. Its development is progressively expanding from pure serialization into a full-featured RPC infrastructure with protocol-agnostic registries, zero-copy message handling, and plugin extensibility.

---

## Goals

Our primary goal for this release is to build out a complete, production-grade RPC layer. The centerpiece is **JSON RPC 2.0 protocol support** in the registry, enabling standard JSON-based remote procedure calls alongside the existing binary REPE protocol. To support this and future protocols efficiently, we plan to introduce a **zero-copy REPE message handling architecture** — replacing the current copy-heavy message-passing model with view-based parsing and direct-to-buffer response building. These two capabilities work together: the zero-copy primitives serve as the foundation on which both REPE and JSON RPC registries operate.

Alongside the protocol work, we are introducing a **standardized C ABI plugin interface** for REPE, enabling dynamic plugin systems that work across compilers and languages. This requires a supporting **REPE buffer serialization API** for converting messages to and from wire format without requiring socket infrastructure. A **thread-safe buffer pool** utility rounds out the infrastructure, providing efficient buffer reuse for concurrent server workloads.

In parallel, two independent serialization improvements are ready to land: an **indexed `rename_key` API** for compile-time key transformation based on member type information, and a **`skip_null_members_on_read` option** that preserves existing values when reading null fields from JSON.

The following capabilities are planned for this release:

- **Target 1: JSON RPC 2.0 Registry** — Standard JSON-based remote procedure call protocol support with object merging
- **Target 2: REPE Buffer API** — Wire-format serialization and deserialization utilities for the REPE protocol
- **Target 3: Zero-Copy REPE Handling** — View-based request parsing and direct response building to eliminate copies
- **Target 4: REPE Plugin Interface** — ABI-stable C plugin interface with C++ helper for building REPE plugins
- **Target 5: Indexed rename_key API** — Compile-time key transformation using member type information
- **Target 6: Null-Tolerant JSON Reading** — Inheritable option to skip null values during deserialization
- **Target 7: Thread-Safe Buffer Pool** — RAII-based buffer management with configurable pool limits

---

## Target 1: JSON RPC 2.0 Registry

The existing registry supports the REPE binary protocol, but many clients and tools speak JSON RPC. Rather than requiring a separate server implementation, we want the same `registry` template to support the [JSON RPC 2.0 specification](https://www.jsonrpc.org/specification) as an alternative protocol, enabling standard JSON-based remote procedure calls against the same registered objects.

A user should be able to create a `registry` parameterized with the JSON RPC protocol constant, register one or more API objects (including merged object groups), and call methods via JSON RPC request strings — receiving JSON RPC response strings in return.

### Requirements

1. **Protocol constant**: A new constant `JSONRPC` (value `30200`) must be defined in the options header (alongside existing protocol constants like `REPE`), importable from the core options namespace.

2. **Registry template with JSONRPC protocol**: `registry<Opts, JSONRPC>` must support the same `on()` registration interface as the REPE registry:
   - `on(T& value)` — registers all public members, functions, and member functions of `T` as JSON RPC endpoints
   - Nested objects register with path-separated method names (e.g., `"outer/inner/method"`)
   - The root endpoint (empty method `""`) returns the entire registered object as JSON

3. **`call(std::string_view json_request) -> std::string`**: The primary entry point for JSON RPC:
   - Parses the incoming JSON string as either a single request object or a batch (JSON array)
   - Returns a JSON RPC 2.0 compliant response string
   - **Single requests**: Returns a response object with `"jsonrpc":"2.0"`, `"result"` or `"error"`, and the matching `"id"`
   - **Batch requests**: Returns a JSON array of response objects (one per non-notification request); notifications in the batch produce no response entry
   - **Notifications**: Requests where `"id"` is `null` or the `"id"` field is missing entirely are notifications — they execute the method but return an empty string (not a JSON object)

4. **Method dispatch**:
   - **Reading a variable**: A request with only `"method"` (no `"params"`) reads the named field and returns its value as `"result"`
   - **Writing a variable**: A request with `"method"` and `"params"` writes `"params"` to the named field and returns `"result":null`
   - **Calling a no-param function**: A request with `"method"` targeting a `std::function<R()>` calls it and returns `"result"` with the return value; void functions return `"result":null`
   - **Calling a function with params**: A request with `"method"` and `"params"` targeting a `std::function<R(P)>` deserializes `"params"` into the parameter type and calls the function
   - **Member functions**: Work like standalone functions but registered under the member function name; `void` return → `"result":null`
   - **Custom endpoints**: Endpoints registered via `glz::custom<&T::setter, &T::getter>` with a custom name work for both read and write

5. **ID handling**: The `"id"` field can be an integer, a string, or `null`. All id types must be preserved exactly in the response.

6. **Error handling** (standard JSON RPC 2.0 error codes):
   - `-32700` (Parse error): Input is not valid JSON
   - `-32600` (Invalid Request): Missing `"jsonrpc":"2.0"`, or empty batch `[]`
   - `-32601` (Method not found): `"method"` does not match any registered endpoint
   - `-32602` (Invalid params): `"params"` cannot be deserialized into the expected type
   - `-32603` (Internal error / Server error): An exception is thrown during method execution; the exception's `what()` message appears in the error `"message"` field
   - Error responses must always be valid JSON (special characters in error messages must be properly escaped)
   - Error responses include `"id"` matching the request (or `null` if the id could not be parsed)

7. **`glz::merge` support**: The registry must accept `glz::merge{obj1, obj2, ...}` via `on(glz::merge<Ts...>&)`. This presents all members of the merged objects as top-level endpoints. Reading the root endpoint (`""`) returns a merged JSON object containing all members. Writing to the merged root is not supported and must return an error with a message containing `"not supported"`.

### Usage scenario

```cpp
struct api { int counter = 0; std::string greet() { return "Hello"; } };
registry<opts{}, JSONRPC> server{};
api a{};
server.on(a);
auto resp = server.call(R"({"jsonrpc":"2.0","method":"greet","id":1})");
// resp contains: {"jsonrpc":"2.0","result":"Hello","id":1}
```

---

## Target 2: REPE Buffer API

The existing REPE implementation works through socket-based helpers, but many use cases (plugins, in-process routing, testing) need to work with REPE messages as byte buffers without socket infrastructure. This target introduces buffer-based serialization and deserialization utilities for REPE messages.

The API should allow creating REPE messages, serializing them to contiguous byte buffers, deserializing them back, and performing lightweight header-only operations for routing and validation.

### Requirements

1. **Header finalization** — `finalize_header(message& msg)`: Sets the header's `query_length`, `body_length`, and `length` fields based on the current `msg.query` and `msg.body` contents. `length` equals `sizeof(header) + query.size() + body.size()`.

2. **Error encoding/decoding**:
   - `encode_error(error_code ec, message& msg)`: Sets `msg.header.ec` to `ec` and clears `msg.body`
   - `encode_error(error_code ec, message& msg, error_message)`: Sets `msg.header.ec` to `ec`. If `error_message` is non-empty, sets `msg.body` to the error message and updates `msg.header.body_length`; if empty, leaves `msg.body` unchanged
   - `decode_error(message& msg) -> std::string`: Returns `"no error"` when `msg.header.ec` is `none`; otherwise returns a string containing `"REPE error"` and the body content (if present)

3. **Buffer serialization**:
   - `to_buffer(const message& msg) -> std::string`: Serializes the message (header + query + body) into a contiguous string. The header occupies the first `sizeof(header)` bytes, followed by query bytes, then body bytes.
   - `to_buffer(const message& msg, std::string& buffer)`: Same but writes into an existing buffer

4. **Buffer deserialization**:
   - `from_buffer(std::string_view data, message& msg) -> error_code`: Deserializes a buffer back into a message. Returns `invalid_header` if the buffer is smaller than `sizeof(header)` or the magic bytes don't match `repe_magic` (0x1507). Returns `version_mismatch` if the version byte is wrong. Returns `invalid_body` if the buffer is truncated (smaller than header.length). Returns `none` on success.
   - `from_buffer(const char* data, size_t size, message& msg) -> error_code`: Pointer/size overload

5. **Header-only parsing** (for routing without full deserialization):
   - `parse_header(std::string_view data, header& hdr) -> error_code`: Parses only the header from a buffer. Same validation as `from_buffer` but does not extract query or body.
   - `parse_header(const char* data, size_t size, header& hdr) -> error_code`: Pointer/size overload

6. **Query extraction**:
   - `extract_query(std::string_view data) -> std::string_view`: Extracts the query string from a serialized buffer without full deserialization. Returns empty string_view if the buffer is too small, has invalid magic, or the query would extend past the buffer.
   - `extract_query(const char* data, size_t size) -> std::string_view`: Pointer/size overload

7. **Zero-copy span helpers**:
   - `is_notify(std::span<const char> data) noexcept -> bool`: Returns true if the notify flag is set in the header. Returns false if the buffer is too small.
   - `extract_id(std::span<const char> data) noexcept -> uint64_t`: Returns the id from the header. Returns 0 if the buffer is too small.
   - `validate_header_only(std::span<const char> data) noexcept -> error_code`: Validates magic and version bytes without extracting payload. Returns `invalid_header` if too small or wrong magic, `version_mismatch` if version is wrong, `none` on success.

8. **Error response generation**:
   - `encode_error_buffer(error_code ec, std::string& buffer, error_message, uint64_t id = 0)`: Creates a complete serialized REPE error response directly in `buffer`, setting the error code, message body, and id in the header. If `error_message` is empty, no body is written and `buffer` contains only the serialized header (i.e., `buffer.size() == sizeof(header)`).
   - `make_error_response(error_code ec, std::string_view message, uint64_t id = 0) -> std::string`: Convenience function that returns a serialized error response as a new string.

9. **Message decoding with error check**:
   - `decode_message(T& value, message& msg) -> std::optional<std::string>`: If `msg.header.ec` is not `none`, returns the decoded error string. Otherwise deserializes `msg.body` as JSON into `value`; returns `std::nullopt` on success or an error string if deserialization fails.

10. **Magic constant**: `repe_magic` must be defined as `inline constexpr uint16_t repe_magic = 0x1507` and used by default in new `header` instances (i.e., `header{}.spec == repe_magic`).

All functions live in the `glz::repe` namespace. The buffer format is: `[header bytes][query bytes][body bytes]`.

### Usage scenario

```cpp
repe::message msg{};
msg.query = "/api/users";
msg.body = R"({"name":"Alice"})";
repe::finalize_header(msg);

std::string wire = repe::to_buffer(msg);
// Send wire over network, then on the receiving side:
repe::message restored{};
auto ec = repe::from_buffer(wire, restored);
// restored.query == "/api/users", restored.body == R"({"name":"Alice"})"
```

---

## Target 3: Zero-Copy REPE Handling

The current REPE message handling copies data between `message` objects at every step — parsing the request creates a full copy, processing it creates another, and building the response creates yet another. For high-throughput servers, this overhead is significant.

This target introduces view-based request parsing and a response builder that writes directly to an output buffer, eliminating intermediate copies. The registry's `call` method gains a new overload that accepts a raw byte span and writes the response into a provided buffer.

### Requirements

1. **`request_view` struct** (in `glz::repe` namespace):
   - Contains: `header hdr{}` (stack copy), `std::string_view query{}`, `std::string_view body{}` — the views point into the original request buffer
   - Methods:
     - `id() const noexcept -> uint64_t`: Returns `hdr.id`
     - `is_notify() const noexcept -> bool`: Returns true if the notify flag is set
     - `error() const noexcept -> error_code`: Returns `hdr.ec`
     - `format() const noexcept -> body_format`: Returns `hdr.body_format`

2. **`parse_result` struct** (in `glz::repe` namespace):
   - Contains: `request_view request{}`, `error_code ec{error_code::none}`
   - `explicit operator bool() const noexcept`: Returns true when `ec == error_code::none`
   - Validation: checks buffer size ≥ `sizeof(header)`, magic == `repe_magic`, version == 1, and buffer contains complete query + body

3. **`parse_request(std::span<const char> buffer) noexcept -> parse_result`**: Parses a raw byte buffer into a `parse_result`. On success, `request.query` and `request.body` are views into the original buffer (zero-copy). On failure, `ec` is set to the appropriate error code (`invalid_header`, `version_mismatch`, or `invalid_body`).

4. **`response_builder` class** (in `glz::repe` namespace):
   - Constructable from `std::string& buffer` (writes directly to the provided buffer)
   - `reset(uint64_t id = 0) noexcept`: Prepares for a new response with the given id
   - `reset(const request_view& request) noexcept`: Copies the id from the request
   - `set_error(error_code ec, std::string_view error_message = {})`: Sets an error response. The `error_message` is written verbatim as a raw UTF-8 string into the response body, and the header's `ec` field is set to the provided error code.
   - `fail(error_code ec, std::string_view error_message = {}) -> bool`: Sets error and returns `true` (convenience for early-return patterns)
   - `set_body_raw(std::string_view body, body_format fmt = body_format::JSON)`: Sets the response body from a raw string view
   - `view() const noexcept -> std::string_view`: Returns a view of the complete serialized response
   - `empty() const noexcept -> bool`: Returns true if no response has been built yet
   - `clear() noexcept`: Resets the builder for reuse
   - The response is a complete REPE message in wire format (header + query + body), written directly into the buffer

5. **`state_view` struct** (in `glz::repe` namespace):
   - Contains: `const request_view& in`, `response_builder& out`
   - `notify() const noexcept -> bool`: Delegates to `in.is_notify()`
   - `has_body() const noexcept -> bool`: Returns true if `in.body` is not empty

6. **Zero-copy read/write helpers**:
   - `read_params<Opts>(Value&&, state_view&)`: Deserializes `state.in.body` into Value
   - `write_response<Opts>(Value&&, state_view&)`: Serializes Value into the response body (skipped if notification)
   - `write_response<Opts>(state_view&)`: Writes a null/empty response body (skipped if notification)

7. **Registry zero-copy call** (REPE protocol only): `registry::call(std::span<const char> request, std::string& response_buffer)`:
   - Parses the request via `parse_request`
   - Dispatches to the registered procedure
   - Writes the response directly into `response_buffer`
   - If the method is not found, writes an error response with `error_code::method_not_found`
   - If the request is a notification (regardless of whether the method is found), `response_buffer` is left unchanged — no bytes are written
   - If the request buffer is invalid, writes an error response with the appropriate error code
   - Preserves the request id in the response

### Usage scenario

```cpp
// Server-side zero-copy call handling
auto request_data = receive_bytes(); // raw REPE bytes from client
std::string response_buf;
registry.call(std::span<const char>{request_data}, response_buf);
send_bytes(response_buf); // response written directly, no intermediate copies
```

---

## Target 4: REPE Plugin Interface

To enable dynamic plugin systems that work across compiler boundaries, we need a standardized C ABI for REPE plugins. A plugin is a shared library that exposes a set of C functions conforming to a versioned interface. A C++ helper makes it easy to implement plugins using the existing `registry`.

### Requirements

1. **C header (`plugin.h`)** — pure C, no C++ constructs:
   - `#define REPE_PLUGIN_INTERFACE_VERSION 3`
   - `repe_buffer` struct: `{ const char* data; uint64_t size; }`
   - `repe_result` enum: `REPE_OK = 0`, `REPE_ERROR_INIT_FAILED = 1`, `REPE_ERROR_ALREADY_INITIALIZED = 2`
   - `repe_plugin_data` struct: `{ const char* name; const char* version; const char* root_path; }`
   - Declared (not defined) plugin export functions:
     - `repe_plugin_info() -> const repe_plugin_data*` (required)
     - `repe_plugin_init() -> repe_result` (optional)
     - `repe_plugin_shutdown() -> void` (optional)
     - `repe_plugin_call(const char* request, uint64_t request_size) -> repe_buffer` (required)

2. **C++ plugin helper** (`plugin_helper.hpp`, in `glz::repe` namespace):
   - `plugin_response_buffer`: A `thread_local std::string` used to store plugin responses
   - `plugin_error_response(error_code ec, std::string_view error_msg, uint64_t id = 0)`: Creates a serialized REPE error response in `plugin_response_buffer`, using `encode_error_buffer` from the buffer API. Default `id` is 0.
   - `plugin_call(Registry& registry, const char* request, uint64_t request_size) -> repe_buffer`: Routes a REPE request through the registry and returns the serialized response. Returns an error response for invalid request buffers (e.g., malformed header). The returned `repe_buffer` points into `plugin_response_buffer` and is valid until the next `plugin_call` on the same thread.
   - Thread safety: Each thread has its own `plugin_response_buffer`, so concurrent `plugin_call` invocations on different threads are safe

### Usage scenario

```cpp
// In a plugin shared library (.so/.dll):
static glz::registry<> my_registry;
extern "C" repe_buffer repe_plugin_call(const char* req, uint64_t size) {
    return glz::repe::plugin_call(my_registry, req, size);
}
```

---

## Target 5: Indexed rename_key API

The library currently supports renaming JSON keys via string-returning `rename_key` in `glz::meta`. However, there's no way to make renaming decisions based on the *type* of each member — for example, automatically using enum type names as JSON keys for enum-typed fields while keeping other field names unchanged.

This target introduces an indexed variant of `rename_key` that receives the member index as a template parameter, enabling compile-time inspection of each member's type.

### Requirements

1. **`member_type_t<T, Index>`**: A type alias that resolves to the type of the member at the given index in struct `T` (after `std::remove_cvref_t`). This enables `rename_key` implementations to branch on member type at compile time (e.g., `if constexpr (std::is_enum_v<member_type_t<T, Index>>)`).

2. **Indexed `rename_key` detection**: Detected when `glz::meta<T>` has a `template <size_t Index> static constexpr auto rename_key()` that returns something convertible to `std::string_view`. This has lower priority than existing string-based `rename_key` overloads.

3. **Member name resolution**: When a type has an indexed `rename_key`, the serialization system calls `meta<T>::template rename_key<I>()` for each member index `I` to determine its JSON key name. The returned value replaces the default member name.

4. **Typical usage patterns** (all must work correctly):
   - Return `glz::name_v<MemberType>` for enum types to use the fully-qualified enum type name (e.g., `"mylib::MyEnum"`) as the JSON key
   - Return the unqualified type name from `glz::name_v<MemberType>` (e.g., `"MyEnum"` instead of `"mylib::MyEnum"`) as the JSON key
   - Return a compile-time string literal to rename a specific member (e.g., `"X"` for member `"x"`)
   - Return `glz::member_nameof<Index, T>` to keep the original name for non-matching members

### Usage scenario

```cpp
// Automatically use enum type names as JSON keys
struct Config { int count{}; MyEnum mode{}; };
// With indexed rename_key: {"count":0,"MyEnum":"First"} instead of {"count":0,"mode":"First"}
```

---

## Target 6: Null-Tolerant JSON Reading

When reading JSON into C++ objects, encountering a `null` value for a non-optional field currently produces a parse error. In many real-world APIs, null simply means "not provided" and the existing default value should be preserved. This target introduces an inheritable compile-time option to skip null values during deserialization.

### Requirements

1. **`skip_null_members_on_read` inheritable option**: Enabled by defining a custom options struct that inherits from `glz::opts` and adds `bool skip_null_members_on_read = true`. The library detects this option at compile time.

2. **Behavior when enabled**: During JSON object reading, if a field's value is the literal `null`, the parser skips it without modifying the corresponding C++ member. The member retains whatever value it had before `read` was called. This works for:
   - String fields (preserve existing string)
   - Integer fields (preserve existing int)
   - Floating-point fields (preserve existing double)
   - Nested object fields: both when a nested struct field's value is `null` (the entire nested object is preserved) and when fields *inside* a nested object are `null` (the null-skip behavior applies recursively)
   - Multiple null fields in a single object

3. **Behavior when disabled** (default): The existing behavior is unchanged — reading `null` into a non-optional type produces a parse error. Reading `null` into an `std::optional<T>` resets it to `std::nullopt`.

4. **Interaction with optional fields**: When enabled, `std::optional<T>` fields also skip null (preserving the existing value) rather than resetting to `std::nullopt`. When disabled, optional fields reset on null as before.

5. **Edge cases**:
   - Empty string `""` is not null and should be read normally
   - Whitespace around `null` (e.g., `"key": null ,`) is handled correctly

### Usage scenario

```cpp
struct Config { std::string name = "default"; int timeout = 30; };
struct skip_null_opts : glz::opts { bool skip_null_members_on_read = true; };
Config cfg{};
cfg.name = "MyApp";
glz::read<skip_null_opts{}>(cfg, R"({"name":null,"timeout":60})");
// cfg.name is still "MyApp" (null was skipped), cfg.timeout is 60
```

---

## Target 7: Thread-Safe Buffer Pool

High-throughput servers (especially coroutine-based) need to minimize memory allocations. A buffer pool allows borrowing pre-allocated `std::string` buffers and automatically returning them when done, with RAII semantics.

### Requirements

1. **`buffer_pool` class** (in `glz` namespace):
   - Constructor: `buffer_pool(size_t max_buffers = 1024, size_t max_buffer_size = 1024 * 1024) noexcept`
   - `borrow() -> scoped_buffer`: Returns a RAII handle to a buffer. If the pool has available buffers, reuses one (clearing its contents); otherwise allocates a new one. The buffer is cleared (`clear()`) before being handed out.
   - `size() const noexcept -> size_t`: Number of available buffers currently in the pool
   - `max_size() const noexcept -> size_t`: Maximum number of buffers the pool will retain
   - `max_buffer_size() const noexcept -> size_t`: Maximum size of an individual buffer before it gets shrunk on return

2. **`scoped_buffer` nested class** (move-only):
   - Default-constructable to an invalid state (`operator bool` returns false); can serve as a target for move assignment
   - `value() noexcept -> std::string&`: Access the underlying buffer
   - `operator->() noexcept -> std::string*`: Pointer-style access
   - `operator*() noexcept -> std::string&`: Dereference access
   - `explicit operator bool() const noexcept`: Returns true if holding a valid buffer
   - On destruction: returns the buffer to the pool. If the buffer's capacity exceeds `max_buffer_size`, calls `shrink_to_fit` before returning. If the pool is already at `max_size`, the buffer is deallocated instead.
   - Move construction and move assignment transfer ownership; the moved-from handle becomes invalid (`operator bool` returns false)
   - Copy construction and copy assignment are deleted

3. **Thread safety**: All pool operations (`borrow`, return-on-destruction) must be thread-safe. Multiple threads can safely borrow and return buffers concurrently.

### Usage scenario

```cpp
glz::buffer_pool pool{};
auto buf = pool.borrow();   // RAII handle
buf.value().resize(1024);   // use the buffer
// buf is automatically returned to the pool when it goes out of scope
```

---

## Completion Criteria

- All new types, functions, and classes are defined in their documented namespaces and includable from the appropriate headers
- The registry supports both REPE (binary) and JSONRPC (JSON) protocols through the same template interface
- Zero-copy REPE handling works end-to-end: parse request → dispatch → build response, all without intermediate message copies
- Plugin interface is ABI-stable (C header) with versioning
- Existing serialization APIs remain unchanged (backward compatibility)
- All new compile-time options work as inheritable options (not added to the base `opts` struct)
