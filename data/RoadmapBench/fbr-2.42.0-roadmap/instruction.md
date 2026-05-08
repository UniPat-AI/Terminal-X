# High-Performance HTTP Framework Enhancement Roadmap

## Overview

This library is a high-performance, Express-inspired HTTP web framework for Go, built on top of the fastest HTTP engine available. Its development focuses on providing an ergonomic API surface for building web applications while maintaining extreme throughput and low memory allocation.

---

## Goals

Our plan for this release centers on expanding the middleware ecosystem with two significant new capabilities: **early data handling** for TLS 1.3 connections and **idempotency key support** for fault-tolerant APIs. The idempotency middleware is the most architecturally complex addition — it introduces request-scoped locking, response caching with serialization, and key validation, forming a complete server-side deduplication system. The early data middleware complements it by giving applications control over which requests are safe to process before the TLS handshake completes.

Alongside these middleware additions, we are introducing new proxy forwarding utilities that enable domain-based routing and round-robin load balancing as simple handler functions. We are also filling a gap in the core context API by adding a convenience method for parsing integer query parameters, and enhancing the favicon middleware to support configurable URL paths.

The following capabilities are planned for this release:

- **Target 1: Integer Query Parameter Parsing** — Add a convenience method to extract and parse integer values from URL query strings
- **Target 2: TLS 1.3 Early Data Middleware** — Implement middleware that controls acceptance of TLS 1.3 early data ("0-RTT") requests
- **Target 3: Idempotency Key Middleware** — Implement a complete request deduplication system using idempotency keys with locking, caching, and key validation
- **Target 4: Domain-Aware Proxy Forwarding** — Add proxy handler functions for domain-based forwarding and round-robin load balancing
- **Target 5: Configurable Favicon URL** — Allow the favicon middleware to serve favicons at custom URL paths

---

## Target 1: Integer Query Parameter Parsing

HTTP handlers frequently need to read integer values from query strings — pagination offsets, resource IDs, quantity parameters. Currently, extracting an integer requires calling the string-based `Query` method followed by manual `strconv.Atoi` conversion and default-value logic. This boilerplate appears in virtually every CRUD handler.

We plan to add a dedicated method on the request context that handles this pattern in a single call: parse the query parameter as an integer, fall back to a caller-supplied default if the value is missing or non-numeric, and fall back to zero if no default is provided.

**Typical usage:** a handler receiving `GET /items?page=3&limit=abc` can call the new method with key `"page"` to get `3`, and with key `"limit"` (with default `20`) to get `20`.

### Requirements

1. **`QueryInt` method on `Ctx`** — signature: `QueryInt(key string, defaultValue ...int) int`
   - Parses the query parameter identified by `key` as a base-10 integer.
   - If parsing succeeds, returns the parsed integer value.
   - If the key is absent, empty, or the value is not a valid integer:
     - Returns the first element of `defaultValue` if provided.
     - Returns `0` if `defaultValue` is not provided.

---

## Target 2: TLS 1.3 Early Data Middleware

TLS 1.3 introduces "early data" (0-RTT), allowing clients to send application data in the first TLS flight before the handshake completes. While this reduces latency, early data is susceptible to replay attacks. Applications need a way to control which requests are allowed to proceed as early data and which should be rejected.

We plan to introduce a middleware package (`middleware/earlydata`) that intercepts requests, determines whether they carry early data, and decides whether to allow or reject them based on configurable policies. The middleware also exposes a helper function so downstream handlers can check whether a given request was processed as early data.

**Typical usage:** register the middleware with `app.Use(earlydata.New())`. By default, safe HTTP methods (GET, HEAD) are allowed as early data while unsafe methods (POST, PUT, DELETE) are rejected with a `425 Too Early` status. Downstream handlers can call `earlydata.IsEarly(c)` to check if the current request is an early-data request.

### Requirements

1. **Package location**: `middleware/earlydata`

2. **`New` function** — signature: `New(config ...Config) fiber.Handler`
   - Returns a middleware handler.
   - If no config is provided, uses `ConfigDefault`.

3. **`IsEarly` function** — signature: `IsEarly(c *fiber.Ctx) bool`
   - Returns `true` if the request was allowed as early data by this middleware, `false` otherwise.
   - Works by checking a context-local value set by the middleware.

4. **`Config` struct** with the following fields:
   - `Next func(c *fiber.Ctx) bool` — skip middleware when returns true. Default: `nil`.
   - `IsEarlyData func(c *fiber.Ctx) bool` — determines if the request is an early-data request. Default: checks if the `"Early-Data"` request header equals `"1"`.
   - `AllowEarlyData func(c *fiber.Ctx) bool` — determines if an early-data request should be allowed. Default: allows if the HTTP method is safe (using `fiber.IsMethodSafe`).
   - `Error error` — the error returned when an early-data request is rejected. Default: `fiber.ErrTooEarly`.

5. **`ConfigDefault` variable** — exported `Config` value with the defaults described above.

6. **Constants**: `DefaultHeaderName = "Early-Data"` and `DefaultHeaderTrueValue = "1"` (exported).

7. **Middleware behavior**:
   - If `Next` returns true, skip the middleware entirely.
   - If the proxy is not trusted (i.e., `c.IsProxyTrusted()` returns false), immediately return the `Error`.
   - If `IsEarlyData` returns false, continue to the next handler (not early data).
   - If `IsEarlyData` returns true and `AllowEarlyData` returns true, mark the request as early data (so `IsEarly` returns true) and continue.
   - If `IsEarlyData` returns true and `AllowEarlyData` returns false, return the `Error`.

---

## Target 3: Idempotency Key Middleware

Network failures, client retries, and load balancer replays can cause the same request to arrive at a server multiple times. Without server-side deduplication, these duplicate requests may trigger duplicate side effects (double charges, duplicate database inserts, etc.). An idempotency key mechanism allows clients to attach a unique key to each request; the server caches the response for that key and returns the cached response on subsequent requests with the same key.

We plan to introduce a middleware package (`middleware/idempotency`) that implements the idempotency key pattern as described in the IETF draft (draft-ietf-httpapi-idempotency-key-header). The middleware handles key extraction, validation, locking (to prevent concurrent processing of the same key), response caching, and cache retrieval — all transparently to the application handler.

**Typical usage:** register with `app.Use(idempotency.New(idempotency.Config{Lifetime: 42 * time.Minute}))`. Clients include an `X-Idempotency-Key` header with a UUID. The first request executes normally and caches the response; subsequent requests with the same key return the cached response without re-executing the handler. After the configured lifetime, the cached response expires and the next request with that key executes anew.

### Requirements

1. **Package location**: `middleware/idempotency`

2. **`New` function** — signature: `New(config ...Config) fiber.Handler`
   - Returns a middleware handler implementing the idempotency key pattern.

3. **`IsFromCache` function** — signature: `IsFromCache(c *fiber.Ctx) bool`
   - Returns `true` if the current response was served from the idempotency cache.

4. **`WasPutToCache` function** — signature: `WasPutToCache(c *fiber.Ctx) bool`
   - Returns `true` if the current response was stored in the idempotency cache during this request.

5. **`ErrInvalidIdempotencyKey`** — exported `error` variable for invalid key validation failures.

6. **`Config` struct** with the following fields:
   - `Next func(c *fiber.Ctx) bool` — skip middleware when returns true. Default: skips when the HTTP method is safe (using `fiber.IsMethodSafe`).
   - `Lifetime time.Duration` — maximum cache duration for an idempotency key. Default: `30 * time.Minute`.
   - `KeyHeader string` — name of the request header containing the idempotency key. Default: `"X-Idempotency-Key"`.
   - `KeyHeaderValidate func(string) error` — validates the idempotency key format. Default: checks that the key length is exactly 36 characters (UUID length); returns an error wrapping `ErrInvalidIdempotencyKey` if invalid.
   - `KeepResponseHeaders []string` — list of response headers to keep in the cached response. Default: `nil` (keep all headers).
   - `Lock Locker` — a locker implementation for key-level mutual exclusion. Default: a new `MemoryLock` instance.
   - `Storage fiber.Storage` — storage backend for cached responses. Default: an in-memory storage with GC interval set to half of `Lifetime`.

7. **`ConfigDefault` variable** — exported `Config` value with the defaults described above.

8. **`Locker` interface**:
   - `Lock(key string) error`
   - `Unlock(key string) error`

9. **`MemoryLock` struct** — an exported implementation of `Locker` using per-key mutexes:
   - Constructor: `NewMemoryLock() *MemoryLock`
   - `Lock(key)` acquires (or creates) a mutex for the given key. Blocks if already locked.
   - `Unlock(key)` releases the mutex. Unlocking an unknown key is a no-op (no error).
   - Must satisfy: `var _ Locker = (*MemoryLock)(nil)`

10. **Middleware behavior**:
    - Requests where `Next` returns true or where the idempotency key header is empty bypass the middleware.
    - The key is validated using `KeyHeaderValidate`; invalid keys receive the validation error.
    - For a previously-seen key whose cached response has not expired, the middleware returns the cached response (preserving status code, headers, and body) and marks the request as from-cache.
    - For a new key, the middleware executes the next handler. Concurrent requests with the same key must not invoke the handler more than once — only the first request executes, and subsequent requests receive the same cached result.
    - If the handler returns an error, the error is propagated and no caching occurs.
    - On success, the complete response (status code, headers, body) is cached for the configured lifetime, and the request is marked as put-to-cache.

---

## Target 4: Domain-Aware Proxy Forwarding

The existing proxy middleware supports load-balanced forwarding via `Balancer`, but lacks convenient single-call functions for two common patterns: forwarding requests that match a specific domain, and simple round-robin forwarding across a list of backend servers without the full `Balancer` configuration ceremony.

We plan to add two new handler-returning functions to the proxy middleware package that cover these patterns as simple, composable building blocks.

**Typical usage:** `app.Get("/payments", proxy.DomainForward("api.example.com", "http://localhost:8000"))` forwards requests whose `Host` header matches `"api.example.com"` to the target address. `app.Use(proxy.BalancerForward([]string{"http://srv1:3001", "http://srv2:3002"}))` distributes requests across the listed servers using round-robin.

### Requirements

1. **`DomainForward` function** — signature: `DomainForward(hostname string, addr string, clients ...*fasthttp.Client) fiber.Handler`
   - Returns a handler that compares the request's `Host` header value against `hostname`.
   - If matched, proxies the request to `addr + c.OriginalURL()` using the existing `Do` function (passing optional `clients`).
   - If not matched, returns `nil` (no-op, allows the next handler to run).

2. **`BalancerForward` function** — signature: `BalancerForward(servers []string, clients ...*fasthttp.Client) fiber.Handler`
   - Returns a handler that selects a backend server from `servers` using round-robin rotation.
   - Distributes requests across the listed servers in round-robin order.
   - If the selected server URL does not start with `"http"`, prepends `"http://"`.
   - Sets the `X-Real-IP` header on the forwarded request to the client's IP (`c.IP()`).
   - Proxies the request to `server + c.OriginalURL()` using the existing `Do` function (passing optional `clients`).

---

## Target 5: Configurable Favicon URL

The favicon middleware currently only responds to requests at the hardcoded path `/favicon.ico`. Some applications serve favicons at alternative paths (e.g., `/favicon.svg`, `/assets/icon.png`) or need to support multiple favicon endpoints.

We plan to add a `URL` configuration field to the favicon middleware so that the path at which the middleware intercepts requests is configurable.

**Typical usage:** `app.Use(favicon.New(favicon.Config{File: "./icon.svg", URL: "/favicon.svg"}))` serves the favicon file at `/favicon.svg` instead of the default `/favicon.ico`.

### Requirements

1. **`URL` field** added to `favicon.Config` struct — type `string`, JSON tag `"url"`.
   - Specifies the URL path at which the favicon middleware intercepts requests.
   - Default value: `"/favicon.ico"` (the existing hardcoded path, referenced via the package-level `fPath` constant).
   - When empty string is provided, defaults to `"/favicon.ico"`.

2. **`ConfigDefault`** updated to include `URL` with the default value.

3. **Behavior change**: the middleware intercepts requests at the path specified by `cfg.URL` instead of the hardcoded default, allowing custom favicon URL paths.

---

## Completion Criteria

- All new functions and types importable from their documented package paths
- Existing APIs remain unchanged (backward compatibility)
- The `earlydata` and `idempotency` middleware packages are fully self-contained with their own `Config`, `ConfigDefault`, and `New` function
- The idempotency middleware correctly handles concurrent requests for the same key without duplicate handler execution
- The proxy forwarding functions integrate with the existing `Do` function for actual HTTP forwarding
