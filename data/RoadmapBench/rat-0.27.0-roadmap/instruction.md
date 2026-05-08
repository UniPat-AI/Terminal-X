# TUI Library Development Roadmap

## Overview

This TUI library provides a rich set of widgets and layout primitives for building
terminal user interfaces in Rust. We are preparing the next release, which focuses on
two complementary directions: enhancing widget APIs for common interaction patterns and
reducing everyday boilerplate across the crate.

The existing `Gauge` widget in `src/widgets/gauge.rs` demonstrates the builder pattern
used for widget configuration, and the existing `ListState` type in `src/widgets/list.rs`
already exposes `select()` and `selected()` for selection management.

---

## Goals

Our plan for this release is to deliver richer styling controls and ergonomic helpers
that let application developers express common patterns in fewer lines of code. The
headline improvements are independent styling for the filled and unfilled portions of
`LineGauge` (**Target 1**) and built-in navigation methods for `List` (**Target 2**).
Building on that theme, we introduce a family of smaller but broadly useful additions:

- **Target 3: Display Conversion Traits** — fluent `.to_span()` / `.to_line()` /
  `.to_text()` conversions from any `Display` type.
- **Target 4: New Border Sets** — solid-filled and invisible border symbol constants.
- **Target 5: Cell Constants and Methods** — a `const fn` constructor and an `EMPTY`
  constant for `Cell`.
- **Target 6: Position and Size Display** — `fmt::Display` implementations for the
  `Position` and `Size` layout types.

---

## Target 1: LineGauge Background Styles

The `LineGauge` widget currently exposes a single `gauge_style` method that conflates the
filled and unfilled portions of the gauge line. Users who want different foreground or
background colors for the filled vs. unfilled segments cannot express this today.

### Requirements

1. **`src/widgets/gauge.rs`** (modify existing `LineGauge`):

Add two new builder methods that give independent styling control over the two portions
of the gauge line:

- `filled_style<S: Into<Style>>(self, style: S) -> Self` — sets the style applied to the
  filled portion of the gauge line.
- `unfilled_style<S: Into<Style>>(self, style: S) -> Self` — sets the style applied to the
  unfilled portion of the gauge line.

Deprecate the existing `gauge_style` method (with a note pointing to `filled_style`).
When the deprecated `gauge_style` is called, its foreground color should become the
`filled_style` foreground and its background color should become the `unfilled_style`
foreground, preserving backward compatibility.

The `LineGauge` should derive `Default` and `PartialEq` (it already derives `Debug` and
`Clone`).

When the `LineGauge` is rendered, the filled portion of the line must use the style set
by `filled_style` and the unfilled portion must use the style set by `unfilled_style`.

### Example usage

```rust
let gauge = LineGauge::default()
    .filled_style(Style::default().fg(Color::Green))
    .unfilled_style(Style::default().fg(Color::White))
    .ratio(0.43);
```

---

## Target 2: List Navigation Methods

Applications that display a `List` widget must manually compute the next or previous
selected index, handle bounds clamping, and deal with the empty-list edge case. This is
error-prone and repetitive.

### Requirements

1. **`src/widgets/list.rs`** (modify existing `ListState`):

Add four new methods to `ListState`:

- `select_next(&mut self)` — if nothing is selected, selects index `0`; otherwise increments
  the selected index by one (saturating at `usize::MAX`). The actual clamping to list
  length happens at render time.
- `select_previous(&mut self)` — if nothing is selected, selects `usize::MAX` (which will
  be clamped to the last item at render time); otherwise decrements the selected index by
  one (saturating at `0`).
- `select_first(&mut self)` — selects index `0`.
- `select_last(&mut self)` — selects `usize::MAX` (clamped to the last item at render time).

2. **Render-time clamping**: when the `List` widget is rendered with a `ListState`, if the
selected index is greater than or equal to the number of items, it must be clamped to
`items.len() - 1`. If the list is empty, the selected index must be set to `None`.
The clamping must mutate `state.selected` in place — after rendering, `state.selected()`
must return the clamped value (or `None` for empty lists), not the original unclamped value.

### Example usage

```rust
let mut state = ListState::default();
state.select_first();          // selects index 0
state.select_next();           // moves to index 1
state.select_previous();       // back to index 0
state.select_last();           // jumps to the last item (clamped at render time)
```

---

## Target 3: Display Conversion Traits

Creating `Span`, `Line`, or `Text` values from numeric types, booleans, or other
`Display`-implementing types currently requires an explicit `.to_string()` followed by
a `From` conversion. A set of conversion traits would make this a single method call.

### Requirements

1. **`src/text/span.rs`** (new trait):

Define a `ToSpan` trait with a single method `fn to_span(&self) -> Span<'_>`. Provide a
blanket implementation for all `T: fmt::Display` that creates a `Span::raw` from the
display string.

2. **`src/text/line.rs`** (new trait):

Define a `ToLine` trait with a single method `fn to_line(&self) -> Line<'_>`. Provide a
blanket implementation for all `T: fmt::Display` that creates a `Line::from` the display
string.

3. **`src/text/text.rs`** (new trait):

Define a `ToText` trait with a single method `fn to_text(&self) -> Text<'_>`. Provide a
blanket implementation for all `T: fmt::Display` that creates a `Text::raw` from the
display string.

4. **`src/text.rs`** (modify re-exports):

Re-export `ToSpan` from `span`, `ToLine` from `line`, and `ToText` from `text` so they
are accessible as `crate::text::{ToSpan, ToLine, ToText}`.

### Example usage

```rust
use ratatui::text::{ToSpan, ToLine, ToText};

let span = (6.66).to_span();       // Span::raw("6.66")
let line = 42.to_line();           // Line containing "42"
let text = "line1\nline2".to_text(); // Text with two lines
```

---

## Target 4: New Border Sets

The existing border symbol sets (`PLAIN`, `ROUNDED`, `DOUBLE`, `THICK`, `QUADRANT_OUTSIDE`,
`QUADRANT_INSIDE`) cover common cases but miss two useful extremes: a solid-filled border
and an invisible border that still reserves space for styling.

### Requirements

1. **`src/symbols/border.rs`** (or the `border` submodule of `src/symbols.rs`):

Add two new constants of type `border::Set`:

- `FULL` — every border position uses the full-block character `"█"` (from `block::FULL`).
  This creates a solid border around the widget area.
- `EMPTY` — every border position uses a single space `" "`. This reserves the border
  space and allows border style to be applied (e.g. background color on the title row)
  without drawing visible border characters.

Both constants should be `pub const` and follow the same structure as `PLAIN` and the
other existing border sets.

### Example usage

```rust
use ratatui::{symbols::border, widgets::Block};

let solid = Block::bordered().title("Title").border_set(border::FULL);
let invisible = Block::bordered().title("Title").border_set(border::EMPTY);
```

---

## Target 5: Cell Constants and Methods

Constructing a `Cell` currently requires either `Cell::default()` followed by mutation,
or manual struct initialization. A constant for the empty cell and a `const fn`
constructor would simplify common patterns, especially in tests.

### Requirements

1. **`src/buffer/cell.rs`** (modify existing `Cell`):

Add a `pub const fn new(symbol: &str) -> Self` constructor that creates a cell with the
given symbol and default styling (equivalent to what `Cell::default()` produces, but with
a custom symbol).

Add a `pub const EMPTY: Self = Self::new(" ")` associated constant that represents a cell
containing a single space with default styling.

### Example usage

```rust
let cell = Cell::new("a");   // cell with symbol "a" and default styling
let empty = Cell::EMPTY;     // equivalent to Cell::new(" ")
```

---

## Target 6: Position and Size Display

The `Position` and `Size` types in the layout module are used throughout applications
for coordinates and dimensions, but they lack `Display` implementations. This forces
users to write manual formatting code when logging or displaying these values.

### Requirements

1. **`src/layout/position.rs`** (modify existing `Position`):

Implement `fmt::Display` for `Position`. The format should be `(x, y)` — for example,
`Position { x: 3, y: 7 }` should display as `(3, 7)`.

2. **`src/layout/size.rs`** (modify existing `Size`):

Implement `fmt::Display` for `Size`. The format should be `{width}x{height}` — for
example, `Size { width: 10, height: 20 }` should display as `10x20`.

### Example usage

```rust
let pos = Position::new(3, 7);
println!("{pos}");   // prints "(3, 7)"

let size = Size::new(10, 20);
println!("{size}");  // prints "10x20"
```

---

## Completion Criteria

- All new methods and traits are importable from their documented module paths
- `LineGauge::filled_style` and `unfilled_style` control filled / unfilled portions independently
- `ListState::select_first/last/next/previous` navigate correctly, including edge cases (empty list, single item, bounds saturation)
- `ToSpan`, `ToLine`, `ToText` convert any `Display` type to the corresponding text primitive
- `border::FULL` and `border::EMPTY` produce the expected visual output
- `Cell::EMPTY` is equivalent to a default cell; `Cell::new("x")` sets the symbol
- `Position` and `Size` display in the documented format
- Existing APIs remain backward compatible
