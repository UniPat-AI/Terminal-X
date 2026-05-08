# RPC Framework Streaming and Multi-Service Development Roadmap

## Overview

This library is a high-performance, extensible Go RPC framework designed for building microservices. It supports multiple transport protocols, serialization formats (Thrift, Protobuf), and middleware-driven extensibility. The framework is evolving toward richer streaming support and more flexible service registration to accommodate complex deployment topologies.

---

## Goals

Our primary goal in this release is to establish the foundational infrastructure for streaming RPC support. This includes introducing new endpoint types for stream-level send/receive operations, a streaming middleware configuration system with built-in tracing, a timeout utility for streaming calls, and context helpers for passing stream references and shared state through middleware chains. These components form a cohesive framework that downstream streaming protocols (e.g., gRPC/HTTP2) will build upon.

In parallel, we plan to deliver full multi-service registration on a single server instance—supporting method-level routing across multiple service definitions, with fallback service designation for handling conflicting method names. This is a critical capability for real-world deployments where a single process serves multiple IDL-defined services.

Additionally, several independent improvements are planned: a new weighted random load balancer using the Alias Method algorithm for O(1) selection time, a server-level context timeout middleware that propagates RPC timeout into the handler context, and new utility functions for extracting caller IP and the underlying request/response objects from middleware context.

The following capabilities are planned for this release:

- **Target 1: Multi-Service Registration** — Enable registering multiple services on a single server with method-level routing and fallback service support
- **Target 2: Streaming Middleware Framework** — Introduce stream-oriented endpoint types, middleware configuration, tracing integration, timeout utilities, and context helpers
- **Target 3: Alias Method Load Balancer** — Add a new weighted random load balancer using the Alias Method algorithm for O(1) pick time
- **Target 4: Server Context Timeout Middleware** — Add a server-level middleware that sets context deadlines from RPC timeout configuration
- **Target 5: Utility API Extensions** — Add convenience functions for extracting caller IP and real request/response objects in middleware

---

## Target 1: Multi-Service Registration

When deploying microservices, it is common for a single server process to host multiple IDL-defined services (e.g., a UserService and an OrderService). Currently, the framework only supports registering a single service per server. When multiple services are registered, there is no mechanism to route incoming requests to the correct service handler based on the service name carried in the request metadata.

This target introduces a multi-service registration framework that allows multiple services to coexist on a single server instance. The system must handle method name conflicts between services (e.g., both services defining a `Get` method) by supporting a "fallback service" designation. When a request arrives without an explicit service name, or when method names conflict, the fallback service's handler is used.

A typical usage scenario: register ServiceA and ServiceB on the same server, designate ServiceB as the fallback service, and when a request for method "Get" arrives without a service name header, it is routed to ServiceB.

### Requirements

1. **Service registry data structures** (`server` package):
   - Introduce a `services` struct (unexported) to manage multiple service registrations. It should contain:
     - `svcSearchMap`: a `map[string]*service` mapping both `"ServiceName.MethodName"` and bare `"MethodName"` keys to the corresponding `*service`
     - `svcMap`: a `map[string]*service` mapping service name to `*service`
     - `conflictingMethodHasFallbackSvcMap`: a `map[string]bool` tracking whether conflicting method names have a fallback service registered
     - `fallbackSvc`: a `*service` pointer to the designated fallback service (nil if none)
   - Provide a constructor `newServices()` that initializes all maps and sets `fallbackSvc` to nil
   - Each `*service` wraps a `*serviceinfo.ServiceInfo` and a handler `interface{}`

2. **Registration options** (`server` package, backed by `internal/server` package):
   - Define `RegisterOption` as a struct with an `F func(o *RegisterOptions)` field (in `internal/server` package)
   - Define `RegisterOptions` as a struct with a `IsFallbackService bool` field (in `internal/server` package)
   - Provide `NewRegisterOptions(opts []RegisterOption) *RegisterOptions` and `ApplyRegisterOptions(opts []RegisterOption, o *RegisterOptions)` in `internal/server` package
   - In the `server` package, re-export these types as type aliases and provide `WithFallbackService() RegisterOption` which sets `IsFallbackService = true`
   - The `Server` interface's `RegisterService` method signature changes to accept variadic `RegisterOption`: `RegisterService(svcInfo *serviceinfo.ServiceInfo, handler interface{}, opts ...RegisterOption) error`

3. **Service addition and validation** (`addService` method on `services`):
   - `addService(svcInfo *serviceinfo.ServiceInfo, handler interface{}, registerOpts *RegisterOptions) error`
   - Validate: if a `CombineService` is already registered (or being registered alongside others), return error `"only one service can be registered when registering combine service"`. A service is considered a CombineService if its `ServiceInfo.ServiceName` is exactly `"CombineService"`
   - Validate: if `registerOpts.IsFallbackService` is true and a fallback is already set, return error `"multiple fallback services cannot be registered. [%s] is already registered as a fallback service"` (where `%s` is the existing fallback's service name)
   - Build the search map: for each method in the service, add entries for both `"ServiceName.MethodName"` (using `remote.BuildMultiServiceKey`) and bare `"MethodName"`. When a bare method name conflicts with an existing entry, track it in `conflictingMethodHasFallbackSvcMap`

4. **Conflict resolution at startup**:
   - Provide `checkFallbackServiceForConflictingMethods(conflictingMethodHasFallbackSvcMap map[string]bool, refuseTrafficWithoutServiceName bool) error`
   - If `refuseTrafficWithoutServiceName` is true, skip validation (return nil)
   - Otherwise, for each conflicting method name, if no fallback service covers it, return error `"method name [%s] is conflicted between services but no fallback service is specified"`

5. **Mock service support** (in `internal/mocks` package):
   - Add `MockService3Name = "MockService3"` constant
   - Add `Service3Info()` returning a `*serviceinfo.ServiceInfo` with `ServiceName: "MockService3"` and a single method `"mock"` (same handler as existing mock)

---

## Target 2: Streaming Middleware Framework

Stream-oriented RPCs (client streaming, server streaming, bidirectional) require per-message middleware capabilities that differ from unary request/response middleware. The existing `Endpoint` type handles full request-response cycles, but there is no analogous mechanism for intercepting individual `Recv` and `Send` operations on a stream.

This target introduces the streaming middleware framework: new endpoint types for send/receive, a configuration struct that wires up middleware chains and tracing, a timeout utility for streaming calls, and context helpers for sharing stream objects and arbitrary data between middlewares.

After implementation, users can define `RecvMiddleware` and `SendMiddleware` functions that wrap individual stream message operations, configure them via `StreamingConfig`, and the framework will automatically build the middleware chain including built-in tracing for stream events.

### Requirements

1. **Prerequisite: Streaming mode type** (in `pkg/serviceinfo` package):
   - Define `StreamingMode` as `type StreamingMode int`
   - Define constants: `StreamingNone StreamingMode = 0`, `StreamingUnary StreamingMode = 1`, `StreamingClient StreamingMode = 2`, `StreamingServer StreamingMode = 4`, `StreamingBidirectional StreamingMode = 6`

2. **Prerequisite: Stream stats events** (in `pkg/stats` package):
   - Add two new `EventIndex` constants `streamRecv` and `streamSend` to the existing iota block (before `predefinedEventNum`)
   - Add two new predefined `Event` variables: `StreamRecv = newEvent(streamRecv, LevelDetailed)` and `StreamSend = newEvent(streamSend, LevelDetailed)`

3. **Recv/Send endpoint types** (in `pkg/endpoint` package):
   - `RecvEndpoint`: a function type `func(stream streaming.Stream, message interface{}) (err error)`
   - `RecvMiddleware`: `func(next RecvEndpoint) RecvEndpoint`
   - `RecvMiddlewareBuilder`: `func(ctx context.Context) RecvMiddleware`
   - `RecvChain(mws ...RecvMiddleware) RecvMiddleware`: connects middlewares into one, applying them in order (last middleware wraps innermost)
   - Analogous `SendEndpoint`, `SendMiddleware`, `SendMiddlewareBuilder`, `SendChain` types and function in a separate file

4. **WithDoFinish interface** (in `pkg/streaming` package):
   - Define `WithDoFinish` interface with a single method `DoFinish(error)`
   - This should be implemented by stream wrappers that want to support manual stream finish signaling

5. **Stream utility functions** (in `pkg/streaming` package):
   - `KitexUnusedProtection` constant (value `0`) for anonymous import protection
   - `UnaryCompatibleMiddleware(mode serviceinfo.StreamingMode, allow bool) bool`: returns true only when `mode == serviceinfo.StreamingUnary` AND `allow` is true
   - `FinishStream(s Stream, err error)`: if `s` implements `WithDoFinish`, call `s.DoFinish(err)`; otherwise log a warning once (using `sync.Once`) that the stream type does not implement `WithDoFinish`

6. **Stream context helpers** (in `pkg/streaming` package):
   - `NewCtxWithStream(ctx context.Context, stream Stream) context.Context`: stores a stream in the context
   - `GetStream(ctx context.Context) Stream`: retrieves the stream from context, returns nil if not found

7. **Context map utility** (new package `pkg/utils/contextmap`):
   - `WithContextMap(ctx context.Context) context.Context`: returns a new context carrying a `*sync.Map`
   - `GetContextMap(ctx context.Context) (m *sync.Map, ok bool)`: retrieves the map; returns `(nil, false)` for nil context or missing key

8. **Streaming configuration** (new package `internal/stream`):
   - `StreamEventHandler` type: `func(ctx context.Context, evt stats.Event, err error)`
   - `StreamingConfig` struct with fields:
     - `RecvMiddlewareBuilders []endpoint.RecvMiddlewareBuilder`
     - `RecvMiddlewares []endpoint.RecvMiddleware`
     - `SendMiddlewareBuilders []endpoint.SendMiddlewareBuilder`
     - `SendMiddlewares []endpoint.SendMiddleware`
     - `EventHandler StreamEventHandler`
   - `InitMiddlewares(ctx context.Context)`: if `EventHandler` is set, prepend tracing middlewares for recv and send; then build middlewares from builders and append them
   - `BuildRecvInvokeChain(ep endpoint.RecvEndpoint) endpoint.RecvEndpoint`: applies `RecvChain` over `RecvMiddlewares`
   - `BuildSendInvokeChain(ep endpoint.SendEndpoint) endpoint.SendEndpoint`: applies `SendChain` over `SendMiddlewares`

9. **Stream tracing middleware** (methods on `StreamingConfig` in `internal/stream` package):
   - `streamRecvTraceMW(ctx context.Context) endpoint.RecvMiddleware`: returns a `RecvMiddleware` that calls `next(stream, message)` and then invokes `EventHandler(stream.Context(), stats.StreamRecv, err)` in a deferred function
   - `streamSendTraceMW(ctx context.Context) endpoint.SendMiddleware`: returns a `SendMiddleware` that calls `next(stream, message)` and then invokes `EventHandler(stream.Context(), stats.StreamSend, err)` in a deferred function

10. **CallWithTimeout** (in `pkg/streaming` package):
   - `CallWithTimeout(timeout time.Duration, cancel context.CancelFunc, f func() (err error)) error`
   - If `timeout <= 0`, call `f()` directly (panic is NOT recovered)
   - If `cancel` is nil and timeout > 0, panic with a message about nil cancel func
   - Otherwise, run `f()` in a goroutine with a timer:
     - If `f()` finishes in time, return its error
     - If timer fires first, call `cancel()` and return `kerrors.ErrRPCTimeout` with a cause message containing `"timeout in business code"`
     - If `f()` panics, call `cancel()` and return `kerrors.ErrRPCTimeout` with a cause message containing `"panic in business code"`

---

## Target 3: Alias Method Load Balancer

The existing weighted random load balancer uses a linear scan to select an instance proportional to weight, which has O(n) time complexity per pick. For services with many instances, this becomes a bottleneck.

This target adds a new load balancer variant that uses the Alias Method algorithm to achieve O(1) selection time after an O(n) initialization step. After creating the balancer with `NewWeightedRandomWithAliasMethodBalancer()`, calling `GetPicker` and then `picker.Next(ctx, request)` selects an instance in constant time regardless of the number of instances.

### Requirements

1. **AliasMethodPicker** (in `pkg/loadbalance` package):
   - An exported struct `AliasMethodPicker` that implements the `Picker` interface
   - Fields: `instances []discovery.Instance`, `weightSum int`, `alias []int`, `prob []float64`
   - Constructor `newAliasMethodPicker(instances []discovery.Instance, weightSum int) Picker` (unexported): creates the picker and calls `init()`
   - `init()` method: implements the classic Alias Method table construction—compute scaled probabilities, partition into small/large lists, pair them to fill `alias` and `prob` arrays
   - `Next(ctx context.Context, request interface{}) discovery.Instance`: generates a random index, then with probability `prob[i]` returns `instances[i]`, otherwise returns `instances[alias[i]]`

2. **Factory function and integration**:
   - `NewWeightedRandomWithAliasMethodBalancer() Loadbalancer`: creates a `weightedBalancer` with kind `lbKindRandomWithAliasMethod`
   - Add a new constant `lbKindRandomWithAliasMethod` (after `lbKindRandom`)
   - In `createPicker`: when kind is `lbKindRandomWithAliasMethod`, use `newRandomPicker` for balanced weights and `newAliasMethodPicker` for unbalanced weights
   - `Name()` returns `"weight_random_with_alias_method"` for this kind

---

## Target 4: Server Context Timeout Middleware

Server handlers currently do not automatically enforce RPC timeout deadlines on the handler context. If a client sets an RPC timeout that is propagated to the server (e.g., via TTHeader), the server handler's context has no corresponding deadline. This means long-running handlers cannot detect that the client has already timed out.

This target adds a server-level middleware that reads the RPC timeout from `RPCInfo` configuration and applies it as a context deadline. When the handler returns an error, the context is cancelled immediately to release resources; when it returns successfully, the cancel function is deferred to avoid premature cancellation of in-flight goroutines.

### Requirements

1. **serverTimeoutMW** (unexported, in `server` package):
   - `serverTimeoutMW(initCtx context.Context) endpoint.Middleware`: a middleware builder
   - The returned middleware:
     - Reads `ri.Config().RPCTimeout()` from the request context's RPCInfo
     - If timeout <= 0, calls `next` directly (fast path, no deadline set)
     - If timeout > 0, wraps the context with `context.WithTimeout(ctx, timeout)` and calls `next`
     - On error from `next`, calls `cancel()` immediately (inside a deferred function) to release resources
     - On success, does NOT call `cancel()` eagerly (the deferred cancel only fires when err != nil)

---

## Target 5: Utility API Extensions

Middleware authors frequently need to extract caller information and the real business request/response objects from the framework's wrapper types. Currently this requires verbose type assertions against internal interfaces.

This target adds three convenience functions to the `kitexutil` package: one for extracting the caller's IP address from RPCInfo, and two for unwrapping the real request and response from the framework's `KitexArgs`/`KitexResult` wrappers.

### Requirements

1. **GetCallerIP** (in `pkg/utils/kitexutil` package):
   - `GetCallerIP(ctx context.Context) (string, bool)`
   - Retrieves `RPCInfo` from context, gets `ri.From().Address().String()`
   - If address string is empty, returns `("", false)`
   - Uses `net.SplitHostPort` to extract the IP part; if splitting fails (e.g., address has no port), returns the full address string
   - Returns `(ip, true)` on success
   - Recovers from panics (returns `("", false)`)

2. **GetRealReqFromKitexArgs** (in `pkg/utils/kitexutil` package):
   - `GetRealReqFromKitexArgs(req interface{}) interface{}`
   - If `req` implements `utils.KitexArgs` (which has `GetFirstArgument() interface{}`), return `arg.GetFirstArgument()`
   - Otherwise return nil

3. **GetRealRespFromKitexResult** (in `pkg/utils/kitexutil` package):
   - `GetRealRespFromKitexResult(resp interface{}) interface{}`
   - If `resp` implements `utils.KitexResult` (which has `GetResult() interface{}`), return `res.GetResult()`
   - Otherwise return nil

---

## Completion Criteria

- All new types and functions are importable from their documented packages
- Existing APIs remain unchanged (backward compatibility)
- Multi-service registration correctly routes requests and detects conflicts
- Streaming middleware chain correctly applies recv/send middlewares and tracing
- Alias Method balancer distributes load proportionally to weights
- Server timeout middleware respects RPC timeout from configuration
- Utility functions correctly extract caller IP and unwrap request/response objects
