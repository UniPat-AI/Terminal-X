# Query Plan Execution Runtime Development Roadmap

## Overview

This project provides a standalone query execution runtime for a database ORM framework. It accepts serialized query plans over HTTP and executes them against databases through pluggable driver adapters, returning results to the calling client. The runtime is being built from scratch in TypeScript to replace an older Rust-based engine, with full observability built in from day one.

---

## Goals

We plan to build the foundational infrastructure modules that every other component of the runtime will depend on. The first priority is a set of **value format parsers** that convert configuration strings (durations, sizes, integers) into typed values used throughout the system. On top of these, we will build a **structured logging system** that integrates with OpenTelemetry context propagation, allowing request-scoped logging with multiple output formats and configurable filtering. In parallel, we need a **distributed tracing layer** that wraps OpenTelemetry spans into an export format consumable by the calling client, with support for span collection, parent-child relationships, and context-aware lifecycle management. Finally, a **client telemetry module** will parse telemetry capture headers and a small error utility will normalize unknown thrown values.

These capabilities form a layered dependency chain: the format parsers are used by the logging events (for timestamps), the logging and tracing systems share OpenTelemetry context management, and the telemetry middleware composes both logging and tracing features. All modules should be implemented under `packages/query-plan-executor/src/`.

The following capabilities are planned for this release:

- **Target 1: Value Format Parsers** — Parse configuration strings (durations, byte sizes, integers, timestamps) into typed runtime values
- **Target 2: Structured Logging System** — Request-scoped logging with level filtering, multiple sink types, and OpenTelemetry context integration
- **Target 3: Distributed Tracing** — Span management with proxy wrapping, parent-child tracking, collection, and client-exportable format
- **Target 4: Client Telemetry & Error Utilities** — Parse telemetry capture headers and normalize error values from unknown types

---

## Target 1: Value Format Parsers

The runtime needs to parse user-supplied configuration values (timeouts, size limits, intervals) from string form into typed representations. These parsers serve as the lowest-level utility layer — other modules (logging, tracing, server) depend on them for converting header values and environment variables into usable types.

For example, a timeout might be specified as `"P3DT2H"` (ISO 8601 duration) or `"5000"` (milliseconds), and a size limit as `"10MB"` or `"1024"` (plain bytes). The parsers must be strict: trailing garbage, invalid formats, and edge cases should all produce clear errors.

### Requirements

1. **Integer parser** (`packages/query-plan-executor/src/formats/numeric.ts`): Export a function `parseInteger(value: string): number`.
   - Must strictly parse decimal integers only — no floating-point, no hex, no leading/trailing whitespace, no trailing non-digit characters
   - Throw `Error` with message `Invalid integer: ${value}` for any input that is not an exact decimal integer representation
   - Valid: `"0"` → 0, `"1"` → 1, `"123"` → 123, `"-456"` → -456
   - Invalid (must throw): `""`, `"abc"`, `"123.45"`, `"123abc"`, `" 123"`, `"123 "`, `"0x10"`

2. **Duration parser** (`packages/query-plan-executor/src/formats/duration.ts`): Export a function `parseDuration(duration: string): Temporal.Duration`. Uses `Temporal` from the `temporal-polyfill` package.
   - Supports two formats: ISO 8601 duration strings (e.g., `"P3DT2H"`) and plain millisecond values (e.g., `"1000"`, `"0"`)
   - Returns a `Temporal.Duration` representing the parsed value
   - Invalid or empty strings should throw

3. **Size parser** (`packages/query-plan-executor/src/formats/size.ts`): Export a function `parseSize(value: string): number` that returns size in bytes.
   - Plain digit strings (e.g., `"1024"`) are interpreted as byte counts
   - Strings with a numeric part followed by a unit (e.g., `"1.5KB"`, `"5 KB"`, `"10 MiB"`) are converted to bytes; whitespace between number and unit is allowed
   - Supported decimal units: `B` (1), `KB` (1000), `MB` (10^6), `GB` (10^9), `TB` (10^12)
   - Supported binary units: `KiB` (1024), `MiB` (1024^2), `GiB` (1024^3), `TiB` (1024^4)
   - Fractional results are floored to the nearest integer (e.g., `"1.5KB"` → 1500, `"1.5MiB"` → 1572864)
   - Throw `Invalid size format: ${value}` for empty strings, non-matching formats, or negative values
   - Throw `Unknown size unit: ${unit}` for unrecognized units

4. **High-resolution time converter** (`packages/query-plan-executor/src/formats/hr-time.ts`): Export a function `instantToHrTime(instant: Temporal.Instant): HrTime` where `HrTime` is the `[seconds, nanoseconds]` tuple type from `@opentelemetry/api`.
   - Converts a `Temporal.Instant` into an `[epochSeconds, partialNanoseconds]` tuple
   - `epochSeconds` is the whole-second component of the epoch time
   - `partialNanoseconds` is the sub-second remainder in nanoseconds (0 to 999,999,999)
   - Example: `'2023-05-20T12:34:56.789123456Z'` → `[1684586096, 789123456]`

---

## Target 2: Structured Logging System

The runtime needs a logging system that supports request-scoped loggers via OpenTelemetry context propagation, multiple output sinks, configurable filtering, and two output formats (JSON and human-readable text). The system must support five log levels including a database-specific `query` level.

Typical usage: a request handler creates a `Logger` with a `FilteringSink` wrapping a `ConsoleSink`, stores it in the OpenTelemetry context via `withActiveLogger`, and downstream code retrieves it via `getActiveLogger` or uses the `log` facade functions. Each log event automatically captures the current trace/span IDs from OpenTelemetry context.

### Requirements

1. **Log levels** (`packages/query-plan-executor/src/log/log-level.ts`):
   - Export `validLogLevels` as a `const` tuple: `['debug', 'query', 'info', 'warn', 'error']`
   - Export type `LogLevel = (typeof validLogLevels)[number]`
   - Export `parseLogLevel(level: string): LogLevel` — throws `Error` with message `Invalid log level: ${level}` if not in the valid list. Parsing is case-sensitive (e.g., `"DEBUG"` is invalid).

2. **Log events** (`packages/query-plan-executor/src/log/event.ts`):
   - Export type `ExtendedAttributes = { [key: string]: AttributeValue | Error | undefined }` (using `AttributeValue` from `@opentelemetry/api`)
   - Export type `ExportableLogEvent = { level: LogLevel, spanId: ExportableSpanId, timestamp: HrTime, message: string, attributes: Attributes }`
   - Export class `LogEvent` with:
     - Constructor: `(level: LogLevel, message: string, attributes?: ExtendedAttributes, timestamp?: Temporal.Instant)`. Defaults: `attributes = {}`, `timestamp = Temporal.Now.instant()`
     - In the constructor, automatically captures the current trace and span IDs from the active OpenTelemetry span context. If no span is active, uses `NULL_TRACE_ID` / `NULL_SPAN_ID` from `../tracing/id`.
     - Public readonly properties: `level`, `traceId`, `spanId`, `timestamp`, `message`, `attributes`
     - Method `export(): ExportableLogEvent` — converts to client format. The `spanId` field is formatted as `` `${traceId}-${spanId}` ``, timestamp uses `instantToHrTime`, and attributes are serialized (Error values converted to string via `String(error)`)

3. **Log filters** (`packages/query-plan-executor/src/log/filter.ts`):
   - Export `const enum FilterDecision { Keep, Discard }` (values 0 and 1)
   - Export type `LogFilter = (event: LogEvent) => FilterDecision`
   - Export `thresholdLogFilter(minLevel: LogLevel)` — returns a filter that keeps events at or above the minimum level. Level severity order: `debug` < `query` < `info` < `warn` < `error`
   - Export `discreteLogFilter(levels: LogLevel[])` — returns a filter that keeps events whose level is in the provided array

4. **Log sinks** (`packages/query-plan-executor/src/log/sink.ts`):
   - Export interface `LogSink { write(event: LogEvent): void }`
   - Export class `ConsoleSink implements LogSink` — takes a `ConsoleFormatter` in constructor; dispatches to `console.debug` (debug), `console.log` (query), `console.info` (info), `console.warn` (warn), `console.error` (error) based on event level, passing the formatter's output via spread
   - Export class `CapturingSink implements LogSink` — stores events in a public `readonly events: LogEvent[]` array; has `export(): ExportableLogEvent[]` method
   - Export class `CompositeSink implements LogSink` — constructor takes `...sinks: LogSink[]`, writes to all
   - Export class `FilteringSink implements LogSink` — constructor takes `(sink: LogSink, filter: LogFilter)`, only forwards events where filter returns `Keep`

5. **Log formatters** (`packages/query-plan-executor/src/log/format.ts`):
   - Export type `LogFormat = 'json' | 'text'`
   - Export `parseLogFormat(format: string): LogFormat` — throws on invalid format
   - Export interface `ConsoleFormatter { format(event: LogEvent): unknown[] }`
   - Export `createLogFormatter(format: LogFormat): ConsoleFormatter` — returns `JsonFormatter` or `TextFormatter`
   - Export class `JsonFormatter implements ConsoleFormatter` — `format()` returns `['%s', JSON.stringify(event)]`
   - Export class `TextFormatter implements ConsoleFormatter` — `format()` returns a console format string with `%c`/`%s` patterns and CSS color styling for levels. The level is uppercased and padded to the max level name length. The output should also include the timestamp as an ISO 8601 string (via `timestamp.toString()`) and the event attributes (e.g., serialized as key-value pairs or a JSON representation).

6. **Logger** (`packages/query-plan-executor/src/log/logger.ts`):
   - Export class `Logger` with:
     - Public readonly `sink: LogSink` property
     - Constructor takes `(sink: LogSink)`
     - Method `log(level: LogLevel, message: string, attributes?: ExtendedAttributes): void` — creates a `LogEvent` and writes to sink
     - Convenience methods: `debug(message, attributes?)`, `query(message, attributes?)`, `info(message, attributes?)`, `warn(message, attributes?)`, `error(message, attributes?)` — all delegate to `log()`

7. **Context management** (`packages/query-plan-executor/src/log/context.ts`):
   - Export `getActiveLogger(): Logger` — retrieves logger from the current OpenTelemetry context. Throws `Error('No active logger found')` if missing, or `Error('Active logger is not an instance of Logger')` if wrong type
   - Export `withActiveLogger<T>(logger: Logger, fn: () => T): T` — runs function with logger stored in a new context via `context.with(context.active().setValue(...), fn)`

8. **Facade** (`packages/query-plan-executor/src/log/facade.ts`):
   - Export functions `debug`, `query`, `info`, `warn`, `error` — each takes `(message: string, attributes?: ExtendedAttributes)` and delegates to `getActiveLogger().{level}(message, attributes)`

9. **Factory** (`packages/query-plan-executor/src/log/factory.ts`):
   - Export `createConsoleLogger(logFormat: LogFormat, logLevel: LogLevel): Logger` — creates a Logger that writes to the console in the specified format, filtering out events below the specified log level

---

## Target 3: Distributed Tracing

The runtime needs to integrate with OpenTelemetry for distributed tracing while also exporting spans in a custom format that the calling client understands. This requires wrapping standard OpenTelemetry spans in a proxy that records all necessary information, managing parent-child relationships, and collecting finished spans for inclusion in HTTP responses.

For example, when a query is executed, a `TracingHandler` creates a child span wrapping the execution. If a `TracingCollector` is active in the current context, the finished span is collected and later serialized into the response. All exported span names are prefixed with `runtime:engine:`.

### Requirements

1. **Trace and span ID types** (`packages/query-plan-executor/src/tracing/id.ts`):
   - Export type `TraceId = string & { length: 32 }` (branded string)
   - Export type `SpanId = string & { length: 16 }` (branded string)
   - Export type `ExportableSpanId = \`${TraceId}-${SpanId}\`` (template literal type)
   - Export `NULL_TRACE_ID` as `'00000000000000000000000000000000'` cast to `TraceId`
   - Export `NULL_SPAN_ID` as `'0000000000000000'` cast to `SpanId`
   - Export `parseTraceId(traceId: string): TraceId` — validates `length === 32`, throws `Error('Invalid trace ID: ...')` otherwise
   - Export `parseSpanId(spanId: string): SpanId` — validates `length === 16`, throws `Error('Invalid span ID: ...')` otherwise

2. **Span options normalization** (`packages/query-plan-executor/src/tracing/options.ts`):
   - Export type `ExtendedSpanOptions = SpanOptions & { name: string }` (extends `SpanOptions` from `@opentelemetry/api`)
   - Export `normalizeSpanOptions(nameOrOptions: string | ExtendedSpanOptions): ExtendedSpanOptions` — if string, returns `{ name: nameOrOptions }`; if object, returns as-is

3. **Span proxy** (`packages/query-plan-executor/src/tracing/span.ts`):
   - Export type `ExportableSpan = { id: ExportableSpanId, parentId: ExportableSpanId | null, name: string, startTime: HrTime, endTime: HrTime, kind: ExportableSpanKind, attributes?: Attributes, links?: ExportableSpanId[] }`
   - Export type `ExportableSpanKind = 'internal' | 'server' | 'client' | 'producer' | 'consumer'`
   - Export `serializeSpanKind(kind: SpanKind): ExportableSpanKind` — maps each `SpanKind` enum value to its lowercase string representation
   - Export class `SpanProxy implements Span`:
     - Constructor takes `{ span: Span, parentSpan: Span | undefined, spanOptions: ExtendedSpanOptions, trueStartTime: Temporal.Instant }`
     - Default span kind is `SpanKind.INTERNAL` when not specified in options
     - Start time: uses `spanOptions.startTime` if provided (converted to HrTime), otherwise captures the actual start time from `trueStartTime`
     - `endAndExport(endTime: Temporal.Instant): ExportableSpan` — ends the underlying span and returns the exportable format. Note: the underlying OTel span is created with the original name (without prefix); the prefix is only applied in the exported result:
       - The `name` field is prefixed: `runtime:engine:${name}`
       - The `id` is formatted as `` `${traceId}-${spanId}` `` from the span context
       - `parentId` is the parent span's ID in the same format, or `null` if no parent
       - `attributes` is only included if non-empty; `links` is only included if non-empty
     - Implements all `Span` interface methods (`spanContext`, `setAttribute`, `setAttributes`, `addEvent`, `addLink`, `addLinks`, `setStatus`, `updateName`, `end`, `isRecording`, `recordException`) by delegating to the wrapped span. Attribute and link mutations (via `setAttribute`, `setAttributes`, `addLink`, `addLinks`) are reflected in the exported span.

4. **Tracing collector** (`packages/query-plan-executor/src/tracing/collector.ts`):
   - Export class `TracingCollector`:
     - Constructor takes `(rootFromSpanId: ExportableSpanId | null)`
     - Static `newInCurrentContext(): TracingCollector` — reads the active span's context to construct the root span ID
     - Public `readonly spans: ExportableSpan[]` array
     - `collectSpan(span: ExportableSpan): void` — pushes the span, but replaces `parentId` with `null` if it matches `rootFromSpanId` (sanitizes internal server spans from the client's view)
   - Export `tracingCollectorContext` object with:
     - `getActive(): TracingCollector | undefined` — reads the active collector from the OpenTelemetry context
     - `withActive<T>(collector: TracingCollector, fn: () => T): T` — stores collector in context and runs function

5. **Tracing handler** (`packages/query-plan-executor/src/tracing/handler.ts`):
   - Export class `TracingHandler`:
     - Constructor takes `(tracer: Tracer)` from `@opentelemetry/api`
     - `runInChildSpan<R>(nameOrOptions: string | ExtendedSpanOptions, callback: (span?: Span, context?: Context) => R): R` — creates an active child span, wraps it in a `SpanProxy`, and executes the callback within that span's context. Handles both synchronous and asynchronous (Promise) return values. On completion (or error), ends the span and sends the exported result to the active `TracingCollector` (if any). If `root: true` is set in options, the span has no parent regardless of current context.

6. **Test utilities** (`packages/query-plan-executor/src/tracing/test-utils.ts`):
   - Export `newIdGenerator(): IdGenerator` — returns an `IdGenerator` (from `@opentelemetry/sdk-trace-base`) that generates sequential hex-padded IDs (span IDs: 16 chars, trace IDs: 32 chars), starting from 1
   - Export class `DisposableTracerProvider extends BasicTracerProvider` — adds `[Symbol.asyncDispose]()` that calls `this.shutdown()`
   - Export `getTestTracerProvider(config?: BasicTracerProviderConfig): DisposableTracerProvider` — creates provider with the sequential ID generator by default; the full `BasicTracerProviderConfig` (from `@opentelemetry/sdk-trace-base`) is passed to the parent constructor, allowing callers to override any provider settings including `spanProcessors` and `idGenerator`
   - Export `getTestTracer(tracerProvider?): Tracer` — creates a tracer named `'test'` from a provider (creates a default one if not provided)

---

## Target 4: Client Telemetry & Error Utilities

The runtime allows clients to request telemetry capture by sending an `X-Capture-Telemetry` header. A parser extracts the capture settings from this header value. Additionally, a small utility normalizes `unknown` thrown values into `Error | string` for consistent error handling throughout the codebase.

### Requirements

1. **Telemetry header parser** (`packages/query-plan-executor/src/server/middleware/client-telemetry.ts`):
   - Export type `CaptureSettings = { spans: boolean, logLevels: LogLevel[] }`
   - Export function `parseClientTelemetryHeader(header: string): CaptureSettings`:
     - The header is a comma-separated list of capture directives; each directive is trimmed of surrounding whitespace before processing
     - The keyword `"tracing"` enables span capture (`spans = true`)
     - All other non-empty values are log level names (validated via `parseLogLevel`, which throws on invalid values)
     - Defaults: `spans = false`, `logLevels = []`
     - Examples: `""` → `{ spans: false, logLevels: [] }`; `"tracing"` → `{ spans: true, logLevels: [] }`; `"info,tracing"` → `{ spans: true, logLevels: ['info'] }`; `"debug,query,info,warn,error"` → `{ spans: false, logLevels: ['debug','query','info','warn','error'] }`

2. **Error extraction utility** (`packages/query-plan-executor/src/utils/error.ts`):
   - Export function `extractErrorFromUnknown(value: unknown): Error | string`:
     - If `value instanceof Error`, return it as-is
     - Otherwise, return `String(value)` (handles `null` → `"null"`, `undefined` → `"undefined"`, numbers, booleans, objects)

---

## Completion Criteria

- All modules are importable from their documented paths under `packages/query-plan-executor/src/`
- The format parsers, logging system, tracing infrastructure, and telemetry utilities are fully functional
- OpenTelemetry context propagation works correctly for both logging and tracing
- All exported span names use the `runtime:engine:` prefix
- The `TracingCollector` correctly sanitizes parent IDs that reference internal server spans
