# TUI Library Development Roadmap

## Overview

This release focuses on two complementary goals. First, several constructor and builder
methods are being redesigned so that everyday patterns — building a layout, creating a
table, populating a list — require less ceremony. Second, new positioning and rendering
options (rect offsets, chart legend placement, list direction, tab padding) give users
control that was previously missing or poorly named.

The constraint helpers and layout constructor form the ergonomic backbone: they eliminate
repetitive `Constraint::Length(n)` chains and make `Layout::new` a one-liner. The widget
improvements (chart legend, list direction, tabs padding, table API) are independent of
each other but share the same design principle — provide sensible defaults and fluent
setters that mirror the rest of the codebase.

The existing `Scrollbar` widget in `src/widgets/scrollbar.rs` and the `Block` builder in
`src/widgets/block.rs` follow the same fluent-setter pattern and can serve as references
for how new builder methods should look.

---

## Goals

We plan to improve ergonomics across the widget and layout APIs, making common patterns
shorter to write and giving users finer-grained control over positioning and rendering.
The core investment is in construction helpers (Targets 1 and 6), while Targets 2–5 each
address a specific usability gap:

- **Target 1: Constraint Helpers & Layout Construction** — creating constraint sets from
  plain numeric iterators is repetitive; a family of `from_*` helpers and a two-argument
  `Layout::new` will eliminate the boilerplate.
- **Target 2: Rect Offset** — manual layout adjustments currently require arithmetic on
  individual fields; a dedicated `Offset` type and `Rect::offset` method will make this
  safe and readable.
- **Target 3: Chart Legend Position** — the chart widget always places its legend in the
  top-right corner; users need the ability to choose among eight cardinal/ordinal positions.
- **Target 4: List Direction & Construction** — the list widget's `start_corner` API is
  confusing; a new `ListDirection` enum and `direction` method replace it, and the
  constructor is made more ergonomic.
- **Target 5: Tabs Padding** — tab labels are always surrounded by a hard-coded single
  space; custom padding on each side will let users control visual density.
- **Target 6: Table API Improvements** — the table constructor currently ignores column
  widths, and cell construction requires going through `From` conversions; explicit
  `Cell::new`, `Cell::content`, `Table::rows`, and a two-argument `Table::new` will make
  the API more discoverable and harder to misuse.

---

## Target 1: Constraint Helpers & Layout Construction

Building a set of constraints from numeric values currently requires mapping each value
individually (e.g., `[10, 20, 30].iter().map(|&n| Constraint::Length(n)).collect()`).
Similarly, creating a layout always goes through `Layout::default()` followed by chained
setters, even though direction and constraints are almost always supplied together.

### Requirements

1. **`src/layout.rs`** (modify existing):

Add five associated functions on `Constraint`:

- `Constraint::from_lengths(lengths)` — accepts `IntoIterator<Item = u16>`, returns
  `Vec<Constraint>` where each element is `Constraint::Length(n)`.
- `Constraint::from_percentages(percentages)` — accepts `IntoIterator<Item = u16>`,
  returns `Vec<Constraint>` with `Constraint::Percentage(n)`.
- `Constraint::from_ratios(ratios)` — accepts `IntoIterator<Item = (u32, u32)>`, returns
  `Vec<Constraint>` with `Constraint::Ratio(n, d)`.
- `Constraint::from_mins(mins)` — accepts `IntoIterator<Item = u16>`, returns
  `Vec<Constraint>` with `Constraint::Min(n)`.
- `Constraint::from_maxes(maxes)` — accepts `IntoIterator<Item = u16>`, returns
  `Vec<Constraint>` with `Constraint::Max(n)`.

Add a convenience constructor on `Layout`:

- `Layout::new(direction, constraints)` — accepts a `Direction` and any
  `IntoIterator` whose items are `AsRef<Constraint>`. Returns a `Layout`
  pre-configured with the given direction and constraints, using default margin
  and the default segment-size behavior (`LastTakesRemainder`).

Note: the existing codebase has a zero-argument `Layout::new()` that
`Default::default()` delegates to. You will need to replace it with this
two-argument version and update the `Default` implementation accordingly (e.g.,
inline the default field values directly). The existing `Layout::default()` must
continue to work, producing a layout with direction `Vertical`, empty
constraints, and zero margin.

### Typical usage

```rust
let widths = Constraint::from_lengths([10, 20, 30]);
let layout = Layout::new(Direction::Horizontal, [
    Constraint::Percentage(50),
    Constraint::Percentage(50),
]);
let chunks = layout.split(area);
```

---

## Target 2: Rect Offset

Moving a `Rect` by a signed delta currently requires manual `saturating_add` arithmetic on
`x` and `y`. A dedicated offset operation would be safer and more readable.

### Requirements

1. **`src/layout/rect/offset.rs`** (new file):

Define a struct `Offset` with two public `i32` fields: `x` and `y`. Positive values move
right/down, negative values move left/up. Derive `Debug`, `Default`, `Clone`, `Copy`.

2. **`src/layout/rect.rs`** (modify existing):

- Declare `mod offset;` and `pub use offset::*;`.
- Add method `Rect::offset(self, offset: Offset) -> Rect` that returns a new `Rect`
  moved by the given offset without changing its `width` or `height`. The `x` and `y`
  fields must be clamped to `[0, u16::MAX - width]` and `[0, u16::MAX - height]`
  respectively, using saturating arithmetic, so the rect never overflows or wraps.

### Typical usage

```rust
// Shift a rect 2 cells right, 1 cell up
let shifted = area.offset(Offset { x: 2, y: -1 });
```

---

## Target 3: Chart Legend Position

The chart widget currently hard-codes the legend in the top-right corner. Users who place
axis titles on the right or top often find the legend overlapping them, with no way to move
it.

### Requirements

1. **`src/widgets/chart.rs`** (modify existing):

Define a new enum `LegendPosition` with eight variants:

- `Top`, `TopRight` (default), `TopLeft`
- `Left`, `Right`
- `Bottom`, `BottomRight`, `BottomLeft`

Derive `Debug`, `Default`, `Clone`, `Copy`, `Eq`, `PartialEq`. The default variant is
`TopRight`.

Add a `legend_position` field to `Chart` of type `Option<LegendPosition>`, defaulting
to `Some(LegendPosition::TopRight)` (preserving the existing top-right legend behavior
for charts that do not call the setter). The existing `hidden_legend_constraints` field
continues to control whether the legend is visible at all; `legend_position` only
determines where the legend is placed when it is visible.

Add a method on `Chart`:

- `Chart::legend_position(mut self, position: Option<LegendPosition>) -> Self` — sets
  where the legend is rendered. Passing `None` hides the legend entirely. Passing
  `Some(pos)` places it at the specified position, adjusting for axis titles if they would
  overlap. Corner variants (`TopLeft`, `TopRight`, `BottomLeft`, `BottomRight`) anchor the
  legend to the corresponding corner of the chart's graph area. `Top` and `Bottom` center
  the legend horizontally; `Left` and `Right` center it vertically. When centering
  produces a fractional position (odd remaining space), use integer division (round
  toward zero), so the legend shifts left/up by one cell in the odd case.

  When a y-axis title is present and would overlap with a `Top`-row legend position
  (`TopLeft`, `Top`, or `TopRight`), the legend shifts down so that its top edge starts
  on the first row below the title. Similarly, when an x-axis title would overlap with a
  `Bottom`-row position, the legend shifts up.

Export `LegendPosition` from `crate::widgets`.

### Typical usage

```rust
let chart = Chart::new(datasets)
    .legend_position(Some(LegendPosition::BottomLeft));
// Pass None to hide the legend entirely
let chart_no_legend = Chart::new(datasets)
    .legend_position(None);
```

---

## Target 4: List Direction & Construction

The list widget's `start_corner` method is misleading — it controls vertical ordering, not
a literal corner. Additionally, creating a list from simple string slices requires explicit
`ListItem` wrapping.

### Requirements

1. **`src/widgets/list.rs`** (modify existing):

Define a new enum `ListDirection` with two variants:

- `TopToBottom` (default)
- `BottomToTop`

Derive `Debug`, `Default`, `Display`, `EnumString`, `Clone`, `Copy`, `Eq`, `PartialEq`,
`Hash`.

Add to `List`:

- `List::direction(mut self, direction: ListDirection) -> Self` — sets the rendering
  direction. `TopToBottom` renders the first item at the top; `BottomToTop` renders the
  first item at the bottom. If there are fewer items than available height, items stick to
  the starting edge (top or bottom).
- Deprecate `List::start_corner` (keep it working by mapping `Corner::BottomLeft` to
  `BottomToTop`, everything else to `TopToBottom`).
- Change `List::new` to accept `IntoIterator` whose items implement `Into<ListItem>`,
  so that `List::new(["Item 1", "Item 2"])` works directly. This requires adding a
  `From<&str>` conversion for `ListItem` (delegating to `ListItem::new`).
- Add `List::items(mut self, items: T) -> Self` — a fluent setter equivalent for setting
  items after construction.

Add to `ListState`:

- `ListState::selected_mut(&mut self) -> &mut Option<usize>` — returns a mutable
  reference to the selected index, allowing direct mutation.

Export `ListDirection` from `crate::widgets`.

### Typical usage

```rust
// Create a list directly from string slices
let list = List::new(["Item 1", "Item 2", "Item 3"])
    .direction(ListDirection::BottomToTop);
```

---

## Target 5: Tabs Padding

Tab labels are currently separated by a hard-coded single space on each side. Applications
with narrow terminals or dense layouts need the ability to remove or customize this padding.

### Requirements

1. **`src/widgets/tabs.rs`** (modify existing):

Add two new fields to `Tabs`: `padding_left: Line` and `padding_right: Line`, both
defaulting to `Line::from(" ")` (single space).

Add methods:

- `Tabs::padding(mut self, left: impl Into<Line>, right: impl Into<Line>) -> Self` —
  sets both left and right padding at once.
- `Tabs::padding_left(mut self, padding: impl Into<Line>) -> Self` — sets left padding.
- `Tabs::padding_right(mut self, padding: impl Into<Line>) -> Self` — sets right padding.

Update the `Tabs` default `highlight_style` from `Style::default()` to
`Style::new().add_modifier(Modifier::REVERSED)` so that the selected tab is visually
distinct out of the box. The highlight style should be applied only to the tab title text
itself, not to the padding characters on either side.

Update the rendering logic to emit `padding_left` before each tab title and
`padding_right` after it (instead of the previous hard-coded single space).

### Typical usage

```rust
// Remove default padding for a compact layout
let tabs = Tabs::new(["Home", "Settings"]).padding("", "");
// Or use custom padding
let tabs = Tabs::new(["Home", "Settings"]).padding("  ", "  ");
```

---

## Target 6: Table API Improvements

Creating a `Table` currently requires a separate `.widths()` call, and `Cell` has no
explicit constructor — users must rely on `From` conversions. Several builder methods are
missing, making the API less discoverable than other widgets.

### Requirements

1. **`src/widgets/table.rs`** (modify existing):

Change the `Table::new` constructor to accept two parameters:

- `Table::new(rows, widths)` — `rows` is `IntoIterator<Item = Row>`, `widths` is
  `IntoIterator` whose items are `AsRef<Constraint>`. The default `segment_size` for
  tables created via `new` is `SegmentSize::None` (leaving extra space unused). The
  default `column_spacing` is 1.

Also update the existing `Table::widths` builder to accept `impl IntoIterator` whose
items are `AsRef<Constraint>` (same convention as the `widths` parameter of `Table::new`),
so that callers can pass arrays, vecs, or iterators without an explicit borrow.

Add builder method:

- `Table::rows(mut self, rows: impl IntoIterator<Item = Row>) -> Self` — replaces the
  current rows.

Add to `Cell`:

- `Cell::new(content: impl Into<Text>) -> Self` — explicit constructor.
- `Cell::content(mut self, content: impl Into<Text>) -> Self` — fluent setter for the
  cell's content.

### Typical usage

```rust
let table = Table::new(
    vec![Row::new(vec![Cell::new("Alice"), Cell::new("30")])],
    [Constraint::Length(10), Constraint::Length(5)],
);
```

---

## Completion Criteria

- All new types importable from their documented paths
- All new methods callable with the documented signatures
- Existing APIs remain backward compatible (deprecated methods still compile)
- Constraint helpers produce the correct `Vec<Constraint>` for any input iterator
- `Rect::offset` clamps to valid `u16` ranges without overflow
- `LegendPosition` controls actual legend placement in rendered output
- `ListDirection::BottomToTop` renders items from bottom edge upward
- Tab padding is reflected in the rendered buffer
- `Table::new(rows, widths)` sets both rows and column widths in a single call
