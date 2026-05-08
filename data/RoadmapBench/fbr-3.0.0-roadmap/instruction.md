# High-Performance Web Framework Major Evolution Roadmap

## Overview

This project is a Go web framework inspired by Express.js, built on top of fasthttp for maximum throughput. It is evolving from a v2 architecture toward a more modular, type-safe, and extensible v3 design that embraces Go generics, interface-based context, and first-class support for modern HTTP patterns.

**Architecture change — interface-based context:** A foundational v3 change is that `Ctx` must be refactored from a concrete struct into a Go interface in the root package. Concretely: (1) define `type Ctx interface { ... }` in the root package (the interface should expose the full surface area of the existing v2 `*Ctx` struct methods); (2) rename the concrete implementation struct (e.g., to `DefaultCtx`) and make it implement `Ctx`; (3) change `type Handler func(*Ctx) error` to `type Handler func(Ctx) error`. All API signatures throughout this document that use `Ctx` refer to the interface type, not a struct pointer. The methods `App.AcquireCtx` and `App.ReleaseCtx` should return and accept `Ctx` (interface) respectively.

---

## Goals

Our primary goal for this release is to build a set of foundational infrastructure primitives that make the framework more modular and composable. At the core, we plan to introduce a **thread-safe application state management system** that serves as the backbone for dependency injection, configuration sharing, and service lifecycle management. This state system uses Go generics to provide type-safe retrieval, eliminating the need for manual type assertions throughout application code.

Alongside the state system, we are introducing several new packages that factor out cross-cutting concerns into reusable components: a **shared extractors package** for consistent value extraction from HTTP requests (used by authentication and session middleware), a **retry addon** with configurable exponential backoff for resilient operations, a comprehensive **binding system** that unifies request data parsing across all content types and sources, and a fully redesigned **HTTP client package** with hooks, cookie jars, and transport abstractions.

On the middleware and routing side, we plan to add a **static file serving middleware** with `fs.FS` support for embedded filesystems, and a **chainable route registration interface** that enables fluent, Express-style route definition. These improvements collectively modernize the framework's API surface while maintaining backward compatibility with existing handler patterns.

The following capabilities are planned for this release:

- **Target 1: Application State Management** — A thread-safe, generic key-value store for application-wide dependency sharing
- **Target 2: Extractors Package** — Shared value extraction utilities for middleware with RFC-compliant auth header parsing
- **Target 3: Exponential Backoff Retry Addon** — A configurable retry mechanism with jitter for resilient operations
- **Target 4: Request Binding System** — Unified request data binding across JSON, XML, forms, query strings, headers, cookies, and URI parameters
- **Target 5: HTTP Client Package** — A redesigned HTTP client with hooks, cookie jars, and multiple transport backends
- **Target 6: Static File Middleware** — File serving middleware with `fs.FS` support, directory browsing, and cache control
- **Target 7: Route Registration Interface** — A chainable, fluent API for Express-style route definition

---

## Target 1: Application State Management

The framework currently lacks a built-in mechanism for sharing application-wide state — configuration values, service instances, and dependencies must be passed through closures or global variables. We plan to introduce a `State` type that provides a thread-safe, generic key-value store accessible from anywhere in the application via `app.State()`.

The state system should support storing arbitrary values, retrieving them with type-safe generic functions, and providing convenience methods for common Go types. A typical usage pattern: create the app, set state values during initialization (`app.State().Set("db", dbConn)`), then retrieve them in handlers (`db, ok := GetState[*sql.DB](app.State(), "db")`).

### Requirements

1. **`State` struct** (defined in the root package, file `state.go`): A thread-safe key-value store. Constructed via the unexported package-level function `newState() *State`, which returns a new empty `State` instance.
   - `Set(key string, value any)` — stores a key-value pair
   - `Get(key string) (any, bool)` — retrieves a value; returns `(nil, false)` if not found
   - `MustGet(key string) any` — retrieves a value; panics with `"state: dependency not found!"` if not found
   - `Has(key string) bool` — returns true if the key exists
   - `Delete(key string)` — removes a key-value pair
   - `Reset()` — removes all keys
   - `Keys() []string` — returns a slice of all keys (order is not guaranteed)
   - `Len() int` — returns the number of stored keys

2. **Generic retrieval functions** (package-level functions in the root package):
   - `GetState[T any](s *State, key string) (T, bool)` — retrieves and type-asserts the value; returns `(zero, false)` if key not found or type assertion fails
   - `MustGetState[T any](s *State, key string) T` — like `GetState` but panics with `"state: dependency not found!"` on failure
   - `GetStateWithDefault[T any](s *State, key string, defaultVal T) T` — returns `defaultVal` if key not found or type assertion fails

3. **Typed convenience getters** (methods on `*State`), each returning `(typedValue, bool)` where `bool` is false on missing key or type mismatch:
   - `GetString`, `GetInt`, `GetBool`, `GetFloat64`, `GetUint`
   - `GetInt8`, `GetInt16`, `GetInt32`, `GetInt64`
   - `GetUint8`, `GetUint16`, `GetUint32`, `GetUint64`, `GetUintptr`
   - `GetFloat32`, `GetComplex64`, `GetComplex128`

4. **App integration**: The `App` struct must expose a `State() *State` method that returns the application's state instance. The state must be initialized when the app is created.

---

## Target 2: Extractors Package

Middleware packages (keyauth, session, CSRF) each implement their own value extraction logic for reading tokens, session IDs, and other values from HTTP requests. This leads to duplicated code and inconsistent behavior. We plan to introduce a shared `extractors` package that provides a uniform extraction pattern with metadata and security validation.

Each extractor encapsulates a function that reads a value from a specific HTTP request source, along with metadata about the source type. Extractors can be chained so that if one source fails, the next is tried. A typical pattern: `ext := extractors.Chain(extractors.FromHeader("X-API-Key"), extractors.FromCookie("api_key"))`.

### Requirements

1. **`Extractor` struct** (in package `extractors`, importable from `{module}/extractors`):
   - `Extract func(Ctx) (string, error)` — the extraction function
   - `Key string` — the parameter/header name used
   - `AuthScheme string` — the auth scheme (e.g. `"Bearer"`), empty for non-auth extractors
   - `Chain []Extractor` — for chained extractors, stores all extractors in the chain
   - `Source Source` — metadata about the extraction source type

2. **`Source` type** (integer enum):
   - `SourceHeader` (0), `SourceAuthHeader` (1), `SourceForm` (2), `SourceQuery` (3), `SourceParam` (4), `SourceCookie` (5), `SourceCustom` (6)

3. **`ErrNotFound` sentinel error**: `errors.New("value not found")` — returned when the requested value is missing or empty.

4. **Extractor factory functions**, each returning an `Extractor` with appropriate `Source` and `Key` metadata:
   - `FromHeader(header string)` — extracts from HTTP header; returns `ErrNotFound` if header is empty
   - `FromCookie(key string)` — extracts from cookie
   - `FromQuery(param string)` — extracts from URL query parameter
   - `FromParam(param string)` — extracts from URL path parameter (with URL unescaping)
   - `FromForm(param string)` — extracts from form data
   - `FromAuthHeader(authScheme string)` — extracts from Authorization header with RFC 9110 compliance; sets `Key` to `"Authorization"` (the underlying header name) and `AuthScheme` to the provided scheme:
     - Case-insensitive scheme matching
     - Requires at least one space between scheme and credentials
     - Validates credentials using token68 character set (`[A-Za-z0-9\-._~+/]+=*`)
     - Returns `ErrNotFound` if scheme doesn't match, header is missing, or credentials are invalid
   - `FromCustom(key string, fn func(Ctx) (string, error))` — wraps a custom function with `Source: SourceCustom` and `Key: key`; if `fn` is nil, replaces it with a default function that returns `ErrNotFound`
   - `Chain(extractors ...Extractor)` — tries each extractor in order, returns the first successful result; returns `ErrNotFound` if all fail or no extractors provided; when extractors are provided, the resulting `Extractor` inherits `Source` and `Key` from the first extractor and its `Chain` field stores a defensive copy of all extractors; when called with no extractors, uses `Source: SourceCustom`

---

## Target 3: Exponential Backoff Retry Addon

For operations that may transiently fail (network calls, resource acquisition), the framework should provide a built-in retry mechanism. We plan to add an `addon/retry` package with configurable exponential backoff that includes jitter to prevent thundering herd problems.

Usage: `backoff := retry.NewExponentialBackoff(); err := backoff.Retry(func() error { return makeAPICall() })`.

### Requirements

1. **`ExponentialBackoff` struct** (in package `retry`, importable from `{module}/addon/retry`):
   - `InitialInterval time.Duration` — starting backoff interval
   - `MaxBackoffTime time.Duration` — cap on sleep duration
   - `Multiplier float64` — multiplier applied to interval after each retry
   - `MaxRetryCount int` — maximum number of retries
   - `currentInterval time.Duration` — internal tracking of current interval (unexported-like but exported field)

2. **`Config` struct** (same fields as `ExponentialBackoff`, used for initialization):
   - `InitialInterval time.Duration`
   - `MaxBackoffTime time.Duration`
   - `Multiplier float64`
   - `MaxRetryCount int`
   - `currentInterval time.Duration` — included for symmetry with `ExponentialBackoff`; typically left as zero in `Config` literals (defaults to `InitialInterval` after `NewExponentialBackoff` constructs the instance)
   - Default values via `DefaultConfig`:
     - `InitialInterval`: 1 second
     - `MaxBackoffTime`: 32 seconds
     - `Multiplier`: 2.0
     - `MaxRetryCount`: 10
     - `currentInterval`: 0 (will be set to `InitialInterval` by `NewExponentialBackoff`)

3. **`NewExponentialBackoff(config ...Config) *ExponentialBackoff`** — creates a new instance with defaults for any unspecified fields. After construction, `currentInterval` must equal `InitialInterval`.

4. **`Retry(f func() error) error`** — executes `f` up to `MaxRetryCount` times:
   - If `f` returns nil, returns nil immediately
   - Between retries, sleeps for a duration computed by the backoff algorithm
   - Returns the last error if all retries fail

5. **Backoff calculation**: Implemented internally as an unexported method `next() time.Duration` on `*ExponentialBackoff`. This method computes and returns the next sleep duration, then updates `currentInterval` by multiplying it by `Multiplier`. The jitter must be generated by calling `rand.Int(rand.Reader, big.NewInt(1000))` from `crypto/rand` to obtain a random millisecond offset (up to 1 second added). The resulting sleep duration is capped at `MaxBackoffTime`. If `rand.Int` returns an error, `next()` should return `MaxBackoffTime` as a fallback and must **not** update `currentInterval`.

6. **`configDefault(config ...Config) Config`** — unexported helper for config normalization. When called with no arguments, returns `DefaultConfig`. When called with a `Config`, returns that config, except that any field with a zero or non-positive value is replaced with the corresponding `DefaultConfig` value.

---

## Target 4: Request Binding System

Currently, parsing request data requires separate calls for each source (query, body, headers). We plan to introduce a unified `Bind` type that provides a consistent interface for binding request data from any source into Go structs, with support for custom binders, struct validation, and auto error handling.

Usage: a handler calls `c.Bind().JSON(&payload)` to parse JSON body, `c.Bind().Query(&filters)` to parse query params, or `c.Bind().All(&combined)` to merge all sources.

### Requirements

1. **`CustomBinder` interface** (root package):
   - `Name() string` — binder identifier for lookup
   - `MIMETypes() []string` — content types this binder handles
   - `Parse(c Ctx, out any) error` — parses request into `out`

2. **`StructValidator` interface** (root package):
   - `Validate(out any) error` — validates the struct after binding

3. **`Bind` struct** (root package, file `bind.go`): manages binding context.
   - Pool-based lifecycle: `AcquireBind() *Bind` and `ReleaseBind(b *Bind)` for `sync.Pool` management
   - **Error handling modes**:
     - `WithoutAutoHandling() *Bind` — returns errors to caller (default behavior)
     - `WithAutoHandling() *Bind` — on error, sets HTTP 400 status and returns a `*Error` with message `"Bad request: {original error}"`

4. **Binding methods** (all on `*Bind`, all return `error`):
   - `Header(out any)` — binds from request headers
   - `RespHeader(out any)` — binds from response headers
   - `Cookie(out any)` — binds from cookies
   - `Query(out any)` — binds from URL query parameters
   - `JSON(out any)` — binds from JSON request body
   - `CBOR(out any)` — binds from CBOR request body
   - `XML(out any)` — binds from XML request body
   - `Form(out any)` — binds from form data (url-encoded and multipart)
   - `URI(out any)` — binds from route parameters
   - `MsgPack(out any)` — binds from MessagePack request body
   - `Body(out any)` — auto-detects content type and delegates to the appropriate binder
   - `All(out any)` — merges from multiple sources with precedence: URI > Body > Query > Header > Cookie (later sources don't overwrite non-zero values from earlier sources)
   - `Custom(name string, dest any)` — looks up a registered custom binder by name

5. **`binder` sub-package** (importable from `{module}/binder`): Contains per-format binder implementations. Key exports:
   - Pool variables: `HeaderBinderPool`, `RespHeaderBinderPool`, `CookieBinderPool`, `QueryBinderPool`, `FormBinderPool`, `URIBinderPool`, `XMLBinderPool`, `JSONBinderPool`, `CBORBinderPool`, `MsgPackBinderPool`
   - Error sentinels: `ErrSuitableContentNotFound`, `ErrMapNotConvertible` (returned when the destination map has a value type that cannot be converted from string values, e.g. `map[string][]int`), `ErrMapNilDestination`
   - Pool helpers: `GetFromThePool[T any](pool *sync.Pool) T`, `PutToThePool[T any](pool *sync.Pool, binder T)`

---

## Target 5: HTTP Client Package

The framework needs a first-class HTTP client that integrates with its ecosystem — supporting the same content encoders, cookie handling, and middleware patterns. We plan to introduce a `client` package with a builder-pattern API, hook system for request/response interception, and support for multiple transport backends.

Usage: `c := client.New(); resp, err := c.R().SetJSON(payload).Post("https://api.example.com/data")`.

### Requirements

1. **`Client` struct** (in package `client`, importable from `{module}/client`): The main HTTP client.
   - **Transport methods** (delegating to fasthttp):
     - `Do(req *fasthttp.Request, resp *fasthttp.Response) error`
     - `DoTimeout(req *fasthttp.Request, resp *fasthttp.Response, timeout time.Duration) error`
     - `DoDeadline(req *fasthttp.Request, resp *fasthttp.Response, deadline time.Time) error`
     - `DoRedirects(req *fasthttp.Request, resp *fasthttp.Response, maxRedirects int) error`
     - `CloseIdleConnections()`
   - **Transport accessors**:
     - `FasthttpClient() *fasthttp.Client`
     - `HostClient() *fasthttp.HostClient`
     - `LBClient() *fasthttp.LBClient`
   - **Request builder**: `R() *Request` — returns a pooled Request bound to this client
   - **Hook management**:
     - `RequestHook() []RequestHook` — returns user-defined request hooks (initially empty on a new client)
     - `AddRequestHook(h ...RequestHook) *Client` — appends request hooks
     - `ResponseHook() []ResponseHook` — returns user-defined response hooks (initially empty on a new client)
     - `AddResponseHook(h ...ResponseHook) *Client` — appends response hooks
   - **Encoder/decoder configuration** (getter/setter pairs, each setter returns `*Client` for chaining). All six encoder/decoder fields are pre-populated with standard library implementations by default (e.g. `encoding/json.Marshal` for JSON, `encoding/xml.Marshal` for XML); they are non-nil on a freshly constructed `Client`:
     - JSON: `JSONMarshal()`, `SetJSONMarshal(f)`, `JSONUnmarshal()`, `SetJSONUnmarshal(f)`
     - XML: `XMLMarshal()`, `SetXMLMarshal(f)`, `XMLUnmarshal()`, `SetXMLUnmarshal(f)`
     - CBOR: `CBORMarshal()`, `SetCBORMarshal(f)`, `CBORUnmarshal()`, `SetCBORUnmarshal(f)`
   - **TLS**: `TLSConfig() *tls.Config`
   - **Logger**: `Logger()` — returns the logger configured for this client; may return nil initially

2. **`RequestHook` type**: `func(*Client, *Request) error`
   **`ResponseHook` type**: `func(*Client, *Response, *Request) error`

3. **Client construction** — the package provides four constructor functions. Each constructor sets exactly one transport backend; the other two transport accessor methods return nil:
   - `New() *Client` — creates a default client backed by a new `*fasthttp.Client`
   - `NewWithClient(c *fasthttp.Client) *Client` — creates from an existing `*fasthttp.Client`; panics if `c` is nil
   - `NewWithHostClient(hc *fasthttp.HostClient) *Client` — creates from an existing `*fasthttp.HostClient`; panics if `hc` is nil
   - `NewWithLBClient(lb *fasthttp.LBClient) *Client` — creates from an existing `*fasthttp.LBClient`; panics if `lb` is nil

4. **`CookieJar`** support for automatic cookie management across requests.

---

## Target 6: Static File Middleware

The framework's filesystem middleware needs to be replaced with a dedicated static file serving middleware that uses Go's `fs.FS` interface for flexible file sources (embedded files, OS directories, etc.). The new middleware should support directory browsing, byte-range requests, cache control, and direct download mode.

Usage: `app.Use("/assets", static.New("./public"))` or with embedded FS: `app.Use("/", static.New("", static.Config{FS: embeddedFS}))`.

### Requirements

1. **`New(root string, cfg ...Config) fiber.Handler`** (in package `static`, importable from `{module}/middleware/static`):
   - `root` is the filesystem root path for serving files
   - Returns a handler that serves static files from the root

2. **`Config` struct**:
   - `FS fs.FS` — optional filesystem interface (embed.FS, os.DirFS, etc.); default: nil (uses OS filesystem via `root`)
   - `Next func(c Ctx) bool` — skip middleware when true; default: nil
   - `ModifyResponse Handler` — alter the response before sending; default: nil
   - `NotFoundHandler Handler` — handle missing files; default: nil
   - `IndexNames []string` — index file names for directory access; default: `["index.html"]`
   - `CacheDuration time.Duration` — expiration for inactive file handlers; default: `10 * time.Second`
   - `MaxAge int` — Cache-Control max-age in seconds; default: 0. When `MaxAge > 0`, sets the `Cache-Control` header to `"public, max-age={MaxAge}"`
   - `Compress bool` — enable compressed file caching; default: false
   - `ByteRange bool` — enable byte-range requests (HTTP 206); default: false
   - `Browse bool` — enable directory browsing; default: false
   - `Download bool` — enable direct download mode (Content-Disposition: attachment); default: false

3. **`ConfigDefault`** exported variable with the default configuration.

4. **`ErrInvalidPath`** exported error: `errors.New("invalid path")` — returned for directory traversal attempts.

5. **Path sanitization**: The middleware must prevent directory traversal attacks by sanitizing requested paths before serving files.

---

## Target 7: Route Registration Interface

The current route registration API requires separate method calls for each HTTP verb, making complex route trees verbose. We plan to introduce a `Register` interface with a chainable API that allows fluent route definition. Routes can be chained with nested path prefixes using `RouteChain`.

Usage: `app.RouteChain("/api").RouteChain("/v1").Get(handler).Post(handler)` registers GET and POST handlers at `/api/v1`.

### Requirements

1. **`Register` interface** (root package, file `register.go`): Defines the chainable route registration API.
   - HTTP verb methods: `All`, `Get`, `Head`, `Post`, `Put`, `Delete`, `Connect`, `Options`, `Trace`, `Patch` — each with signature `(handler any, handlers ...any) Register`
   - `Add(methods []string, handler any, handlers ...any) Register` — register for specific methods
   - `RouteChain(path string) Register` — create a sub-registration with a nested path prefix

2. **`Registering` struct** (implements `Register`):
   - Fields: `app *App`, `group *Group`, `path string`
   - Each HTTP method delegates to the app's internal route registration
   - `RouteChain` creates a new `Registering` with the combined path prefix
   - Handler parameters use `any` type to support multiple handler signatures

3. **`App.RouteChain(path string) Register`** — entry point that creates a `Registering` instance bound to the app with the given path prefix.

---

## Completion Criteria

- All new types, functions, and packages importable from their documented paths
- `State` is accessible via `app.State()` and supports concurrent access
- Extractors are usable by middleware for consistent value extraction
- Retry addon provides configurable exponential backoff with jitter
- Binding system handles all major content types and supports custom binders
- Client package supports request building, hooks, and multiple transport backends
- Static middleware serves files from both OS and embedded filesystems
- Route registration supports fluent chaining with nested path prefixes
- Existing handler patterns and core APIs remain functional
