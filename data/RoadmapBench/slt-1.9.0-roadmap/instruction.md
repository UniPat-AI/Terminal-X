# GUI Toolkit Rust API Development Roadmap

## Overview

The toolkit exposes a `SharedString` type as its primary string representation. It is reference-counted, immutable, and cheap to clone — analogous to `Arc<str>` but optimized for the toolkit's internals. Many Rust developers work with `SharedString` extensively, yet the type currently lacks several trait implementations that would make it a seamless drop-in alongside standard library string types. Similarly, the geometry types (`PhysicalPosition`, `LogicalPosition`, `PhysicalSize`, `LogicalSize`) are used throughout application code for window positioning, size calculations, and coordinate transformations, but they cannot be serialized, which limits their use in configuration files, IPC, and state persistence.

On the backend selection front, the toolkit supports multiple rendering backends (software, OpenGL, Vulkan, Metal, Direct3D) and windowing systems. Until now, the only way to influence backend selection was through the `SLINT_BACKEND` environment variable, which is inflexible for applications that need to adapt their rendering strategy at runtime based on hardware detection or user preferences.

The existing `SharedString` type in `internal/core/string.rs` and the geometry types in `internal/core/api.rs` can serve as references for the coding patterns used in this project.

---

## Goals

We are preparing the next release of the toolkit's Rust API. The central theme of this release is improving ergonomics and interoperability of the core types that Rust developers use daily when building applications with the toolkit.

The following capabilities are planned for this release:

- **Target 1: ToSharedString Trait** — Converting arbitrary displayable values into the toolkit's shared string type currently requires manual formatting; a blanket conversion trait would eliminate this boilerplate.
- **Target 2: SharedString Path Conversions** — The shared string type cannot currently be used where the standard library expects path or OS string references, forcing unnecessary intermediate conversions.
- **Target 3: Serde Serialization for Geometry Types** — Position and size types lack serialization support, preventing users from persisting or transmitting layout coordinates without manual conversion.
- **Target 4: BackendSelector API** — Choosing a rendering backend and graphics API is currently done exclusively through environment variables; a programmatic builder API would give applications fine-grained control at startup.

---

## Target 1: ToSharedString Trait

Users who want to convert a numeric value or any `Display` type into a `SharedString` must currently write `SharedString::from(format!("{}", value))`, which is verbose and involves an intermediate heap allocation. A conversion trait would provide the idiomatic `.to_shared_string()` method for any type that implements `Display`.

### Requirements

1. **`internal/core/string.rs`** (modify existing):

Introduce a public trait `ToSharedString` with a single method:

```rust
fn to_shared_string(&self) -> SharedString
```

Provide a blanket implementation for all types that implement `Display` (including `?Sized` types), so that any displayable value gains the `to_shared_string()` method automatically. The implementation should produce the same result as `format!("{}", self)` converted to a `SharedString`.

2. **`api/rs/slint/lib.rs`** (modify existing): Re-export `ToSharedString` from the public API alongside `SharedString`, so that users can write `use slint::ToSharedString;`.

---

## Target 2: SharedString Path Conversions

When Rust developers want to use a `SharedString` as a file path — for example, passing it to `std::fs::read()` or `Path::new()` — they must first call `.as_str()` and then convert. This is a common pattern in toolkit applications that load resources from user-specified paths. Implementing the standard `AsRef<Path>` and `AsRef<OsStr>` traits would allow `SharedString` to be used directly wherever the standard library expects a path reference.

### Requirements

1. **`internal/core/string.rs`** (modify existing):

Implement `AsRef<std::path::Path>` for `SharedString`. This implementation should be gated on `#[cfg(feature = "std")]`.

Implement `AsRef<std::ffi::OsStr>` for `SharedString`. This should also be gated on `#[cfg(feature = "std")]`.

After these implementations, code like the following should compile:

```rust
let s = SharedString::from("/tmp/example.txt");
let path: &std::path::Path = s.as_ref();
let os_str: &std::ffi::OsStr = s.as_ref();
```

---

## Target 3: Serde Serialization for Geometry Types

The toolkit's coordinate types — `PhysicalPosition`, `LogicalPosition`, `PhysicalSize`, and `LogicalSize` — are used throughout application code for window placement, hit testing, and layout calculations. Currently, none of these types support serialization, which prevents users from saving window positions to a configuration file, sending coordinates over a network protocol, or logging structured position data.

### Requirements

1. **`internal/core/api.rs`** (modify existing):

Implement `serde::Serialize` and `serde::Deserialize` for all four geometry types. These implementations should only be available when the `serde` Cargo feature is enabled.

The four types to modify are:

- **`LogicalPosition`** — fields: `x: f32`, `y: f32`
- **`PhysicalPosition`** — fields: `x: i32`, `y: i32`
- **`LogicalSize`** — fields: `width: f32`, `height: f32`
- **`PhysicalSize`** — fields: `width: u32`, `height: u32`

The serialization implementations should use the default serde behavior (field names matching the struct field names). After this change, the following should work with `serde_json`:

```rust
let pos = PhysicalPosition::new(100, 200);
let json = serde_json::to_string(&pos).unwrap();
let deserialized: PhysicalPosition = serde_json::from_str(&json).unwrap();
assert_eq!(pos, deserialized);
```

---

## Target 4: BackendSelector API

Applications that need to select a specific rendering backend or graphics API version currently rely on the `SLINT_BACKEND` environment variable. This approach is inflexible: it cannot be changed after process startup, it doesn't support requesting a specific graphics API version, and it provides no way to handle selection failures gracefully. A programmatic `BackendSelector` with a builder API would address all of these limitations.

### Requirements

1. **`internal/backends/selector/api.rs`** (new file):

Create a `BackendSelector` struct with a builder-pattern API that allows callers to specify requirements for the rendering backend, graphics API, and renderer.

The following public methods should be provided, all returning `Self` to enable chaining (marked `#[must_use]`):

- `BackendSelector::new() -> BackendSelector` — Creates a new selector with no requirements.
- `require_opengl_es_with_version(self, major: u8, minor: u8) -> Self` — Requires OpenGL ES with specific version.
- `require_opengl_es(self) -> Self` — Requires OpenGL ES (any version).
- `require_opengl(self) -> Self` — Requires OpenGL (any version).
- `require_opengl_with_version(self, major: u8, minor: u8) -> Self` — Requires OpenGL with specific version.
- `require_metal(self) -> Self` — Requires Apple Metal.
- `require_vulkan(self) -> Self` — Requires Vulkan.
- `require_d3d(self) -> Self` — Requires Direct3D.
- `renderer_name(self, name: String) -> Self` — Requires a renderer by name (e.g., `"skia"`, `"femtovg"`).
- `backend_name(self, name: String) -> Self` — Requires a backend by name (e.g., `"winit"`, `"qt"`).
- `select(self) -> Result<(), PlatformError>` — Finalizes selection; tries to match requirements against compiled-in backends/renderers and sets the chosen one as the active platform.

Implement `Drop` for `BackendSelector`: if `select()` was never called explicitly, dropping the selector should trigger backend selection automatically, panicking on failure.

2. **`internal/backends/selector/lib.rs`** (modify existing): Declare `pub mod api;` to expose the new module.

3. **`api/rs/slint/lib.rs`** (modify existing): Re-export the backend selector API with `pub use i_slint_backend_selector::api::*;` so that `slint::BackendSelector` is available to users.

---

## Completion Criteria

- `ToSharedString` trait is importable from the public crate and works on any `Display` type
- `SharedString` can be used as `AsRef<Path>` and `AsRef<OsStr>`
- All four geometry types serialize/deserialize correctly with `serde_json` when the `serde` feature is enabled
- `BackendSelector` is importable from the public crate and supports the full builder API
- Existing APIs remain backward compatible — no changes to existing public method signatures or behavior
