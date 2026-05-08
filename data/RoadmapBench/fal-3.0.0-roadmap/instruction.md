# Web Framework Development Roadmap

## Overview

The framework has matured as a high-performance WSGI toolkit, but the Python ecosystem is rapidly converging on asynchronous I/O as the standard approach for building scalable web services. Rather than creating an entirely separate async framework, the goal of this development cycle is to embrace the ASGI specification — the async counterpart to WSGI — so that a single codebase can serve both synchronous and asynchronous workloads. This is the defining change: first-class ASGI support, including full HTTP request/response handling and real-time WebSocket communication, all accessible through the same routing, middleware, and testing infrastructure that WSGI users already know.

Alongside the ASGI work, the framework's media handling pipeline is being significantly expanded. Two new built-in media handlers — for multipart form data and URL-encoded forms — will let applications process common web form submissions without third-party dependencies. A new CORS middleware provides out-of-the-box cross-origin resource sharing for both WSGI and ASGI apps. An application inspection module gives developers programmatic and human-readable introspection into their app's routing table, middleware stack, sinks, and error handlers. Finally, new specialized error types improve the framework's error taxonomy, enabling more precise error handling for media parsing failures and unmatched routes.

Before starting, study the existing `App` class (the WSGI application entry point), the `Request`/`Response` objects, the `testing` module (especially `TestClient` and `simulate_*` methods), and the `media` package structure. The ASGI app class will inherit from the WSGI `App` and override the call interface; the testing infrastructure must be extended to drive ASGI apps through an async conductor pattern.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: ASGI HTTP Support**
- **Target 2: ASGI WebSocket and Server-Sent Events**
- **Target 3: Multipart Form Data Handler**
- **Target 4: CORS Middleware**
- **Target 5: Application Inspection**
- **Target 6: URL-Encoded Form Handler and New Error Types**

---

## Target 1: ASGI HTTP Support

The framework needs a full ASGI application class that can handle HTTP requests asynchronously. This is the foundation that all other async features build upon — without it, async responders, WebSocket, and SSE are impossible.

Once implemented, users can write async resource classes and serve them via any ASGI server:

```python
import falcon.asgi

class ThingsResource:
    async def on_get(self, req, resp):
        resp.media = {'items': await fetch_items()}

app = falcon.asgi.App()
app.add_route('/things', ThingsResource())
# Run with: uvicorn myapp:app
```

### Requirements

1. **`falcon/asgi/__init__.py`** (new package):

Create the `falcon.asgi` package exporting: `App`, `Request`, `Response`, `BoundedStream`, `SSEvent`, `WebSocket`, `WebSocketOptions`.

2. **`falcon/asgi/app.py`** (new file):

An ASGI application class `App` that implements the ASGI callable interface `async __call__(self, scope, receive, send)`. It must:

- Support the `http` scope type for standard HTTP request handling
- Support the `lifespan` scope type for startup/shutdown events
- Require ASGI version 3.x (reject unsupported versions gracefully via lifespan failure events)
- Validate HTTP spec versions (support 1.0, 1.1, 2.0)
- Reject unsupported scope types by raising `UnsupportedScopeError`
- Route requests to async responder methods (`async def on_get`, `async def on_post`, etc.) on resource classes
- Enforce that all responders on ASGI resources are coroutine functions; raise `TypeError` if a synchronous responder is registered on an ASGI app (message: "responder must be a non-blocking async coroutine")
- Conversely, the WSGI `App` must reject coroutine responders with a `TypeError` indicating that the responder must be a regular synchronous method

3. **`falcon/asgi/request.py`** and **`falcon/asgi/response.py`** (new files):

ASGI-specific `Request` and `Response` classes that handle the async read/write patterns required by ASGI. The response must support:
- Setting `text`, `data`, `media`, and `stream` attributes (same interface as WSGI)
- Async generator streams and file-like objects with async `read()` methods
- `set_stream()` helper for setting stream with content length
- SSE support via a `sse` attribute that accepts an async iterable of `SSEvent` objects

4. **`falcon/asgi/stream.py`** (new file):

An async `BoundedStream` for reading ASGI request bodies.

5. **`falcon/util/sync.py`** (new file):

Async/sync bridge utilities:
- `sync_to_async(func, *args, **kwargs)`: run a synchronous callable in an executor
- `async_to_sync(coroutine, *args, **kwargs)`: invoke a coroutine from synchronous code
- `wrap_sync_to_async(func)`: wrap a sync callable as a coroutine (thread-safe by default)
- `wrap_sync_to_async_unsafe(func)`: wrap a sync callable as a coroutine without thread safety
- `create_task(coroutine)`: create an asyncio task
- `get_running_loop()`: get the current running event loop
- `runs_sync(coroutine)`: decorator making a coroutine callable synchronously

These must be importable from `falcon` directly (e.g., `falcon.sync_to_async`, `falcon.async_to_sync`).

6. **`falcon/testing/` updates**:

Extend the testing module with ASGI support:
- `ASGIConductor`: an async context manager for testing ASGI apps; supports `await conductor.simulate_get()`, `simulate_post()`, etc. Entering the conductor as an async context manager triggers ASGI lifespan startup; exiting triggers shutdown. It must not wrap a WSGI `App`: using `ASGIConductor` as an async context manager with a WSGI callable must `raise CompatibilityError` (same intent as `TestClient`).
- `TestClient`: when wrapping an ASGI `App`, entering it as an async context manager should return an `ASGIConductor`. Attempting to use `TestClient` as an async context manager with a WSGI app should raise `CompatibilityError`. When wrapping an ASGI `App`, the synchronous `simulate_*` methods should also work by internally running the ASGI protocol via an asyncio event loop. When the client is constructed with default `headers=` (per the existing WSGI `TestClient` keyword argument), those defaults must be merged into every simulated ASGI request—both for synchronous `simulate_*` and for `await conductor.simulate_*()` on an `ASGIConductor` obtained via `async with TestClient(asgi_app, headers=...)`.
- `create_scope(**kwargs)`: create an ASGI HTTP scope dict; must validate scheme (only `http`/`https`), reject query strings starting with `?`, support cookies dict
- `ASGIRequestEventEmitter`, `ASGIResponseEventCollector`: low-level ASGI event helpers
- `ASGILifespanEventEmitter(shutting_down)`: lifespan event helper; `shutting_down` is an `asyncio.Condition` controlling when shutdown is sent
- `SimpleTestResourceAsync`: async version of `SimpleTestResource`
- Simulated ASGI HTTP responses (whether obtained via synchronous `TestClient.simulate_*` or via `ASGIConductor`) must expose the **same result surface as** the existing WSGI `falcon.testing.client.Result`: `status` as the full PEP 3333 status string (e.g. `'200 OK'`, not only `'200'`), `status_code` as an integer, `headers` as case-insensitive dict-like access, and consistent `content` / `text` / `json` behavior.

7. **`falcon/errors.py` updates**:

New error classes for ASGI:
- `CompatibilityError(ValueError)`: raised when mixing WSGI/ASGI incorrectly
- `UnsupportedScopeError(RuntimeError)`: raised for unsupported ASGI scope types
- `UnsupportedError(RuntimeError)`: raised for unsupported HTTP versions

8. **`falcon/__init__.py` updates**:

Export new symbols: `App` (the WSGI app, renamed from `API`), all new error classes, all sync/async utilities, `ASGI_SUPPORTED` boolean flag, `BoundedStream` (from `falcon.stream`).

---

## Target 2: ASGI WebSocket and Server-Sent Events

Building on the ASGI core, the framework needs real-time communication support through WebSocket connections and Server-Sent Events streaming.

Once implemented, a resource can handle WebSocket connections alongside regular HTTP:

```python
class ChatResource:
    async def on_websocket(self, req, ws):
        await ws.accept()
        while True:
            msg = await ws.receive_text()
            await ws.send_text(f'echo: {msg}')
```

And stream Server-Sent Events by assigning an async iterable of `SSEvent` objects to `resp.sse`:

```python
class EventStream:
    async def on_get(self, req, resp):
        async def emitter():
            yield SSEvent(text='hello')
            yield SSEvent(json={'count': 42}, event='update')
        resp.sse = emitter()
```

### Requirements

1. **`falcon/asgi/ws.py`** (new file):

A `WebSocket` class that wraps the ASGI WebSocket protocol. Resource classes handle WebSocket connections via `async def on_websocket(self, req, ws)` responders. The `WebSocket` object provides:
- `ws.subprotocols` (tuple of str): read-only tuple of subprotocols requested by the client during the handshake
- `await ws.accept(subprotocol=None)`: accept the connection
- `await ws.close(code=1000)`: close the connection
- `await ws.send_text(data)` / `await ws.send_data(data)` / `await ws.send_media(media)`: send messages
- `await ws.receive_text()` / `await ws.receive_data()` / `await ws.receive_media()`: receive messages

A `WebSocketOptions` class for configuring WebSocket behavior (max receive buffer, media handlers, error close codes).

New error classes:
- `WebSocketDisconnected(ConnectionError)`: base disconnect error
- `WebSocketPathNotFound(WebSocketDisconnected)`: no route matched the WebSocket path; instances should expose a default WebSocket close `code` of **3404** (convention: 3000 + HTTP 404) when no path matches
- `WebSocketHandlerNotFound(WebSocketDisconnected)`: route exists but has no `on_websocket` responder
- `WebSocketServerError(WebSocketDisconnected)`: server error during WebSocket handling

2. **`falcon/asgi/structures.py`** (new file):

An `SSEvent` class for Server-Sent Events. Constructor accepts keyword arguments:
- `data` (bytes): raw byte data
- `text` (str): string data (UTF-8 encoded)
- `json` (object): JSON-serializable object
- `event` (str): event type identifier
- `event_id` (str): event ID
- `retry` (int): reconnection time in milliseconds
- `comment` (str): comment line

A `serialize(handler=None)` method produces the SSE wire format as `bytes` (each field on its own line, double newline between events). If no content is provided, emit a `: ping` keepalive comment. The `data`/`text`/`json` fields are mutually exclusive with `data` taking priority.

Responses stream SSE by setting `resp.sse` to an async iterable of `SSEvent` instances.

3. **Testing updates**:
- `ASGIWebSocketSimulator`: simulates WebSocket client connections for testing. Provides async methods: `send_text(payload)`, `send_data(payload)`, `send_json(media)`, `receive_text()`, `receive_data()`, `receive_json()`, `close()`. Also exposes the `closed` (bool), `close_code` (int), and `subprotocol` (str or None — the subprotocol selected during the WebSocket handshake) properties.
- `ASGIConductor`: in addition to HTTP `simulate_*` methods, provide `simulate_ws(path='/', subprotocols=None)` as an **async context manager** that drives a WebSocket handshake against the ASGI app and yields a client-side object with the same surface as `ASGIWebSocketSimulator` (the simulator may be the implementation detail).
- `create_scope_ws()`: creates an ASGI WebSocket scope

---

## Target 3: Multipart Form Data Handler

Applications that accept file uploads or complex form submissions need a robust multipart parser. The framework should provide a built-in handler for `multipart/form-data` that integrates with the existing media handler pipeline.

Once registered, the multipart handler allows direct iteration over form parts:

```python
class UploadResource:
    def on_post(self, req, resp):
        for part in req.get_media():
            if part.filename:
                save_file(part.secure_filename, part.data)
            else:
                process_field(part.name, part.text)
```

### Requirements

1. **`falcon/media/multipart.py`** (new file):

`MultipartFormHandler(BaseHandler)`: a media handler registered for `multipart/form-data`. When `req.get_media()` is called on a multipart request, it returns an iterable of `BodyPart` objects.

`BodyPart`: represents a single part in a multipart message. Properties and methods:
- `name`: the form field name (from Content-Disposition)
- `filename`: the original filename (if present)
- `secure_filename`: a sanitized version of the filename, safe for filesystem use
- `content_type`: the part's content type (defaults to `text/plain`)
- `data`: the raw bytes of the part body (reads and caches the stream)
- `text`: the decoded string content
- `stream`: a stream-like object for reading the part body incrementally
- `get_media()`: deserialize the part body using the configured media handlers (e.g., parse a JSON part as a dict)
- `get_data()`: read and return the part body as bytes

`MultipartParseError(MediaMalformedError)`: raised on malformed input.

`MultipartParseOptions`: configuration for multipart parsing:
- `max_body_part_buffer_size` (int): maximum size for buffering a part body; default `1048576` (1 MiB). Exceeding this limit for any part must raise `MultipartParseError`.
- `max_body_part_count` (int): maximum number of parts
- `max_body_part_headers_size` (int): maximum size for part headers

The handler's `serialize()` method should raise `NotImplementedError` (multipart serialization is not supported).

The handler instance exposes its configuration via a `parse_options` attribute of type `MultipartParseOptions`, allowing runtime adjustment of limits (e.g., `handler.parse_options.max_body_part_count = 10`). An empty body (no parts found) should raise `MultipartParseError`.

2. **`falcon/request.py` updates**:

Add a `get_media()` method to the WSGI `Request` class that dispatches to the appropriate media handler based on the request's `Content-Type` header. This method replaces the property-based access pattern with a callable that supports additional parameters (e.g., `default_when_empty`). The ASGI `Request` class should provide an equivalent async-compatible implementation.

Register `MultipartFormHandler` as a default media handler for `multipart/form-data` in the application's default media handler map (alongside the existing JSON handler), so that `req.get_media()` works out of the box for multipart requests without explicit handler configuration.

Export `MultipartFormHandler` from `falcon.media`.

---

## Target 4: CORS Middleware

Cross-origin resource sharing is a universal requirement for web APIs consumed by browsers. The framework should include a built-in CORS middleware rather than requiring every project to implement its own.

Usage is as simple as a single constructor argument:

```python
app = falcon.App(cors_enable=True)
```

For finer control, instantiate the middleware directly:

```python
app = falcon.App(middleware=[
    falcon.CORSMiddleware(allow_origins=['https://example.com'],
                          allow_credentials='*')
])
```

### Requirements

1. **`falcon/middleware.py`** (new file):

`CORSMiddleware`: a middleware class that handles CORS headers and preflight requests.

Constructor keyword arguments:
- `allow_origins` (str or iterable of str): origins to allow. The string `'*'` acts as a wildcard matching every origin. Passing `'*'` inside a list raises `ValueError`. Default: `'*'`.
- `expose_headers` (str, list of str, or None): additional response headers to expose via `Access-Control-Expose-Headers`. If a list, join with `', '`. Default: `None`.
- `allow_credentials` (str, iterable of str, or None): origins for which to set `Access-Control-Allow-Credentials: true`. The string `'*'` means all allowed origins get credentials. Passing `'*'` inside a list raises `ValueError`. Default: `None`.

Behavior in `process_response(self, req, resp, resource, req_succeeded)`:
- If no `Origin` header in request, do nothing
- If `allow_origins` is not `'*'` and the origin is not in the allowed set, do nothing
- If `Access-Control-Allow-Origin` is not already set on the response, set it (to `'*'` if wildcard, or the specific origin)
- If the origin matches `allow_credentials`, set `Access-Control-Allow-Credentials: true` and use the specific origin (not `'*'`) as the Allow-Origin value
- If the response already has `Access-Control-Allow-Origin` set (by the responder), do not override it, and do not add credentials headers
- Handle preflight (OPTIONS with `Access-Control-Request-Method`): set `Access-Control-Allow-Methods` to the route's `Allow` header value, `Access-Control-Allow-Headers` to the request's `Access-Control-Request-Headers` (or `'*'` if absent), and `Access-Control-Max-Age` to `'86400'`

Also provide `async process_response_async(self, *args)` that delegates to the sync version.

The `App` constructor should accept a `cors_enable` boolean keyword argument. When `True`, automatically prepend a `CORSMiddleware()` instance to the middleware stack.

Export `CORSMiddleware` from `falcon` directly.

---

## Target 5: Application Inspection

For debugging, documentation generation, and CLI tooling, developers need a way to programmatically inspect an app's structure — its routes, middleware, sinks, error handlers, and static routes.

After implementation, developers can introspect a running application:

```python
from falcon.inspect import inspect_app, StringVisitor

info = inspect_app(app)
print(StringVisitor().process(info))
# prints a human-readable summary of routes, middleware, sinks, etc.
```

### Requirements

1. **`falcon/inspect.py`** (new file):

Top-level inspection functions:
- `inspect_app(app)` → `AppInfo`: full inspection of the application
- `inspect_routes(app)` → list of `RouteInfo`
- `inspect_static_routes(app)` → list of `StaticRouteInfo`
- `inspect_sinks(app)` → list of `SinkInfo`
- `inspect_error_handlers(app)` → list of `ErrorHandlerInfo`
- `inspect_middleware(app)` → `MiddlewareInfo`

Data classes:
- `AppInfo`: top-level container with `routes`, `middleware`, `static_routes`, `sinks`, `error_handlers`, `asgi` (bool) attributes
- `RouteInfo`: route URI template + list of `RouteMethodInfo`
- `RouteMethodInfo(method, source_info, function_name, internal)`: constructor takes the HTTP method name, source file information (str), the responder function name, and an `internal` (bool) flag indicating whether this is a default responder added by the framework. The `suffix` attribute is derived by parsing **`function_name`**: the `on_{verb}` / `on_{verb}_` prefix uses the lowercase HTTP verb **embedded in that function name** (e.g. `get` in `on_get_suffix`), not the constructor `method` argument alone—implementations must recover the verb from `function_name` (support the same verbs Falcon uses for responders: `get`, `head`, `post`, `put`, `options`, `patch`, `delete`). If the name matches `on_{verb}_<rest>`, the suffix is `<rest>`; if it matches `on_{verb}` exactly, the suffix is `''`. For function names that do not match the `on_*` responder pattern, the suffix is an empty string `''`.
- `StaticRouteInfo`: prefix + directory path + fallback filename
- `SinkInfo`: prefix + function/class name
- `ErrorHandlerInfo`: exception class name + handler function name
- `MiddlewareInfo`: `middleware_classes` (list of `MiddlewareClassInfo`), `middleware_tree` (`MiddlewareTreeInfo`), `independent` (bool)
- `MiddlewareClassInfo`: class name + list of `MiddlewareMethodInfo`
- `MiddlewareMethodInfo`: method name
- `MiddlewareTreeInfo`: `request`, `resource`, `response` lists of `MiddlewareTreeItemInfo`
- `MiddlewareTreeItemInfo`: method name + class name

`StringVisitor`: a visitor class that converts info objects into a human-readable string representation. It provides `process(app_info)` and individual `visit_*` methods for each info type.

`register_router(router_class)`: decorator to register custom router inspection logic.

Export these from `falcon.inspect`.

---

## Target 6: URL-Encoded Form Handler and New Error Types

The framework should handle `application/x-www-form-urlencoded` forms natively and provide more specific error types for media handling failures and route-not-found scenarios.

With the new handler registered by default, form data is available through the same `get_media()` interface:

```python
class LoginResource:
    def on_post(self, req, resp):
        form = req.get_media()  # automatically uses URLEncodedFormHandler
        username = form['username']
```

The new `HTTPRouteNotFound` error type enables custom handling of unmatched routes:

```python
app.add_error_handler(falcon.HTTPRouteNotFound, custom_404_handler)
```

### Requirements

1. **`falcon/media/urlencoded.py`** (new file):

`URLEncodedFormHandler(BaseHandler)`: a media handler for `application/x-www-form-urlencoded` content.

Constructor keyword arguments:
- `keep_blank` (bool, default `True`): whether to keep empty-string values
- `csv` (bool, default `False`): whether to split comma-separated values into lists

Methods:
- `serialize(media, content_type=None) -> bytes`: encode a dict using `urllib.parse.urlencode` with `doseq=True`
- `serialize_async(media, content_type=None) -> bytes`: async version that delegates to `serialize`
- `deserialize(stream, content_type, content_length)`: decode the ASCII body using the framework's `parse_query_string` utility. Raise `MediaMalformedError` if the body is not valid ASCII, chaining the original `UnicodeDecodeError` as the `__cause__` (i.e., `raise MediaMalformedError(...) from original_error`).
- `deserialize_async(stream, content_type, content_length)`: async version of the above. If `stream.read` is a coroutine function, await it to obtain the body bytes before decoding; the implementation must not call the synchronous `deserialize` with a coroutine object in place of the byte string.

Register `URLEncodedFormHandler` as a default media handler for `application/x-www-form-urlencoded` in the application's default media handler map (alongside the existing JSON and multipart handlers), so that `req.get_media()` works out of the box for URL-encoded form requests.

Export `URLEncodedFormHandler` from `falcon.media`.

2. **`falcon/errors.py` updates**:

- `MediaNotFoundError(HTTPBadRequest)`: raised when deserializing an empty request body with a handler that does not support it. Allows the `get_media()` method to accept a `default_when_empty` parameter.
- `MediaMalformedError(HTTPBadRequest)`: raised when a media handler encounters invalid or unparseable data in the request body.
- `HTTPRouteNotFound(HTTPNotFound)`: a specialized subclass of `HTTPNotFound` raised by the framework when no route matches the request. This enables custom error handlers to distinguish "no route matched" from explicit 404 responses raised by responders.

When integrating with the **WSGI** `App`, the dispatch path for an unmatched path must **`raise HTTPRouteNotFound`** (after sinks and static routes are considered, if still no match) so that `add_error_handler(HTTPRouteNotFound, ...)` runs. Using only the legacy `path_not_found` responder without raising is not sufficient for this release.

All three error classes must be importable from `falcon` directly.

---

## Completion Criteria

- The `falcon.asgi` package is importable and provides a fully functional ASGI application class
- Resources can define async responders (`async def on_get`, etc.) for ASGI apps and sync responders for WSGI apps
- The testing module supports both WSGI and ASGI apps through `TestClient` and `ASGIConductor`
- All new media handlers integrate with the existing `req.get_media()` pipeline
- CORS middleware works with both WSGI and ASGI apps
- Application inspection produces accurate, complete information about the app's structure
- All new classes and functions are importable from their documented paths
- Existing WSGI APIs remain unchanged (backward compatibility)
