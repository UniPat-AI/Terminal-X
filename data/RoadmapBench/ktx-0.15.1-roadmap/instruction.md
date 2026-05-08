# High-Performance RPC Framework Generic Call Modernization Roadmap

## Overview

This library is a high-performance, extensible RPC framework for Go, supporting both Thrift and gRPC protocols for microservices communication. It provides service registration, load balancing, circuit breaking, retry mechanisms, and streaming capabilities. Its generic call subsystem — the mechanism that allows invoking services without pre-compiled stubs — is the focus of ongoing evolution toward multi-service and streaming support.

---

## Goals

Our primary goal for this release is to modernize the generic call infrastructure. The current generic call system was designed around single-service, request-response (ping-pong) patterns. We plan to introduce a **v2 generic call API** that natively supports multi-service routing and all four streaming modes (unary, client streaming, server streaming, bidirectional streaming). This requires refactoring the `Generic` interface to use dynamic method resolution, introducing new streaming server abstractions, and building a raw binary thrift codec that underpins the v2 API.

To enable this refactoring, several foundational changes must land first: the `ServiceInfo` type needs a context-aware method resolution function (replacing the current string-keyed lookup), and the `Invocation` metadata type needs to carry resolved method-level information — currently it only stores service and method *names*, but downstream components need the full `MethodInfo` to determine handler type, streaming mode, and codec behavior. These infrastructure changes are prerequisites for the v2 API but also improve the framework's internal architecture. Additionally, the `invocation` struct has known data race issues that need thread-safety fixes.

In parallel, we plan to improve error handling for streaming scenarios — adding a new error type for streaming cancellation and structured error constructors for method validation failures — and fix a bug in the generic thrift integer range checking logic.

The following capabilities are planned for this release:

- **Target 1: Streaming Error Types and Method Validation Errors** — New error primitives for streaming cancellation and structured method validation failures
- **Target 2: Raw Binary Thrift Reader/Writer and Integer Range Fix** — Low-level binary thrift codec for raw byte streaming, plus a fix for negative integer truncation checking
- **Target 3: RPCInfo Invocation Enhancement** — Extend invocation metadata to carry method-level info, improve thread safety, and adjust the default transport protocol
- **Target 4: ServiceInfo Generic Method Infrastructure** — Context-aware method resolution type and new constants for the generic call system
- **Target 5: Generic Interface v2 and Streaming Support** — Complete refactoring of the Generic interface, new v2 binary thrift generic, multi-service handler struct, and streaming server abstractions

---

## Target 1: Streaming Error Types and Method Validation Errors

The framework's error system (`pkg/kerrors`) currently has `ErrStreamingProtocol` for streaming protocol errors but lacks an error type for streaming cancellation — a distinct failure mode that occurs when a stream is actively terminated by a peer or due to context cancellation. Additionally, when method routing fails (method doesn't exist in the service, or a non-streaming method is called in a streaming context), there are no standard error constructors that embed service and method names for diagnostics.

This target adds one new error variable and three error constructor functions. After implementation, callers can use `errors.Is(err, ErrStreamingCanceled)` to detect cancellation, and the method validation functions produce consistently formatted diagnostic messages.

### Requirements

1. **`ErrStreamingCanceled`** — A new package-level error variable in `pkg/kerrors/streaming_errors.go`. It is a sentinel error representing the parent type for all streaming canceled errors. Its error message is `"streaming canceled"`. It must be recognizable as a framework error (i.e., `IsKitexError(ErrStreamingCanceled)` returns `true`). Follow the same pattern as the existing `ErrStreamingProtocol` in the same file.

2. **`ErrNonExistentMethod(svcName, method string) error`** — A function in `pkg/kerrors/kerrors.go` that returns an error wrapping `ErrInternalException`. The cause message must follow the format: `"non-existent method, service: {svcName}, method: {method}"`.

3. **`ErrNotStreamingMethod(svcName, method string) error`** — A function in `pkg/kerrors/kerrors.go` that returns an error wrapping `ErrInternalException`. The cause message must follow the format: `"not a streaming method, service: {svcName}, method: {method}"`.

4. **`ErrNotUnaryMethod(svcName, method string) error`** — A function in `pkg/kerrors/kerrors.go` that returns an error wrapping `ErrInternalException`. The cause message must follow the format: `"not a unary method, service: {svcName}, method: {method}"`.

---

## Target 2: Raw Binary Thrift Reader/Writer and Integer Range Fix

The generic call system needs a raw binary thrift codec that can read and write thrift-encoded bytes directly without IDL parsing. This is the low-level building block for the v2 binary thrift generic API (Target 5). The raw codec works at the byte level — writing raw byte slices as thrift payloads and reading raw struct bytes from the wire.

Additionally, there is a bug in the integer range checking logic for thrift generic writes: when a larger signed integer type is downcast to a smaller thrift type (e.g., `int64` value written as `I08`), the current check incorrectly rejects negative values that fit within the target type's signed range. For example, `int32(-1)` should be representable as `I08` (it fits in the range `[-128, 127]`), but the current check fails. After the fix, `int16(-1)` written as `I08` succeeds, `int32(-1)` written as `I08` and `I16` succeeds, and `int64(-1)` written as `I08`, `I16`, and `I32` succeeds.

### Requirements

1. **`RawReaderWriter`** — A new struct in `pkg/generic/thrift/raw.go` that embeds `*RawReader` and `*RawWriter`. Constructor: `NewRawReaderWriter() *RawReaderWriter` returns a `RawReaderWriter` with initialized reader and writer.

2. **`RawWriter`** — A struct implementing the `MessageWriter` interface. Constructor: `NewRawWriter() *RawWriter`. Its `Write` method:
   - If `msg` is `nil`, write a single thrift `STOP` byte (`0x00`) to `out`
   - If `msg` is `[]byte`, write the raw bytes directly to the output buffer without length prefix

3. **`RawReader`** — A struct implementing the `MessageReader` interface. Constructor: `NewRawReader() *RawReader`. Its `Read` method:
   - If `dataLen > 0`, read exactly `dataLen` bytes from `in`
   - If `dataLen == 0`, read the complete struct from the input by skipping one `STRUCT` type, returning the raw bytes as an independent copy that does not reference the input buffer

4. **Integer range fix** in `pkg/generic/thrift/write.go` — Fix the integer range checking logic so that negative values fitting within the target type's signed range are accepted. After the fix:
   - `int16(-1)` written as `I08` succeeds (fits in `[-128, 127]`)
   - `int32(-1)` written as `I08` and `I16` succeeds
   - `int64(-1)` written as `I08`, `I16`, and `I32` succeeds

---

## Target 3: RPCInfo Invocation Enhancement

The RPC metadata system tracks call information through the `Invocation` interface (`pkg/rpcinfo`). Currently, `Invocation` carries package name, service name, method name, streaming mode, and business error — but not the resolved `MethodInfo` for the current call. The v2 generic call system (Target 5) needs `MethodInfo` to be available on the invocation so that downstream components (codecs, handlers) can look up method metadata without re-querying the service registry.

Additionally, the `invocation` struct has data race issues: the business error and extra metadata accessors can be read and written concurrently by different goroutines (e.g., when timeout middleware starts a new goroutine that reads invocation state while the main goroutine is still writing). Finally, the default transport protocol should be changed from `Framed` to `PurePayload` (value `0`).

### Requirements

1. **`Invocation` interface** (`pkg/rpcinfo/interface.go`) — Add a new method `MethodInfo() serviceinfo.MethodInfo` that returns the resolved method info for the current RPC call, or `nil` if not yet set. Place it after the existing `MethodName()` method.

2. **`InvocationSetter` interface** (`pkg/rpcinfo/invocation.go`) — Add a new method `SetMethodInfo(methodInfo serviceinfo.MethodInfo)`.

3. **`invocation` struct implementation** — Implement `MethodInfo()` and `SetMethodInfo()` on the `invocation` struct to satisfy the updated `Invocation` and `InvocationSetter` interfaces. After `SetMethodInfo(mi)`, calling `MethodInfo()` must return `mi`. When the invocation is reset/recycled via `zero()`, `MethodInfo()` must return `nil`.

4. **Thread safety for `BizStatusErr`/`SetBizStatusErr`** — `BizStatusErr()` and `SetBizStatusErr()` must be safe for concurrent read/write from different goroutines without external synchronization. `SetBizStatusErr(nil)` must be valid and cause `BizStatusErr()` to return `nil`. When the invocation is reset/recycled, the business error state must be cleared safely with respect to concurrent readers.

5. **Thread safety for `Extra`/`SetExtra`** — `SetExtra()` and `Extra()` must be safe for concurrent read/write from different goroutines. When the invocation is reset/recycled, the extra metadata must be cleared safely with respect to concurrent access.

6. **`copyInvocation`** (`pkg/rpcinfo/copy.go`) — After copying, the destination invocation must have the same `MethodInfo()`, `StreamingMode()`, and `BizStatusErr()` values as the source. The copy must use thread-safe accessors for the business error.

7. **Default transport protocol** (`pkg/rpcinfo/rpcconfig.go`) — The default transport protocol for newly created RPC configurations must be `PurePayload` (value `0`) instead of `Framed`.

---

## Target 4: ServiceInfo Generic Method Infrastructure

The `ServiceInfo` type (`pkg/serviceinfo`) is the central registry entry for each service. Its method lookup function `MethodInfo(name string)` currently takes only a method name, but the v2 generic call system needs to pass context information (e.g., streaming mode hints for binary generics that have no IDL). The `GenericMethod` field — a function that resolves method info for generic services — also needs the same context parameter.

This target introduces a named function type for the generic method resolver, adds constants that will be used by the generic subsystem, and changes the method resolution signatures to accept `context.Context`.

### Requirements

1. **`GenericMethodFunc` type** — A new named function type in `pkg/serviceinfo/serviceinfo.go`:
   ```go
   type GenericMethodFunc func(ctx context.Context, methodName string) MethodInfo
   ```

2. **New constants** in `pkg/serviceinfo/serviceinfo.go`:
   - `PackageName = "PackageName"` — Key for package name in ServiceInfo.Extra
   - `CombineServiceKey = "combine_service"` — Key indicating a combined (multi-service) service
   - `CombineServiceName = "CombineService"` — Canonical service name for combined services

3. **`ServiceInfo.GenericMethod` field type** — Change from `func(name string) MethodInfo` to `GenericMethodFunc`. This is a breaking change: all code that assigns a function to this field must now accept `(ctx context.Context, methodName string)` as parameters.

4. **`ServiceInfo.MethodInfo()` method signature** — Change from `MethodInfo(name string) MethodInfo` to `MethodInfo(ctx context.Context, name string) MethodInfo`. Update the implementation logic:
   - First try `i.Methods[name]` (direct lookup from the static methods map)
   - If nil and `i.GenericMethod` is set, call `i.GenericMethod(ctx, name)` as fallback
   - Return nil otherwise

---

## Target 5: Generic Interface v2 and Streaming Support

This is the core feature of the release. The `Generic` interface (`pkg/generic`) needs to be refactored from a codec-centric design (where each generic type exposes its payload codec and message reader/writer) to a method-centric design (where each generic type provides a unified method resolver). The current interface has accumulated methods that are either deprecated (`Framed()`) or leak internal codec details (`PayloadCodec()`, `MessageReaderWriter()`). The new design replaces these with two universal methods: `GenericMethod()` for dynamic method resolution and `GetExtra()` for extensible metadata queries.

After this refactoring, the new `BinaryThriftGenericV2` can be implemented — a service-name-aware binary thrift generic that uses the raw reader/writer from Target 2 and supports multi-service routing and streaming. Additionally, a new `ServiceV2` handler struct supports all four call patterns (unary, client streaming, server streaming, bidirectional) with explicit service name routing, and three streaming server interfaces provide type-safe abstractions for server-side stream handling.

### Requirements

1. **`Generic` interface refactoring** (`pkg/generic/generic.go`) — The interface should contain exactly these methods:
   - `Close() error` (from the embedded `Closer` interface — no change)
   - `PayloadCodecType() serviceinfo.PayloadCodec` (no change)
   - `GenericMethod() serviceinfo.GenericMethodFunc` — **NEW**: Returns a function that resolves method info dynamically. For generics with IDL information, the function uses the method name to determine streaming mode and return appropriate method info. For binary generics without IDL, it reads streaming mode from the context (via `internal/generic.GetGenericStreamingMode(ctx)`).
   - `IDLServiceName() string` (no change)
   - `GetExtra(key string) interface{}` — **NEW**: Returns generic-specific metadata by key. Different implementations return different values for different keys (e.g., whether this is a binary generic, whether services should be combined, the package name).

   **Removed methods** (must be deleted from the interface and all implementations):
   - `PayloadCodec() remote.PayloadCodec`
   - `Framed() bool`
   - `GetMethod(req interface{}, method string) (*Method, error)`
   - `MessageReaderWriter() interface{}`

2. **`Method` struct** — Remove the `Name string` field. The struct retains only `Oneway bool` and `StreamingMode serviceinfo.StreamingMode`.

3. **Update all existing `Generic` implementations** — Every type that implements `Generic` (binary thrift, map thrift, JSON thrift, HTTP thrift, JSON protobuf, HTTP protobuf-thrift, binary protobuf) must:
   - Remove implementations of the four deleted methods
   - Add `GenericMethod()` that returns a `serviceinfo.GenericMethodFunc`
   - Add `GetExtra(key string) interface{}` that returns appropriate metadata

4. **`BinaryThriftGenericV2(serviceName string) Generic`** — A new constructor in `pkg/generic/generic.go` that creates a binary thrift generic bound to a specific service name. It uses `thrift.NewRawReaderWriter()` (from Target 2) as its codec. Key behaviors:
   - `PayloadCodecType()` returns `serviceinfo.Thrift`
   - `IDLServiceName()` returns the provided `serviceName`
   - `GenericMethod()` returns a function that, for any method name, returns a non-nil `MethodInfo` (since binary generics accept any method)

5. **`ServiceV2` struct** (`pkg/generic/generic_service.go`) — A new exported struct for multi-service generic call handlers:
   ```
   GenericCall    func(ctx context.Context, service, method string, request interface{}) (response interface{}, err error)
   ClientStreaming func(ctx context.Context, service, method string, stream ClientStreamingServer) (err error)
   ServerStreaming func(ctx context.Context, service, method string, request interface{}, stream ServerStreamingServer) (err error)
   BidiStreaming  func(ctx context.Context, service, method string, stream BidiStreamingServer) (err error)
   ```
   Each handler is optional (may be nil). Unlike the existing `Service` interface, all handlers receive the `service` name as a parameter for multi-service routing.

6. **Streaming server interfaces** (`pkg/generic/streaming.go`) — Three new interfaces for server-side generic streaming:

   - **`ClientStreamingServer`**: `Recv(ctx context.Context) (req interface{}, err error)`, `SendAndClose(ctx context.Context, res interface{}) error`, `SetHeader(hd streaming.Header) error`, `SendHeader(hd streaming.Header) error`, `SetTrailer(hd streaming.Trailer) error`, `Streaming() streaming.ServerStream`

   - **`ServerStreamingServer`**: `Send(ctx context.Context, res interface{}) error`, `SetHeader(hd streaming.Header) error`, `SendHeader(hd streaming.Header) error`, `SetTrailer(hd streaming.Trailer) error`, `Streaming() streaming.ServerStream`

   - **`BidiStreamingServer`**: `Recv(ctx context.Context) (req interface{}, err error)`, `Send(ctx context.Context, res interface{}) error`, `SetHeader(hd streaming.Header) error`, `SendHeader(hd streaming.Header) error`, `SetTrailer(hd streaming.Trailer) error`, `Streaming() streaming.ServerStream`

7. **`ServiceInfoWithGeneric` update** (`pkg/generic/generic_service.go`) — Update the function that creates `ServiceInfo` from a `Generic` instance to use the new API:
   - Populate the `GenericMethod` field using the `Generic` instance's method resolver
   - Populate extra metadata using the `Generic` instance's metadata accessor

---

## Completion Criteria

- All new types, functions, and interfaces are importable from their documented paths
- The `Generic` interface has exactly 5 methods: `Close`, `PayloadCodecType`, `GenericMethod`, `IDLServiceName`, `GetExtra`
- All existing `Generic` implementations compile and satisfy the updated interface
- `BinaryThriftGenericV2("svc").GenericMethod()(ctx, "anyMethod")` returns non-nil `MethodInfo`
- `ErrStreamingCanceled` is recognized as a framework error
- `NewInvocation().MethodInfo()` returns nil; after `SetMethodInfo(mi)` it returns `mi`
- Default transport protocol is `PurePayload` (0), not `Framed`
- `ServiceInfo.MethodInfo(ctx, name)` accepts context as first parameter
- Negative integers pass range checks when downcast to smaller thrift types
- Backward compatibility maintained for all APIs not explicitly changed in this roadmap
