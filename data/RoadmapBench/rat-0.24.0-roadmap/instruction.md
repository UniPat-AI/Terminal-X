# TUI Framework Development Roadmap

## Overview

We are preparing the next release of our terminal UI framework library. The central theme is enriching the widget toolkit with new visual capabilities and improving the ergonomics of core data types.

This release extends the library in two main directions. The first — and primary — focus is expanding the visual vocabulary available to widget authors: we plan to add support for arbitrary border symbol sets to the `Block` widget (including two new quadrant-based border styles), and introduce a new marker mode for the `Canvas` widget that doubles vertical resolution using Unicode half-block characters. Together these changes will let applications render richer, more precise terminal UIs without external dependencies.

The second direction is API ergonomics. Several core types will receive small but broadly useful additions: a method to check whether a layout rectangle is empty, a `raw` constructor on `Line` for symmetry with `Span::raw` and `Text::raw`, and direct mutable buffer access on `Frame` for advanced rendering patterns.

The existing `Block` widget in `src/widgets/block.rs` and the `Canvas` widget in `src/widgets/canvas.rs` (with its internal grid abstraction) can serve as references for the builder-pattern and rendering conventions used throughout the codebase.

---

## Goals

Our primary goal is to deliver new visual primitives that expand what widget authors can render:

- **Target 1: Block Custom Borders** — enable pixel-style and fully custom border characters beyond the four built-in line styles.
- **Target 2: Canvas Half-Block Marker** — add a higher-resolution rendering mode that treats each cell as two square pixels with independent colors.

In parallel, we plan to improve API ergonomics with targeted additions to core types:

- **Target 3: Rect Empty Check** — add a dedicated method for the common check of whether a rectangle has zero area.
- **Target 4: Line Raw Constructor** — add a `raw` constructor to `Line` for symmetry with `Span::raw` and `Text::raw`.
- **Target 5: Frame Buffer Access** — expose mutable access to the underlying buffer during draw calls for advanced rendering patterns.

---

## Target 1: Block Custom Borders

The `Block` widget currently supports four border styles (`Plain`, `Rounded`, `Double`, `Thick`), each backed by a fixed set of Unicode line-drawing characters. Users who want pixel-style borders built from quadrant block characters, or entirely custom symbol sets, have no way to achieve this today.

### Requirements

1. **`src/symbols.rs`** (modify existing):

Add a new `border` submodule (alongside the existing `line` submodule) containing a `border::Set` struct with eight `&'static str` fields: `top_left`, `top_right`, `bottom_left`, `bottom_right`, `vertical_left`, `vertical_right`, `horizontal_top`, `horizontal_bottom`. Note that unlike `line::Set` (which has a single `horizontal` and `vertical` field), `border::Set` distinguishes top/bottom horizontal edges and left/right vertical edges.

Add two new `border::Set` constants for quadrant-style borders:

- `border::QUADRANT_OUTSIDE` — uses the outer quadrant block characters for corners (`▛`, `▜`, `▙`, `▟`), half blocks for edges (`▀`, `▄`, `▌`, `▐`).
- `border::QUADRANT_INSIDE` — uses the inner quadrant block characters for corners (`▗`, `▖`, `▝`, `▘`), reversed half blocks for edges.

2. **`src/widgets/block.rs`** (modify existing):

- Add two new variants to `BorderType`: `QuadrantInside` and `QuadrantOutside`.
- Rename the existing `line_symbols` method to `border_symbols` (and `to_line_set` to `to_border_set`) to reflect the broader scope.
- The `border_symbols` / `to_border_set` methods must map the new variants to the corresponding `border::Set` constants.
- Add a `border_set(self, border_set: border::Set) -> Block` builder method that allows the caller to supply a completely custom `border::Set`, overriding whatever `border_type` was selected.
- When rendering, the widget must use the stored `border_set` to draw all eight border positions (four corners, four edges).

3. **Rendering contracts**:

| Border type | Top-left | Horizontal top | Top-right | Vertical left | Vertical right | Bottom-left | Horizontal bottom | Bottom-right |
|---|---|---|---|---|---|---|---|---|
| `QuadrantInside` | `▗` | `▄` | `▖` | `▐` | `▌` | `▝` | `▀` | `▘` |
| `QuadrantOutside` | `▛` | `▀` | `▜` | `▌` | `▐` | `▙` | `▄` | `▟` |

A fully custom `border::Set` with user-chosen single-character strings (e.g., `"1"`, `"2"`, `"T"`, `"B"`, `"L"`, `"R"`, `"3"`, `"4"`) must render those exact characters at the corresponding positions.

---

## Target 2: Canvas Half-Block Marker

The `Canvas` widget currently supports four marker types (`Dot`, `Block`, `Bar`, `Braille`). The `Braille` marker offers the highest resolution (2×4 dots per cell) but only supports a single foreground color per cell. There is no marker that combines reasonable resolution with per-pixel color control.

### Requirements

Add a `HalfBlock` variant to the `Marker` enum. Also add a `half_block` submodule to the symbols module with three character constants: `UPPER` (`'▀'`), `LOWER` (`'▄'`), and `FULL` (`'█'`).

Implement a `Grid` trait implementation for the `HalfBlock` marker. The half-block mode treats each terminal cell as two vertically stacked square pixels (upper half and lower half), doubling the canvas's vertical resolution to `(width, height * 2)`. Each pixel can independently carry a color.

When `Marker::HalfBlock` is selected, the canvas must use this new grid implementation. Each output cell must carry an appropriate character and foreground/background color pair based on the colors of its two pixel slots:

| Upper pixel | Lower pixel | Character | Foreground | Background |
|---|---|---|---|---|
| reset | reset | space | reset | reset |
| color A | reset | `▀` | A | reset |
| reset | color B | `▄` | B | reset |
| color A | color B (A ≠ B) | `▀` | A | B |
| color A | color A | `█` | A | A |

Unlike other markers that only produce foreground colors, the `HalfBlock` marker requires both foreground and background colors per cell. The `Canvas` must produce output with both foreground and background colors set when this marker is active.

---

## Target 3: Rect Empty Check

Layout code frequently checks whether a `Rect` has zero width or zero height before proceeding with rendering or splitting. Currently this requires `rect.width == 0 || rect.height == 0`, which is verbose and easy to get wrong (e.g., checking only one dimension).

### Requirements

1. **`src/layout/rect.rs`** (new file, extracted from `src/layout.rs`):

Add a public `const fn is_empty(self) -> bool` method on `Rect` that returns `true` when either `width` or `height` is zero.

The `Rect` type may be refactored into its own submodule file (`src/layout/rect.rs`) while remaining publicly re-exported from `layout` — the public API path `crate::layout::Rect` must not change.

---

## Target 4: Line Raw Constructor

`Span::raw` and `Text::raw` both provide a convenient way to create unstyled content from a string. `Line` currently lacks an equivalent, forcing users to go through `Line::from` or manual `Span` construction.

### Requirements

1. **`src/text/line.rs`** (modify existing):

Add a `pub fn raw<T>(content: T) -> Line<'a>` method where `T: Into<Cow<'a, str>>`.

- If the input contains newline characters (`'\n'`), split on newlines and create one `Span::raw` per segment (with the newlines removed).
- If there are no newlines, create a single `Span::raw`.
- The resulting `Line` must have `alignment` set to `None` (inheriting parent alignment).

---

## Target 5: Frame Buffer Access

During a `Terminal::draw` call, the `Frame` provides `render_widget` for normal rendering. However, some advanced patterns — custom compositing, post-processing effects, direct cell manipulation — require mutable access to the underlying `Buffer`. Currently there is no public API for this.

### Requirements

1. **`src/terminal.rs`** (modify existing):

Add a `pub fn buffer_mut(&mut self) -> &mut Buffer` method on `Frame` that returns a mutable reference to the frame's internal drawing buffer. This allows widget implementations and draw callbacks to read and write buffer cells directly.

---

## Completion Criteria

- All new `BorderType` variants render the correct quadrant characters when used with `Block`.
- `Block::border_set` with a fully custom `border::Set` renders the specified characters.
- `Canvas` with `Marker::HalfBlock` produces half-block characters with correct foreground/background colors.
- `Rect::is_empty()` returns `true` if and only if width or height is zero.
- `Line::raw` splits multi-line input into multiple spans and produces a single span for single-line input.
- `Frame::buffer_mut()` provides mutable access to the draw buffer within a `Terminal::draw` callback.
- Existing APIs remain backward compatible — no previously public type or method is removed or has its signature changed in a breaking way (beyond the documented `line_symbols` → `border_symbols` rename).
