# Web Framework Development Roadmap

## Overview

The framework has relied on a vendored third-party library for media type parsing and content negotiation since its early days. While functional, this dependency has accumulated long-standing bugs around parameter matching and preference ordering, and it cannot be extended to meet evolving HTTP standards. The central goal of this development phase is to replace that vendored library with a native implementation that correctly handles RFC 9110 content negotiation semantics — including parameter-aware quality scoring and a `parse_header()` utility that serves as a drop-in replacement for the `cgi.parse_header()` function removed from Python's standard library in 3.13.

In parallel, the routing system gains two commonly requested converters: a `PathConverter` that can match across `/` boundaries (consuming all remaining path segments), and a `FloatConverter` analogous to the existing `IntConverter`. Both extend the `BaseConverter` infrastructure with a new `CONSUME_MULTIPLE_SEGMENTS` protocol.

The request and response objects receive several quality-of-life improvements — an integer-based `status_code` property, a `headers_lower` accessor for case-insensitive header matching, a `get_header_as_int()` convenience method, and expanded cookie support (partitioned storage via CHIPS, configurable `SameSite` on unset). The `append_link()` method gains RFC 8288 link-extension support. Finally, HTTP error handling is modernized with the `HTTPContentTooLarge` rename (per RFC 9110), new status code constants, a `Handlers.copy()` method, testing utilities (`Result.__repr__`, `Result.content_type`), and an `xml_error_serialization` flag for controlling the default error serializer.

---

## Goals

Our primary goal is to eliminate the framework's last major external dependency for HTTP semantics: the vendored media-type library. Replacing it with a first-party implementation gives us full control over RFC 9110 compliance and unblocks future content-negotiation features. While that foundational work is underway, we plan to round out the routing layer with two long-requested converters, streamline the request/response surface with several ergonomic properties, and bring the error hierarchy and testing utilities in line with modern HTTP terminology.

- **Target 1: Media Type Utilities** — the cornerstone of this release; a native content-negotiation engine that replaces the vendored library.
- **Target 2: Routing Converters** — `FloatConverter` and multi-segment `PathConverter` for the URI template system.
- **Target 3: Request & Response API Enhancements** — convenience properties and cookie improvements on the request/response objects.
- **Target 4: HTTP Status, Errors & Testing Utilities** — aligning error classes and status constants with RFC 9110, plus testing introspection.

---

## Target 1: Media Type Utilities

The framework needs its own media type parsing and content negotiation engine to replace the vendored third-party library. This module must handle real-world `Accept` headers correctly, including parameter matching, quality values, and wildcard types — all according to RFC 9110.

### Requirements

1. **`falcon/util/mediatypes.py`** (new file):

Create a media type utilities module that provides three public functions:

- **`parse_header(line)`**: Parse a Content-type style header string into a tuple of `(main_value, params_dict)`. The main value is stripped of whitespace. Parameters are extracted from semicolon-separated `key=value` pairs; parameter names are lowercased; quoted values have their quotes and backslash escapes processed. Parameters without a `=value` part are silently ignored. This replaces the `cgi.parse_header()` function removed from the standard library.

- **`quality(media_type, header)`**: Given a media type string and an `Accept` header value, return the quality factor (0.0–1.0) of the best-matching media range. Matching follows RFC 9110 Section 12.5.1 precedence: exact type match beats subtype wildcard beats full wildcard; among equal type matches, ranges whose parameters match exactly are preferred; finally the `q` parameter determines quality. When no range matches, return 0.0. Raise `InvalidMediaType` for malformed media types and `InvalidMediaRange` for malformed ranges (including non-numeric, infinite, or out-of-range `q` values).

- **`best_match(media_types, header)`**: Given an iterable of candidate media types and an `Accept` header value, return the candidate with the highest quality. Return an empty string if nothing matches or the candidate list is empty.

The module should also define two supporting dataclasses used by the matching logic:
- `_MediaType` with a `parse(media_type)` class method that extracts `main_type`, `subtype`, and `params`.
- `_MediaRange` with a `parse(media_range)` class method that additionally extracts the `quality` value from the `q` parameter. The `quality` field defaults to `1.0` when no `q` parameter is present. The `q` parameter (case-insensitive) is extracted as the `quality` value and is **not** included in `params`. A bare `*` (without a slash) is treated as equivalent to `*/*`, with `main_type='*'` and `subtype='*'`.

2. **`falcon/__init__.py`**: The module `mediatypes` and the function `parse_header` must be importable from the top-level `falcon` package (i.e., `falcon.mediatypes` and `falcon.parse_header`).

3. **`falcon/util/__init__.py`**: The `mediatypes` module and `parse_header` must also be importable from `falcon.util`.

4. **Error classes**: The module relies on `InvalidMediaType(ValueError)` and `InvalidMediaRange(InvalidMediaType)` exception classes that should be defined in the errors module and exported from the top-level package.

---

## Target 2: Routing Converters

Users frequently need to capture floating-point IDs in URI templates (e.g., sensor readings, GPS coordinates) and to match "catch-all" suffixes that span multiple `/`-separated segments (e.g., file paths, nested resource hierarchies). The routing system currently supports `int`, `dt`, and `uuid` converters but has no way to handle either pattern, forcing developers to write custom parsing logic in their responders.

### Requirements

1. **`falcon/routing/converters.py`** (modify existing file):

2. **`FloatConverter`** (identifier: `float`):
- Accepts keyword arguments: `min` (float, optional), `max` (float, optional), `finite` (bool, default `True`).
- `convert(value)` parses a string to float. Rejects values with leading/trailing whitespace. When `finite` is `True` (or `None`), rejects `nan`, `inf`, and `-inf`. Applies min/max bounds validation. Returns `None` on rejection.
- Must support scientific notation (e.g., `'1.5e2'` → `150.0`).
- URI template usage: `/{id:float}`, `/{id:float(min=1.0, max=10.0)}`, `/{id:float(finite=False)}`.

3. **`PathConverter`** (identifier: `path`):
- Sets class attribute `CONSUME_MULTIPLE_SEGMENTS = True`.
- `convert(value)` receives an iterable of path segment strings and joins them with `'/'`.
- Can only be used at the end of a URL template. The router must reject attempts to add child routes after a `{name:path}` segment (raising `ValueError`), and reject compound/complex segments containing `:path` (e.g., `/foo/{bar:path}-x`).
- URI template usage: `/files/{filepath:path}`, `/api/{version:int}/{rest:path}`.
- The template `/foo/{bar:path}` should match `/foo/a/b/c` (producing `bar='a/b/c'`) and `/foo/` (producing `bar=''` when trailing slash stripping is off), but NOT `/foo` (no trailing slash, no segments to consume).

4. **`BaseConverter`**: Add a class variable `CONSUME_MULTIPLE_SEGMENTS: ClassVar[bool] = False` to the abstract base class.

5. **`BUILTIN` tuple**: Register both new converters: `('float', FloatConverter)` and `('path', PathConverter)`.

6. **`__all__`**: Include `FloatConverter` and `PathConverter`.

The compiled router (`falcon/routing/compiled.py`) must be updated to recognize converters with `CONSUME_MULTIPLE_SEGMENTS = True` and pass all remaining path segments as a list to their `convert()` method.

---

## Target 3: Request & Response API Enhancements

Middleware and responder authors routinely need to inspect headers as integers, compare status codes numerically, and fine-tune cookie attributes — operations that currently require verbose boilerplate. These additions make the most common patterns one-liners while keeping the existing API surface intact.

### Requirements

1. **`falcon/request.py`** (modify existing file):

- **`get_header_as_int(header, required=False)`**: Retrieve a request header value and convert it to `int`. If the header is missing and `required` is `False`, return `None`. If missing and `required` is `True`, raise `HTTPBadRequest`. If the value cannot be parsed as an integer, raise `HTTPInvalidHeader`. Uses `get_header()` internally.

- **`headers_lower`** property: Return a cached dictionary mapping all request header names to their values, with header names normalized to lowercase. The result must be cached so that repeated accesses return the same object.

2. **`falcon/response.py`** (modify existing file):

- **`status_code`** property (getter + setter): The getter returns the integer HTTP status code. The setter accepts an integer and updates the response status accordingly. This enables numeric comparisons like `if resp.status_code >= 400`.

- **`set_cookie(..., partitioned=False)`**: Add a `partitioned` keyword argument (bool, default `False`). When `True`, the cookie is opted into partitioned storage (CHIPS). The resulting `Set-Cookie` header must include the `Partitioned` attribute.

- **`unset_cookie(name, samesite='Lax', domain=None, path=None)`**: Add a `samesite` keyword argument (str, default `'Lax'`) that allows overriding the `SameSite` attribute on the expiration cookie. Previously this was hardcoded to `'Lax'`.

- **`append_link(..., link_extension=None)`**: Add a `link_extension` keyword argument (optional iterable of `(param, value)` tuples). When provided, each tuple is formatted as `; param=value` and appended to the Link header value, per RFC 8288, Section 3.4.2.

---

## Target 4: HTTP Status, Errors & Testing Utilities

HTTP terminology has evolved since the framework's error hierarchy was first designed. RFC 9110 renamed "Payload Too Large" to "Content Too Large" and introduced the 421 status code, and test authors have long wanted richer introspection on simulated responses (content type, readable repr). This target aligns the framework with current standards and closes those testing gaps.

### Requirements

1. **`falcon/errors.py`** (modify existing file):

- **`HTTPContentTooLarge`**: Rename the existing `HTTPPayloadTooLarge` class to `HTTPContentTooLarge` (matching RFC 9110 Section 15.5.14). Keep `HTTPPayloadTooLarge` as a deprecated compatibility subclass.

- **`HTTPError.status_code`** property: Add a read-only `status_code` property to `HTTPError` that returns the integer status code, consistent with the `Response.status_code` property from Target 3. The `HTTPError.__init__` `status` parameter should also accept an integer (e.g., `418`) in addition to the existing string format (e.g., `'418 I'm a teapot'`).

2. **`falcon/status_codes.py`** (modify existing file):

- Add `HTTP_421 = '421 Misdirected Request'` and an alias `HTTP_MISDIRECTED_REQUEST = HTTP_421`.
- Update the `HTTP_413` value from `'413 Payload Too Large'` to `'413 Content Too Large'`.

3. **`falcon/media/handlers.py`** (modify existing file):

- **`Handlers.copy()`**: Implement a `copy()` method that creates a shallow copy of the handlers instance. The copy should be an independent `Handlers` instance (respecting subclasses) containing the same media type mappings. This allows customizing media handlers per-instance without affecting the original.

4. **`falcon/testing/client.py`** (modify existing file):

- **`Result.content_type`** property: Add a `content_type` property to `_ResultBase` (the base class for both `Result` and `StreamedResult`) that returns the value of the `Content-Type` header, or `None` if the header is not present.

- **`Result.__repr__`**: Add a `__repr__` method to `Result` that produces output in the format `Result<{status} {content_type} {content}>`. If content exceeds 40 bytes, truncate to first 20 bytes + `b'...'` + last 20 bytes.

5. **`falcon/response.py`** (modify existing file):

- **`ResponseOptions.xml_error_serialization`**: Add a `xml_error_serialization` boolean attribute (default `True`) to `ResponseOptions`. When `False`, the default error serializer omits XML media types from content negotiation, effectively disabling automatic XML error responses.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- `falcon.parse_header`, `falcon.mediatypes`, `falcon.HTTPContentTooLarge`, `falcon.HTTP_421` accessible from the top-level package
- `FloatConverter` and `PathConverter` registered in the `BUILTIN` tuple and usable in URI templates
- Existing APIs remain unchanged (backward compatibility) where not explicitly deprecated
- The `Handlers.copy()` method returns a `Handlers` instance (not a plain `dict`)
- `Result.__repr__` follows the specified truncation format
