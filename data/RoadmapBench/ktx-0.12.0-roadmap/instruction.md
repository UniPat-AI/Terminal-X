# RPC Framework Streaming Infrastructure Development Roadmap

## Overview

This library is a high-performance Go RPC framework focused on microservice communication. Its development is extending beyond traditional request-response patterns to support streaming protocols, enabling real-time bidirectional data flows alongside its existing RPC capabilities.

---

## Goals

Our primary goal for this release is to establish a complete streaming infrastructure layer based on TTHeader protocol. We plan to introduce a new `streamx` package that defines the core streaming abstraction — interfaces for client and server streams, typed generic wrappers for send/recv operations, and a middleware chain system modeled after the existing endpoint middleware pattern. This core framework is the foundation everything else builds upon.

To make the streaming abstraction concrete, we need a TTHeader-based transport provider. This involves building several foundational components: concurrent-safe container data structures (a pipe, a queue, a stack, and an object pool) for managing stream state and transport resources, and a protocol layer that handles frame encoding/decoding, stream-level error classification, and asynchronous message reading. These lower-level pieces are the engine behind the streaming interfaces.

In parallel, we plan to enhance the generic-call subsystem with a provider option mechanism and a service metadata interface. This allows generic codecs to carry extra metadata (such as whether multiple services are combined) and lets callers configure IDL parse modes and Go-tag handling on a per-provider basis. These improvements are independent of the streaming work and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: StreamX Core Streaming Framework** — Define the core streaming interfaces, typed generic stream wrappers, middleware chains, and provider contracts
- **Target 2: TTStream Container Data Structures** — Build concurrent-safe containers for stream transport: pipe, queue, stack, and object pool
- **Target 3: TTStream Protocol and Error Handling** — Implement frame encoding/decoding, streaming exception hierarchy, and asynchronous stream reader
- **Target 4: Generic Provider Options and ExtraProvider** — Add a metadata interface and option types for configuring generic IDL providers

---

## Target 1: StreamX Core Streaming Framework

The existing RPC framework handles request-response patterns well, but lacks a first-class abstraction for streaming communication — where clients and servers exchange sequences of messages over a persistent connection. Without a unified streaming interface, each transport protocol (gRPC, TTHeader) would need to expose its own streaming API, leading to fragmentation.

This target introduces the `pkg/streamx/` package: a self-contained streaming framework that defines what streams look like, how typed messages flow through them, and how middleware can intercept send/recv operations. After implementation, a user can create a `GenericClientStream[Request, Response]` that wraps any concrete stream, call `Send(ctx, &req)` to dispatch messages through middleware, and `Recv(ctx)` to receive typed responses — all without knowing which transport protocol is underneath.

### Requirements

1. **Header and Trailer metadata types** in `pkg/streamx/header_trailer.go`:
   - `Header` — a type alias for `map[string]string`, used for stream-level metadata sent at the beginning
   - `Trailer` — a type alias for `map[string]string`, used for end-of-stream metadata

2. **Core stream interfaces** in `pkg/streamx/stream.go`:
   - `StreamingMode` — a type alias for `serviceinfo.StreamingMode` (from `pkg/serviceinfo`)
   - Constants re-exported from `serviceinfo`: `StreamingNone`, `StreamingUnary`, `StreamingClient`, `StreamingServer`, `StreamingBidirectional`
   - `Stream` interface — the base streaming interface with two methods:
     - `SendMsg(ctx context.Context, m any) error`
     - `RecvMsg(ctx context.Context, m any) error`
   - `ClientStream` interface — extends `Stream` with `ClientStreamMetadata` and one additional method:
     - `CloseSend(ctx context.Context) error`
   - `ServerStream` interface — extends `Stream` with `ServerStreamMetadata`
   - `ClientStreamMetadata` interface:
     - `Header() (Header, error)`
     - `Trailer() (Trailer, error)`
   - `ServerStreamMetadata` interface:
     - `SetHeader(hd Header) error`
     - `SendHeader(hd Header) error`
     - `SetTrailer(tl Trailer) error`

3. **Typed streaming interfaces** (generics) in the same file:
   - `ServerStreamingClient[Res any]` interface with method `Recv(ctx context.Context) (*Res, error)`; embeds `ClientStream`
   - `ServerStreamingServer[Res any]` interface with method `Send(ctx context.Context, res *Res) error`; embeds `ServerStream`
   - `ClientStreamingClient[Req, Res any]` interface with methods `Send(ctx context.Context, req *Req) error` and `CloseAndRecv(ctx context.Context) (*Res, error)`; embeds `ClientStream`
   - `ClientStreamingServer[Req, Res any]` interface with method `Recv(ctx context.Context) (*Req, error)`; embeds `ServerStream`
   - `BidiStreamingClient[Req, Res any]` interface with methods `Send(ctx context.Context, req *Req) error` and `Recv(ctx context.Context) (*Res, error)`; embeds `ClientStream`
   - `BidiStreamingServer[Req, Res any]` interface with methods `Send(ctx context.Context, res *Res) error` and `Recv(ctx context.Context) (*Req, error)`; embeds `ServerStream`

4. **GenericClientStream and GenericServerStream** — typed wrappers that integrate send/recv middleware:
   - `GenericClientStream[Req, Res any]` struct embedding `ClientStream`, `StreamSendMiddleware`, and `StreamRecvMiddleware`:
     - Constructor: `NewGenericClientStream[Req, Res any](cs ClientStream) *GenericClientStream[Req, Res]`
     - `Send(ctx, *Req) error` — sends through `StreamSendMiddleware` if set, otherwise delegates to `ClientStream.SendMsg`
     - `Recv(ctx) (*Res, error)` — creates a `new(Res)`, receives through `StreamRecvMiddleware` if set, otherwise delegates to `ClientStream.RecvMsg`
     - `CloseAndRecv(ctx) (*Res, error)` — calls `CloseSend` then `Recv`
     - `SendMsg` and `RecvMsg` must also respect middleware when set
     - `SetStreamSendMiddleware(e StreamSendMiddleware)` and `SetStreamRecvMiddleware(e StreamRecvMiddleware)` setters
   - `GenericServerStream[Req, Res any]` struct embedding `ServerStream`, `StreamSendMiddleware`, and `StreamRecvMiddleware`:
     - Constructor: `NewGenericServerStream[Req, Res any](ss ServerStream) *GenericServerStream[Req, Res]`
     - `Send(ctx, *Res) error`, `Recv(ctx) (*Req, error)`, `SendAndClose(ctx, *Res) error` (delegates to `Send`)
     - `SendMsg` and `RecvMsg` must also respect middleware when set
     - Setters: `SetStreamSendMiddleware`, `SetStreamRecvMiddleware`
   - Interface compliance: `GenericClientStream` must satisfy `ServerStreamingClient`, `ClientStreamingClient`, and `BidiStreamingClient`. `GenericServerStream` must satisfy `ServerStreamingServer`, `ClientStreamingServer`, and `BidiStreamingServer`.

5. **Stream middleware types** in `pkg/streamx/stream_middleware.go`:
   - `StreamEndpoint` — function type: `func(ctx context.Context, streamArgs StreamArgs, reqArgs StreamReqArgs, resArgs StreamResArgs) (err error)`
   - `StreamMiddleware` — function type: `func(next StreamEndpoint) StreamEndpoint`
   - `StreamRecvEndpoint` — function type: `func(ctx context.Context, stream Stream, res any) (err error)`
   - `StreamSendEndpoint` — function type: `func(ctx context.Context, stream Stream, req any) (err error)`
   - `StreamRecvMiddleware` — function type: `func(next StreamRecvEndpoint) StreamRecvEndpoint`
   - `StreamSendMiddleware` — function type: `func(next StreamSendEndpoint) StreamSendEndpoint`
   - Chain functions that compose middlewares so that the first middleware in the argument list is the outermost wrapper and executes first. For example, `StreamRecvMiddlewareChain(mw1, mw2)` produces a chain where calling `chain(final)` results in execution order `mw1 → mw2 → final`:
     - `StreamMiddlewareChain(mws ...StreamMiddleware) StreamMiddleware`
     - `StreamRecvMiddlewareChain(mws ...StreamRecvMiddleware) StreamRecvMiddleware`
     - `StreamSendMiddlewareChain(mws ...StreamSendMiddleware) StreamSendMiddleware`

6. **Stream argument interfaces** in `pkg/streamx/stream_args.go`:
   - `StreamArgs` interface with method `Stream() Stream`
   - `StreamMiddlewaresArgs` interface with method `Middlewares() (StreamMiddleware, StreamRecvMiddleware, StreamSendMiddleware)`
   - `MutableStreamArgs` interface with methods: `SetStream(st Stream)`, `SetStreamMiddleware(mw StreamMiddleware)`, `SetStreamRecvMiddleware(mw StreamRecvMiddleware)`, `SetStreamSendMiddleware(mw StreamSendMiddleware)`
   - `StreamReqArgs` interface with methods: `Req() any`, `SetReq(req any)`
   - `StreamResArgs` interface with methods: `Res() any`, `SetRes(res any)`
   - Helper functions:
     - `WithStreamArgsContext(ctx context.Context, args StreamArgs) context.Context`
     - `GetStreamArgsFromContext(ctx context.Context) StreamArgs`
     - `AsStream(args interface{}) (Stream, error)` — extracts a `Stream` from `StreamArgs`
     - `NewStreamArgs(stream Stream) StreamArgs`
     - `NewStreamReqArgs(req any) StreamReqArgs`
     - `NewStreamResArgs(res any) StreamResArgs`

7. **Handler function types** in `pkg/streamx/stream_handler.go`:
   - `UnaryHandler[Req, Res any]` — `func(ctx context.Context, req *Req) (*Res, error)`
   - `ClientStreamingHandler[Req, Res any]` — `func(ctx context.Context, stream ClientStreamingServer[Req, Res]) (*Res, error)`
   - `ServerStreamingHandler[Req, Res any]` — `func(ctx context.Context, req *Req, stream ServerStreamingServer[Res]) error`
   - `BidiStreamingHandler[Req, Res any]` — `func(ctx context.Context, stream BidiStreamingServer[Req, Res]) error`

8. **Provider interfaces**:
   - `ClientProvider` interface in `pkg/streamx/client_provider.go`:
     - `NewStream(ctx context.Context, ri rpcinfo.RPCInfo) (ClientStream, error)` (where `rpcinfo` is `github.com/cloudwego/kitex/pkg/rpcinfo`)
   - `ServerProvider` interface in `pkg/streamx/server_provider.go`:
     - `Available(ctx context.Context, conn net.Conn) bool`
     - `OnActive(ctx context.Context, conn net.Conn) (context.Context, error)`
     - `OnInactive(ctx context.Context, conn net.Conn) (context.Context, error)`
     - `OnStream(ctx context.Context, conn net.Conn) (context.Context, ServerStream, error)`
     - `OnStreamFinish(ctx context.Context, ss ServerStream, err error) (context.Context, error)`

9. **EventHandler type** in `pkg/streamx/client_options.go`:
   - `EventHandler` — `func(ctx context.Context, evt stats.Event, err error)` (where `stats` is `github.com/cloudwego/kitex/pkg/stats`)

---

## Target 2: TTStream Container Data Structures

The TTHeader streaming transport needs efficient concurrent data structures to manage frame pipelines, connection pools, and stream registries. Standard library channels and sync primitives alone are insufficient — we need a non-blocking write / blocking read pipe for frame delivery, a lock-free queue for task scheduling, a thread-safe stack with range-deletion for connection management, and an idle-timeout object pool for transport reuse.

This target builds these four generic containers in `pkg/streamx/provider/ttstream/container/`. After implementation, a caller can create `pipe := NewPipe[Frame]()`, write frames from a transport goroutine with `pipe.Write(ctx, frames...)`, and read them blockingly from a handler goroutine with `pipe.Read(ctx, buf)` — getting back `io.EOF` when the pipe closes.

### Requirements

1. **Pipe[Item any]** — a non-blocking write, blocking read queue. Importable from `pkg/streamx/provider/ttstream/container`:
   - `NewPipe[Item any]() *Pipe[Item]` — constructor
   - `Read(ctx context.Context, items []Item) (n int, err error)` — blocks until at least one item is available; fills `items` buffer and returns count; returns `io.EOF` (via `ErrPipeEOF`) when the pipe is closed; returns `ErrPipeCanceled` when canceled; respects context cancellation
   - `Write(ctx context.Context, items ...Item) error` — non-blocking enqueue of one or more items; returns error if pipe is closed or canceled
   - `Close()` — closes the pipe; subsequent reads will drain remaining items then return `ErrPipeEOF` (which wraps `io.EOF`); subsequent writes will return error
   - `Cancel()` — cancels the pipe; subsequent reads/writes return `ErrPipeCanceled`
   - Sentinel errors: `ErrPipeEOF` (must satisfy `errors.Is(err, io.EOF)`) and `ErrPipeCanceled`
   - Concurrent safety: multiple goroutines may call Write and Read simultaneously

2. **Queue[ValueType any]** — a concurrent-safe FIFO queue:
   - `NewQueue[ValueType any]() *Queue[ValueType]` — constructor
   - `Add(val ValueType)` — enqueue
   - `Get() (ValueType, bool)` — non-blocking dequeue; returns `(value, true)` if available, `(zero, false)` if empty
   - `Size() int` — returns current element count
   - Must be safe for concurrent Add/Get from different goroutines

3. **Stack[ValueType any]** — a thread-safe stack with bottom-access support:
   - `NewStack[ValueType any]() *Stack[ValueType]` — constructor
   - `Push(value ValueType)` — push to top
   - `Pop() (ValueType, bool)` — LIFO pop from top
   - `PopBottom() (ValueType, bool)` — FIFO pop from bottom
   - `Size() int` — returns current element count
   - `RangeDelete(checking func(v ValueType) (deleteNode, continueRange bool))` — iterate from bottom to top, calling `checking` for each element; if `deleteNode` is true, remove that element; if `continueRange` is false, stop iteration
   - Must be safe for concurrent access

4. **ObjectPool** — an idle-timeout based object pool for reusable resources:
   - `Object` interface with method `Close(exception error) error`
   - `NewObjectPool(idleTimeout time.Duration) *ObjectPool` — constructor; periodically cleans up objects that have been idle longer than `idleTimeout`
   - Internal storage: `objects` field of type `map[string]*Stack[objectWithTime]`, where `objectWithTime` is an unexported struct pairing an `Object` with its push timestamp. Objects for each key are stored in a `Stack` (from this package)
   - `Push(key string, o Object)` — store an object under a key (multiple objects can share the same key, stored in a stack)
   - `Pop(key string) Object` — retrieve the most recently pushed object for the key; returns `nil` if none available
   - `Close()` — stop the pool and release all remaining objects
   - Objects that exceed the idle timeout are removed and their `Close(nil)` method is called

---

## Target 3: TTStream Protocol and Error Handling

Once we have streaming interfaces (Target 1) and containers (Target 2), we need the protocol machinery that actually moves data. The TTHeader streaming protocol encodes messages as typed frames (meta, header, data, trailer) with a stream ID, method name, and metadata headers. We also need a systematic error classification — different failure modes (illegal frames, transport errors, application exceptions) should be distinguishable so the framework can route them to the right recovery path.

This target builds the frame codec, exception type system, and asynchronous stream reader in `pkg/streamx/provider/ttstream/`. Additionally, we introduce a new streaming protocol error sentinel in `pkg/kerrors/` that serves as the parent type for all streaming-specific errors. After implementation, a caller can encode a frame with `EncodeFrame(ctx, writer, frame)`, decode it with `DecodeFrame(ctx, reader)`, and distinguish error types using `errors.Is(err, kerrors.ErrStreamingProtocol)`.

### Requirements

1. **Streaming protocol error sentinel** in `pkg/kerrors/streaming_errors.go`:
   - `ErrStreamingProtocol` — a package-level error variable; acts as the parent type for all streaming protocol related (but not user-aware) errors; its error message is `"streaming protocol error"`

2. **Frame types and codec** in `pkg/streamx/provider/ttstream/frame.go`:
   - Frame type constants (package-level, unexported): `metaFrameType = 1`, `headerFrameType = 2`, `dataFrameType = 3`, `trailerFrameType = 4`
   - Internal `streamFrame` struct holding: `sid` (int32), `method` (string), `meta` (IntHeader), `header` (StrHeader), `trailer` (StrHeader)
   - `Frame` struct (unexported) wrapping `streamFrame` with: `typ` (frame type), `payload` ([]byte)
   - `newFrame(sf streamFrame, typ int32, payload []byte) *Frame` — internal constructor that creates a `Frame` from the given stream frame, type, and payload
   - `EncodeFrame(ctx context.Context, writer bufiox.Writer, fr *Frame) error` — encodes a frame using TTHeader protocol and flushes the writer
   - `DecodeFrame(ctx context.Context, reader bufiox.Reader) (*Frame, error)` — reads and decodes a frame from the reader
   - `EncodePayload(ctx context.Context, msg thrift.FastCodec) ([]byte, error)` — serializes a Thrift FastCodec message to bytes
   - `DecodePayload(ctx context.Context, payload []byte, msg thrift.FastCodec) error` — deserializes bytes into a Thrift FastCodec message
   - Frame encode/decode must be symmetric: encoding then decoding a frame must preserve `sid`, `method`, `header`, `typ`, and `payload`
   - Where `bufiox` is `github.com/cloudwego/gopkg/bufiox` and `thrift` is `github.com/cloudwego/gopkg/protocol/thrift`
   - A test helper type `testRequest` must be provided in a test file (e.g., `mock_test.go`) within `package ttstream`. It has two exported fields `A int32` and `B string`, and implements the `thrift.FastCodec` interface (`FastRead`, `FastWriteNocopy`, `BLength`). This type is used by the payload codec tests

3. **Metadata types** in `pkg/streamx/provider/ttstream/metadata.go`:
   - `IntHeader` — type alias for `map[uint16]string`
   - `StrHeader` — type alias for `streamx.Header` (which is `map[string]string`)

4. **Exception type hierarchy** in `pkg/streamx/provider/ttstream/exception.go`:
   - `tException` interface (unexported) with methods: `error`, `TypeId() int32`
   - Exception type instances (unexported package-level variables), each with a unique code:
     - `errApplicationException` (code 12001) — does NOT have `kerrors.ErrStreamingProtocol` as parent
     - `errUnexpectedHeader` (code 12002) — IS a `kerrors.ErrStreamingProtocol`
     - `errIllegalBizErr` (code 12003) — IS a `kerrors.ErrStreamingProtocol`
     - `errIllegalFrame` (code 12004) — IS a `kerrors.ErrStreamingProtocol`
     - `errIllegalOperation` (code 12005) — IS a `kerrors.ErrStreamingProtocol`
     - `errTransport` (code 12006) — IS a `kerrors.ErrStreamingProtocol`
   - Each exception type supports `WithCause(err error) error` — wraps a cause error while preserving the exception's identity for `errors.Is`
   - Special behavior for `errApplicationException.WithCause(err)`: if `err` implements `thrift.ApplicationException` (which has `TypeId() int32`), then `TypeId()` returns the cause's TypeId; otherwise returns `errApplicationException`'s own code (12001)
   - All exception types except `errApplicationException` must satisfy `errors.Is(err, kerrors.ErrStreamingProtocol)`

5. **Stream reader** in `pkg/streamx/provider/ttstream/stream_reader.go`:
   - An internal (unexported) type that provides asynchronous message I/O for a single stream
   - Constructor: `newStreamReader() *streamReader` — creates and returns a new stream reader instance
   - `input(ctx, payload []byte)` — enqueue a payload (non-blocking)
   - `output(ctx) ([]byte, error)` — dequeue a payload (blocking); returns the payload or an error if the reader is closed or context is canceled
   - `close(err error)` — close the reader with an error; any remaining payloads in the buffer are returned by subsequent `output` calls before the error is returned
   - Must support concurrent input/output from different goroutines
   - Context cancellation must be respected: if the context is canceled while waiting for output, return `context.Canceled`

---

## Target 4: Generic Provider Options and ExtraProvider

The generic-call subsystem lets users make RPC calls without code generation, using dynamic IDL parsing. Currently, parse behavior is fixed globally — there's no way to configure parse mode or Go-tag handling per provider instance, and codecs don't carry metadata about their configuration (like whether they serve combined multi-service IDLs). This makes it harder to build multi-service generic servers.

This target introduces two mechanisms: (1) an `ExtraProvider` interface that codecs implement to expose key-value metadata, and (2) option types (`ThriftIDLProviderOption`, `ParseOption`) that configure provider behavior at creation time. After implementation, a user can create a provider with `NewThriftFileProviderWithOption(path, []ThriftIDLProviderOption{WithParseMode(thrift.CombineServices)})`, get a generic from it, and query `g.(ExtraProvider).GetExtra(CombineServiceKey)` to get `"true"`.

### Requirements

1. **ExtraProvider interface** in `pkg/generic/generic.go`:
   - `ExtraProvider` interface with method `GetExtra(key string) string`
   - `CombineServiceKey` constant with value `"combine_service"`
   - All existing generic types that wrap a codec must implement `ExtraProvider.GetExtra` by looking up the key in an internal `extra` map on their codec: `mapThriftGeneric`, `jsonThriftGeneric`, `jsonPbGeneric`, `httpThriftGeneric`, `httpPbThriftGeneric`
   - `BinaryThriftGeneric` does NOT implement `ExtraProvider` (type assertion to `ExtraProvider` must return false)
   - Each codec must initialize its `extra` map during construction and explicitly set `extra[CombineServiceKey]` based on the provider's parse mode: `"true"` for `CombineServices`, `"false"` otherwise

2. **ThriftIDLProviderOption** in `pkg/generic/thriftidl_provider_option.go`:
   - `ThriftIDLProviderOption` struct with field `F func(opt *thriftIDLProviderOptions)` (the inner options type is unexported)
   - `WithParseMode(parseMode thrift.ParseMode) ThriftIDLProviderOption` — sets the IDL parse mode (where `thrift` is `pkg/generic/thrift`)
   - `WithGoTagDisabled(disable bool) ThriftIDLProviderOption` — disables Go struct tag alias resolution

3. **ParseOption** in `pkg/generic/thrift/parse_option.go`:
   - `ParseOption` struct with field `F func(opt *parseOptions)` (the inner options type is unexported)
   - `WithGoTagDisabled(disable bool) ParseOption` — disables Go tag alias in descriptor parsing

4. **New provider constructors** that accept options:
   - `NewThriftFileProviderWithOption(path string, opts []ThriftIDLProviderOption, includeDirs ...string) (DescriptorProvider, error)` — in `pkg/generic/thriftidl_provider.go`
   - `NewThriftFileProviderWithDynamicgoWithOption(path string, opts []ThriftIDLProviderOption, includeDirs ...string) (DescriptorProvider, error)` — in the same file
   - Existing providers (`NewThriftContentProvider`, `NewThriftContentProviderWithDynamicGo`, `NewThriftContentWithAbsIncludePathProvider`, `NewThriftContentWithAbsIncludePathProviderWithDynamicGo`) gain an optional `opts ...ThriftIDLProviderOption` parameter

5. **ServiceInfoWithGeneric integration**:
   - `ServiceInfoWithGeneric(g Generic)` must check if `g` implements `ExtraProvider` and if `GetExtra(CombineServiceKey) == "true"`, then set `svcInfo.Extra["combine_service"] = true`

---

## Completion Criteria

- All new packages (`pkg/streamx/`, `pkg/streamx/provider/ttstream/container/`) are importable and compile cleanly
- All interfaces, types, and functions are accessible from their documented paths
- Streaming middleware chains compose correctly (right-to-left wrapping)
- Container data structures are concurrent-safe and behave correctly under parallel access
- Frame encode/decode is symmetric (roundtrip preserves all fields)
- Exception types satisfy the documented `errors.Is` relationships
- Generic provider options configure parse behavior correctly
- Existing APIs remain unchanged (backward compatibility)
