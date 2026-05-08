# RPC Framework Configuration, Detection & API Modernization Roadmap

## Overview

This project is a high-performance, extensible RPC framework for Go, designed to support multiple transport protocols (Thrift, Protobuf, gRPC) and provide production-grade features such as service discovery, load balancing, circuit breaking, and observability. The framework is evolving toward a more modular architecture with externalized configuration management and extensible protocol handling.

---

## Goals

Our primary goal for this release is to introduce a set of **configuration value items** that integrate the framework's retry, circuit breaker, timeout, and rate limiting settings with an external configuration management system. These four item types share a common interface (`ConfigValueItem`) and follow the same patterns for JSON deserialization, deep copying, and equality comparison, forming the backbone of dynamic configuration support.

In parallel, we plan to **refactor the protocol detection server** from a hardcoded HTTP/2 detection mechanism to a general-purpose, extensible framework that allows registering arbitrary protocol detectors. This is a significant architectural improvement that decouples protocol-specific logic from the detection infrastructure. Additionally, we will **migrate the stats/tracing utilities** from an internal package to the public `rpcinfo` package, making `TraceController`, `Record`, and related functions available to extended repositories. The error handler API will also be updated to receive request context for richer error processing.

Several independent improvements are also planned: a **Thrift reflection registry** for IDL descriptor information, a **gRPC header metadata API** for extracting header information from context without explicit setup, and **codec/header improvements** including byte type support in generic Thrift writing and type-safe header flag handling.

The following capabilities are planned for this release:

- **Target 1: Configuration Value Items** — Introduce four typed configuration items for integration with an external configuration management system
- **Target 2: Protocol Detection Framework** — Refactor the server-side protocol detection to support registering custom protocol detectors
- **Target 3: Public Stats API & Error Handler Enhancement** — Migrate tracing and stats utilities to a public package and add context to error handling
- **Target 4: Thrift Reflection Registry** — Provide a global registry for IDL file descriptors to support runtime reflection
- **Target 5: gRPC Header Metadata API** — Add a public API to retrieve gRPC header metadata from context
- **Target 6: Generic Codec & Header Improvements** — Fix byte type handling in generic Thrift writing and improve TTheader flag type safety

---

## Target 1: Configuration Value Items

The framework currently has runtime configuration types for retry policies, circuit breakers, RPC timeouts, and rate limiters, but these types exist in isolation—they cannot be managed through an external configuration center. We plan to introduce wrapper types that implement the `ConfigValueItem` interface (from `github.com/cloudwego/configmanager/iface`), enabling each configuration type to be dynamically loaded from JSON, deep-copied safely, and compared for equality. This is the foundation for connecting the framework's configuration to systems like etcd, Consul, or proprietary configuration centers.

A typical usage pattern: a configuration center pushes a JSON blob like `{"rpc_timeout_ms": 2000, "conn_timeout_ms": 100}`, the framework deserializes it into an `RPCTimeout` object via `NewRPCTimeout`, compares it to the current config with `EqualsTo`, and applies it if different.

### Requirements

1. **Circuit Breaker Config Item** (`pkg/circuitbreak/item_circuit_breaker.go`):
   - Define a type `CBConfigItem` implementing `iface.ConfigValueItem`, wrapping the existing circuit breaker configuration for management through an external configuration center
   - Define a constant `TypeCircuitBreaker` of type `iface.ItemType` with value `"cb_config"`
   - `CopyDefaultCBConfig() iface.ConfigValueItem` — returns a deep copy of the default circuit breaker configuration as a `*CBConfigItem`
   - `NewCBConfig` — a package-level `var` with signature `func(json.RawMessage) (iface.ConfigValueItem, error)` that deserializes a `*CBConfigItem` from JSON. The JSON schema follows the existing circuit breaker config fields (e.g., `{"enable": true, "err_rate": 0.3, "min_sample": 100}`)
   - `DeepCopy() iface.ConfigValueItem` — returns an independent deep copy of the circuit breaker configuration
   - `EqualsTo(other iface.ConfigValueItem) bool` — returns `true` if `other` represents the same circuit breaker configuration

2. **Limiter Config Item** (`pkg/limiter/item_limiter.go`):
   - Define a new struct `LimiterConfig` implementing `iface.ConfigValueItem`
   - Fields: `ConnectionLimit int64` (JSON tag `"connection_limit"`), `QPSLimit int64` (JSON tag `"qps_limit"`)
   - Define a constant `TypeLimiter` of type `iface.ItemType` with value `"limiter_config"`
   - Default configuration: zero values for both fields (meaning no limit)
   - `NewLimiterConfig` — a package-level `var` with signature `func(json.RawMessage) (iface.ConfigValueItem, error)` for JSON deserialization into a `*LimiterConfig`
   - `CopyDefaultLimitConfig() iface.ConfigValueItem` — returns a deep copy of the default limiter configuration
   - `DeepCopy() iface.ConfigValueItem` — returns an independent deep copy of the limiter configuration
   - `EqualsTo(item iface.ConfigValueItem) bool` — returns `true` if `item` represents the same limiter configuration

3. **Retry Config Item** (`pkg/retry/item_retry.go`):
   - Define a new struct `RetryConfig` implementing `iface.ConfigValueItem`
   - Field: `Config *Policy` (JSON tag `"config"`), wrapping the existing `Policy` type
   - Define a constant `TypeRetry` of type `iface.ItemType` with value `"retry_config"`
   - Default configuration: an empty `Policy`
   - `NewRetryConfig` — a package-level `var` with signature `func(json.RawMessage) (iface.ConfigValueItem, error)` for JSON deserialization into a `*RetryConfig`
   - `CopyDefaultRetryConfig() iface.ConfigValueItem` — returns a deep copy of the default retry configuration
   - `DeepCopy() iface.ConfigValueItem` — returns an independent deep copy of the retry configuration
   - `EqualsTo(other iface.ConfigValueItem) bool` — returns `true` if `other` represents the same retry configuration

4. **RPC Timeout Config Item** (`pkg/rpctimeout/item_rpc_timeout.go`):
   - Define a new struct `RPCTimeout` implementing both `iface.ConfigValueItem` and `rpcinfo.Timeouts`
   - Fields: `RPCTimeoutMS int` (JSON tag `"rpc_timeout_ms"`), `ConnTimeoutMS int` (JSON tag `"conn_timeout_ms"`)
   - Define a constant `TypeRPCTimeout` of type `iface.ItemType` with value `"rpc_timeout"`
   - Default values: `RPCTimeoutMS: 1000`, `ConnTimeoutMS: 50`
   - `NewRPCTimeout` — a package-level `var` with signature `func(json.RawMessage) (iface.ConfigValueItem, error)` for JSON deserialization into an `*RPCTimeout`
   - `CopyDefaultRPCTimeout() iface.ConfigValueItem` — returns a deep copy of the default timeout configuration
   - `DeepCopy() iface.ConfigValueItem` — returns an independent deep copy of the timeout configuration
   - `EqualsTo(other iface.ConfigValueItem) bool` — returns `true` if `other` represents the same timeout configuration
   - `RPCTimeout() time.Duration` — returns the RPC timeout as a `time.Duration` (millisecond precision)
   - `ConnectTimeout() time.Duration` — returns the connection timeout as a `time.Duration` (millisecond precision)
   - `ReadWriteTimeout() time.Duration` — returns the read/write timeout, which equals the RPC timeout

---

## Target 2: Protocol Detection Framework

The current protocol detection server is hardcoded to detect only HTTP/2 (gRPC). When a connection arrives, it checks if the data starts with the gRPC client preface and routes accordingly. This design cannot accommodate additional protocols. We plan to refactor the detection server into a general-purpose framework where any number of protocol detectors can be registered, each implementing a standardized detection interface. The default handler processes requests that no detector matches.

A typical setup: create a detection server factory by passing the default Thrift handler factory and one or more detectable handler factories (e.g., gRPC). When a new connection arrives, the framework iterates over registered detectors, calling `ProtocolMatch` on each. The first detector that returns `nil` (success) handles the connection.

### Requirements

1. **`DetectableServerTransHandler` interface** (in `pkg/remote/trans/detection`):
   - Embeds `remote.ServerTransHandler`
   - Adds method: `ProtocolMatch(ctx context.Context, conn net.Conn) (err error)` — returns `nil` if the connection data matches this handler's protocol, non-nil otherwise

2. **`NewSvrTransHandlerFactory` refactored signature**:
   - Old: `NewSvrTransHandlerFactory(defaultHandlerFactory, http2HandlerFactory remote.ServerTransHandlerFactory)`
   - New: `NewSvrTransHandlerFactory(defaultHandlerFactory remote.ServerTransHandlerFactory, detectableHandlerFactory ...remote.ServerTransHandlerFactory) remote.ServerTransHandlerFactory`
   - When creating transport handlers, factories whose handlers implement `DetectableServerTransHandler` are used for protocol detection; those that don't are logged as warnings and skipped
   - The factory continues to implement `MuxEnabled() bool` returning `false` (unchanged from the existing implementation)

3. **`svrTransHandler` behavior**:
   - `OnRead`: performs protocol detection on first read for a connection — each registered detectable handler's `ProtocolMatch` is checked, and the first handler returning `nil` (match) processes the connection. If no handler matches, the default handler is used. Subsequent reads on the same connection reuse the previously matched handler
   - `SetPipeline(pipeline)`: propagated to all registered detectable handlers and the default handler
   - `SetInvokeHandleFunc(endpoint)`: propagated to all registered handlers (those implementing `remote.InvokeHandleFuncSetter`) and the default handler
   - `GracefulShutdown(ctx context.Context) error`: iterates all registered handlers and the default handler, calling `GracefulShutdown` on those that implement `remote.GracefulShutdown`; returns `nil`

---

## Target 3: Public Stats API & Error Handler Enhancement

The framework's tracing and stats utility functions (`Record`, `CalcEventCostUs`) and the `Controller` type currently live in an internal package, making them inaccessible to extended repositories that need to build custom tracing integrations. We plan to migrate these to the public `pkg/rpcinfo` package, rename `Controller` to `TraceController` for clarity, and add a new `ClientPanicToErr` utility. Additionally, the server error handler will be updated to receive request context.

A typical integration: a custom tracing middleware creates a `TraceController`, appends one or more `stats.Tracer` implementations, then calls `DoStart` at the beginning of an RPC and `DoFinish` at the end. The `Record` function is used within middleware to log individual events (e.g., connection establishment, serialization) against the RPC stats.

### Requirements

1. **`TraceController`** (in `pkg/rpcinfo`):
   - A struct type for managing a collection of `stats.Tracer` instances
   - `Append(col stats.Tracer)` — adds a tracer to the controller
   - `DoStart(ctx context.Context, ri RPCInfo) context.Context` — records `stats.RPCStart`, then calls `Start(ctx)` on each tracer in order, returning the enriched context. Uses a single deferred recover; if any tracer panics, remaining tracers are skipped.
   - `DoFinish(ctx context.Context, ri RPCInfo, err error)` — records `stats.RPCFinish`, sets error on stats if `err != nil`, then calls `Finish(ctx)` on each tracer in **reverse** order. Uses a single deferred recover; if any tracer panics, remaining tracers are skipped.
   - `HasTracer() bool` — returns `true` if there are any tracers

2. **`Record`** function (in `pkg/rpcinfo`):
   - `Record(ctx context.Context, ri RPCInfo, event stats.Event, err error)` — if ctx is nil or `ri.Stats()` is nil, returns immediately. Otherwise records the event with `StatusError` if err is non-nil, or `StatusInfo` if nil.

3. **`CalcEventCostUs`** function (in `pkg/rpcinfo`):
   - `CalcEventCostUs(start, end Event) uint64` — returns 0 if either event is nil or `IsNil()`. Otherwise returns the duration in microseconds.

4. **`ClientPanicToErr`** function (in `pkg/rpcinfo`, new):
   - `ClientPanicToErr(ctx context.Context, panicInfo interface{}, ri RPCInfo, logErr bool) error`
   - Constructs an error message in the format: `"KITEX: client panic, to_service=%s to_method=%s error=%v\nstack=%s"` using `ri.To().ServiceName()`, `ri.To().Method()`, `panicInfo`, and `debug.Stack()`
   - Records the panic in the RPC stats so that `ri.Stats().Panicked()` returns `true`
   - If `logErr` is true, logs the error
   - Returns the error

5. **Error handler context parameter** (`server/option_advanced.go`):
   - `WithErrorHandler` now takes `func(context.Context, error) error` instead of `func(error) error`
   - The error handling middleware passes the request context to the handler function

---

## Target 4: Thrift Reflection Registry

Currently there is no way to access IDL descriptor information at runtime. We plan to introduce a reflection registry that allows generated code to register Thrift IDL file descriptors, and provides query functions to retrieve them. This is the foundation for future IDL introspection capabilities.

A typical integration: generated Thrift code calls `RegisterIDL(descriptorBytes)` at init time to register IDL information. At runtime, other components retrieve descriptors via `GlobalFiles.GetFileDescriptors()` to inspect service definitions.

### Requirements

1. **`Files` struct** (in `pkg/reflection/thrift`, package name `thriftreflection`):
   - A struct that manages a collection of `*reflection.FileDescriptor` (using `github.com/cloudwego/thriftgo/reflection`), keyed by filename
   - `NewFiles() *Files` — constructor, initializes an empty registry
   - `Register(desc *reflection.FileDescriptor)` — registers a descriptor keyed by `desc.Filename`. Thread-safe when called on `GlobalFiles`
   - `GetFileDescriptors() map[string]*reflection.FileDescriptor` — returns the registered descriptors. When called on `GlobalFiles`, returns an independent copy of the map (modifications to the returned map do not affect the registry)

2. **Global registry**:
   - `GlobalFiles *Files` — package-level global instance, initialized with `NewFiles()`. Thread-safe for concurrent access
   - `RegisterIDL(bytes []byte)` — decodes bytes via `reflection.Decode(bytes)` and registers the result on `GlobalFiles`

---

## Target 5: gRPC Header Metadata API

When using gRPC transport, header metadata is received after the first response. Previously, clients had to explicitly use `GRPCHeader()` to set up a pointer in the context before making a call, then read the header from that pointer afterward. We plan to make header metadata automatically available in the context after a call completes, and provide a simple API to retrieve it.

A typical usage: after making a gRPC call, retrieve header metadata with `md := nphttp2.GetHeaderMetadataFromCtx(ctx)` to access server-provided metadata such as request IDs or tracing headers, without needing to set up `GRPCHeader()` beforehand.

### Requirements

1. **`GetHeaderMetadataFromCtx`** function (in `pkg/remote/trans/nphttp2`):
   - `GetHeaderMetadataFromCtx(ctx context.Context) *metadata.MD` — retrieves the gRPC header metadata from the context
   - Returns `nil` if no header metadata has been set in the context
   - The metadata is stored in context using the same key as `GRPCHeader()`, so metadata set via `GRPCHeader()` is also retrievable through this function

2. **Automatic header/trailer context propagation**:
   - When the gRPC client receives response headers, the header metadata should be automatically stored in the context
   - If the user has not called `GRPCHeader()` to pre-set a pointer, header metadata is automatically stored in the context, making it retrievable via `GetHeaderMetadataFromCtx`
   - If the user has called `GRPCHeader()`, the existing pointer is filled directly (backward compatible)
   - Same logic applies to trailer metadata with `GRPCTrailer()`

---

## Target 6: Generic Codec & Header Improvements

Two independent improvements to the codec layer: the generic Thrift writer's `writeInt8` function currently only accepts `int8` values, but Go's `byte` type is `uint8`, causing failures when writing byte values to Thrift I08 fields. Additionally, the TTheader codec's flag handling uses unsafe type assertions that can panic on invalid input.

After these fixes, generic Thrift map writing correctly handles Go `byte` values in I08 fields (e.g., `byte(128)` is written as `int8(-128)`), and TTheader flag operations are resilient to invalid stored types.

### Requirements

1. **`writeInt8` byte support** (`pkg/generic/thrift/write.go`):
   - The `writeInt8` function must accept both `int8` and `uint8` (byte) values
   - For `int8` values: write the value directly
   - For `uint8`/`byte` values: convert to `int8` using standard Go type conversion and write (e.g., `byte(128)` becomes `int8(-128)`)
   - For any other type: return an error indicating the type is unsupported

2. **HeaderFlags type safety** (`pkg/remote/codec/header_codec.go`):
   - `getFlags`: must safely handle the case where the stored value in `message.Tags()[HeaderFlagsKey]` is not of type `HeaderFlags`. In such cases, return zero value instead of panicking
   - `setFlags`: must store flag values in a way that `getFlags` can reliably retrieve them as `HeaderFlags` type

---

## Completion Criteria

- All new types, functions, and interfaces are importable from their documented packages
- Configuration items implement `iface.ConfigValueItem` and support JSON deserialization, deep copy, and equality comparison
- `RPCTimeout` additionally implements `rpcinfo.Timeouts`
- Protocol detection framework supports registering arbitrary protocol detectors via variadic factory parameters
- `TraceController`, `Record`, `CalcEventCostUs`, and `ClientPanicToErr` are accessible from `pkg/rpcinfo`
- `GetHeaderMetadataFromCtx` retrieves gRPC header metadata from context
- Generic Thrift writing handles both `int8` and `byte` types
- TTheader flags are type-safe
- Existing APIs remain backward compatible
