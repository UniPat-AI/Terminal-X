# High-Performance Web Framework Enhancement Roadmap

## Overview

This library is a fast, Express-inspired web framework for Go, built on top of a high-performance HTTP engine. Its development focuses on providing a rich, ergonomic API surface for building web applications and REST services, with progressive additions of routing capabilities, middleware, and context utilities.

---

## Goals

Our primary goal for this release is to introduce **route parameter constraints** — a type-safe mechanism that allows developers to restrict route parameters to specific formats (integers, booleans, GUIDs, date-time patterns, regex, etc.) directly in the route definition. This is the most significant enhancement, as it fundamentally extends the routing subsystem and affects how the framework parses, matches, and validates URL parameters at the core level.

Alongside this core routing enhancement, we plan to deliver several independent improvements: a new context method for XML serialization with a configurable encoder, a new middleware for exposing environment variables as a JSON API, extensibility improvements to the CSRF middleware (making token extractors public and user-replaceable), TLS client introspection support via `ClientHelloInfo`, and an IP validation mechanism for proxy-aware deployments. These features are self-contained and can be implemented in any order, but route constraints should be tackled first as it involves the deepest changes to the framework internals.

The following capabilities are planned for this release:

- **Target 1: Route Parameter Constraints** — Enable type-safe constraints on route parameters using inline syntax
- **Target 2: XML Context Support** — Add XML serialization to the context and a configurable XML encoder
- **Target 3: Environment Variable Middleware** — Expose environment variables as a JSON API endpoint
- **Target 4: CSRF Extractor Extensibility** — Make CSRF token extractors public and allow custom extractors
- **Target 5: TLS Client Introspection** — Provide access to TLS `ClientHelloInfo` from the request context
- **Target 6: IP Validation** — Add opt-in IP address validation for proxy header parsing

---

## Target 1: Route Parameter Constraints

Currently, route parameters (`:param`) accept any string value. This forces developers to write validation logic inside every handler. We plan to introduce inline type constraints so that routes only match when the parameter value satisfies the declared constraint. A route like `/users/:id<int>` would only match if `:id` is a valid integer; otherwise the request falls through to the next route or returns 404.

Multiple constraints can be combined with `;` separator (e.g., `:param<int;range(1,100)>`), and constraints can accept data arguments in parentheses. The constraint check happens during route matching — if any constraint fails, the route does not match.

Typical usage: define `app.Get("/user/:id<int>", handler)` — requests to `/user/42` match and set `id="42"`, but `/user/abc` does not match.

### Requirements

1. **Constraint type system**: Define an exported type `TypeConstraint` (as `int16`) and an exported `Constraint` struct in the main framework package with the following fields:
   - `ID TypeConstraint` — the constraint type identifier
   - `RegexCompiler *regexp.Regexp` — pre-compiled regex (only populated for regex constraints)
   - `Data []string` — constraint arguments (e.g., `["5"]` for `minLen(5)`, `["2","5"]` for `betweenLen(2,5)`)

2. **Constraint type constants** (unexported, used internally): Each supported constraint type has a corresponding unexported constant used as the `Constraint.ID` value. The full list of constants is: `noConstraint` (always passes), `intConstraint`, `boolConstraint`, `floatConstraint`, `alphaConstraint`, `datetimeConstraint`, `guidConstraint`, `minLenConstraint`, `maxLenConstraint`, `lenConstraint`, `betweenLenConstraint`, `minConstraint`, `maxConstraint`, `rangeConstraint`, `regexConstraint`.

3. **Constraint name constants** (exported, in `helpers.go`): string constants mapping human-readable names to constraint types:
   - `ConstraintInt = "int"`, `ConstraintBool = "bool"`, `ConstraintFloat = "float"`, `ConstraintAlpha = "alpha"`, `ConstraintGuid = "guid"`
   - `ConstraintMinLen = "minLen"`, `ConstraintMaxLen = "maxLen"`, `ConstraintLen = "len"`, `ConstraintBetweenLen = "betweenLen"`
   - `ConstraintMinLenLower = "minlen"`, `ConstraintMaxLenLower = "maxlen"`, `ConstraintBetweenLenLower = "betweenlen"` (case-insensitive aliases)
   - `ConstraintMin = "min"`, `ConstraintMax = "max"`, `ConstraintRange = "range"`, `ConstraintDatetime = "datetime"`, `ConstraintRegex = "regex"`

4. **Route syntax**: Constraints are declared inside angle brackets after the parameter name: `:param<constraintType>` or `:param<constraintType(data)>`. The delimiters are:
   - `<` / `>` — constraint block start/end
   - `;` — separator between multiple constraints
   - `(` / `)` — data argument delimiters
   - `,` — separator between multiple data arguments
   - Backslash `\` escaping is supported for all delimiters (e.g., `\;` to include a literal semicolon)

5. **Route segment integration**: Route segments must be capable of holding parsed constraints. When a route pattern contains constraint syntax (e.g., `:param<int>`), the parsed constraints are associated with that segment. During route matching, each constraint's `CheckConstraint` method must return `true` for the parameter value — if any constraint fails, the route does not match.

6. **`CheckConstraint(param string) bool`** method on `*Constraint` — validates the parameter value against the constraint. Behavior by constraint type:
   - `int`: param must be parseable by `strconv.Atoi`
   - `bool`: param must be parseable by `strconv.ParseBool`
   - `float`: param must be parseable by `strconv.ParseFloat` (bitSize 32)
   - `alpha`: every rune in param must satisfy `unicode.IsLetter`
   - `guid`: param must be parseable as a UUID (using the framework's internal `uuid.Parse`)
   - `minLen(n)`: `len(param) >= n`
   - `maxLen(n)`: `len(param) <= n`
   - `len(n)`: `len(param) == n`
   - `betweenLen(min,max)`: `min <= len(param) <= max`
   - `min(n)`: param parsed as int must be `>= n`
   - `max(n)`: param parsed as int must be `<= n`
   - `range(min,max)`: param parsed as int must be `>= min` and `<= max`
   - `datetime(layout)`: param must be parseable by `time.Parse(layout, param)`
   - `regex(pattern)`: param must match the pre-compiled regex
   - Constraints that require data arguments (`minLen`, `maxLen`, `len`, `min`, `max`, `datetime`, `regex`) return `false` if no data is provided. `betweenLen` and `range` require at least 2 data arguments.
   - For `int`-based constraints (`min`, `max`, `range`), if the param itself is not a valid integer, the constraint fails.
   - For `min`, `max`, and `range`, if a data argument (the bound value) cannot be parsed as an integer, that bound defaults to `0`. For example, `range(abc,100)` behaves as `range(0,100)`.

7. **Malformed constraint handling**: If a constraint type string doesn't match any known type, it defaults to `noConstraint` (which always passes). If constraint data delimiters are malformed (e.g., `<int;bool((>`), the malformed part is ignored and only valid constraints are applied.

---

## Target 2: XML Context Support

The context object currently supports JSON serialization via `c.JSON()`, but there is no equivalent for XML. We plan to add a `c.XML()` method that serializes any value to XML and sets the appropriate content type. Additionally, the framework configuration should support a custom XML encoder, following the same pattern as the existing `JSONEncoder` / `JSONDecoder`.

Typical usage: `c.XML(myStruct)` serializes to XML and sets `Content-Type: application/xml`.

### Requirements

1. **`XMLMarshal` type** in the `utils` package (`utils/xml.go`): a function type `func(v interface{}) ([]byte, error)` — mirrors the XML marshal signature.

2. **`XMLEncoder` config field**: Add `XMLEncoder utils.XMLMarshal` to the framework's `Config` struct. Default value: `xml.Marshal` (from `encoding/xml`). This allows users to substitute a custom XML encoding library.

3. **`c.XML(data interface{}) error`** method on the context:
   - Encodes `data` using `app.config.XMLEncoder`
   - Sets the response body to the encoded bytes
   - Sets `Content-Type` header to `application/xml`
   - Returns the encoder's error (if any) directly — does not wrap it

4. **`c.Format()` integration**: The existing `Format()` method should use `c.XML()` for XML content negotiation, ensuring the custom `XMLEncoder` is respected in all XML output paths.

---

## Target 3: Environment Variable Middleware

There is currently no built-in way to expose server environment variables over HTTP for debugging or monitoring. We plan to add a middleware that serves environment variables as a JSON response, with the ability to whitelist specific variables (with defaults) or blacklist variables from exposure.

Typical usage: `app.Use("/envvars", envvar.New(envvar.Config{ExportVars: map[string]string{"APP_ENV": "development"}}))` — a GET to `/envvars` returns `{"vars":{"APP_ENV":"production"}}` (or the default if `APP_ENV` is not set).

### Requirements

1. **Package location**: `middleware/envvar/`

2. **`Config` struct** with two fields:
   - `ExportVars map[string]string` — if non-empty, only these keys are included; map values serve as defaults when the env var is not set
   - `ExcludeVars map[string]string` — keys to exclude (only used when `ExportVars` is empty, i.e., in "export all" mode)

3. **`EnvVar` struct**: `Vars map[string]string` with JSON tag `json:"vars"` — the response payload structure. Also add an unexported `set(key, val string)` method on `*EnvVar` to set key-value pairs in the `Vars` map.

4. **`newEnvVar(cfg Config) *EnvVar`** (unexported helper): Constructs and returns an `*EnvVar` from the given `Config`, applying the ExportVars/ExcludeVars logic described below. The `New` handler should delegate to this function internally.

5. **`New(config ...Config) fiber.Handler`** function:
   - Only responds to GET requests; returns `405 Method Not Allowed` for other methods
   - When `ExportVars` is non-empty: only the specified keys appear in the response. For each key, its map value serves as the default; if the corresponding environment variable exists, the actual value takes precedence
   - When `ExportVars` is empty: all environment variables are exposed, except those whose keys appear in `ExcludeVars`
   - Serializes the result using the app's `JSONEncoder`, sets `Content-Type: application/json; charset=utf-8`, and returns status 200
   - On encoding error: writes the error message as response body with status 500

6. **ExportVars takes precedence over ExcludeVars**: when `ExportVars` is set, `ExcludeVars` is ignored entirely.

---

## Target 4: CSRF Extractor Extensibility

The CSRF middleware currently uses internal (unexported) extractor functions to retrieve the CSRF token from requests. This prevents users from implementing custom extraction logic. We plan to make all extractor functions public and add an `Extractor` field to the CSRF config, allowing users to provide a completely custom token extraction function.

Typical usage: configure `csrf.New(csrf.Config{Extractor: myCustomExtractor})` where `myCustomExtractor` is a `func(c *fiber.Ctx) (string, error)`.

### Requirements

1. **Rename extractor functions to exported**: The five existing extractor functions must be renamed from lowercase to uppercase:
   - `csrfFromParam` → `CsrfFromParam`
   - `csrfFromForm` → `CsrfFromForm`
   - `csrfFromCookie` → `CsrfFromCookie`
   - `csrfFromHeader` → `CsrfFromHeader`
   - `csrfFromQuery` → `CsrfFromQuery`
   
   Their signatures remain `func(param string) func(c *fiber.Ctx) (string, error)`.

2. **`HeaderName` constant**: Add an exported constant `HeaderName = "X-Csrf-Token"` in the CSRF package.

3. **`Extractor` config field**: Change the existing unexported `extractor` field in `Config` to an exported `Extractor func(c *fiber.Ctx) (string, error)` field. Update the default config to use `CsrfFromHeader(HeaderName)`.

4. **Config resolution logic**: When `Extractor` is explicitly set by the user, it takes precedence — `KeyLookup` is ignored and the custom `Extractor` is used directly. When `Extractor` is `nil`, the framework derives the extractor from `KeyLookup` as before.

5. **Default config update**: `ConfigDefault.KeyLookup` should use `"header:" + HeaderName` and `ConfigDefault.Extractor` should be `CsrfFromHeader(HeaderName)`.

---

## Target 5: TLS Client Introspection

When the framework handles TLS connections, developers currently have no way to inspect TLS handshake details (such as the client's ServerName Indication, supported TLS versions, or signature schemes). We plan to expose the `tls.ClientHelloInfo` from the TLS handshake through the request context.

Typical usage: inside a handler, call `info := c.ClientHelloInfo()` to get the `*tls.ClientHelloInfo` (returns `nil` if the connection is not TLS or no TLS handler is configured).

### Requirements

1. **`TLSHandler` struct** (exported, in the main framework package):
   - Contains an unexported field `clientHelloInfo *tls.ClientHelloInfo`
   - Has a method `GetClientInfo(info *tls.ClientHelloInfo) (*tls.Certificate, error)` that stores the `info` and returns `(nil, nil)` — designed to be used as a `tls.Config.GetCertificate` callback

2. **`app.SetTLSHandler(tlsHandler *TLSHandler)`**: Stores the `TLSHandler` on the app instance (thread-safe, using the app's mutex). The app struct gains an unexported `tlsHandler *TLSHandler` field.

3. **`c.ClientHelloInfo() *tls.ClientHelloInfo`**: Returns the stored `ClientHelloInfo` from `app.tlsHandler`. Returns `nil` if `app.tlsHandler` is nil.

4. **TLS listener integration**: When the app listens on TLS (via `ListenTLS` or `ListenMutualTLS`), the TLS handler should be automatically configured so that `ClientHelloInfo` is captured from incoming TLS connections and made available to handlers via `c.ClientHelloInfo()`.

---

## Target 6: IP Validation

The `c.IP()` and `c.IPs()` methods currently return raw header values without validation when a proxy header is configured. Invalid entries (non-IP strings) pass through unfiltered, which can cause issues in downstream processing. We plan to add an opt-in `EnableIPValidation` config option that filters out invalid IP addresses from proxy headers.

Typical usage: create the app with `fiber.New(fiber.Config{EnableIPValidation: true, ProxyHeader: "X-Forwarded-For"})` — `c.IP()` then returns only the first valid IP from the header, and `c.IPs()` returns only valid IPs.

### Requirements

1. **`EnableIPValidation` config field**: Add `EnableIPValidation bool` to the framework's `Config` struct. Default: `false`. When enabled, `c.IP()` and `c.IPs()` validate each IP address using `net.ParseIP` before returning it.

2. **Behavior when validation is enabled**:
   - `c.IPs()` returns only valid IP addresses from the `X-Forwarded-For` header, preserving order but omitting invalid entries
   - `c.IP()` with a proxy header returns the first valid IP from that header; if no valid IP is found, falls back to the connection's remote IP (`fasthttp.RemoteIP()`)
   - Empty header values result in an empty slice for `IPs()` and the remote IP for `IP()`

3. **Behavior when validation is disabled** (default): Existing behavior is preserved — raw header values are returned without validation. Invalid entries appear as-is in the returned values.

---

## Completion Criteria

- Route constraint parsing and matching works correctly for all supported constraint types, including combined constraints and escape sequences
- XML serialization is available on the context with a configurable encoder
- Environment variable middleware correctly handles export/exclude modes and responds only to GET
- CSRF extractor functions are public and a custom extractor can be injected via config
- TLS ClientHelloInfo is accessible from the context when a TLS handler is configured
- IP validation correctly filters invalid addresses when enabled
- All existing APIs remain backward compatible
