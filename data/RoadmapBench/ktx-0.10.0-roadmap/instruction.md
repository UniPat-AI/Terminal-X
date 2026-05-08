# RPC Framework Resilience and Codec Enhancement Development Roadmap

## Overview

This library is a high-performance, extensible Go RPC framework designed for building microservices. Its development focuses on improving fault tolerance, serialization efficiency, and developer ergonomics for large-scale distributed systems.

---

## Goals

Our primary goal for this release is to improve the resilience and customizability of the framework's fault-tolerance mechanisms. We plan to extend the circuit breaker subsystem to accept custom error classification functions, and to upgrade the retry subsystem so that all user-provided result-retry callbacks receive a `context.Context` parameter — enabling context-aware retry decisions for the first time. In tandem, the consistent hash load balancer will be simplified by removing its per-key result cache, which caused memory growth in scenarios with highly scattered or near-random hash keys.

On the codec side, we are introducing a skip decoder that allows the framework's fast codec (FastCodec) to work with the standard Thrift Binary Protocol by parsing and skipping the raw Thrift struct without relying on the legacy Apache codec. This enables a path toward removing Apache-generated codec code entirely.

Additionally, several independent improvements are ready to land: an option to specify IP version (IPv4/IPv6) when resolving HTTP addresses, and a thread-safe linear memory allocator (span cache) for reducing small-object GC pressure in the fast codec path. These are self-contained and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Circuit Breaker Custom Error Classification** — Allow users to provide custom functions for determining error types in circuit breaker decisions
- **Target 2: Context-Aware Retry Callbacks** — Add `context.Context` to all retry result-classification callbacks
- **Target 3: Consistent Hash Cache Removal** — Remove the per-key result cache from the consistent hash load balancer
- **Target 4: Skip Decoder for Thrift Protocol** — Implement a byte-level skip decoder for extracting Thrift struct payloads without Apache codec
- **Target 5: HTTP Resolver IP Version Option** — Support specifying IPv4 or IPv6 when resolving HTTP addresses
- **Target 6: Span Cache Linear Allocator** — Introduce a GC-friendly thread-safe memory allocator for byte slices

---

## Target 1: Circuit Breaker Custom Error Classification

The circuit breaker subsystem currently uses hard-coded error classification functions (`ErrorTypeOnServiceLevel` and `ErrorTypeOnInstanceLevel`) to determine whether an error should count toward the circuit breaker threshold. Users who need custom business logic — for example, treating certain application-level errors as non-failures — have no way to override this behavior.

This target introduces a functional options pattern for `CBSuite` construction, enabling users to supply custom error classification functions at both the service level and instance level. A wrapping utility allows composing custom logic on top of the default classification, so users can selectively override only the cases they care about.

After implementation, users can construct a `CBSuite` with custom error classification like:
```go
suite := NewCBSuite(RPCInfo2Key, WithServiceGetErrorType(myFunc))
ctl := suite.ServiceControl()
// ctl.GetErrorType now uses myFunc
```

### Requirements

1. **`GetErrorTypeFunc` type alias**: Define a new exported type `GetErrorTypeFunc` in `pkg/circuitbreak/circuitbreak.go` as `func(ctx context.Context, request, response interface{}, err error) ErrorType`. Update the `Control.GetErrorType` field to use this type instead of the inline function signature.

2. **`CBSuiteConfig` and `CBSuiteOption`**: In a new file `pkg/circuitbreak/cbsuite_option.go`:
   - Define `CBSuiteConfig` struct with two unexported fields: `serviceGetErrorTypeFunc GetErrorTypeFunc` and `instanceGetErrorTypeFunc GetErrorTypeFunc`
   - Define `CBSuiteOption` as `func(s *CBSuiteConfig)`

3. **Option functions**: Provide four option constructors:
   - `WithServiceGetErrorType(customFunc GetErrorTypeFunc) CBSuiteOption` — directly replaces the service-level error classification
   - `WithWrappedServiceGetErrorType(customFunc GetErrorTypeFunc) CBSuiteOption` — wraps: calls `ErrorTypeOnServiceLevel` first; if it returns `TypeSuccess`, then calls `customFunc`
   - `WithInstanceGetErrorType(f GetErrorTypeFunc) CBSuiteOption` — directly replaces the instance-level error classification
   - `WithWrappedInstanceGetErrorType(f GetErrorTypeFunc) CBSuiteOption` — wraps: calls `ErrorTypeOnInstanceLevel` first; if it returns `TypeSuccess`, then calls `customFunc`

4. **`WrapErrorTypeFunc`**: A public utility `WrapErrorTypeFunc(customFunc, originalFunc GetErrorTypeFunc) GetErrorTypeFunc` that returns a composed function: call `originalFunc` first; if it returns anything other than `TypeSuccess`, return that; otherwise return `customFunc`'s result.

5. **Update `NewCBSuite`**: Change signature to `NewCBSuite(genKey GenServiceCBKeyFunc, options ...CBSuiteOption) *CBSuite`. Add a field `config CBSuiteConfig` to the `CBSuite` struct. Default `serviceGetErrorTypeFunc` to `ErrorTypeOnServiceLevel` and `instanceGetErrorTypeFunc` to `ErrorTypeOnInstanceLevel`. Apply options. The `initServiceCB` and `initInstanceCB` methods must use the configured functions from `config` instead of the hard-coded defaults.

---

## Target 2: Context-Aware Retry Callbacks

The retry subsystem allows users to define custom result-retry logic through `ShouldResultRetry`, which currently provides `ErrorRetry func(err error, ri rpcinfo.RPCInfo) bool` and `RespRetry func(resp interface{}, ri rpcinfo.RPCInfo) bool`. However, these callbacks lack access to `context.Context`, preventing users from making retry decisions based on context metadata (deadlines, tracing info, custom values).

This target adds context-aware variants of these callbacks and updates all internal call sites to use them. The old callbacks are deprecated but remain for backward compatibility, with an automatic conversion mechanism.

After implementation, users can define context-aware retry logic:
```go
retry := &ShouldResultRetry{
    ErrorRetryWithCtx: func(ctx context.Context, err error, ri rpcinfo.RPCInfo) bool {
        return ctx.Value("should-retry") == true && err != nil
    },
}
```

### Requirements

1. **New fields on `ShouldResultRetry`**: Add two new fields to the `ShouldResultRetry` struct in `pkg/retry/policy.go`:
   - `ErrorRetryWithCtx func(ctx context.Context, err error, ri rpcinfo.RPCInfo) bool`
   - `RespRetryWithCtx func(ctx context.Context, resp interface{}, ri rpcinfo.RPCInfo) bool`
   - The old `ErrorRetry` and `RespRetry` fields remain but are deprecated.

2. **New methods on `*FailurePolicy`**: Add the following methods (all on pointer receiver `*FailurePolicy`):
   - `IsRespRetryWithCtxNonNil() bool` — returns true if `ShouldResultRetry != nil && ShouldResultRetry.RespRetryWithCtx != nil`
   - `IsErrorRetryWithCtxNonNil() bool` — returns true if `ShouldResultRetry != nil && ShouldResultRetry.ErrorRetryWithCtx != nil`
   - `IsRespRetry(ctx context.Context, resp interface{}, ri rpcinfo.RPCInfo) bool` — returns `IsRespRetryWithCtxNonNil() && ShouldResultRetry.RespRetryWithCtx(ctx, resp, ri)`
   - `IsErrorRetry(ctx context.Context, err error, ri rpcinfo.RPCInfo) bool` — returns `IsErrorRetryWithCtxNonNil() && ShouldResultRetry.ErrorRetryWithCtx(ctx, err, ri)`
   - `ConvertResultRetry()` — if `ErrorRetry` is set but `ErrorRetryWithCtx` is nil, wraps `ErrorRetry` into an `ErrorRetryWithCtx` that ignores `ctx`; same for `RespRetry` → `RespRetryWithCtx`
   - Change existing `IsRespRetryNonNil`, `IsErrorRetryNonNil`, `IsRetryForTimeout` from value receivers to pointer receivers `*FailurePolicy`

3. **`ShouldResultRetry.IsValid()`**: Add `func (rr *ShouldResultRetry) IsValid() bool` returning true if any of the four callback fields is non-nil.

4. **Update `AllErrorRetry()`**: Change `AllErrorRetry()` to use `ErrorRetryWithCtx` instead of `ErrorRetry`:
   ```go
   func AllErrorRetry() *ShouldResultRetry {
       return &ShouldResultRetry{ErrorRetryWithCtx: func(ctx context.Context, err error, ri rpcinfo.RPCInfo) bool {
           return err != nil
       }}
   }
   ```

5. **Update `Retryer` interface**: Change `AppendErrMsgIfNeeded(err error, ri rpcinfo.RPCInfo, msg string)` to `AppendErrMsgIfNeeded(ctx context.Context, err error, ri rpcinfo.RPCInfo, msg string)` in the `Retryer` interface and all implementations (`failureRetryer`, `backupRetryer`).

6. **Update internal call sites**: In `failureRetryer.Do`, replace direct calls to `r.policy.ShouldResultRetry.ErrorRetry(...)` and `r.policy.ShouldResultRetry.RespRetry(...)` with calls to `r.policy.IsErrorRetry(ctx, ...)` and `r.policy.IsRespRetry(ctx, ...)`. Update `isRetryErr` to accept and pass `ctx`. Call `ConvertResultRetry()` in `setSpecifiedResultRetryIfNeeded` after setting the policy.

7. **`WithContainerCBSuiteOptions`**: Add a new `ContainerOption` function `WithContainerCBSuiteOptions(opts ...circuitbreak.CBSuiteOption) ContainerOption` that stores `CBSuiteOption`s for creating the internal `CBSuite`. The `cbContainer` struct gains a `cbSuiteOptions []circuitbreak.CBSuiteOption` field. Update `NewRetryContainer` to pass these options when creating a new `CBSuite` in all code paths (including the `enablePercentageLimit` branch that rebuilds `cbContainer`).

8. **`BackupPolicy.String()` and `FailurePolicy.String()`**: Change from value receiver to pointer receiver.

9. **Dump format update**: In `failureRetryer.Dump()`, the `specified_result_retry` map should include four keys: `"error_retry"` (from `IsErrorRetryWithCtxNonNil`), `"resp_retry"` (from `IsRespRetryWithCtxNonNil`), `"old_error_retry"` (from `IsErrorRetryNonNil`), `"old_resp_retry"` (from `IsRespRetryNonNil`).

---

## Target 3: Consistent Hash Cache Removal

The consistent hash load balancer maintains a per-key result cache (`cachedConsistResult`) with an expiration daemon to avoid recomputing hash lookups. However, in scenarios where hash keys are highly scattered or near-random (common in production), this cache grows unboundedly, causing high memory usage and latency. The expiration daemon adds additional goroutine and lock overhead.

This target removes the per-key result cache entirely, computing the hash lookup directly on each request. The `ExpireDuration` option is deprecated and has no effect. The daemon goroutine, cache warming logic, and associated locks are all removed.

After this change, `NewConsistentHashOption(f)` returns an option with `VirtualFactor=100` and `Weighted=true` but no `ExpireDuration`. The picker computes the result directly via `buildConsistResult(info, hash)` without caching.

### Requirements

1. **Deprecate `ExpireDuration`**: Mark the `ExpireDuration` field in `ConsistentHashOption` as deprecated with a comment indicating it no longer has any effect. `NewConsistentHashOption` must not set `ExpireDuration` (the zero value `0` is fine).

2. **Remove per-key caching from `consistInfo`**: Remove the `cachedConsistResult sync.Map` and `sfg singleflight.Group` fields from the `consistInfo` struct.

3. **Remove `Touch` from `consistResult`**: Remove the `Touch atomic.Value` field from `consistResult`.

4. **Simplify `consistPicker.Next`**: Instead of looking up/storing in cache, directly call `buildConsistResult(info, hash)` and return `Primary`. Remove the replica-traversal logic from `Next` (the picker returns `Primary` only).

5. **Simplify `buildConsistResult`**: Change signature to `buildConsistResult(info *consistInfo, key uint64) *consistResult`. Remove the replica-building logic — just find the virtual node via binary search, set `Primary`, and return. Remove the `cb *consistBalancer` parameter.

6. **Remove `consistBalancer` caching infrastructure**: Remove `updateLock sync.Mutex` from `consistBalancer`. Remove the `AddToDaemon()` method and all daemon-related global variables (`consistBalancers`, `consistBalancersLock`, `consistBalancerDaemonOnce`). Remove the cache-warming logic from `updateConsistInfo` — it should simply compute `newConsistInfo(e)` and store it. Remove the `updateLock.Lock()/Unlock()` calls from `Rebalance` and `Delete`.

7. **Keep `consistPickerPool`**: The sync.Pool for picker reuse remains.

---

## Target 4: Skip Decoder for Thrift Protocol

The framework's fast codec (FastCodec/Frugal) requires knowing the exact byte boundaries of the Thrift struct payload. In the standard Thrift Binary Protocol (as opposed to the TTHeader-framed protocol), the payload length is not known in advance, so FastCodec cannot be used — the framework falls back to the slower Apache Thrift codec.

This target introduces a `skipDecoder` that efficiently parses a Thrift Binary Protocol byte stream field-by-field, skipping over values without deserializing them, to determine the struct boundaries. This allows FastCodec to work with standard Thrift Buffer Protocol.

### Requirements

1. **`skipDecoder` struct**: In a new file `pkg/remote/codec/thrift/skip_decoder.go`, define an unexported `skipDecoder` struct embedding `remote.ByteBuffer` to track parsing state through the byte stream.

2. **`NextStruct` method**: `NextStruct() (buf []byte, err error)` — reads the byte stream and returns the raw bytes of a complete Thrift STRUCT. The decoder must correctly skip over all standard Thrift Binary Protocol types: BOOL/BYTE (1 byte), I16 (2 bytes), I32 (4 bytes), I64/DOUBLE (8 bytes), STRING (4-byte length prefix + content), STRUCT (fields until STOP byte), MAP (6-byte header + elements), SET/LIST (5-byte header + elements). It must enforce `DEFAULT_RECURSION_DEPTH`, returning `NewTProtocolExceptionWithType(DEPTH_LIMIT, ...)` if exceeded, and `NewTProtocolExceptionWithType(INVALID_DATA, ...)` for unknown type IDs.

3. **`EnableSkipDecoder` constant**: Add `EnableSkipDecoder CodecType = 0b10000` to the codec type constants in `pkg/remote/codec/thrift/thrift.go`.

4. **Integration into unmarshal path**: When the thrift codec has `FastRead` enabled and the data implements `ThriftMsgFastCodec`:
   - If `dataLen > 0` (payload length known): use existing direct `FastRead`
   - If `dataLen == 0` AND `EnableSkipDecoder` is set in `CodecType`: use `skipDecoder.NextStruct()` to extract the struct bytes, then call `FastRead` on those bytes
   - Otherwise: fall through to basic unmarshal

---

## Target 5: HTTP Resolver IP Version Option

The default HTTP resolver uses `net.ResolveTCPAddr("tcp", ...)` which may return either IPv4 or IPv6 addresses depending on DNS resolution order. In environments where only one IP version is available or preferred, users need to force a specific version.

This target adds a functional options pattern to `NewDefaultResolver`, with options to constrain resolution to IPv4 or IPv6 only.

### Requirements

1. **Network constants**: Define unexported constants `tcp = "tcp"`, `tcp4 = "tcp4"`, `tcp6 = "tcp6"` in `pkg/http/resolver.go`.

2. **`ResolverOption` type**: Define `ResolverOption func(cfg *resolverConfig)` and an unexported `resolverConfig` struct with a `network string` field.

3. **Option functions**:
   - `WithIPv4() ResolverOption` — sets `network` to `tcp4`
   - `WithIPv6() ResolverOption` — sets `network` to `tcp6`

4. **Update `NewDefaultResolver`**: Change signature to `NewDefaultResolver(options ...ResolverOption) Resolver`. Default network is `tcp`. Apply options. The `defaultResolver` struct embeds `*resolverConfig`. In `Resolve`, use `net.ResolveTCPAddr(p.network, ...)` instead of hard-coded `"tcp"`.

---

## Target 6: Span Cache Linear Allocator

The fast codec path makes many small byte-slice allocations (for `ReadString`, `ReadBinary`) which create GC pressure. A thread-safe linear allocator that batches small allocations into larger backing buffers can significantly reduce the number of individual heap objects.

This target introduces a `span` (single-class allocator) and `spanCache` (multi-class allocator) in a new `pkg/mem` package.

### Requirements

1. **`span` struct** in `pkg/mem/span.go`: A thread-safe linear allocator that serves byte slices from a pre-allocated backing buffer to minimize GC pressure.
   - `NewSpan(size int) *span` — creates a span with given backing buffer capacity using `dirtmake.Bytes(0, size)`
   - `Make(_n int) []byte` — returns a byte slice of length `n`. Requests within the span's remaining capacity are served from the backing buffer; oversized requests or contention scenarios fall back to `dirtmake.Bytes(n, n)`. Must be safe for concurrent use without a traditional mutex.
   - `Copy(buf []byte) []byte` — allocates a slice via `Make(len(buf))` and copies `buf` into it

2. **`spanCache` struct**: Multi-class allocator with `spans [spanCacheSize]*span` where `spanCacheSize = 10`.
   - `NewSpanCache(spanSize int) *spanCache` — creates all 10 span levels
   - `Make(n int) []byte` — computes span class from `spanClass(n) - minSpanClass`; if out of range, falls back to `dirtmake.Bytes(n, n)`; otherwise delegates to the appropriate span
   - `Copy(buf []byte) []byte` — calls `Make` and copies

3. **Constants**: `minSpanObject = 128`, `maxSpanObject = (minSpanObject << spanCacheSize) - 1` (i.e. 128 KB - 1), `minSpanClass = 8`.

4. **`spanClass(size int) int`**: Returns `bits.Len(uint(size))` (the minimum number of bits to represent `size`); returns 0 for size 0.

---

## Completion Criteria

- All new types, functions, and methods are importable from their documented paths
- `NewCBSuite` accepts variadic `CBSuiteOption` parameters
- `ShouldResultRetry` supports both old (deprecated) and new context-aware callbacks
- `NewConsistentHashOption` no longer sets `ExpireDuration`; consistent hash picker computes results without caching
- `skipDecoder.NextStruct()` correctly extracts Thrift struct bytes from a Binary Protocol stream
- `NewDefaultResolver` accepts `ResolverOption` parameters for IP version control
- `NewSpanCache` and `NewSpan` allocate and return correctly sized byte slices
- Existing APIs remain backward compatible
