# Web Framework Development Roadmap

## Overview

The framework's next evolutionary step centers on **built-in media handling** — a pluggable content-type negotiation and serialization system that replaces the need for responders to manually parse request bodies and serialize response data. Until now, developers have had to handle JSON encoding/decoding themselves inside every responder; the new media framework makes this automatic and extensible to any content type. A `media` property on both requests and responses, backed by a registry of content-type handlers, lets responders work with native Python objects rather than raw byte streams. A companion set of **media type constants** and an optional **JSON Schema validation decorator** round out the system.

A second significant addition is **URI template field converters** — a mechanism for type-converting and validating path segments at routing time. Instead of matching all path segments as strings and converting manually inside responders, developers can now annotate URI template fields with converter types (e.g., `{id:int}`, `{when:dt}`, `{uid:uuid}`). The router calls converters during matching, and a route only matches if conversion succeeds; this enables type-safe routing without responder boilerplate.

Beyond the two headline features, several independent improvements are ready to land: **RFC 7239 Forwarded header support** with a full set of proxy-aware request attributes, **a datetime query parameter parser**, a **referer** header accessor, and new **5xx error classes** covering the remaining HTTP 5xx status codes. These are self-contained and can be implemented in any order, but the media framework should be tackled first as it introduces the most new files and the widest API surface.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: Media Framework**
- **Target 2: URI Template Field Converters**
- **Target 3: Forwarded Proxy Attributes**
- **Target 4: Request Parameter and Header Enhancements**
- **Target 5: Error Classes**

---

## Target 1: Media Framework

Modern API frameworks need built-in content negotiation so that responders can work with deserialized objects rather than raw byte streams. This target introduces a pluggable media handling system with handler registration, automatic serialization/deserialization, and input validation.

### Requirements

1. **`falcon/constants.py`** (new file):

Define media type string constants used throughout the framework. These must be importable from the top-level `falcon` namespace:

- `MEDIA_JSON` = `'application/json; charset=UTF-8'`
- `MEDIA_MSGPACK` = `'application/msgpack'`
- `MEDIA_YAML` = `'application/yaml'`
- `MEDIA_XML` = `'application/xml'`
- `MEDIA_JS` = `'application/javascript'`
- `MEDIA_HTML` = `'text/html; charset=utf-8'`
- `MEDIA_TEXT` = `'text/plain; charset=utf-8'`
- `MEDIA_JPEG` = `'image/jpeg'`
- `MEDIA_PNG` = `'image/png'`
- `MEDIA_GIF` = `'image/gif'`
- `DEFAULT_MEDIA_TYPE` = `MEDIA_JSON`

Also define `HTTP_METHODS` as a tuple of the nine standard HTTP method strings.

2. **`falcon/media/base.py`** (new file):

An abstract base class `BaseHandler` that defines the handler contract. Subclasses must implement:
- `serialize(self, media)` — convert a Python object to bytes
- `deserialize(self, raw)` — convert raw bytes to a Python object

Attempting to instantiate `BaseHandler` directly (or a subclass that does not implement both methods) must raise `TypeError`.

3. **`falcon/media/handlers.py`** (new file):

A `Handlers` class (subclassing `UserDict`) that maps media type strings to handler instances. Its default constructor registers a `JSONHandler` for both `'application/json'` and `'application/json; charset=UTF-8'`. It must support looking up the appropriate handler for a given media type string. If no handler matches, it raises `falcon.HTTPUnsupportedMediaType`.

4. **`falcon/media/json.py`** (new file):

A `JSONHandler(BaseHandler)` that uses Python's `json` module. `deserialize` parses JSON from raw bytes; on invalid JSON, it raises `falcon.HTTPBadRequest`. `serialize` returns a UTF-8 byte string of the JSON representation (non-ASCII characters must be preserved, not escaped).

5. **`falcon/media/msgpack.py`** (new file):

A `MessagePackHandler(BaseHandler)` that uses the `msgpack` library. On deserialization failure, raises `falcon.HTTPBadRequest`.

6. **`falcon/media/__init__.py`** (new file):

Re-exports `BaseHandler`, `Handlers`, `JSONHandler`, and `MessagePackHandler`.

7. **`falcon/media/validators/jsonschema.py`** (new file):

A `validate(schema)` decorator factory. When applied to a responder method, it validates `req.media` against the given JSON Schema dict (using the `jsonschema` library) before calling the responder. On validation failure, raises `falcon.HTTPBadRequest` whose `description` is the `message` attribute of the `jsonschema.ValidationError`.

8. **`falcon/request.py`** (modify):

Add a `media` property to `Request` that:
- On first access, deserializes the request body using the handler registered for the request's content type in `self.options.media_handlers`. When the Content-Type is absent (`None`) or `*/*`, the handler lookup should fall back to the default media type.
- Caches the deserialized result in an instance attribute named `_media` for subsequent accesses

Add `default_media_type` and `media_handlers` attributes to `RequestOptions`.

9. **`falcon/response.py`** (modify):

Add a `media` property to `Response`:
- The getter returns the stored media object (stored in an instance attribute named `_media`)
- The setter serializes the object using the handler registered for the response's content type. If `content_type` is not set (`None` or empty) or is `*/*`, it defaults to the configured default media type. The serialized result is accessible via `resp.data`

Add a `_set_media_type(media_type)` internal method that sets the Content-Type header only if not already present.

Add `default_media_type` and `media_handlers` attributes to `ResponseOptions`.

10. **`falcon/__init__.py`** (modify): Ensure all constants defined in `falcon/constants.py` are importable from the top-level `falcon` namespace.

---

## Target 2: URI Template Field Converters

Responders often need to parse and validate path segments (e.g., ensuring an ID is an integer or a timestamp matches a specific format). Rather than doing this in every responder, the router can handle it automatically — a route with `{id:int}` only matches when the path segment is a valid integer.

### Requirements

1. **`falcon/routing/converters.py`** (new file):

Implement an abstract `BaseConverter` with a single abstract method `convert(self, value)` that returns the converted value on success or `None` on failure.

Three built-in converters:

- **`IntConverter`**: Constructor signature: `IntConverter(num_digits=None, min=None, max=None)` (all positional-or-keyword). If `num_digits` is provided, it must be a positive integer (raise `ValueError` if zero or negative). The input value must consist solely of digit characters — reject any input containing leading/trailing whitespace or non-digit characters by returning `None`. Rejects values that don't match the digit constraints or fall outside the min/max range by returning `None`. Otherwise returns the integer value.

- **`DateTimeConverter`**: Accepts an optional `format_string` (default: `'%Y-%m-%dT%H:%M:%SZ'`). Returns a `datetime` object or `None` if parsing fails.

- **`UUIDConverter`**: Converts a string to a `uuid.UUID` object. Accepts standard UUID formats (with hyphens, without hyphens, URN prefix). Returns `None` if the string is not a valid UUID.

A module-level `BUILTIN` tuple of `(identifier, converter_class)` pairs makes the built-in converters discoverable by the router under the identifiers `'int'`, `'dt'`, and `'uuid'`.

2. **`falcon/routing/__init__.py`** (modify): Export the converter classes.

3. **`falcon/routing/compiled.py`** (modify): Integrate converters into the `CompiledRouter` so that URI templates with `{field:converter_name}` or `{field:converter_name(args)}` syntax are recognized. When a route with converters is matched, each annotated field is passed through its converter's `convert()` method; if any returns `None`, the route is considered non-matching.

4. **Custom converter registration**: Add a `RouterOptions` class (e.g., in `falcon/routing/compiled.py`) with a `converters` dict attribute that maps identifier strings to converter classes, pre-populated with the entries from `converters.BUILTIN`. Expose a `router_options` attribute on `falcon.API` (an instance of `RouterOptions`) so that users can register custom converters via `app.router_options.converters['name'] = MyConverterClass`. The `CompiledRouter` must consult `router_options.converters` when parsing URI templates.

---

## Target 3: Forwarded Proxy Attributes

Applications behind reverse proxies need to reconstruct the original client-facing URL. The standard `Forwarded` header (RFC 7239) and the legacy `X-Forwarded-*` headers carry this information, but parsing them correctly is tricky. This target adds a parsed `Forwarded` representation and a set of convenience properties.

### Requirements

1. **`falcon/request.py`** (modify):

Implement a `Forwarded` class with four attributes, all defaulting to `None`:
- `src` — the `"for"` parameter value
- `dest` — the `"by"` parameter value
- `host` — the `"host"` parameter value
- `scheme` — the `"proto"` parameter value (lowercased)

This class must be importable as `falcon.Forwarded` (add to `falcon/__init__.py` imports).

Add the following properties to `Request`:

- **`forwarded`**: Parses the `Forwarded` header (RFC 7239) and returns a list of `Forwarded` objects, one per hop. Returns `None` if the header is absent.

- **`forwarded_scheme`**: Returns the original URL scheme (always lowercased, regardless of source). Checks the first hop's `scheme` in the `Forwarded` header, then falls back to `X-Forwarded-Proto`, then to `self.scheme`.

- **`forwarded_host`**: Returns the original hostname. Checks the first hop's `host` in `Forwarded`, then falls back to `X-Forwarded-Host`, then to `self.host`.

- **`forwarded_uri`**: Returns the full reconstructed URI using `forwarded_scheme`, `forwarded_host`, and `self.relative_uri`.

- **`forwarded_prefix`**: Returns the URI prefix using `forwarded_scheme`, `forwarded_host`, and the application root (`self.app`).

- **`prefix`**: Returns the non-forwarded URI prefix: `scheme + '://' + netloc + app`.

---

## Target 4: Request Parameter and Header Enhancements

Two small but frequently requested conveniences: parsing datetime query parameters and accessing the Referer header.

### Requirements

1. **`falcon/request.py`** (modify):

- **`get_param_as_datetime(name, format_string='%Y-%m-%dT%H:%M:%SZ', required=False, store=None)`**: Returns a query parameter parsed as a `datetime.datetime` according to the given `format_string`. If the parameter is missing and `required` is `False`, returns `None`. If `required` is `True`, raises an error. If `store` is provided, saves the parsed value into the store dict. Raises `HTTPInvalidParam` if the value does not match the format.

- **`referer`** property: Returns the value of the `Referer` request header, or `None` if absent.

---

## Target 5: Error Classes and Object Representations

The framework's error hierarchy covers most HTTP 4xx and 5xx codes, but a few 5xx codes are missing. Additionally, the core objects lack useful `__repr__` implementations, making debugging harder than necessary.

### Requirements

1. **`falcon/errors.py`** (modify):

Add three new error classes following the same pattern as existing error classes (constructor signature: `title=None, description=None, **kwargs`):

- **`HTTPNotImplemented`** — HTTP 501
- **`HTTPGatewayTimeout`** — HTTP 504
- **`HTTPVersionNotSupported`** — HTTP 505

2. **`falcon/status_codes.py`** (modify): Add the corresponding status code strings `HTTP_501`, `HTTP_504`, `HTTP_505` if not already present.

3. **`falcon/__init__.py`** (modify): Export the new error classes.

4. **`falcon/http_error.py`** (modify):

Add a `__repr__` method to `HTTPError` that returns a string in the format `'<ClassName: status>'`, where `ClassName` is the class name and `status` is the error's status string.

5. **`falcon/request.py`** (modify):

Add a `__repr__` method to `Request` that returns a string in the format `'<ClassName: METHOD url>'`, where `ClassName` is the class name, `METHOD` is the HTTP method, and `url` is the request URL (repr-escaped).

6. **`falcon/response.py`** (modify):

Add a `__repr__` method to `Response` that returns a string in the format `'<ClassName: status>'`, where `ClassName` is the class name and `status` is the response status string.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Media framework: `req.media` and `resp.media` work with JSON out of the box; MessagePack available when registered
- URI converters: `{field:int}`, `{field:dt}`, `{field:uuid}` syntax recognized by the router
- Forwarded attributes: RFC 7239 parsing and X-Forwarded-* fallback both functional
- Existing APIs remain unchanged (backward compatibility)
- All media type constants accessible from the top-level `falcon` namespace
