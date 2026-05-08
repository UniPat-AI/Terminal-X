# Web Framework Enhancement Roadmap

## Overview

This development cycle focuses on making the framework's static file serving production-ready by adding HTTP cache validation — a critical feature for any web framework that serves assets directly. Until now, static routes returned files without any caching metadata, forcing browsers to re-download unchanged assets on every request. The centerpiece of this release is full RFC 9110 compliance for conditional requests: `ETag` and `Last-Modified` headers on responses, plus server-side evaluation of `If-None-Match` and `If-Modified-Since` to return HTTP 304 when content hasn't changed. This dramatically reduces bandwidth and latency for static asset delivery.

In parallel, several independent improvements land across the framework's API surface. The CORS middleware gains support for the emerging Private Network Access specification, allowing public websites to safely request resources from private network devices. A long-standing inconsistency in the cookie API is corrected by renaming the `samesite` parameter to `same_site` (with proper deprecation of the old name). The `secure_filename` utility learns to truncate filenames to a configurable maximum length — essential for file upload handling where filesystem limits matter. The JSON media handler becomes more resilient by auto-detecting non-standard deserialization error types from third-party libraries. The ASGI testing helper `create_scope` now correctly propagates the raw (percent-encoded) URI path. And the testing `Result` object gains a `__rich__` method for pretty-printing in modern Python REPLs. These are self-contained improvements that can be implemented in any order, but the static route caching should be tackled first as it involves the most significant behavioral change.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: Static Route Cache Validation**
- **Target 2: Filename Length Limiting**
- **Target 3: CORS Private Network Access and WebSocket Sink Routing**
- **Target 4: Cookie API Consistency**
- **Target 5: Media Handler Resilience and ASGI Scope Improvements**
- **Target 6: Testing Utilities and Constants**

---

## Target 1: Static Route Cache Validation

Serving static files efficiently requires the server to tell browsers when content hasn't changed, so they can use their local cache instead of re-downloading. The framework's `StaticRoute` currently serves files with no caching headers at all.

### Requirements

1. **`falcon/routing/static.py`** (modify existing file):

The static route handler needs to compute and set two caching headers on every successful response, and then check incoming conditional request headers to decide whether to return the full file or a 304 Not Modified.

2. **ETag generation**: Derive an ETag string from the file's modification time (truncated to integer, formatted as lowercase hex) and file size (lowercase hex), joined by a hyphen. For example, a file with mtime 1736617934 and size 9 bytes produces ETag `6782afce-9`. Set this as a strong ETag on the response (the framework wraps it in quotes automatically).

3. **Last-Modified**: Compute a UTC datetime from the file's modification time, strip microseconds (replace with zero), and set it as the response's `last_modified`.

4. **Conditional request evaluation**: Implement a helper `_is_not_modified(req, current_etag, last_modified)` that follows RFC 9110 Section 13.1.3 precedence rules:
- If `If-None-Match` is present, it takes precedence. Return `True` if the header is a wildcard `*`, or if any tag in the header matches the current ETag.
- Only if `If-None-Match` is absent, check `If-Modified-Since`. Return `True` if `last_modified <= req.if_modified_since`.
- Otherwise return `False`.

When the resource is not modified, close the file handle and set the response status to HTTP 304. No body should be sent.

5. **File opening refactor**: The existing `_open_range` must be replaced with two separate functions: `_open_file(path)` that opens the file and returns `(file_handle, stat_result)` (raising `IOError` on failure and ensuring the file handle is closed on `fstat` error), and `_set_range(fh, st, req, resp)` that handles range requests using the already-opened file handle and stat.

6. **ASGI static route**: The async variant `StaticRouteAsync.__call__` should accept an optional `ws` keyword argument (defaulting to `None`). If a WebSocket connection is received, raise `HTTPBadRequest`.

7. **`falcon/routing/__init__.py`**: Add an `__all__` tuple exporting: `BaseConverter`, `CompiledRouter`, `CompiledRouterOptions`, `DateTimeConverter`, `FloatConverter`, `IntConverter`, `map_http_methods`, `PathConverter`, `set_default_responders`, `StaticRoute`, `StaticRouteAsync`, `UUIDConverter`.

---

## Target 2: Filename Length Limiting

When accepting file uploads, sanitized filenames can still exceed filesystem path length limits. The `secure_filename` utility needs a way to truncate the result to a configurable maximum.

### Requirements

1. **`falcon/util/misc.py`** (modify existing file):

Add an optional `max_length` parameter to `secure_filename(filename, max_length=None)`. When `max_length` is a positive integer and the sanitized filename exceeds it:
- Split the filename into root and extension (using `os.path.splitext`).
- If `max_length` is large enough to fit at least one character of root plus the full extension, truncate the root and append the extension.
- If the extension itself is too long (i.e., `max_length < len(extension) + 1`), fall back to truncating the entire filename from the left (head-only truncation, no extension preservation).
- A `max_length` of `0` or `None` means no truncation.
- A negative `max_length` should raise `ValueError`.

Also add an internal helper `_has_arg_name(func, name)` that checks whether a callable accepts a parameter with the given name. This helper must correctly handle both hashable and unhashable callables.

2. **`falcon/media/multipart.py`** (modify existing file):

Add a `max_secure_filename_length` attribute (default `None`) to the `MultipartParseOptions` class. When set, the `BodyPart.secure_filename` property should pass this value as the `max_length` argument to `secure_filename()`.

---

## Target 3: CORS Private Network Access and WebSocket Sink Routing

Two improvements to the framework's network-facing middleware and ASGI routing.

### CORS Private Network Access

The emerging [Private Network Access](https://wicg.github.io/private-network-access/) specification allows public websites to request resources from devices on private networks, with explicit server opt-in. The built-in CORS middleware needs to support this.

**`falcon/middleware.py`** (modify existing file):

Add an `allow_private_network` boolean keyword argument (default `False`) to `CORSMiddleware.__init__`. Store it as `self.allow_private_network`. In `process_response`, within the preflight (OPTIONS) handling block, after setting the standard CORS headers: if `self.allow_private_network` is `True` and the request contains the header `Access-Control-Request-Private-Network: true`, set the response header `Access-Control-Allow-Private-Network` to `true`.

### WebSocket Sink Routing

When a WebSocket connection hits an ASGI app with no matching route, a matching sink is invoked — but currently the `WebSocket` object is passed in place of the incompatible `resp` parameter. This needs to be fixed with a backward-compatible approach.

**`falcon/asgi/app.py`** (modify existing file):

In the `_handle_websocket` method, when dispatching to a sink (no matched route), check whether the sink callable accepts a `ws` keyword argument (using `_has_arg_name`). If it does, call it with `resp=None, ws=web_socket`. If it does not, issue a `DeprecatedWarning` and pass `web_socket` as the second positional argument (the old behavior). This mirrors the pattern already used for ASGI error handlers.

The `StaticRouteAsync` WebSocket rejection (from Target 1) ensures that WebSocket connections to static routes get a proper 3400 disconnect code.

---

## Target 4: Cookie API Consistency

The `unset_cookie` method uses `samesite` (no underscore) while `set_cookie` uses `same_site` (with underscore). This inconsistency should be fixed with proper deprecation.

### Requirements

1. **`falcon/response.py`** (modify existing file):

Change the `unset_cookie` method signature. The new signature should be:
`unset_cookie(self, name, domain=None, path=None, same_site='Lax', samesite=None)`

Note the parameter reordering: `domain` and `path` come before `same_site`. The old `samesite` parameter is kept for backward compatibility but deprecated. When `samesite` is provided (not `None`), emit a `DeprecatedWarning` with message `'The "samesite" parameter is deprecated. Use same_site instead.'` and use its value. Otherwise use `same_site`.

---

## Target 5: Media Handler Resilience and ASGI Scope Improvements

### JSONHandler Non-Standard Error Detection

Third-party JSON libraries (such as msgspec) may raise exceptions that are not subclasses of `ValueError` on invalid input. The `JSONHandler` should auto-detect this at initialization time.

**`falcon/media/json.py`** (modify existing file):

In `JSONHandler.__init__`, after storing `self._loads`, auto-detect whether the custom `loads` function raises a non-`ValueError` exception on invalid input. If it does, the handler should recognize that exception type as a deserialization error (in addition to `ValueError`).

In `JSONHandler.deserialize` (and its async counterpart), catch the full set of recognized deserialization error types (not just `ValueError`).

### ASGI create_scope raw_path

**`falcon/testing/helpers.py`** (modify existing file):

In `create_scope()`, before URL-decoding the path, extract the raw path portion (everything before the `?` query separator). Add `'raw_path': raw_path.encode()` to the returned scope dictionary. This ensures percent-encoded characters are preserved in `raw_path` as required by the ASGI specification.

---

## Target 6: Testing Utilities and Constants

Several small improvements to the testing and constants infrastructure.

### Result Rich Representation

**`falcon/testing/client.py`** (modify existing file):

Add a `__rich__` method to the `Result` class for pretty-printed output when using the `rich` library. The method should:

1. Content longer than 40 bytes should be truncated to show the first 20 bytes, `...`, and the last 20 bytes. The existing `__repr__` should share this same truncation logic.
2. Map the first character of the status string to a color: `'1'` → `'blue'`, `'2'` → `'green'`, `'3'` → `'magenta'`, `'4'` → `'red'`, `'5'` → `'red'`.
3. Return a rich markup string in the format: `'[bold]Result[/]<[bold {color}]{status}[/] [italic yellow]{content_type}[/] [grey50]{content}[/]>'`

### New Media Type Constants

**`falcon/constants.py`** (modify existing file):

Add two new constants:
- `MEDIA_CSV = 'text/csv; charset=utf-8'`
- `MEDIA_PARQUET = 'application/vnd.apache.parquet'`

Also add `.csv` → `MEDIA_CSV` and `.parquet` → `MEDIA_PARQUET` entries to the `_DEFAULT_STATIC_MEDIA_TYPES` mapping.

**`falcon/__init__.py`**: Export `MEDIA_CSV` and `MEDIA_PARQUET` in `__all__` and add the corresponding import statements.

### httpnow Deprecation

**`falcon/testing/__init__.py`** (modify existing file):

The `falcon.testing.httpnow` compatibility alias should be marked as deprecated. Calling it should emit a `DeprecatedWarning` directing users to `falcon.http_now()` instead.

---

## Completion Criteria

- All new functionality importable from their documented module paths
- Existing APIs remain unchanged (backward compatibility)
- Static route cache validation follows RFC 9110 precedence rules (If-None-Match over If-Modified-Since)
- Deprecated parameters emit proper warnings but continue to function
- Cookie `same_site` parameter works identically to the old `samesite`
- JSONHandler gracefully handles non-ValueError deserialization errors
