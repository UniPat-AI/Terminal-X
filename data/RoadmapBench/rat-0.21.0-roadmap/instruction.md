# Terminal UI Library Development Roadmap

## Background

This is a Rust-based terminal UI library that provides a rich set of widgets for building text-based user interfaces. The library already supports line, rectangle, and map shapes on its canvas, a variety of styled text types, and stateful list/table widgets.

We are preparing the next release, whose central theme is expanding the widget ecosystem and improving ergonomics for common styling and layout patterns. The centerpiece is a batch of **new visual primitives** — a circle shape for canvas drawing and a masked text type for secure data — that fill gaps frequently requested by application authors. Alongside these new primitives, several **ergonomic improvements** will land across existing widgets: Block gains padding support and bottom-title placement, Color gains string parsing, Sparkline gains bidirectional rendering, and List/Table states gain builder methods and offset accessors.

The existing `Canvas` widget in `src/widgets/canvas/` and the `Sparkline` widget in `src/widgets/sparkline.rs` follow patterns that can serve as references for the new shape and rendering direction respectively. The `Block` widget in `src/widgets/block.rs` already has `inner()` for computing usable area; padding extends this existing mechanism.

---

## Goals

Our goal is to deliver a cohesive set of widget enhancements in a single release. The **core additions** — Circle and Masked text (Targets 1–2) — introduce entirely new visual primitives. The **layout and styling improvements** (Targets 3–4) address the most common pain points in Block usage and color configuration. The **rendering and state enhancements** (Targets 5–6) round out the release with bidirectional sparklines, stateful widget builders, per-line text alignment, and test-backend debugging support.

- **Target 1: Circle Shape** — canvas-based applications need a circle primitive for drawing accuracy radii and other round shapes.
- **Target 2: Masked Text** — applications displaying sensitive data (passwords, tokens) need a way to mask characters while preserving string length.
- **Target 3: Block Padding and Bottom Title** — complex layouts need inner padding without extra `Layout` nesting, and titles should be placeable on the bottom border.
- **Target 4: Color Parsing and Style Methods** — users configuring colors from external sources (config files, CLI args) need string-to-color conversion, and style composition on individual spans needs to be more ergonomic.
- **Target 5: Sparkline Render Direction** — sparkline charts should support right-to-left rendering for use cases where the most recent data point appears on the left.
- **Target 6: List, Table, Text, and Backend Enhancements** — stateful widgets need builder-style construction and richer accessor APIs, text lines need per-line alignment control, and the test backend needs a `Display` implementation for debugging.

---

## Target 1: Circle Shape

Canvas applications that render maps or radar displays need to draw circles, but the only built-in shapes today are lines, rectangles, and map outlines. Without a circle primitive, users must compute point-by-point approximations manually.

### Requirements

1. **`src/widgets/canvas/circle.rs`** (new file):

A `Circle` struct that implements the `Shape` trait. The struct has four public fields: `x: f64` (center x), `y: f64` (center y), `radius: f64`, and `color: Color`. The `draw` method should render the circle outline on the canvas using the configured color by sampling 360 points along the circumference — for each degree `i` from 0 to 359, compute `(self.x + self.radius * cos(i° in radians), self.y + self.radius * sin(i° in radians))` and paint the corresponding point. The rendered output must produce a visually correct circle when drawn with Braille markers.

2. **`src/widgets/canvas/mod.rs`**: Export `Circle` from `crate::widgets::canvas`.

---

## Target 2: Masked Text

Applications that display passwords, API keys, or other sensitive strings need to show placeholder characters (e.g., `*`) instead of the actual content, while preserving the string's display width.

### Requirements

1. **`src/text/masked.rs`** (new file):

A `Masked<'a>` struct wrapping a `Cow<'a, str>` and a `mask_char: char`. Provide:

- `Masked::new(s: impl Into<Cow<'a, str>>, mask_char: char) -> Self`
- `mask_char(&self) -> char` — returns the mask character
- `value(&self) -> Cow<'a, str>` — returns the masked string (every character replaced by `mask_char`)
- `Debug` implementation that shows the **original** (unmasked) value as a plain string (no struct wrapper or quotes — `format!("{:?}", masked)` should return the same as `format!("{}", original_str)`)
- `Display` implementation that shows the **masked** value
- `From<&'a Masked<'a>>` and `From<Masked<'a>>` conversions to both `Cow<'a, str>` (yielding the masked value) and `Text<'a>` (yielding `Text::raw` of the masked value)

2. **`src/text.rs`** (or module root): Export `Masked` from `crate::text`.

---

## Target 3: Block Padding and Bottom Title

Building nested layouts just to add spacing between a block's border and its content is tedious and error-prone. Additionally, placing a title on the bottom border is currently impossible, even though many UI designs call for it.

### Requirements

1. **`src/widgets/block.rs`**:

A `Padding` struct with four public `u16` fields: `left`, `right`, `top`, `bottom`. The struct should derive `Debug`, `Clone`, `PartialEq`, `Eq`, `Hash`. Provide constructors:

- `Padding::new(left, right, top, bottom)` — explicit values
- `Padding::zero()` — all zeros
- `Padding::horizontal(value)` — left and right set to `value`, top/bottom zero
- `Padding::vertical(value)` — top and bottom set to `value`, left/right zero
- `Padding::uniform(value)` — all four set to `value`

Add a `padding` field to `Block` (defaulting to `Padding::zero()`) with a builder method `padding(self, padding: Padding) -> Block`. The `inner()` method must subtract padding from the available area after accounting for borders.

Add a `title_on_bottom` field (defaulting to `false`) with a builder method `title_on_bottom(self) -> Block`. When true, the title renders on the bottom border row instead of the top.

2. **`src/widgets/mod.rs`**: Export `Padding` from `crate::widgets`.

---

## Target 4: Color Parsing and Style Methods

Users who load color values from configuration files or command-line arguments currently have to write their own string-to-Color mapping. Adding `FromStr` to `Color` eliminates this boilerplate. Additionally, applying style overrides to individual `Span` values requires reconstructing the span; adding `patch_style` and `reset_style` directly on `Span` makes composition more ergonomic.

### Requirements

1. **`src/style.rs`**:

Implement `std::str::FromStr` for `Color`. The parser should handle:

- Named colors: `"black"`, `"red"`, `"green"`, `"yellow"`, `"blue"`, `"magenta"`, `"cyan"`, `"gray"`, `"darkgray"`, `"lightred"`, `"lightgreen"`, `"lightyellow"`, `"lightblue"`, `"lightmagenta"`, `"lightcyan"`, `"white"` (case-insensitive match; leading/trailing whitespace is **not** stripped)
- Indexed colors: a bare integer string like `"10"` parses to `Color::Indexed(10)`
- RGB hex: a `#` followed by exactly 6 hex digits like `"#FF0000"` parses to `Color::Rgb(255, 0, 0)`
- Anything else returns an error

Define a `ParseColorError` type for the error case.

2. **`src/text.rs`** (Span methods):

Add to `Span`:

- `patch_style(&mut self, style: Style)` — patches the span's style with the given style (using `Style::patch`)
- `reset_style(&mut self)` — resets the span's style to `Style::reset()`

---

## Target 5: Sparkline Render Direction

Sparkline charts currently render data only from left to right. For some use cases — such as showing a time series where the most recent value should appear on the right edge — right-to-left rendering is needed.

### Requirements

1. **`src/widgets/sparkline.rs`**:

A `RenderDirection` enum with two variants: `LeftToRight` and `RightToLeft`. It should derive `Debug`, `Clone`, `Copy`.

Add a `direction` field to `Sparkline` (defaulting to `LeftToRight`) with a builder method `direction(self, direction: RenderDirection) -> Sparkline`. When direction is `RightToLeft`, bars are drawn starting from the right edge of the sparkline area, with the first data element at the rightmost position.

2. **`src/widgets/mod.rs`**: Export `RenderDirection` from `crate::widgets`.

---

## Target 6: List, Table, Text, and Backend Enhancements

Stateful list and table widgets require manual field mutation to set initial state, and lack accessor methods for the scroll offset. Additionally, text lines cannot carry individual alignment, forcing all lines in a paragraph to share one alignment. Finally, the test backend has no `Display` implementation, making it hard to debug buffer contents during development.

### Requirements

1. **`src/widgets/list.rs`**:

Add to `List`:
- `len(&self) -> usize` — returns the number of items
- `is_empty(&self) -> bool` — returns true if no items

Add to `ListState`:
- `offset(&self) -> usize` — returns the current scroll offset
- `offset_mut(&mut self) -> &mut usize` — mutable reference to the offset
- `with_selected(self, selected: Option<usize>) -> Self` — builder for selected index
- `with_offset(self, offset: usize) -> Self` — builder for scroll offset

2. **`src/widgets/table.rs`**:

Add to `TableState`:
- `offset_mut(&mut self) -> &mut usize` — mutable reference to the offset
- `with_selected(self, selected: Option<usize>) -> Self` — builder for selected index
- `with_offset(self, offset: usize) -> Self` — builder for scroll offset

3. **`src/text/line.rs`** (new file):

The existing `Spans` type represents a single styled line, but it lacks per-line alignment and has an unconventional name. Introduce a `Line<'a>` struct with two public fields: `spans: Vec<Span<'a>>` and `alignment: Option<Alignment>` (defaulting to `None`). The struct should derive `Debug`, `Clone`, `PartialEq`, `Default`, `Eq`. Provide:

- `From<&str>`, `From<String>`, `From<Vec<Span>>`, `From<Span>` conversions (each wrapping the input into the `spans` field with default alignment)
- `width(&self) -> usize` — returns the sum of widths of all spans
- `patch_style(&mut self, style: Style)` — patches the style of each span
- `reset_style(&mut self)` — resets the style of each span to `Style::reset()`
- `alignment(self, alignment: Alignment) -> Self` — sets the line's alignment

4. **`src/text.rs`**: Refactor the module by splitting `Span` into the existing file, `Line` into `src/text/line.rs`, `Masked` into `src/text/masked.rs`, and the deprecated `Spans` into `src/text/spans.rs`. Change `Text::lines` from `Vec<Spans<'a>>` to `Vec<Line<'a>>`. Update all `From` conversions on `Text` accordingly (e.g., `From<&str>`, `From<String>`, `From<Span>`, `From<Vec<Line>>`, etc.). Add `From<Spans<'a>> for Line<'a>` for backward compatibility.

When a `Paragraph` renders its lines, each line's individual alignment (if set) should take precedence over the paragraph-level alignment.

5. **`src/backend/test.rs`**:

Implement `std::fmt::Display` for `TestBackend`. The output should render the buffer contents as quoted lines, matching the existing `buffer_view` helper format.

---

## Completion Criteria

- All new types importable from their documented module paths
- Circle renders correctly on Canvas with Braille markers
- Masked text displays mask characters and preserves original in Debug
- Block padding subtracts from inner area; bottom title renders on the last row
- Color parses named, indexed, and RGB hex strings; invalid input returns Err
- Sparkline right-to-left renders data mirrored from the right edge
- List/Table state builders produce correct initial state; Line alignment is respected
- TestBackend Display produces non-empty buffer representation
- Existing APIs remain backward compatible
