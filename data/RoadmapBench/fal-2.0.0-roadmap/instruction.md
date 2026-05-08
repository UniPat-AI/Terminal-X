# Web Framework Development Roadmap

## Overview

The framework has reached a pivotal major release that represents a deliberate shift from a minimal, compatibility-first design to a more expressive, modern API. The central theme is **developer ergonomics**: making common tasks — managing request/response state, handling cookies and ETags, configuring media serialization, and routing — cleaner, safer, and less error-prone. The framework removes all legacy compatibility shims, establishes new default behaviors, and introduces several first-class abstractions that replace previous ad-hoc patterns.

The most structurally significant change is the new **Context type system**: both requests and responses now use a bare attribute-based context object instead of a plain dict, enabling natural `req.context.user = 'Alice'` syntax while retaining dict compatibility for migration. This touches the framework's core data model. In parallel, a new **ETag class** brings RFC 7232-compliant entity-tag parsing and comparison — replacing raw string values with proper semantic objects that understand weak vs. strong comparison.

Beyond these foundational changes, the release delivers a wide set of improvements: new convenience methods on Request (float parameter parsing, parameter existence checking, cookie value retrieval), new Response properties (content length, expiry, headers view, response completion signaling), a configurable JSON media handler, suffixed responders for cleaner multi-route resource mapping, static route fallback serving, enhanced error handling (custom headers on errors, iterable exception registration), and a more capable testing client. These are independent of each other and can be implemented in any order, but the Context and ETag systems should be tackled first as they underpin the framework's data model.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: Context Type System**
- **Target 2: ETag Handling**
- **Target 3: Request Parameter Methods**
- **Target 4: Response Properties and Headers**
- **Target 5: Cookie Handling**
- **Target 6: Media Handler Configuration**
- **Target 7: Suffixed Responders**
- **Target 8: Static Route Fallback**
- **Target 9: Error Handling Improvements**
- **Target 10: Testing Framework Enhancements**

---

## Target 1: Context Type System

Historically, request and response context objects were plain dicts. This forced callers into bracket syntax (`req.context['key']`) and prevented IDE autocompletion. The framework now provides a `Context` class that supports natural attribute access while maintaining full backward compatibility with the dict interface.

### Requirements

1. **`falcon/util/structures.py`** (new class in existing file):

Add a `Context` class — a bare object that supports both attribute access and dict-like item access interchangeably: setting `ctx.foo = 'bar'` makes `ctx['foo']` return `'bar'` and vice versa. Non-string keys (e.g., integers) are also supported alongside string keys. It must support:

- **Attribute access**: `ctx.foo = 'bar'`; `ctx.foo` returns `'bar'`
- **Mapping interface**: `ctx['foo']` returns `'bar'`; `ctx['foo'] = 'baz'` sets the attribute; `del ctx['foo']` removes it
- **Container protocol**: `'foo' in ctx` checks existence; `len(ctx)` returns item count; `iter(ctx)` iterates keys
- **Dict-like methods**: `get(key, default=None)`, `keys()`, `values()`, `items()`, `pop(key, default=None)` (returns `None` when key is missing and no default given, unlike standard `dict.pop` which raises `KeyError`), `update(mapping_or_iterable)`, `setdefault(key, default_value)`, `copy()` (returns a new `Context` instance), `clear()`, `popitem()`
- **Equality**: two `Context` instances are equal if their underlying dicts are equal; a `Context` is equal to a plain dict with the same contents
- **Representation**: `repr(ctx)` and `str(ctx)` return `Context({inner_dict_repr})`, e.g., `Context({'key': 'value'})`
- **Not hashable**: `Context` instances are not hashable (consistent with mutable mapping types)

2. **`falcon/request.py`** (modify existing file):

Change the default `context_type` class attribute from `dict` to the new `Context` class. The `context_type` attribute is a callable used to create the context object; it receives the `Request` instance as its sole argument (if it accepts one) or no arguments (if it takes none). Subclasses may override `context_type` with any callable — a class, a factory function `(req) -> obj`, or `dict`. If `context_type` is not callable, a `TypeError` should be raised at construction time.

3. **`falcon/response.py`** (modify existing file):

Apply the same `context_type` change: default to `Context`, pass `self` (the Response instance) to the factory if it accepts an argument. Same override and error semantics as Request.

4. **`falcon/util/__init__.py`**: Export `Context` from the `falcon.util` namespace. Also ensure it is importable as `falcon.Context`.

---

## Target 2: ETag Handling

HTTP entity-tags (ETags) are used for conditional requests and cache validation. Previously, `if_match` and `if_none_match` returned raw header strings, leaving parsing to the caller. The framework now introduces an `ETag` class that models RFC 7232 semantics, and the response `etag` setter auto-wraps values in double quotes for compliance.

### Requirements

1. **`falcon/util/structures.py`** (new class in existing file):

Add an `ETag` class that subclasses `str`. An ETag carries the tag value (without quotes or `W/` prefix) as its string content, plus:

- **`is_weak`** attribute (bool, default `False`): whether the tag is a weak validator
- **`dumps()`** method: serializes to HTTP header format — `W/"tag"` if weak, `"tag"` if strong
- **`loads(etag_str)`** class method: parses a single ETag string. If prefixed with `W/` or `w/` (case-insensitive), strips it and sets `is_weak = True`. Strips surrounding double quotes from the tag value only if it starts with `"` and ends with `"`. If only one side has a quote, or neither side has a quote, the tag value is used as-is
- **Equality (`==`)**: two ETags are equal if their tag values match (case-sensitive), regardless of weak/strong status (this is the "weak comparison" per RFC 7232)
- **`strong_compare(other)`** method: returns `True` only if both are strong (not weak) and have the same tag value

2. **`falcon/request.py`** (modify existing properties):

- `if_match` property: parse the `If-Match` header into a list of `ETag` objects. If the header is `*`, return `['*']` (a list containing the string `'*'`). If absent, empty, or contains only whitespace/commas, return `None`. Both single-value and multi-value headers must be handled correctly: unquoted single values should be accepted as-is, while comma-separated headers should extract all properly quoted ETag values (with optional `W/` prefix). Junk text before a quoted value and unquoted tokens in a comma-separated header are silently ignored.
- `if_none_match` property: same parsing for the `If-None-Match` header.

3. **`falcon/response.py`** (modify existing property):

- `etag` setter: when a value is assigned, automatically wrap it in double quotes if not already quoted (i.e., prepend `"` and append `"` if the value doesn't start with `"`). This ensures RFC 7232 compliance. The getter should return the stored (quoted) value.

4. **`falcon/util/__init__.py`**: Export `ETag` from the `falcon.util` namespace. Also ensure `falcon.ETag` is available.

---

## Target 3: Request Parameter Methods

Query string parameter handling is one of the most common operations in any web framework. This target adds two new convenience methods and a universal `default` parameter to all `get_param_*` methods.

### Requirements

1. **`falcon/request.py`** (modify existing file):

2. **`get_param_as_float(name, required=False, min_value=None, max_value=None, store=None, default=None)`**: Parse the named query parameter as a `float`. Behavior mirrors `get_param_as_int`:
- Return `None` (or `default` if provided) when the parameter is missing (and `required` is `False`)
- Raise `HTTPBadRequest` (specifically `HTTPInvalidParam` with title `'Invalid parameter'`) if the value cannot be converted to float
- Raise `HTTPBadRequest` (`HTTPInvalidParam`) if the value falls outside `[min_value, max_value]` (either bound is optional)
- If `store` is provided, store the parsed float under `store[name]`

3. **`has_param(name)`**: Return `True` if the named query parameter is present in the request, `False` otherwise. Return `False` for `None` input.

4. **`default` parameter on all `get_param_*` methods**: Add a `default` keyword argument to `get_param()`, `get_param_as_int()`, `get_param_as_float()`, `get_param_as_bool()`, `get_param_as_list()`, `get_param_as_json()`, and `get_param_as_datetime()`. When the parameter is missing and `required` is `False`, return `default` instead of `None`.

---

## Target 4: Response Properties and Headers

The Response class gains several new properties for common HTTP headers, plus a read-only headers view and a response completion signal.

### Requirements

1. **`falcon/response.py`** (modify existing file):

2. **`content_length`** (read/write property): Get or set the `Content-Length` header value. The getter returns the current value (as a string), the setter accepts an integer or string. The deprecated `stream_len` should become an alias for this property.

3. **`expires`** (read/write property): Get or set the `Expires` header. The setter accepts a `datetime` object and formats it as an HTTP date string (RFC 1123 format, e.g., `'Tue, 01 Jan 2013 10:30:30 GMT'`).

4. **`headers`** (read-only property): Return a case-insensitive dict-like view of all response headers, **excluding** Set-Cookie headers. This includes both standard headers (set via `set_header`) and extra headers (set via `append_header`). Attempting to assign to `resp.headers` should raise `AttributeError`.

5. **`complete`** (bool attribute, default `False`): When set to `True` on the response, signals the framework to short-circuit further request processing. This is useful when middleware has fully constructed the response and no further responder or middleware processing is needed.

6. **`get_header(name, default=None)`**: Add a `default` keyword argument. When the header is not found and no default is given, return `None`. Raise `HeaderNotSupported` (a new error class that is a subclass of `ValueError`) if the caller tries to access `'Set-Cookie'` via `get_header`, `set_header`, `delete_header`, or `set_headers`.

7. **`append_header(name, value)`**: Extend existing behavior to support appending `Set-Cookie` header values. Multiple Set-Cookie headers should be stored separately (not comma-joined).

---

## Target 5: Cookie Handling

Reading request cookies previously returned only the first value for a given cookie name. Applications dealing with multiple values for the same cookie name had no supported mechanism. The framework now provides a dedicated method and reimplements cookie parsing based on RFC 6265.

### Requirements

1. **`falcon/request.py`** (modify existing file):

2. **`get_cookie_values(name)`**: Return a `list` of all values for the named cookie, preserving the order they appeared in the `Cookie` header. Return `None` if the cookie name is not present at all. This is distinct from the `cookies` property, which returns only the first value per name (for backward compatibility).

The underlying cookie parsing must be reimplemented to follow RFC 6265:
- Cookies are semicolon-separated `name=value` pairs
- Leading and trailing whitespace in cookie names and values should be stripped before validation, to be lenient with non-conformant clients
- Invalid cookie names (containing control characters (0x00-0x1F, 0x7F), non-ASCII bytes (0x80+), or separator characters `()<>@,;:\\"/[]?={} \t`) are silently ignored
- For backward compatibility, double-quoted cookie values should have backslash-escape sequences decoded (e.g., `\012` → newline character) following the behavior of the obsolete RFC 2109
- Multiple cookies with the same name are all preserved (accessible via `get_cookie_values`)
- The `cookies` property returns a dict mapping each name to its **first** value only

---

## Target 6: Media Handler Configuration

The JSON media handler was previously hardcoded to use the standard library's `json` module. Applications wanting to use faster alternatives (ujson, orjson, rapidjson) had to replace the entire handler. The framework now allows configuring custom serialization and deserialization functions.

### Requirements

1. **`falcon/media/json.py`** (modify existing file):

2. **`JSONHandler(dumps=None, loads=None)`**: Accept optional `dumps` and `loads` callables in the constructor.
- `dumps`: a function with signature `(obj) -> str_or_bytes`. Default: `json.dumps` with `ensure_ascii=False`
- `loads`: a function with signature `(str_or_bytes) -> obj`. Default: `json.loads`

3. **`serialize(media, content_type)`**: Serialize the media object to bytes using the configured `dumps` function. The `content_type` parameter is new (previously not passed).

4. **`deserialize(stream, content_type, content_length)`**: Deserialize from a stream using the configured `loads` function. The signature changed from a single `raw` argument to `(stream, content_type, content_length)`. Raw data is obtained via `stream.read()`.

5. **`falcon/media/base.py`** (modify existing file):

Update the `BaseHandler` abstract interface to reflect the new signatures: `serialize(media, content_type)` and `deserialize(stream, content_type, content_length)`.

---

## Target 7: Suffixed Responders

When a resource needs to handle multiple related routes (e.g., a collection endpoint and an individual item endpoint), the previous approach required creating separate resource classes. The framework now supports mapping multiple routes to the same resource instance using method name suffixes.

### Requirements

1. **`falcon/api.py`** (modify existing method):

2. **`add_route(uri_template, resource, suffix=None, **kwargs)`**: When `suffix` is provided, the router maps HTTP methods to `on_{method}_{suffix}` responders instead of `on_{method}`. For example, with `suffix='collection'`:
- GET maps to `on_get_collection(self, req, resp, ...)`
- POST maps to `on_post_collection(self, req, resp, ...)`

If no matching suffixed responder is found on the resource, raise a `SuffixedMethodNotFoundError`.

3. **`falcon/routing/compiled.py`** (modify existing class):

4. **`map_http_methods(resource, suffix=None)`**: A method on `CompiledRouter` that creates the method map for a resource, supporting the optional suffix. Child classes can override this to customize method mapping.

5. **`add_route(uri_template, resource, **kwargs)`**: The router's `add_route` method no longer receives a pre-built `method_map`; instead it calls `map_http_methods` internally.

6. **`falcon/routing/util.py`** (modify existing file):

7. **`SuffixedMethodNotFoundError`**: A custom exception class inheriting from `Exception`. Raised when `add_route` is called with a `suffix` but the resource has no matching `on_{method}_{suffix}` responders.

8. **`map_http_methods(resource, suffix=None)`**: The utility function that scans a resource for `on_{method}` (or `on_{method}_{suffix}`) methods and returns a method map dict.

---

## Target 8: Static Route Fallback

Single-page applications and static sites often need to serve a default file (e.g., `index.html`) when the requested path doesn't match any existing file. The static route handler now supports a fallback mechanism.

### Requirements

1. **`falcon/routing/static.py`** (modify existing class):

2. **`StaticRoute(prefix, directory, downloadable=False, fallback_filename=None)`**: When `fallback_filename` is set and a requested file is not found, serve the fallback file instead of returning 404. Validation:
- `fallback_filename` must point to an existing file (checked via `os.path.isfile` against the joined directory + filename path)
- `fallback_filename` must not be a directory (`.`, `/tmp`, etc.)
- Raise `ValueError` with a message containing `'fallback_filename'` if validation fails

The `match()` method should also return `True` for the bare prefix path (without trailing slash) when `fallback_filename` is set.

3. **`falcon/api.py`** (modify `add_static_route`):

Pass the `fallback_filename` parameter through to `StaticRoute`.

---

## Target 9: Error Handling Improvements

Error handling receives three enhancements: custom response headers on error classes, registering handlers for multiple exception types at once, and a modernized handler signature.

### Requirements

1. **`falcon/errors.py` and `falcon/http_error.py`** (modify existing files):

All HTTP error classes (e.g., `HTTPBadRequest`, `HTTPNotFound`, `HTTPMethodNotAllowed`, `HTTPPayloadTooLarge`) should accept an optional `headers` keyword argument — a dict of response headers to include when the error is serialized. These headers are merged with any framework-generated headers (like `Allow` for 405 responses).

Also rename `HTTPRequestEntityTooLarge` to `HTTPPayloadTooLarge` per RFC 7231 (the old name is removed).

2. **`falcon/api.py`** (modify `add_error_handler`):

3. **`add_error_handler(exception, handler=None)`**: The `exception` parameter now accepts:
- A single exception class (existing behavior)
- An iterable (tuple, list, generator) of exception classes

Validation: every item in the iterable must be a subclass of `BaseException`. Raise `TypeError` for invalid inputs (e.g., non-exception types, strings, or non-class objects).

The error handler signature is modernized to `handler(req, resp, ex, params)` (previously `handler(ex, req, resp, params)`). A backward-compatibility shim should detect legacy-style handler signatures and adapt them automatically, reordering the arguments from `(ex, req, resp, params)` to `(req, resp, ex, params)` when called. Detection is based on inspecting the handler's function signature: if the first positional parameter is named `req` or `request`, it is treated as a new-style handler; otherwise it is assumed to be a legacy handler whose arguments need reordering.

---

## Target 10: Testing Framework Enhancements

The testing client receives new capabilities for simulating more realistic request scenarios: custom hostnames, remote IP addresses, additional CGI variables, and query strings embedded in the URL path.

### Requirements

1. **`falcon/testing/client.py`** (modify existing function):

2. **`simulate_request(..., host=DEFAULT_HOST, remote_addr=None, extras=None)`**: Three new keyword parameters:
- `host` (str): hostname for the request URL (default: `'falconframework.org'`)
- `remote_addr` (str): remote IP address (default: `'127.0.0.1'`)
- `extras` (dict): additional CGI variables to add to the WSGI environ dict

Also support query strings embedded in the `path` parameter: if `path` contains `?`, split it into path and query string. However, if `query_string` or `params` are also specified alongside a `?` in the path, raise `ValueError`.

The `extras` dict must not be allowed to override the request method (raise `ValueError` if `extras['REQUEST_METHOD']` differs from the `method` parameter).

All convenience methods (`simulate_get`, `simulate_head`, `simulate_post`, `simulate_put`, etc.) should pass through these new parameters.

3. **`falcon/testing/helpers.py`** (modify existing function):

4. **`create_environ(..., host=DEFAULT_HOST, remote_addr=None)`**: Accept `host` and `remote_addr` and set them in the WSGI environ dict (`SERVER_NAME`/`HTTP_HOST` for host, `REMOTE_ADDR` for remote_addr).

5. **`Result.json`** property: Return `None` when the response body is empty, instead of raising an error.

6. **Generator WSGI app support**: The `simulate_request` function must also work correctly with non-Falcon WSGI applications that use generators. Per PEP 3333, a WSGI app may return a generator that calls `start_response` only when the first item is yielded (i.e., during iteration, not before). The current implementation reads `srmock.status` and `srmock.headers` before the iterable is consumed, which fails for such generator apps because those values are still `None`. Ensure that `start_response` side effects are available before reading the status and headers from `StartResponseMock`.

---

## Completion Criteria

- All new classes (`Context`, `ETag`) and methods importable from their documented paths
- `falcon.Context` and `falcon.ETag` available as top-level imports
- Existing APIs remain functional (backward compatibility for dict-style context access, legacy error handler signatures)
- All `get_param_*` methods accept the `default` keyword argument
- Response `headers` property excludes Set-Cookie headers
- Static route fallback serves the configured file when the requested file is not found
- Suffixed responders map correctly to `on_{method}_{suffix}` methods
- Testing client supports host, remote_addr, extras, and query string in path
