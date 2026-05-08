# HTTP Framework Context & Routing Enhancements Development Roadmap

## Overview

This library is a high-performance HTTP web framework written in Go, inspired by Express.js. It provides a rich context API for handling requests, responses, routing, and middleware composition, all built on top of a fast HTTP engine.

---

## Goals

Our primary goal for this release is to enhance the framework's template rendering system by introducing a view-binding mechanism and improving how mounted sub-applications handle their own template engines. The new `Bind` method on the request context will allow handlers to pre-populate template variables that persist across the request lifecycle, composing naturally with the existing `Locals` and direct `Render` bind parameters. Alongside this, the mount system will be rearchitected so that each mounted sub-application can use its own configured template engine when rendering views — currently, only the root application's engine is consulted.

In parallel, several independent routing and context improvements are planned: a `RedirectToRoute` method that resolves named routes with parameters into redirect URLs, a `RedirectBack` method that redirects to the HTTP Referer header with a fallback, a `RestartRouting` method that re-enters the routing pipeline from the beginning, session-only cookie support, a download mode for static file serving, and a utility to save uploaded files directly to an abstract storage backend. We also plan to simplify the framework's error type by reverting `Error.Message` to a plain `string` (removing the polymorphic `interface{}` variant introduced in a prior release), expose standard JSON error types for public use, and add utility functions for type conversion and string trimming edge cases.

The following capabilities are planned for this release:

- **Target 1: View Binding & Mounted App Rendering** — Introduce a context-level view variable binding mechanism and rearchitect mount handling so sub-applications can render with their own template engines
- **Target 2: Named Route Redirect & Referer Redirect** — Add methods to redirect by route name with parameters, and to redirect back to the referer
- **Target 3: Session-Only Cookies** — Allow cookies to be scoped to the browser session by omitting expiration headers
- **Target 4: Restart Routing** — Enable re-entering the routing pipeline from the current handler
- **Target 5: Static File Download Mode** — Add an option to serve static files as downloads (with Content-Disposition: attachment)
- **Target 6: Save File to Storage** — Provide a method to save uploaded multipart files directly to an abstract storage backend
- **Target 7: Error Type Simplification & JSON Error Types** — Revert the error message field to `string` and expose standard JSON error type aliases
- **Target 8: Utility Improvements** — Add a generic `ToString` conversion function and fix string trimming for edge cases

---

## Target 1: View Binding & Mounted App Rendering

The framework currently passes template variables only at render time via the `Render(name, bind)` call, or via `Locals` when `PassLocalsToViews` is enabled. This means handlers that want to set template variables early in the middleware chain have no dedicated mechanism — they must either mutate a shared map or rely on `Locals`. Additionally, when a sub-application is mounted at a prefix, rendering always uses the root application's template engine, so sub-apps with their own `Views` configuration cannot render their own templates.

This target introduces a `Bind` method on the context that accumulates key-value pairs into a view bind map, which is then merged into the template data at render time. The rendering pipeline is also rearchitected so that mounted sub-applications can use their own configured `Views` engine.

### Requirements

1. **`Ctx.Bind(vars Map) error`** — Adds the given key-value pairs to an internal view bind map on the context. This method can be called multiple times; later calls merge into the same map (overwriting duplicate keys). Returns `nil`.
   - The bind map is lazily initialized on first call.
   - When `Render` is called, the bind map entries are merged into the `bind` parameter (a `Map`) before rendering. Explicitly passed bind values take precedence over bind map values (i.e., if both `Bind` and the `Render` call set the same key, the `Render` call's value wins because bind map entries are set first, then overwritten by explicit values).
   - When `PassLocalsToViews` is enabled, locals are also merged, but only for keys not already present in the bind map.
   - The bind map is released when the context is returned to the pool (in `ReleaseCtx`).

2. **Mounted sub-application rendering** — When `Render` is called, the framework must resolve which `Views` engine to use based on the current request path and mounted sub-applications:
   - If a mounted sub-application's prefix matches the current request's original URL and that sub-application has its own `Views` engine configured, that engine is used for rendering.
   - If no matching sub-application has `Views` configured, rendering falls back to raw `html/template` from the filesystem.
   - The `ViewsLayout` configuration of the matched sub-application is used (not necessarily the root application's layout).

3. **Mount mechanism update** — `App.Mount` and `Group.Mount` must propagate the entire sub-application instance (not just its error handler) to the parent. This means sub-app configurations (including `Views`, `ViewsLayout`, and `ErrorHandler`) are all accessible from the parent when resolving rendering and error handling.

4. **Built-in HTML template engine** — Provide a simple HTML template engine at `internal/template/html` that implements the `Views` interface. This engine is used by sub-applications that want to render HTML templates from the filesystem.
   - `html.New(directory string, extension string) *Engine` — Creates a new engine that loads templates from `directory` with the given file `extension`.
   - The `Engine` must implement the `Views` interface: `Load() error` to parse templates from the directory, and `Render(w io.Writer, name string, bind interface{}, layout ...string) error` to execute a named template with the given data.

---

## Target 2: Named Route Redirect & Referer Redirect

Currently, redirecting requires constructing the target URL manually. When routes have named parameters (e.g., `/user/:name`), building the URL from a route name and a set of parameters requires knowledge of the route's path structure. Additionally, there is no built-in way to redirect back to the page the user came from (the `Referer` header).

This target adds two redirect convenience methods to the context.

### Requirements

1. **`Ctx.RedirectToRoute(routeName string, params Map, status ...int) error`** — Looks up the named route via `App().GetRoute(routeName)`, substitutes parameters from `params` into the route path segments, and redirects to the resulting URL.
   - Parameter substitution: route parameter placeholders (`:name` for named, `?` for optional, `+` for greedy) in the route path are replaced with corresponding values from `params`. For greedy parameters (`+`), the `+` key in `params` provides the substituted value. Static path segments remain unchanged. If an optional parameter key is not present in `params`, the parameter is substituted with an empty string (the segment delimiter `/` is preserved, e.g., route `/user/:name?` with empty params results in `/user/`).
   - If `status` is not provided, defaults to 302 (Found).
   - The parameter values are converted to strings using the `utils.ToString` function (see Target 8).

2. **`Ctx.RedirectBack(fallback string, status ...int) error`** — Reads the `Referer` request header. If present and non-empty, redirects to that URL. If the `Referer` header is empty, redirects to the `fallback` URL.
   - If `status` is not provided, defaults to 302 (Found).

---

## Target 3: Session-Only Cookies

HTTP cookies can be either persistent (with `Expires` or `Max-Age` set) or session-only (no expiration, deleted when the browser session ends). Currently, the framework always sets `MaxAge` and `Expires` on cookies, even when the intent is a session-only cookie.

This target adds a `SessionOnly` option to the `Cookie` struct.

### Requirements

1. **`Cookie.SessionOnly bool`** — New field on the `Cookie` struct (json tag: `"session_only"`). When set to `true`, the `Cookie()` method must **not** set `MaxAge` or `Expires` on the underlying fasthttp cookie, regardless of the values in the `Cookie` struct. When `false` (default), behavior is unchanged.

2. **CSRF middleware integration** — The CSRF middleware's `Config` struct gains a corresponding `CookieSessionOnly bool` field. When set to `true`, CSRF cookies are created with `SessionOnly: true`.

---

## Target 4: Restart Routing

Sometimes a handler needs to restart the routing pipeline — for example, after modifying the request path, a handler may want the framework to re-match routes from the beginning rather than continuing to the next handler in the current chain.

This target adds a `RestartRouting` method to the context.

### Requirements

1. **`Ctx.RestartRouting() error`** — Re-enters the framework's routing function from the beginning, effectively restarting route matching.
   - Handlers may be executed again (the same handler that called `RestartRouting` could be re-entered if the path still matches).
   - Typical use case: change `c.Path(newPath)` then call `c.RestartRouting()` to route to the new path.
   - Returns the error from the re-entered routing pipeline (or `nil`).

---

## Target 5: Static File Download Mode

When serving static files, the framework currently sends them inline (the browser displays them). Some use cases require the file to be served as a download (i.e., with a `Content-Disposition: attachment` header).

### Requirements

1. **`Static.Download bool`** — New field on the `Static` configuration struct (json tag: `"download"`). Default `false`. When `true`, after the static file handler serves the file, the framework calls `c.Attachment()` to set the `Content-Disposition: attachment` header, prompting the browser to download rather than display the file.

---

## Target 6: Save File to Storage

The framework provides `SaveFile` to save an uploaded file to the local filesystem. However, applications often need to save files to external storage backends (e.g., S3, Redis, or any implementation of the framework's `Storage` interface).

### Requirements

1. **`Ctx.SaveFileToStorage(fileheader *multipart.FileHeader, path string, storage Storage) error`** — Saves the contents of the uploaded multipart file to the given `storage` backend under the specified `path`, with no expiration (zero TTL).
   - Returns any error encountered during the process.
   - The `Storage` interface is already defined in the framework with `Get`, `Set`, `Delete`, `Reset`, and `Close` methods.

---

## Target 7: Error Type Simplification & JSON Error Types

In a previous release, the `Error` struct's `Message` field was changed from `string` to `interface{}`, and a `NewErrors` function was added that accepts multiple messages. This introduced backwards-incompatible behavior. This target reverts those changes and adds public type aliases for standard JSON error types.

### Requirements

1. **`Error.Message` field type change** — Change the `Message` field of the `Error` struct from `interface{}` back to `string`.

2. **`Error.Error() string`** — Update the `Error()` method to return `e.Message` directly (since it is now a `string`, no `fmt.Sprint` needed).

3. **`NewError(code int, message ...string) *Error`** — Change the parameter type from `...interface{}` to `...string`. Behavior: if no message is provided, uses `utils.StatusMessage(code)` as default; if a message is provided, uses `message[0]`.

4. **Remove `NewErrors` function** — The `NewErrors(code int, messages ...interface{}) *Error` function should be removed entirely.

5. **JSON error type aliases** — Add the following public type aliases in the framework's root package, aliasing to the corresponding types from the internal JSON encoder errors package (`internal/go-json/errors`):
   - `InvalidUnmarshalError`
   - `MarshalerError`
   - `SyntaxError`
   - `UnmarshalTypeError`
   - `UnsupportedTypeError`
   - `UnsupportedValueError`

---

## Target 8: Utility Improvements

Several utility functions in the framework need improvements. A generic type-to-string conversion utility is needed to support parameter substitution in features like `RedirectToRoute`, where parameter values of various types must be converted to URL-safe strings. Additionally, the existing string trimming function has an edge-case bug that needs to be fixed.

### Requirements

1. **`utils.ToString(arg interface{}, timeFormat ...string) string`** — A generic conversion function that converts various Go types to their string representation:
   - `int`, `int8`, `int16`, `int32`, `int64`: decimal string
   - `uint`, `uint8`, `uint16`, `uint32`, `uint64`: decimal string
   - `string`: returned as-is
   - `[]byte`: converted to string
   - `bool`: `"true"` or `"false"`
   - `float32`, `float64`: decimal notation without trailing zeros (e.g., `3.14`, `2.5`, `100`)
   - `time.Time`: formatted using the first `timeFormat` argument, or `"2006-01-02 15:04:05"` as default
   - `fmt.Stringer`: calls `.String()`
   - All other types: returns `""`

2. **`utils.Trim` bug fix** — The existing `Trim(s string, cutset byte)` function has a bug: when the input string consists entirely of the cutset character (e.g., `Trim(" ", ' ')`), it returns a single character instead of an empty string. After the fix, `Trim(" ", ' ')` must return `""` and `Trim("  ", ' ')` must return `""`.

---

## Completion Criteria

- All new methods (`Bind`, `RedirectToRoute`, `RedirectBack`, `RestartRouting`, `SaveFileToStorage`) are callable on `*Ctx`
- The `Cookie` struct has the `SessionOnly` field and it correctly suppresses expiration headers
- The `Static` struct has the `Download` field that triggers attachment disposition
- Mounted sub-applications can render views using their own configured template engine
- `Error.Message` is `string`, `NewError` accepts `...string`, and `NewErrors` is removed
- All six JSON error type aliases are publicly accessible from the framework's root package
- `utils.ToString` handles all specified types
- `utils.Trim` correctly handles all-cutset strings
- Existing APIs remain backward compatible (except for the intentional `Error` struct changes)
