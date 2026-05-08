# Cross-Platform GUI Toolkit Development Roadmap

## Overview

This library is a cross-platform GUI toolkit for Go that provides a comprehensive set of widgets, layouts, and canvas primitives for building native-quality applications. Its development focus is on expanding the visual primitives and data abstractions available to application developers.

---

## Goals

Our primary goal for this release is to significantly expand the canvas drawing primitives. We plan to introduce three new shape types — arcs, polygons, and squares — along with enhanced corner radius controls (per-corner independent radii and a "fully rounded" pill mode) for rectangles and images. Together, these additions allow developers to build richer visual experiences without resorting to custom rendering code.

In parallel, we are introducing new container types for common navigation patterns and content clipping, a wrapping row layout for dynamic content arrangement, and generics-based typed data binding interfaces that replace the previous per-type boilerplate. Additional improvements include recursive storage deletion, IPv6 address support in URI parsing, JSON theme fallback configuration, and widget-level enhancements to ordered list numbering and entry field validation display.

The following capabilities are planned for this release:

- **Target 1: Canvas Shape Types & Rectangle Enhancements** — New Arc, Polygon, and Square primitives with enhanced corner radius controls
- **Target 2: Navigation & Clip Containers** — Stack-based navigation container and rectangular clipping container
- **Target 3: RowWrap Layout** — Dynamically wrapping row layout for variable-width content
- **Target 4: Data Binding Generics** — Generic typed interfaces for list and tree data bindings
- **Target 5: Storage Enhancements** — Recursive deletion and IPv6 URI support
- **Target 6: JSON Theme Fallback** — Theme loading from JSON with custom fallback support
- **Target 7: Widget Enhancements** — Ordered list start number customization and entry validation display options

---

## Target 1: Canvas Shape Types & Rectangle Enhancements

The canvas package currently provides rectangles, circles, lines, gradients, text, and images as its core drawing primitives. Many applications need arc-shaped or polygon-shaped regions — for progress rings, pie charts, badge shapes, or decorative elements — but currently must implement these through custom drawing code. This target introduces first-class `Arc` and `Polygon` canvas objects, a convenience `NewSquare` constructor, and enhanced rectangle features including aspect ratio enforcement, per-corner independent radius control, and a fully-rounded "pill" mode via a sentinel constant. It also adds corner radius support to images and a new "cover" image fill mode.

For example, a developer building a dashboard can create a progress ring with `canvas.NewDoughnutArc(0, progress*360, accentColor)`, draw a hexagonal badge with `canvas.NewPolygon(6, badgeColor)`, or use `canvas.RadiusMaximum` on a rectangle to produce a pill-shaped button background.

### Requirements

1. **`RadiusMaximum` constant** in the `canvas` package: a `float32` constant set to `math.MaxFloat32` that, when applied to any `CornerRadius` field, produces fully rounded (pill-shaped) corners. Importable from `fyne.io/fyne/v2/canvas`.

2. **`Arc` canvas object** (`canvas/arc.go`), implementing `fyne.CanvasObject`:
   - Struct fields: `FillColor color.Color`, `StartAngle float32`, `EndAngle float32`, `CornerRadius float32`, `StrokeColor color.Color`, `StrokeWidth float32`, `CutoutRatio float32`
   - `NewArc(startAngle, endAngle, cutoutRatio float32, color color.Color) *Arc` — creates an arc with the given angles, cutout ratio, and fill color
   - `NewPieArc(startAngle, endAngle float32, color color.Color) *Arc` — creates a pie-shaped arc (CutoutRatio = 0.0)
   - `NewDoughnutArc(startAngle, endAngle float32, color color.Color) *Arc` — creates a doughnut-shaped arc (CutoutRatio = 0.5)
   - Methods: `Hide()`, `Move(fyne.Position)`, `Refresh()`, `Resize(fyne.Size)`

3. **`Polygon` canvas object** (`canvas/polygon.go`), implementing `fyne.CanvasObject`:
   - Struct fields: `FillColor color.Color`, `StrokeColor color.Color`, `StrokeWidth float32`, `CornerRadius float32`, `Angle float32`, `Sides uint`
   - `NewPolygon(sides uint, color color.Color) *Polygon` — creates a regular polygon with the specified number of sides and fill color
   - Methods: `Hide()`, `Move(fyne.Position)`, `Refresh()`, `Resize(fyne.Size)`

4. **`NewSquare` convenience constructor** (`canvas/square.go`):
   - `NewSquare(color color.Color) *Rectangle` — returns a `*Rectangle` with `Aspect` set to `1` and the given fill color

5. **`Rectangle` enhancements** (`canvas/rectangle.go`):
   - New fields on the existing `Rectangle` struct:
     - `Aspect float32` — when non-zero, enforces an aspect ratio (width/height); the rectangle will be made shorter or narrower to meet the requested aspect
     - `TopRightCornerRadius float32`
     - `TopLeftCornerRadius float32`
     - `BottomRightCornerRadius float32`
     - `BottomLeftCornerRadius float32`
   - Per-corner radii allow independent control of each corner. When any per-corner field is set alongside the existing `CornerRadius`, both take effect (per-corner values override `CornerRadius` for their respective corners).

6. **Image enhancements** (`canvas/image.go`):
   - New `CornerRadius float32` field on the existing `Image` struct
   - New `ImageFillCover` constant (value `3`) added to the `ImageFill` type — maintains the image aspect ratio whilst filling the space, centering the content and clipping equally from both sides if the output aspect ratio does not match

---

## Target 2: Navigation & Clip Containers

Applications often need a navigation stack pattern (push/back/forward through content screens) and a simple way to clip content to a rectangular region. This target introduces two new container types in the `container` package.

A typical usage: create a `Navigation` with a root view, then `Push` new views on user interaction; the container manages the back/forward button states and title display. The `Clip` container wraps any canvas object and clips rendering to its bounds.

### Requirements

1. **`Navigation` container** (`container/navigation.go`), implementing `fyne.Widget`:
   - Struct fields: `Root fyne.CanvasObject`, `Title string`, `OnBack func()`, `OnForward func()`
   - `NewNavigation(root fyne.CanvasObject) *Navigation` — creates a navigation container with a root object and empty title; sets `OnBack` to call `nav.Back()` and `OnForward` to call `nav.Forward()` by default
   - `NewNavigationWithTitle(root fyne.CanvasObject, title string) *Navigation` — creates a navigation container with a root object and default title; sets `OnBack` to call `nav.Back()` and `OnForward` to call `nav.Forward()` by default
   - `Push(obj fyne.CanvasObject)` — pushes an object onto the stack, hides the current top, uses the current `Title` as the level title; clears any existing forward history
   - `PushWithTitle(obj fyne.CanvasObject, title string)` — pushes with a specified title for this level; clears any existing forward history
   - `Back() fyne.CanvasObject` — pops the top object and returns it; shows the previous object; returns `nil` if at root level (level 0, or level 1 when Root is set)
   - `Forward() fyne.CanvasObject` — re-shows the next object in the stack if one was previously popped via `Back()`; returns `nil` if already at the top
   - `SetTitle(s string)` — changes the root navigation title
   - `SetCurrentTitle(s string)` — changes the title for the current level (only effective when level > 1)
   - When constructed with a non-nil `Root`, the root object is automatically placed on the stack at level 1 and back is disabled. When constructed with `nil` root, the stack starts empty at level 0.
   - `CreateRenderer()` returns a renderer with back/forward buttons (disabled when not applicable) and a centered title label

2. **`Clip` container** (`container/clip.go`), implementing `fyne.Widget`:
   - `NewClip(content fyne.CanvasObject) *Clip` — creates a new clipping container
   - `Content fyne.CanvasObject` field — the content to clip
   - `MinSize()` returns `fyne.NewSize(1, 1)`
   - `CreateRenderer()` returns a renderer whose `IsClip()` method is defined (this signals the rendering pipeline to clip)
   - The content is laid out at the maximum of its own MinSize and the clip container's size

---

## Target 3: RowWrap Layout

When displaying a collection of items with varying widths, a standard grid or box layout either truncates or forces fixed sizes. The RowWrap layout arranges objects in rows that wrap dynamically to the next line when the container width is exceeded, similar to CSS `flex-wrap`.

For example, given three objects of widths 30, 80, and 50 in a 125-wide container, the first two fit on row 1 (30 + padding + 80 < 125) and the third wraps to row 2.

### Requirements

1. **`NewRowWrapLayout()`** in `layout` package (`layout/rowwrap.go`), returning `fyne.Layout`:
   - Arranges visible objects in rows, wrapping to the next row when the next object would exceed the container width
   - Objects are separated by `theme.Padding()` both horizontally and vertically
   - Each row's height is the maximum MinSize height among all visible objects
   - Hidden objects are skipped entirely
   - `MinSize` before layout: returns the widest object's width and the total stacked height (all objects as if one per row); returns `(0, 0)` when there are no visible objects
   - `MinSize` after layout: returns the actual arranged dimensions

2. **`NewRowWrapLayoutWithCustomPadding(horizontal, vertical float32)`** — same behavior but with custom horizontal and vertical padding values instead of `theme.Padding()`

---

## Target 4: Data Binding Generics

The data binding system currently defines separate interfaces for each concrete type (`BoolList`, `IntList`, `FloatList`, etc.), each repeating the same method signatures. This target introduces generic `List[T]` and `Tree[T]` interfaces that unify the pattern, along with generic constructor functions, while keeping the existing type aliases for backward compatibility.

After this target, a developer can create a typed list binding with `binding.NewList[int](comparator)` and operate on it with type-safe `Append`, `Get`, `GetValue`, and `Set` methods — no type assertions needed. Existing code using `binding.NewIntList()` continues to work as before.

### Requirements

1. **Generic `List[T]` interface** in `data/binding` package (`data/binding/lists.go`):
   - Embeds `DataList`
   - Methods: `Append(value T) error`, `Get() ([]T, error)`, `GetValue(index int) (T, error)`, `Prepend(value T) error`, `Remove(value T) error`, `Set(list []T) error`, `SetValue(index int, value T) error`

2. **Generic `ExternalList[T]` interface**:
   - Embeds `List[T]`
   - Adds `Reload() error`

3. **Generic constructors**:
   - `NewList[T any](comparator func(T, T) bool) List[T]`
   - `BindList[T any](v *[]T, comparator func(T, T) bool) ExternalList[T]`

4. **Type aliases** for backward compatibility — existing concrete types become aliases:
   - `BoolList = List[bool]`, `ExternalBoolList = ExternalList[bool]`
   - `BytesList = List[[]byte]`, `ExternalBytesList = ExternalList[[]byte]`
   - `FloatList = List[float64]`, `ExternalFloatList = ExternalList[float64]`
   - `IntList = List[int]`, `ExternalIntList = ExternalList[int]`
   - `RuneList = List[rune]`, `ExternalRuneList = ExternalList[rune]`
   - `StringList = List[string]`, `ExternalStringList = ExternalList[string]`
   - `URIList = List[fyne.URI]`, `ExternalURIList = ExternalList[fyne.URI]`

5. **Generic `Tree[T]` interface** in `data/binding` package (`data/binding/trees.go`):
   - Embeds `DataTree`
   - Methods: `Append(parent, id string, value T) error`, `Get() (map[string][]string, map[string]T, error)`, `GetValue(id string) (T, error)`, `Prepend(parent, id string, value T) error`, `Remove(id string) error`, `Set(ids map[string][]string, values map[string]T) error`, `SetValue(id string, value T) error`

6. **Generic `ExternalTree[T]` interface**:
   - Embeds `Tree[T]`
   - Adds `Reload() error`

7. **Generic tree constructors**:
   - `NewTree[T any](comparator func(T, T) bool) Tree[T]`
   - `BindTree[T any](ids *map[string][]string, v *map[string]T, comparator func(T, T) bool) ExternalTree[T]`

8. **Tree type aliases**: same pattern as lists:
   - `BoolTree = Tree[bool]`, `ExternalBoolTree = ExternalTree[bool]`
   - (and similarly for Bytes, Float, Int, Rune, String, URI)

---

## Target 5: Storage Enhancements

The storage subsystem needs two improvements: recursive deletion of URI trees and proper handling of IPv6 addresses in URI parsing and reconstruction.

For example, a developer cleaning up temporary file hierarchies can call `storage.DeleteAll(rootURI)` to remove an entire directory tree in one operation. Similarly, IPv6 addresses like `http://[2001:db8::200e]:8080/path` must parse and round-trip correctly.

### Requirements

1. **`DeleteAllRepository` interface** in `storage/repository` package (`storage/repository/repository.go`):
   - Embeds `WritableRepository`
   - Method: `DeleteAll(fyne.URI) error`

2. **`GenericDeleteAll(u fyne.URI) error`** function in `storage/repository` package (`storage/repository/generic.go`):
   - Recursively deletes the URI and all of its children
   - If the repository implements `DeleteAllRepository`, delegates to its `DeleteAll` method
   - Must handle repositories with varying capabilities (`WritableRepository`, `ListableRepository`) appropriately
   - Returns `ErrOperationNotSupported` if the repository does not support deletion

3. **`storage.DeleteAll(u fyne.URI) error`** function in `storage` package (`storage/uri.go`):
   - Looks up the repository; if it implements `repository.DeleteAllRepository`, calls its `DeleteAll`
   - Otherwise delegates to `repository.GenericDeleteAll`

4. **IPv6 URI support** in `storage/repository/parse.go`:
   - `ParseURI` must correctly handle IPv6 addresses enclosed in square brackets (per RFC 3986 §3.2.2)
   - Example: `ParseURI("http://[2001:db8:4006:812::200e]:8080/path/page.html")` must round-trip: the resulting URI's `String()` method must return the original string unchanged
   - IPv6 addresses without a port must also round-trip: `"http://[2001:db8:4006:812::200e]/path/page.html"`
   - Existing behavior of `ParseURI` for non-IPv6 URIs (including `file:` scheme normalization and error handling for invalid inputs) must be preserved

---

## Target 6: JSON Theme Fallback

The existing `FromJSON` and `FromJSONReader` functions always fall back to the default theme for missing values. Applications that define a custom base theme need the ability to specify a different fallback.

For instance, a developer with a corporate base theme can call `theme.FromJSONWithFallback(jsonData, corporateTheme)` so that any values not overridden in the JSON inherit from the corporate theme rather than the built-in default.

### Requirements

1. **`FromJSONWithFallback(data string, fallback fyne.Theme) (fyne.Theme, error)`** in `theme` package (`theme/json.go`):
   - Parses JSON theme data and returns a theme that falls back to the specified `fallback` theme for any values not present in the JSON
   - On parse error, returns the fallback theme along with the error

2. **`FromJSONReaderWithFallback(r io.Reader, fallback fyne.Theme) (fyne.Theme, error)`**:
   - Same behavior as `FromJSONWithFallback` but reads from an `io.Reader`

---

## Target 7: Widget Enhancements

Two small widget improvements: customizable start numbers for ordered rich-text lists, and an option to always display validation indicators on entry fields.

For example, a developer rendering legal clauses can set `listSegment.SetStartNumber(5)` to start numbering at 5, and an entry field with `AlwaysShowValidationError: true` will display its validation state immediately on render without waiting for user interaction.

### Requirements

1. **`ListSegment` start number** in `widget` package (`widget/richtext_objects.go`):
   - `SetStartNumber(s int)` — sets the starting number for an ordered list
   - `StartNumber() int` — returns the starting number (default is 1 when `SetStartNumber` has not been called). Note: 0 is a valid start number; `SetStartNumber(0)` followed by `StartNumber()` must return 0, not 1. Implementations must distinguish between the default state (never called, returns 1) and an explicit call with 0.
   - When rendering an ordered list, item numbering begins at `StartNumber()` instead of always starting at 1
   - Unordered lists are not affected by `SetStartNumber`

2. **`Entry` validation display** in `widget` package (`widget/entry.go`):
   - New `AlwaysShowValidationError bool` field — when true, the validator runs automatically on render without user interaction, reflecting any validation errors found or those explicitly set via `SetValidationError()`
   - New `Icon fyne.Resource` field — an icon displayed at the outer left of the entry, used to indicate the purpose of the entry (not clickable)

---

## Completion Criteria

- All new types and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- New canvas types implement `fyne.CanvasObject`
- New container types implement `fyne.Widget`
- New layout implements `fyne.Layout`
- Generic data binding interfaces maintain type aliases for all existing concrete types
- URI parsing correctly handles IPv6 addresses per RFC 3986
