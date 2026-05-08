# GUI Toolkit Core Library — Stabilization Roadmap

## Overview

As the toolkit approaches production readiness, several API rough edges need to be addressed before we can commit to long-term stability guarantees. The primary thrust is introducing proper error handling through a `PlatformError` type — platform initialization, window creation, and event loop execution all currently panic on failure, which is unacceptable for production applications. This error type will propagate through the core API functions that interact with the platform layer.

Alongside error handling, we are making targeted improvements to the platform abstraction layer. The clipboard API will gain explicit clipboard type selection to support X11's dual-clipboard model. The software renderer API will be simplified by replacing its compile-time const generic parameter with a runtime configuration enum, making it more ergonomic to use. Finally, the event types need minor cleanup: the `WindowEvent` key text field should use `SharedString` instead of `char` to support multi-character key sequences, and the `PointerEventButton` enum's `None` variant should be renamed to `Other` for clarity.

The existing `SetPlatformError` type in the `platform` module and the `SharedString` type in the string module can serve as references for the patterns used in this release.

---

## Goals

We are preparing a major stabilization release of our core GUI toolkit library. The central theme of this release is **API maturity**: replacing panicking functions with proper error handling, cleaning up enum naming for consistency, and simplifying the software renderer's compile-time configuration into runtime choices.

The following capabilities are planned for this release:

- **Target 1: PlatformError Type** — platform-level operations currently panic on failure; we need a unified error type so callers can handle failures gracefully.
- **Target 2: Clipboard Enum** — the clipboard API currently assumes a single system clipboard; we need to distinguish between the default clipboard and the selection clipboard to support X11 primary selection.
- **Target 3: RepaintBufferType and Software Renderer API** — the software renderer uses a const generic parameter for buffer age configuration, making it awkward to use; we plan to replace it with a runtime enum and add a region type to report what was repainted.
- **Target 4: WindowEvent and PointerEventButton Cleanup** — the `WindowEvent` key event text field uses `char` which cannot represent multi-character key sequences; rename the misleading `PointerEventButton::None` variant; and stop deriving `Copy` on `WindowEvent` since it now contains heap-allocated data.

---

## Target 1: PlatformError Type

Platform-level operations (window creation, event loop execution, showing/hiding windows) currently have no way to report failures gracefully. When a platform backend is not available or encounters an error, the library panics. Production applications need a proper error type to handle these cases.

### Requirements

1. **`api.rs`** (or equivalent core API module):

Introduce a new public enum `PlatformError` with the `#[non_exhaustive]` attribute:

- `NoPlatform` — no default platform was selected or could be initialized.
- `NoEventLoopProvider` — the platform does not provide an event loop.
- `SetPlatformError(platform::SetPlatformError)` — a platform was already set from another thread. Wraps the existing `SetPlatformError` type from the platform module.
- `Other(String)` — a platform-specific error with a descriptive message.

The type must implement `Debug` (derived) and `Display` (manual implementation):

- `NoPlatform` displays: `"No default Slint platform was selected, and no Slint platform was initialized"`
- `NoEventLoopProvider` displays: `"The Slint platform do not provide an event loop"`
- `SetPlatformError(_)` displays: `"The Slint platform was initialized in another thread"`
- `Other(msg)` displays the contained message string directly.

Implement the following conversions:

- `From<String>` for `PlatformError` — maps to `Other(value)`.
- `From<&str>` for `PlatformError` — maps to `Other(value.into())`.

When the `std` feature is enabled, implement `std::error::Error` for `PlatformError`.

2. **Re-export**: `PlatformError` must be accessible from the `platform` module (via `pub use`).

### Typical usage

```rust
// A platform backend can signal failure through PlatformError:
let err: PlatformError = "GPU context lost".into();
eprintln!("Platform failure: {}", err);
```

---

## Target 2: Clipboard Enum

The platform trait's clipboard methods (`clipboard_text`, `set_clipboard_text`) currently operate on a single implicit clipboard. On X11 and Wayland, there are two distinct clipboards: the default clipboard (Ctrl+C/Ctrl+V) and the selection clipboard (select-to-copy, middle-click-to-paste). We need an enum to distinguish between them.

### Requirements

1. **`platform.rs`** (or equivalent platform module):

Introduce a new public enum `Clipboard` with `#[non_exhaustive]`:

- `DefaultClipboard` — the standard clipboard used for Ctrl+C / Ctrl+V. Corresponds to the secondary clipboard on X11. This is the `#[default]` variant.
- `SelectionClipboard` — the clipboard used when text is selected. Corresponds to the primary clipboard on X11.

Derive: `PartialEq`, `Clone`, `Default`.

### Typical usage

```rust
// Platform trait methods now accept a clipboard specifier:
// platform.set_clipboard_text("hello", Clipboard::SelectionClipboard);
// let text = platform.clipboard_text(Clipboard::DefaultClipboard);
```

---

## Target 3: RepaintBufferType and Software Renderer API

The `SoftwareRenderer` struct currently uses a const generic parameter `MAX_BUFFER_AGE` to configure buffer reuse strategy at compile time. This is ergonomically awkward — users must specify the parameter on every type mention, and changing the strategy requires recompilation. We plan to replace this with a runtime enum and also introduce a `PhysicalRegion` type to report what area was actually repainted.

### Requirements

1. **`software_renderer.rs`** (or equivalent module):

2. **`RepaintBufferType` enum** — a new public enum with `#[derive(PartialEq, Eq, Debug, Clone, Default)]`:

- `NewBuffer` — the full window is always redrawn; no partial rendering. This is the `#[default]` variant.
- `ReusedBuffer` — only redraw parts changed since the previous render call. Assumes the same buffer is passed every time.
- `SwappedBuffers` — redraw parts changed during the last two frames. For double-buffering with buffer swapping.

3. **`PhysicalRegion` struct** — a new opaque public struct representing the region that was repainted:

- `bounding_box_size(&self) -> PhysicalSize` — returns the size of the bounding box of the repainted region.
- `bounding_box_origin(&self) -> PhysicalPosition` — returns the origin (top-left corner) of the bounding box.

Both `PhysicalSize` and `PhysicalPosition` are existing types in the API module. Derive `Clone` and `Debug` for `PhysicalRegion`.

4. **`SoftwareRenderer` struct** — remove the `MAX_BUFFER_AGE` const generic parameter. The `new()` constructor should accept a `RepaintBufferType` as its first argument to configure buffer reuse strategy at runtime. The `render()` method should return a `PhysicalRegion` describing what area was repainted, instead of `()`.

5. **`MinimalSoftwareWindow` struct** — similarly remove the `MAX_BUFFER_AGE` const generic. The `new()` constructor should accept a `RepaintBufferType` parameter.

### Typical usage

```rust
// Creating a software renderer with double-buffer support:
let renderer = SoftwareRenderer::new(RepaintBufferType::SwappedBuffers);
// After rendering, inspect what area was repainted:
// let region = renderer.render(&mut buffer, stride);
// let size = region.bounding_box_size();
```

---

## Target 4: WindowEvent and PointerEventButton Cleanup

Several event-handling types need cleanup for the stabilization release.

### Requirements

1. **PointerEventButton enum** (in the common enums module):

- Rename the `None` variant to `Other`. The semantics are the same: a button that is none of left, right, or middle (e.g., a fourth mouse button).
- Add the `#[non_exhaustive]` attribute to the enum.

2. **WindowEvent enum** (in the platform module):

- Change the `text` field of `KeyPressed` and `KeyReleased` variants from `char` to `SharedString`. This allows representing multi-character key sequences and special keys.
- Change the derive list: the enum should derive `Debug`, `Clone`, and `PartialEq`, but **not** `Copy`. Since `SharedString` is a heap-allocated type, `Copy` is no longer valid.

The `position()` method on `WindowEvent` should continue to work: it returns `Some(position)` for pointer events and `None` for key/exit events.

### Typical usage

```rust
// Key events now support multi-character sequences:
let evt = WindowEvent::KeyPressed { text: SharedString::from("Enter") };
// The renamed button variant avoids confusion with Option::None:
let evt = WindowEvent::PointerPressed { position, button: PointerEventButton::Other };
```

---

## Completion Criteria

- `PlatformError` is constructible from all four variants and implements `Display` and `From<String>`
- `Clipboard` is constructible with both variants and has a working `Default` implementation
- `RepaintBufferType` is constructible with all three variants and has a working `Default` implementation
- `PhysicalRegion` exposes `bounding_box_size()` and `bounding_box_origin()` methods
- `SoftwareRenderer` and `MinimalSoftwareWindow` no longer have const generic parameters
- `PointerEventButton::Other` is the correct variant name (not `None`)
- `WindowEvent::KeyPressed` and `KeyReleased` accept `SharedString` for the `text` field
- `WindowEvent` implements `Clone` but not `Copy`
- All existing public APIs remain backward compatible except for the documented breaking changes
