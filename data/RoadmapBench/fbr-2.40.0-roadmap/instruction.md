# Go Web Framework Extensibility and Routing Enhancement Development Roadmap

## Overview

This library is a high-performance, Express-inspired web framework for Go, built on top of fasthttp. Its development is progressively expanding the framework's extensibility — allowing developers to customize HTTP methods, middleware routing patterns, and sub-application composition — while keeping the API surface familiar to Express.js users.

---

## Goals

Our primary goal is to modernize the application mounting system. Currently, mounting a sub-app eagerly copies all of the sub-app's routes into the parent at mount time, which means routes registered on the sub-app *after* mounting are silently lost. We plan to redesign mounting with lazy route registration — deferring route merging until the server actually starts — so that registration order no longer matters. This unlocks a new `MountPath()` API, an `OnMount` lifecycle hook, and group-level mounting via `Group.Mount()`.

In parallel, three independent improvements are ready to land. First, a configurable HTTP method registry (`RequestMethods` / `DefaultMethods`) that lets applications register and route custom HTTP verbs like `LOAD` or `PURGE`. Second, Express-style multiple-prefix middleware registration, so `app.Use([]string{"/api", "/v2"}, handler)` works as expected. Third, allowing route parameter constraints to coexist with the optional-parameter modifier (e.g., `/:id<int>?`). On the middleware side, the pprof middleware gains a URL prefix option, and the logger middleware is being refactored around a pluggable tag system with custom tag support and a post-log callback.

The following capabilities are planned for this release:

- **Target 1: Custom HTTP Methods** — Allow applications to register and route arbitrary HTTP methods beyond the standard nine
- **Target 2: Multiple-Prefix Middleware Registration** — Support passing a string slice to `Use()` for registering middleware on multiple paths at once
- **Target 3: Optional Parameters with Route Constraints** — Allow route parameters to be both constrained and optional simultaneously
- **Target 4: Improved Mounting System** — Redesign sub-app mounting to be order-independent, add `MountPath()`, `OnMount` hook, and `Group.Mount()`
- **Target 5: Pprof URL Prefix** — Add a configurable URL prefix to the pprof middleware
- **Target 6: Logger Custom Tags and Done Callback** — Introduce a pluggable tag system for the logger middleware with custom tag registration and a post-log callback

---

## Target 1: Custom HTTP Methods

The framework currently hardcodes the nine standard HTTP methods (GET, HEAD, POST, PUT, DELETE, CONNECT, OPTIONS, TRACE, PATCH). Applications that need custom methods — for example, `PURGE` for cache invalidation or `LOAD` for custom protocols — cannot register routes for them. This target introduces a configurable method registry so that applications can define their own set of HTTP methods at startup.

After implementation, a developer would be able to create an app with custom methods like:
```
app := New(Config{ RequestMethods: append(DefaultMethods, "LOAD", "TEST") })
app.Add("LOAD", "/resource", handler)
```
The `LOAD` route should be reachable, while requests with methods not in the registry should receive a `400 Bad Request` response.

### Requirements

1. **`DefaultMethods` variable**: Expose a package-level `var DefaultMethods []string` containing the nine standard HTTP methods in canonical order: GET, HEAD, POST, PUT, DELETE, CONNECT, OPTIONS, TRACE, PATCH. This variable allows users to reference the defaults when composing custom method lists.

2. **`Config.RequestMethods` field**: Add a `RequestMethods []string` field to the `Config` struct. When provided, it defines the complete set of HTTP methods the app recognizes. When empty/nil, default to `DefaultMethods`.

3. **Router stack sizing**: The app must allocate routing slots for all methods in `RequestMethods`. Calling `app.Stack()` must return a slice with one entry per registered method, so that custom methods get their own routing slots.

4. **Method-to-index mapping**: The method-to-integer lookup must be per-app instance (a method on `*App`, not a package-level function) so that each app can have its own method registry. When `RequestMethods` is customized, the app must still correctly map any registered method to its routing slot.

5. **`app.Add()` and `group.Add()` behavior**: These methods must accept any method string present in the app's `RequestMethods`. Attempting to register a route with a method not in `RequestMethods` must panic with the message `"add: invalid http method %s\n"` (where `%s` is the invalid method name).

6. **`app.All()` and `group.All()`**: These methods must iterate over `app.config.RequestMethods` (not a hardcoded list) when registering handlers for all methods.

7. **Request dispatch**: Incoming requests with a method present in `RequestMethods` are routed normally. Requests with a method not in `RequestMethods` should return status `400 Bad Request`. When a known method has no matching route but other methods do, return `405 Method Not Allowed`.

---

## Target 2: Multiple-Prefix Middleware Registration

Currently, `app.Use()` and `group.Use()` only accept a single string path prefix. To register the same middleware on multiple paths, developers must call `Use()` once per prefix. This target adds Express-style multiple-prefix support by accepting a `[]string` argument.

After implementation, the following should work:
```
app.Use([]string{"/api", "/v2"}, handler)
// handler is invoked for both /api/* and /v2/*
```
Similarly, group-level `Use()` should accept `[]string` prefixes relative to the group's prefix.

### Requirements

1. **`app.Use()` accepts `[]string`**: The `Use()` method's variadic argument parsing must recognize a `[]string` value in addition to `string` and `Handler`. When a `[]string` is passed, the middleware is registered once for each prefix in the slice.

2. **`group.Use()` accepts `[]string`**: Same behavior as `app.Use()`, but each prefix is combined with the group's existing prefix via the standard group path computation.

3. **Backward compatibility**: When a single `string` prefix is passed (the existing behavior), routing is unchanged. When both a `string` and a `[]string` are passed, the `[]string` takes precedence and the standalone string prefix is ignored.

4. **Unrecognized argument types** passed to `Use()` must still trigger a panic with the message `"use: invalid handler %v\n"`.

---

## Target 3: Optional Parameters with Route Constraints

The framework already supports optional route parameters (`/:param?`) and constrained parameters (`/:param<int>`), but combining them (`/:param<int>?`) does not work correctly — the constraint check runs even when the parameter is absent (empty string), causing the route to reject valid requests with no parameter.

After this fix, a route like `/:userId<int>?` should match both `/42` (with the constraint enforced on "42") and `/` (with the parameter being empty, constraint skipped).

### Requirements

1. **Skip constraint validation for absent optional parameters**: When a route parameter is both optional and absent (the parameter value is empty), constraint validation must be skipped entirely. The constraint should only be evaluated when the parameter is actually present.

2. **Constraint enforcement for present values**: When the optional parameter is present (non-empty), all constraints must be evaluated normally — a value that fails the constraint results in no match.

3. **Existing constraint behavior unchanged**: Non-optional constrained parameters (e.g., `/:param<int>`) must continue to behave exactly as before.

---

## Target 4: Improved Mounting System

The current mounting mechanism eagerly copies sub-app routes into the parent at mount time. This means any routes registered on the sub-app *after* `app.Mount()` are silently lost. Additionally, there is no way for a mounted sub-app to discover its own mount path, and groups cannot mount sub-apps. This target redesigns mounting to be lazy and order-independent.

After implementation, registration order should no longer matter:
```
app := New()
micro := New()
app.Mount("/api", micro)
micro.Get("/users", handler)  // works even though registered after Mount
```
And sub-apps can query their mount path: `micro.MountPath()` returns `"/api"`.

### Requirements

1. **Lazy route registration**: `app.Mount(prefix, subApp)` must **not** copy sub-app routes into the parent immediately. Instead, it only records the association. Route merging happens lazily when the server starts (i.e., when `app.Test()` or `app.Listen()` is called). This ensures that routes registered on the sub-app *after* `Mount()` are still reachable.

2. **`app.MountPath()` method**: Returns the path where this app was mounted. For the root app, returns `""`. For `app.Mount("/api", sub)`, `sub.MountPath()` returns `"/api"`. For nested mounts, paths are concatenated: if `one.Mount("/two", two)` and `app.Mount("/one", one)`, then `two.MountPath()` returns `"/one/two"`.

3. **`Group.Mount(prefix, subApp)`**: Groups must also support mounting sub-apps. The effective mount path is computed by combining the group's prefix with the given prefix.

4. **`OnMount` hook**: Add a new lifecycle hook type `OnMountHandler = func(*App) error`. Sub-apps can register handlers via `app.Hooks().OnMount(handler)`. The handler receives the **parent** app as an argument and is executed during the `Mount()` call (not deferred to startup). The hook fires for both `app.Mount()` and `group.Mount()`.

5. **Mount-aware existing hooks**: The `OnRoute`, `OnName`, `OnGroup`, and `OnGroupName` hooks must prepend the sub-app's mount path to the route/group path before invoking handlers. This ensures hook handlers see the full path as it will appear in the parent app.

6. **`Group` struct changes**: Groups created via `grp.Group(prefix)` must maintain a parent-child relationship so that the `Name()` method uses the enclosing group's name as a prefix. Routes must be associated with their originating group — this is used by `app.Name()` to determine the correct name prefix.

7. **Error handler resolution with configured check**: When resolving error handlers for a mounted sub-app, only use the sub-app's error handler if it was *explicitly configured* (not just the default).

---

## Target 5: Pprof URL Prefix

In systems with multiple ingress endpoints or reverse proxies, the default `/debug/pprof` path may collide with other services. This target adds a configurable URL prefix to the pprof middleware so that pprof endpoints can be served under an arbitrary path prefix.

After implementation, `app.Use(pprof.New(pprof.Config{Prefix: "/myapp"}))` serves pprof at `/myapp/debug/pprof/` instead of `/debug/pprof/`.

### Requirements

1. **`Config.Prefix` field**: Add a `Prefix string` field to `pprof.Config`. Default value is `""` (no prefix). The prefix should start with a slash but not end with one (e.g., `"/federated-fiber"`).

2. **Path matching**: All pprof path comparisons (`HasPrefix`, `case` matches) must prepend `cfg.Prefix` to the `/debug/pprof` base path. This includes the index page, cmdline, profile, symbol, trace, and all named profile endpoints (allocs, block, goroutine, heap, mutex, threadcreate).

3. **Redirect behavior**: The "other" fallback case (unknown sub-paths) must redirect to `cfg.Prefix + "/debug/pprof/"`.

4. **Non-pprof requests**: Requests that do not match the prefixed pprof path must pass through to `c.Next()` as before.

---

## Target 6: Logger Custom Tags and Done Callback

The logger middleware currently uses a monolithic switch statement to process format tags, making it impossible for users to add their own tags or override existing ones. This target refactors the logger to use a tag function registry, introduces exported types for the tag function signature, and adds a post-log callback.

After implementation, users can register custom tags:
```
app.Use(logger.New(logger.Config{
    Format: "${method} ${myTag}",
    CustomTags: map[string]logger.LogFunc{
        "myTag": func(output logger.Buffer, c *fiber.Ctx, data *logger.Data, extraParam string) (int, error) {
            return output.WriteString("custom-value")
        },
    },
}))
```
And receive a callback after each log entry is written:
```
app.Use(logger.New(logger.Config{
    Done: func(c *fiber.Ctx, logString []byte) {
        // send logString to external system
    },
}))
```

### Requirements

1. **`Buffer` interface**: Define an exported `Buffer` interface in the logger package with methods: `Len() int`, `ReadFrom(io.Reader) (int64, error)`, `WriteTo(io.Writer) (int64, error)`, `Bytes() []byte`, `Write([]byte) (int, error)`, `WriteByte(byte) error`, `WriteString(string) (int, error)`, `Set([]byte)`, `SetString(string)`, `String() string`.

2. **`Data` struct**: Define an exported `Data` struct in the logger package with fields: `Pid string`, `ErrPaddingStr string`, `ChainErr error`, `Start time.Time`, `Stop time.Time`, `Timestamp atomic.Value`. Provide a package-level `DataPool` of type `sync.Pool` that creates `*Data` instances.

3. **`LogFunc` type**: Define an exported type `LogFunc func(output Buffer, c *fiber.Ctx, data *Data, extraParam string) (int, error)`.

4. **`Config.CustomTags` field**: Add a `CustomTags map[string]LogFunc` field to `logger.Config`. When set, these tag functions are merged with the built-in tag functions. Custom tags with the same name as built-in tags override the built-in behavior.

5. **`Config.Done` field**: Add a `Done func(c *fiber.Ctx, logString []byte)` field to `logger.Config`. When set, this callback is invoked after the log string has been written to the output, receiving the Fiber context and the complete log string as a byte slice. It must be called regardless of whether the default format or a custom format is used. When the middleware is skipped (`Next` returns `true`), the `Done` callback is **not** called.

6. **Tag constants moved to separate file**: The tag name constants (`TagPid`, `TagTime`, `TagMethod`, etc.) must remain exported and accessible from the logger package. They may be reorganized into a dedicated file but their values and names must not change.

7. **Efficient tag resolution**: Tag resolution must be efficient — the format string should not be re-parsed on every request.

---

## Completion Criteria

- All new types, functions, and methods importable from their documented packages
- Existing APIs remain backward compatible (existing routes, middleware, and configurations continue to work)
- Custom HTTP methods route correctly and reject unknown methods with appropriate status codes
- Mounting is order-independent: routes registered on sub-apps after `Mount()` are reachable
- Logger custom tags and Done callback function correctly in both default and custom format modes
