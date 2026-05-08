# UI Toolkit Development Roadmap

## Overview

This library is a cross-platform GUI toolkit for building native desktop applications, providing a widget library, platform integration, rendering backends, and an event handling system.

---

## Goals

We are preparing the next release of the toolkit. The central theme of this release is expanding the transform system to support scaling and rotation on all visual elements, and improving layout capabilities with new alignment modes and better property access.

The following capabilities are planned for this release:

- **Target 1: Universal Transform Properties** — currently only images and text can be rotated; we plan to extend transforms (rotation and scaling) to all elements.
- **Target 2: GridLayout Property Access** — grid cell properties (`row`, `col`, `rowspan`, `colspan`) cannot be read from bindings today; we want to make them accessible.
- **Target 3: Math.sign() Function** — the math library lacks a sign function; we want to add `Math.sign()` and the `.sign()` method on numeric values.
- **Target 4: LayoutAlignment.space-evenly** — the current alignment modes lack a `space-evenly` option that distributes remaining space equally before, between, and after all elements.
- **Target 5: Empty Layout Size Constraints** — empty layouts with padding currently report incorrect minimum and preferred sizes; we need to fix this so they account for padding even when they have no children.

---

## Background

The toolkit's element system supports a domain-specific language (DSL) where UI components are declared with properties, layouts, and event handlers. An interpreter and compiler process the DSL source, resolve properties, lower layouts, and generate a runtime representation.

The first major effort in this release is **universal transforms**: until now, only `Image` and `Text` elements supported `rotation-angle`. We plan to introduce a general-purpose `Transform` item that provides `transform-rotation`, `transform-scale-x`, `transform-scale-y`, and `transform-origin` properties on **every** element. The old `rotation-angle` property on Image/Text becomes a deprecated alias for `transform-rotation`. The restriction that prevented rotation on non-Image/Text elements and the restriction preventing rotated elements from having children are both lifted.

The second effort addresses several layout improvements: a new `space-evenly` alignment mode for box layouts, the ability to read grid cell placement properties from bindings, and a fix for empty layout size constraints.

Finally, a small but useful addition to the expression language: a `Math.sign()` function and its method form `.sign()`.

The existing layout solver in `internal/core/layout.rs` (`solve_box_layout`, `box_layout_info`, `box_layout_info_ortho`) can serve as a reference for how alignment modes are implemented. The `LayoutAlignment` enum is defined in `internal/common/enums.rs`. The existing `Rotate` item in `internal/core/items.rs` and its registration in `internal/compiler/builtins.slint` show how transform items are structured.

---

## Target 1: Universal Transform Properties

Currently, rotation is restricted to `Image` and `Text` elements via a compiler pass that rejects rotation properties on any other element type. This prevents developers from rotating or scaling general containers, rectangles, and other visual items. We plan to lift this restriction and introduce a complete transform system.

### Requirements

1. **`internal/common/enums.rs`** and **`internal/compiler/builtins.slint`**: Rename the `Rotate` item to `Transform` and replace its properties:
- `rotation-angle` (angle) → `transform-rotation` (angle) — rotation in degrees
- `rotation-origin-x` (length), `rotation-origin-y` (length) → `transform-origin` (Point) — a single Point value `{ x, y }` for the transform center
- Add new properties: `transform-scale-x` (float) and `transform-scale-y` (float) — independent horizontal and vertical scale factors
- Add a convenience shorthand `transform-scale` (float) that sets both `transform-scale-x` and `transform-scale-y` to the same value; individual axis overrides still take precedence

These transform properties must be available on **all elements** (Rectangle, TouchArea, etc.), not just Image and Text. The compiler pass that restricts rotation to Image/Text (`check_rotation`) should be replaced with a deprecation pass that warns users about the old property names.

2. **`internal/core/items.rs`**: Update the `Rotate` struct to become `Transform`:
- Replace `rotation_angle: Property<f32>` with `transform_rotation: Property<f32>`
- Replace `rotation_origin_x: Property<LogicalLength>` and `rotation_origin_y: Property<LogicalLength>` with `transform_origin: Property<LogicalPosition>`
- Add `transform_scale_x: Property<f32>` and `transform_scale_y: Property<f32>`
- Add a convenience shorthand `transform_scale: Property<f32>` that binds to both `transform_scale_x` and `transform_scale_y` (individual axis properties override when set explicitly)
- Update the `render()` method to apply scaling before rotation: `scale(scale_x, scale_y)` then `rotate(rotation)`
- Rename the VTable from `RotateVTable` to `TransformVTable`

3. **`internal/compiler/builtins.slint`**: For backward compatibility, add `rotation-angle` as a deprecated property alias for `transform-rotation` on Image and Text elements (using the `<=>` binding alias syntax).

4. **`internal/compiler/passes/`**: Remove the `check_rotation` pass. Add a new `deprecated_rotation_origin` pass that emits deprecation warnings when the old property names (`rotation-angle`, `rotation-origin-x`, `rotation-origin-y`) are used, advising to use `transform-rotation`, `transform-origin.x`, `transform-origin.y` instead. Update the `lower_property_to_element` pass so that transform properties on any element type generate a `Transform` child item (previously the `Rotate` child was only generated for Image/Text).

---

## Target 2: GridLayout Property Access

Grid cell placement properties (`row`, `col`, `rowspan`, `colspan`) are currently write-only: they can be set when placing an element in a `GridLayout`, but their values cannot be read back from other bindings. This prevents patterns like conditional styling based on cell position.

### Requirements

1. **`internal/compiler/passes/lower_layout.rs`**: When lowering grid layouts, preserve the `row`, `col`, `rowspan`, and `colspan` properties as readable integer properties on the element. After the layout pass processes the grid cell placement, the property values should remain accessible so that other bindings can reference them via `element.row`, `element.col`, etc.

The expected behavior is that within a `GridLayout`, any child element's `row`, `col`, `rowspan`, and `colspan` properties can be read from bindings. This applies both to elements that explicitly set `row`/`col` properties and to elements placed implicitly via `Row {}` blocks — in both cases, the computed row and column positions must be exposed as readable integer properties on the child element after lowering.

For example, with explicit placement:

```
GridLayout {
    rect1 := Rectangle { row: 0; col: 0; }
    rect2 := Rectangle { row: 0; col: 1; }
    rect3 := Rectangle { row: 1; col: 0; }
}
// rect1.row == 0, rect1.col == 0, rect2.col == 1, rect3.row == 1
```

And with implicit placement via `Row {}`:

```
GridLayout {
    Row {
        rect1 := Rectangle { }
        rect2 := Rectangle { }
    }
    Row {
        rect3 := Rectangle { }
    }
}
// rect1.row == 0, rect1.col == 0, rect2.row == 0, rect2.col == 1, rect3.row == 1, rect3.col == 0
```

---

## Target 3: Math.sign() Function

The toolkit's expression language includes math functions like `Math.abs()`, `Math.round()`, `Math.clamp()`, but lacks a sign function. We want to add `Math.sign(x)` that returns `-1` for negative values and `1` for zero or positive values.

### Requirements

1. **`internal/compiler/builtin_macros.rs`**: Add a `Sign` variant to the `BuiltinMacroFunction` enum. Implement the sign function as a conditional expression: if `x < 0` return `-1.0`, else return `1.0`. The argument must be convertible to `float`; report an error if exactly one argument is not provided.

2. **`internal/compiler/lookup.rs`** (or equivalent registration): Register `sign` as a builtin function available in both `Math.sign(x)` and standalone `sign(x)` forms, as well as the method form `value.sign()`.

The function semantics:
- `sign(positive_number)` → `1.0`
- `sign(0)` → `1.0`
- `sign(-0)` → `1.0`
- `sign(negative_number)` → `-1.0`
- `(4).sign()` → `1.0`
- `-5.8.sign()` → `-1.0`
- Calling with no arguments or more than one argument is a compile error.
- Calling with a non-numeric type (e.g., length, string) is a compile error.

---

## Target 4: LayoutAlignment.space-evenly

The `LayoutAlignment` enum currently supports `stretch`, `center`, `start`, `end`, `space-between`, and `space-around`. We want to add a `space-evenly` variant that distributes remaining space equally between all gaps (including before the first and after the last element).

### Requirements

1. **`internal/common/enums.rs`**: Add a `SpaceEvenly` variant to the `LayoutAlignment` enum, after `SpaceAround`. Its documentation: "Use the preferred size for all elements, distribute remaining space evenly before the first element, after the last element and between elements."

Note: `SpaceAround` uses half-size gaps at the edges and full-size gaps between elements. `SpaceEvenly` uses equal-size gaps everywhere.

2. **`internal/core/layout.rs`** (`solve_box_layout`): Add a branch for `LayoutAlignment::SpaceEvenly`. The spacing computation:
```
spacing = (size_without_padding - pref_size) / (num_spacings + 2)
starting_position = padding.begin + spacing
```
Where `num_spacings` is `count - 1` (number of gaps between elements). The `+2` accounts for the gaps before the first element and after the last element.

This should be usable in the DSL as `alignment: space-evenly` on `HorizontalLayout` and `VerticalLayout`.

---

## Target 5: Empty Layout Size Constraints

Empty layouts (layouts with no children, or all children hidden/conditional) currently report `max: 0` for their size constraint, regardless of padding. This causes incorrect layout behavior when empty layouts participate in outer layouts.

### Requirements

1. **`internal/core/layout.rs`** (`box_layout_info`): When a layout has zero visible children, compute the minimum and preferred sizes as the sum of padding (`padding.begin + padding.end`). If the alignment is `Stretch`, set `max` equal to `min`; otherwise, leave `max` as the default large value. Currently the early return for `count < 1` sets `max: 0` which is incorrect.

2. **`internal/core/layout.rs`** (`box_layout_info_ortho`): Remove the early return for `count < 1` that sets `max: 0`. Instead, let the function fall through to the normal computation, which naturally handles padding for empty layouts.

Expected behavior:
- An empty `HorizontalLayout` (stretch alignment) with no padding: `min-width = 0`, `preferred-width = 0`, `max-width = 0`, `min-height = 0`, `preferred-height = 0`, `max-height = very large`
- An empty `VerticalLayout` with `padding: 2px`: `min-width = 4px`, `preferred-width = 4px`, `max-width = 4px` (cross-axis stretch), `min-height = 4px`, `preferred-height = 4px`, `max-height = 4px` (main-axis stretch)
- An empty `HorizontalLayout` with `alignment: center`: `min-width = 0`, `preferred-width = 0`, `max-width = very large`, `min-height = 0`, `preferred-height = 0`, `max-height = very large`
- An empty `VerticalLayout` with `alignment: end; padding-left: 10px; padding-top: 50px`: `min-height = 50px`, `preferred-height = 50px`, `max-height = very large`, `min-width = 10px`, `preferred-width = 10px`, `max-width = very large`

---

## Completion Criteria

- All new transform properties (`transform-rotation`, `transform-scale-x`, `transform-scale-y`, `transform-origin`) work on any element type
- Old `rotation-angle` on Image/Text remains functional (with deprecation warning)
- `Math.sign()` returns `-1.0` for negative and `1.0` for non-negative values
- `space-evenly` alignment distributes space equally in all gaps
- Grid cell properties are readable from bindings
- Empty layouts with padding report correct size constraints
- Existing APIs and behaviors remain backward compatible
