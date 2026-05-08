# TUI Library Development Roadmap

## Overview

We are preparing the next release of the library. The central theme of this release is
strengthening the widget toolkit and making everyday data-access and text-composition
patterns more ergonomic and safer.

---

## Goals

This release focuses on two complementary goals: expanding the expressive power of
the widget system (a new chart variant, richer text composition) and improving the
developer experience for core data structures (safe buffer access, state navigation
helpers, fallible rendering).

The primary features are:

- **Target 1: Bar Graph Type** — the chart widget can only plot scatter points and connected lines; we plan to add a bar variant so users can visualize categorical data without switching widgets.
- **Target 2: Buffer Safe Access API** — accessing cells in a buffer currently requires `get(x, y)` which panics on out-of-bounds; we aim to introduce safe alternatives that return `Option` and support idiomatic index-operator syntax.
- **Target 3: Table & List State Navigation** — the `TableState` type lacks the navigation convenience methods that `ListState` already offers, and neither type supports scrolling by a configurable amount. Our goal is to bring parity and add bulk-scroll support.

Alongside the core features, we are introducing several ergonomic improvements:

- **Target 4: Text Composition Operators** — constructing multi-span lines and multi-line text blocks requires verbose `vec![]` construction; we plan to add `+`, `+=`, and `extend` operators to reduce boilerplate.
- **Target 5: Terminal Fallible Draw & Layout Constants** — the terminal `draw` method does not support fallible render callbacks that return `Result`; we are adding a `try_draw` variant and common zero-value constants for layout primitives.

---

## Target 1: Bar Graph Type

Users who want to visualize categorical data as vertical bars must currently resort to
the separate `BarChart` widget, which does not share the `Chart` widget's axis system,
dataset layering, or marker customization. Adding a bar variant directly to `GraphType`
lets any existing `Chart` + `Dataset` setup display bars without switching widgets.

### Requirements

1. **`src/widgets/chart.rs`** (modify existing):

Add a `Bar` variant to the `GraphType` enum. The variant must support `Display`
(yielding `"Bar"`), `FromStr` parsing, and the standard trait set (`Clone`, `Copy`,
`PartialEq`, `Hash`, `Debug`).

When a dataset uses `GraphType::Bar`, the chart renders a vertical bar from the
x-axis baseline up to each data point's y-value. The bar inherits the dataset's
foreground style color. Scatter points are always rendered for every data point,
regardless of graph type.

---

## Target 2: Buffer Safe Access API

The current `Buffer::get(x, y)` and `Buffer::get_mut(x, y)` methods panic when
coordinates fall outside the buffer area. Application code that computes positions
dynamically — particularly during resize — can trigger these panics. A safe API
that returns `Option` and accepts `Position` values instead of raw coordinates would
prevent crashes and align with the library's ongoing migration to the `Position` type.

### Requirements

1. **`src/buffer/buffer.rs`** (modify existing):

Add `pub fn cell<P: Into<Position>>(&self, position: P) -> Option<&Cell>` that
returns `None` when the position is outside the buffer's area. Add the mutable
counterpart `pub fn cell_mut<P: Into<Position>>(&mut self, position: P) -> Option<&mut Cell>`.

Implement `Index<P>` and `IndexMut<P>` for `Buffer` where `P: Into<Position>`. These
operators return `&Cell` / `&mut Cell` and panic with a descriptive message when the
position is out of bounds. This allows `buf[(0, 0)]` and `buf[Position::new(0, 0)]`
syntax.

Mark the existing `get(x, y)` and `get_mut(x, y)` methods as `#[deprecated]` with
guidance to use the new methods.

---

## Target 3: Table & List State Navigation

`ListState` already offers `select_first`, `select_next`, `select_previous`, and
`select_last` for keyboard-driven navigation. `TableState` lacks these, forcing table
users to reimplement the same selection logic. Additionally, neither state type
supports scrolling by an arbitrary amount in a single call.

### Requirements

1. **`src/widgets/table/table_state.rs`** (modify existing):

Add the following public methods to `TableState`:

- `pub fn select_first(&mut self)` — sets the selection to `Some(0)`.
- `pub fn select_next(&mut self)` — advances from the current index via
  `saturating_add(1)`, or starts at `0` if nothing is selected.
- `pub fn select_previous(&mut self)` — decrements from the current index via
  `saturating_sub(1)`, or selects `usize::MAX` if nothing is selected (the render
  logic will clamp to the last visible row).
- `pub fn select_last(&mut self)` — sets the selection to `Some(usize::MAX)` (clamped
  at render time).
- `pub fn scroll_down_by(&mut self, amount: u16)` — advances the selection by
  `amount` positions using `saturating_add`.
- `pub fn scroll_up_by(&mut self, amount: u16)` — moves the selection back by
  `amount` positions using `saturating_sub`.

The scroll methods treat `None` as `0` (i.e., if nothing is selected, scrolling down
by `n` selects index `n`; scrolling up from nothing selects `0`).

2. **`src/widgets/list/state.rs`** (new file, part of list module refactor) or
3. **`src/widgets/list.rs`** (modify existing):

Add `pub fn scroll_down_by(&mut self, amount: u16)` and
`pub fn scroll_up_by(&mut self, amount: u16)` to `ListState` with identical semantics
to the `TableState` versions above.

---

## Target 4: Text Composition Operators

Building a multi-span `Line` or multi-line `Text` today requires explicit `vec![]`
construction: `Line::from(vec![span1, span2])`. For interactive UIs that compose
styled fragments dynamically, a fluent `+` / `+=` syntax is more natural and reduces
visual noise.

### Requirements

1. **`src/text/span.rs`** (modify existing):

Implement `Add<Self>` for `Span<'a>` returning `Line<'a>`. Concatenating two spans
produces a `Line` containing both spans in order.

2. **`src/text/line.rs`** (modify existing):

- `Add<Span<'a>>` for `Line<'a>` — appends the span to the line's span list; the
  line's style and alignment are preserved.
- `Add<Self>` for `Line<'a>` — joining two lines produces a `Text` containing both
  lines; the resulting `Text` has the default style and no alignment override.
- `AddAssign<Span<'a>>` for `Line<'a>` — in-place append.
- `Extend<Span<'a>>` for `Line<'a>` — extend a line's span list from an iterator of
  spans.

3. **`src/text/text.rs`** (modify existing):

- `Add<Line<'a>>` for `Text<'a>` — appends the line; the text's style is preserved.
- `AddAssign<Line<'a>>` for `Text<'a>` — in-place append.

---

## Target 5: Terminal Fallible Draw & Layout Constants

The `Terminal::draw` method accepts a closure that returns `()`, which means any error
inside the render callback must be handled before returning. For applications whose
rendering depends on fallible I/O or parsing, this forces awkward patterns. A
`try_draw` variant that accepts `FnOnce(&mut Frame) -> Result<(), E>` where
`E: Into<io::Error>` would let callers use the `?` operator naturally.

Separately, `Size::new(0, 0)` and `Position::new(0, 0)` are common enough to
warrant dedicated constants.

### Requirements

1. **`src/terminal/terminal.rs`** (modify existing):

Add `pub fn try_draw<F, E>(&mut self, render_callback: F) -> io::Result<CompletedFrame>`
where `F: FnOnce(&mut Frame) -> Result<(), E>` and `E: Into<io::Error>`. The method
behaves identically to `draw` except that it allows the callback to return a
`Result<(), E>`. If the callback returns `Err`, the error is converted to `io::Error`
and propagated. On success, a `CompletedFrame` is returned just as `draw` does.

2. **`src/terminal/frame.rs`** (modify existing):

Add `pub const fn area(&self) -> Rect` returning the viewport area. Mark the existing
`size()` method as `#[deprecated]` with guidance to use `area()`.

3. **`src/layout/size.rs`** (modify existing):

Add `pub const ZERO: Self = Self::new(0, 0)` to `Size`.

4. **`src/layout/position.rs`** (modify existing):

Add `pub const ORIGIN: Self = Self { x: 0, y: 0 }` to `Position`.

---

## Completion Criteria

- All new types and methods importable from their documented module paths
- `GraphType::Bar` renders vertical bars from x-axis baseline to data point
- `Buffer::cell` / `Buffer::cell_mut` return `Option` for safe access; index operators
  panic with descriptive messages on out-of-bounds
- `TableState` and `ListState` navigation and scroll methods use saturating arithmetic
  and treat `None` selection as index `0`
- Text `Add` / `AddAssign` / `Extend` implementations preserve the left operand's style
- `Terminal::try_draw` propagates callback errors as `io::Error`
- Existing APIs remain backward compatible (deprecated methods still functional)
