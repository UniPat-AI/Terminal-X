# Cross-Platform GUI Toolkit Enhancement Roadmap

## Overview

This library is a cross-platform GUI toolkit for building native desktop and mobile applications in Go. It provides a rich widget set, layout system, data binding framework, and canvas drawing primitives. The toolkit's architecture separates rendering drivers from widget logic, allowing the same application code to run on multiple platforms.

---

## Goals

Our primary goal for this release is to expand the collection widget family with a new grid-wrapping layout widget and to significantly enhance existing collection widgets (Table, List, Tree) with header support, keyboard focus handling, and granular item refresh capabilities. These collection improvements share common patterns — they all gain `Focusable` interface support and `RefreshItem` methods — and together represent the most substantial area of work.

In parallel, we plan to introduce a complete tree data binding system to the data binding framework, complementing the existing list bindings with hierarchical data support. On the widget side, the Slider gains tap-to-position, end-of-change callbacks, and keyboard navigation. The dialog subsystem is refactored to export a `FormDialog` type and introduce a `CustomDialog` with flexible button management. Numerous smaller additions round out the release: boolean binding operators, geometry helpers, a layout rename for clarity, text truncation modes, widget importance theming, themed resource helpers, and various widget API additions.

The following capabilities are planned for this release:

- **Target 1: Boolean Binding Operators** — Logical composition of bound boolean values
- **Target 2: Tree Data Binding** — Hierarchical data binding support for tree-structured data
- **Target 3: GridWrap Collection Widget** — A scrollable grid layout for large collections of uniformly-sized items
- **Target 4: Table Headers and Sticky Cells** — Column/row headers and non-scrolling pinned cells for the Table widget
- **Target 5: Slider Enhancements** — Tap-to-position, end-of-change notification, and keyboard navigation for Slider
- **Target 6: Dialog Improvements** — Exported FormDialog type, custom dialogs without buttons, and importance-styled confirm buttons
- **Target 7: Widget and API Additions** — Importance type, text truncation, widget method additions, geometry helpers, layout rename, and rich text enhancements
- **Target 8: Theme Resource Enhancements** — Colored themed resources and new theme color names

---

## Target 1: Boolean Binding Operators

The data binding framework currently supports individual boolean bindings but lacks a way to compose them logically. When building reactive UIs, developers frequently need to derive a combined state from multiple boolean sources — for example, enabling a submit button only when all form fields are valid, or showing a warning when any of several conditions is true.

This target introduces three logical operators — `Not`, `And`, and `Or` — that accept existing `Bool` bindings and return new `Bool` bindings reflecting the composed logical state. These operators are two-way: setting the output propagates back to the inputs where semantically meaningful.

### Requirements

1. **`Not` operator** — a function `Not(data Bool) Bool` in the `data/binding` package that returns a `Bool` binding whose value is the logical inverse of the input binding.
   - Getting the result returns `!input`.
   - Setting the result to a value sets the input to `!value`.

2. **`And` operator** — a function `And(data ...Bool) Bool` that accepts a variadic list of `Bool` bindings and returns a `Bool` whose value is `true` only when **all** inputs are `true`.
   - The binding is two-way: setting the output to `true` sets all inputs to `true`; setting to `false` sets all inputs to `false`.

3. **`Or` operator** — a function `Or(data ...Bool) Bool` that accepts a variadic list of `Bool` bindings and returns a `Bool` whose value is `true` when **at least one** input is `true`.
   - The binding is two-way: setting the output to `true` sets all inputs to `true`; setting to `false` sets all inputs to `false`.

---

## Target 2: Tree Data Binding

The data binding framework supports flat lists (`DataList`, `StringList`, etc.) but has no support for hierarchical tree-structured data. Many GUI widgets — including the existing `Tree` widget — work with parent-child relationships that are not representable as a flat list.

This target introduces a complete tree data binding system. A tree binding organizes items into a hierarchy where each item has an ID and may have child items. The root of the tree is identified by the empty string constant `DataTreeRootID`. Typed tree bindings are provided for all standard value types (bool, int, float, string, bytes, rune), each supporting creation, external variable binding with reload, and structural operations (append, prepend, set).

### Requirements

1. **`DataTree` interface** — defined in the `data/binding` package as the base interface for all bindable data trees. It extends `DataItem` and declares:
   - `GetItem(id string) (DataItem, error)` — retrieves the data item at the given ID; returns an error if the ID does not exist. For typed trees (e.g., `FloatTree`), the returned item implements the corresponding typed binding interface (e.g., `Float`), allowing type assertion to access typed `Get`/`Set` methods.
   - `ChildIDs(string) []string` — returns the ordered list of child IDs for the given parent ID. The root parent is identified by the empty string.

2. **`DataTreeRootID` constant** — a `string` constant with value `""`, exported from `data/binding`, representing the root node's parent ID.

3. **Typed tree bindings** — for each value type `T` in {`Bool`, `Bytes`, `Float`, `Int`, `Rune`, `String`}, provide:
   - An interface `{T}Tree` extending `DataTree` with typed methods:
     - `Append(parent, id string, value {t}) error` — appends a new item as the last child of the given parent.
     - `Get() (map[string][]string, map[string]{t}, error)` — returns the full tree structure (IDs map) and values map.
     - `GetValue(id string) ({t}, error)` — returns the value for a specific item ID.
     - `Prepend(parent, id string, value {t}) error` — prepends a new item as the first child of the given parent.
     - `Set(ids map[string][]string, values map[string]{t}) error` — replaces the entire tree structure and values.
     - `SetValue(id string, value {t}) error` — updates the value at a specific ID.
   - An interface `External{T}Tree` extending `{T}Tree` with `Reload() error` — re-reads from the bound external variables.
   - A constructor `New{T}Tree() {T}Tree` — creates an empty tree.
   - A binding constructor `Bind{T}Tree(ids *map[string][]string, v *map[string]{t}) External{T}Tree` — binds to external map variables.

4. **Listener notification semantics**:
   - Tree-level listeners are notified when the **structure** changes (items added/removed), not when individual values change.
   - Item-level listeners (obtained via `GetItem`) are notified when that specific item's **value** changes.
   - `SetValue` on an existing item only triggers the item listener, not the tree listener.
   - `Set` with a new structure triggers the tree listener; it also triggers item listeners only for items whose values actually changed.
   - `Append` and `Prepend` trigger the tree listener (structural change).
   - `Reload` on an external tree triggers the appropriate listeners based on what changed.

---

## Target 3: GridWrap Collection Widget

The widget library provides `List` for displaying large scrollable collections in a single column. However, when items are uniform in size (like file icons or thumbnails), a wrapping grid layout is more space-efficient and visually appropriate. Currently developers must build this pattern from scratch.

This target introduces `GridWrap`, a new collection widget with an API closely mirroring `List`. It lays out items in a scrollable wrapping grid — items fill each row left to right, then wrap to the next row. Like `List`, it virtualizes rendering for performance, only creating visible items. It supports item selection, keyboard focus navigation (arrow keys + space to select), and data binding integration.

### Requirements

1. **`GridWrapItemID` type** — defined as `type GridWrapItemID = int` (type alias, not a new type) in the `widget` package.

2. **`GridWrap` struct** — a new exported struct in the `widget` package embedding `BaseWidget`. Public fields:
   - `Length func() int` — returns the total number of items.
   - `CreateItem func() fyne.CanvasObject` — factory for creating a reusable item template.
   - `UpdateItem func(id GridWrapItemID, item fyne.CanvasObject)` — binds data to a visible item.
   - `OnSelected func(id GridWrapItemID)` — called when an item is selected.
   - `OnUnselected func(id GridWrapItemID)` — called when an item is unselected.

3. **Constructors**:
   - `NewGridWrap(length func() int, createItem func() fyne.CanvasObject, updateItem func(GridWrapItemID, fyne.CanvasObject)) *GridWrap`
   - `NewGridWrapWithData(data binding.DataList, createItem func() fyne.CanvasObject, updateItem func(binding.DataItem, fyne.CanvasObject)) *GridWrap`

4. **Selection methods**:
   - `Select(id GridWrapItemID)` — selects the item, triggering `OnSelected`.
   - `Unselect(id GridWrapItemID)` — unselects the item, triggering `OnUnselected`.
   - `UnselectAll()` — unselects all items.

5. **Scroll methods**:
   - `ScrollTo(id GridWrapItemID)` — scrolls to make the specified item visible.
   - `ScrollToBottom()` — scrolls to the last item.
   - `ScrollToTop()` — scrolls to the first item.
   - `ScrollToOffset(offset float32)` — scrolls to a specific pixel offset.
   - `GetScrollOffset() float32` — returns the current scroll offset.

6. **`RefreshItem(id GridWrapItemID)`** — refreshes a single item by calling `UpdateItem` for that ID only.

7. **Keyboard focus** — `GridWrap` implements `fyne.Focusable`:
   - Arrow keys navigate the focus highlight through the grid (left/right within a row, up/down between rows).
   - Space key selects the currently focused item.

---

## Target 4: Table Headers and Sticky Cells

The Table widget currently displays only data cells with no built-in support for row or column headers. Spreadsheet-style interfaces and data grids commonly need labeled headers and pinned rows/columns that remain visible during scrolling.

This target adds header rows, header columns, and sticky (non-scrolling) cells to the Table widget. By default, headers display sequential labels, but custom header rendering is supported through callback functions.

### Requirements

1. **New fields on the `Table` struct**:
   - `ShowHeaderRow bool` — when `true`, displays a header row at the top of the table. Defaults to a column-letter style label (A, B, C...) unless custom header callbacks are provided.
   - `ShowHeaderColumn bool` — when `true`, displays a header column at the left of the table. Defaults to a row-number style label (1, 2, 3...) unless custom header callbacks are provided.
   - `CreateHeader func() fyne.CanvasObject` — optional factory for creating custom header cell widgets. Must be paired with `UpdateHeader`.
   - `UpdateHeader func(id TableCellID, template fyne.CanvasObject)` — updates a header cell. The `id` parameter uses `-1` for the row or column component to indicate a header position: `{Row: -1, Col: N}` for column headers, `{Row: N, Col: -1}` for row headers.
   - `StickyRowCount int` — number of data rows that remain visible (do not scroll) at the top. If `ShowHeaderRow` is true, sticky rows appear below the header.
   - `StickyColumnCount int` — number of data columns that remain visible at the left. If `ShowHeaderColumn` is true, sticky columns appear next to the header.

2. **`NewTableWithHeaders` constructor** — `func NewTableWithHeaders(length func() (int, int), create func() fyne.CanvasObject, update func(TableCellID, fyne.CanvasObject)) *Table` — creates a Table with both `ShowHeaderRow` and `ShowHeaderColumn` set to `true`.

3. **`Table.RefreshItem(id TableCellID)`** — refreshes a single cell without refreshing the entire table.

4. **Keyboard focus** — Table implements `fyne.Focusable` with arrow key navigation between cells.

---

## Target 5: Slider Enhancements

The Slider widget currently only responds to drag interactions and has no support for tap-to-position, no callback for when the user finishes adjusting the value, and no keyboard accessibility.

This target adds three capabilities: (1) tapping on the slider track moves the thumb to the tapped position, (2) a new callback fires when the user finishes a drag or tap interaction, and (3) keyboard focus support with arrow key value adjustment.

### Requirements

1. **`OnChangeEnded` field** — a new `func(float64)` field on the `Slider` struct. Called when a user interaction that changed the value completes:
   - After a drag operation ends (`DragEnd`), if the value changed during the drag.
   - After a tap on a new position.
   - **Not** called when the value is set programmatically via `SetValue`.
   - **Not** called when a tap lands on the current position (no change).

2. **`Tapped(e *fyne.PointEvent)`** — a new method that positions the slider thumb at the tapped location and fires `OnChanged` and `OnChangeEnded`.

3. **Keyboard focus** — Slider implements `fyne.Focusable` and `desktop.Hoverable`:
   - `FocusGained()` / `FocusLost()` — track focus state.
   - `MouseIn()` / `MouseOut()` — track hover state.
   - `TypedKey(event *fyne.KeyEvent)` — for horizontal orientation: `KeyRight` increments by `Step`, `KeyLeft` decrements. For vertical orientation: `KeyUp` increments, `KeyDown` decrements. Values are clamped to `[Min, Max]`.
   - `TypedRune(_ rune)` — no-op (required by interface).

---

## Target 6: Dialog Improvements

The dialog subsystem currently exposes only a `Dialog` interface, making it impossible for callers to access type-specific methods. The custom dialog constructors return the interface, and `NewForm` returns the interface, preventing access to form-specific operations like programmatic submission.

This target exports the concrete `FormDialog` and `CustomDialog` types, adds a button-free custom dialog constructor, a method to set buttons on custom dialogs, programmatic form submission, and importance styling for confirm buttons.

### Requirements

1. **`CustomDialog` type** — a new exported struct in the `dialog` package. Wraps the internal dialog type.
   - `NewCustom(title, dismiss string, content fyne.CanvasObject, parent fyne.Window) *CustomDialog` — creates a custom dialog (was previously returning `Dialog` interface).
   - `NewCustomWithoutButtons(title string, content fyne.CanvasObject, parent fyne.Window) *CustomDialog` — creates a custom dialog with no buttons at all.
   - `ShowCustom(title, dismiss string, content fyne.CanvasObject, parent fyne.Window)` — convenience show function.
   - `ShowCustomWithoutButtons(title string, content fyne.CanvasObject, parent fyne.Window)` — convenience show function.
   - `SetButtons(buttons []fyne.CanvasObject)` — replaces the button row of the dialog. Passing an empty slice removes all buttons.
   - `NewCustomConfirm(title, confirm, dismiss string, content fyne.CanvasObject, callback func(bool), parent fyne.Window) *ConfirmDialog` — creates a confirm dialog with custom content (was previously returning `Dialog` interface).

2. **`FormDialog` type** — the existing internal `formDialog` type is exported as `FormDialog` in the `dialog` package.
   - `NewForm(title, confirm, dismiss string, items []*widget.FormItem, callback func(bool), parent fyne.Window) *FormDialog` — now returns the concrete type instead of `Dialog` interface.
   - `Submit()` — programmatically submits the form: if validation passes, the confirm callback is called with `true` and the dialog is hidden; if validation fails, the dialog remains visible and the callback is not called.

3. **`ConfirmDialog.SetConfirmImportance(importance widget.Importance)`** — sets the visual importance (styling) of the confirm button using the `widget.Importance` type.

---

## Target 7: Widget and API Additions

This target collects several independent, smaller additions that round out the widget and API surface.

### Requirements

1. **`Importance` type** — a new exported `type Importance int` in the `widget` package, replacing the previous `ButtonImportance` type. Constants:
   - `MediumImportance` (default, iota value 0)
   - `HighImportance`
   - `LowImportance`
   - `DangerImportance`
   - `WarningImportance`
   - `SuccessImportance` (new in this release)

2. **`Label.Importance`** — a new `Importance` field on the `Label` struct that controls the text color prominence.

3. **`TextTruncation` type** — a new exported `type TextTruncation int` in the root `fyne` package. Constants:
   - `TextTruncateOff` (default, iota value 0) — no truncation.
   - `TextTruncateClip` — truncate at the available space boundary.
   - `TextTruncateEllipsis` — truncate with an ellipsis character (…).

4. **Widget method additions**:
   - `Entry.Append(text string)` — appends text to the entry's current content.
   - `Select.SetOptions(options []string)` — replaces the Select widget's options list and refreshes.
   - `Check.SetText(text string)` — changes the text label of a Check widget and refreshes.

5. **Geometry helpers** in the root `fyne` package:
   - `NewSquareSize(side float32) Size` — creates a `Size` where `Width == Height == side`.
   - `NewSquareOffsetPos(length float32) Position` — creates a `Position` where `X == Y == length`.

6. **Stack layout rename** — the existing `Max` layout and container are renamed to `Stack` for clarity:
   - `layout.NewStackLayout() fyne.Layout` — new function (replaces `NewMaxLayout` which is now deprecated).
   - `container.NewStack(objects ...fyne.CanvasObject) *fyne.Container` — new function (replaces `NewMax` which is now deprecated).

7. **PopUp relative positioning**:
   - `PopUp.ShowAtRelativePosition(rel fyne.Position, to fyne.CanvasObject)` — shows the popup at a position relative to a specified canvas object.
   - `ShowPopUpAtRelativePosition(content fyne.CanvasObject, canvas fyne.Canvas, rel fyne.Position, to fyne.CanvasObject)` — convenience function that creates and shows a popup at a relative position.

8. **Rich text enhancements**:
   - `HyperlinkSegment.OnTapped func()` — a new field. When set, this callback is invoked on tap instead of the default `OpenURL` behavior.
   - `ImageSegment.Alignment fyne.TextAlign` — a new field controlling the horizontal alignment of the image within the rich text flow.

9. **Collection widget refresh** — `List.RefreshItem(id ListItemID)` and `Tree.RefreshItem(id TreeNodeID)` methods added for refreshing individual items without a full widget refresh.

10. **Tree with data binding** — `NewTreeWithData(data binding.DataTree, createItem func(bool) fyne.CanvasObject, updateItem func(binding.DataItem, bool, fyne.CanvasObject)) *Tree` — creates a Tree widget backed by a `DataTree` binding.

11. **Canvas rounded rectangles** — `Rectangle.CornerRadius float32` — a new field on `canvas.Rectangle` that, when non-zero, renders the rectangle with rounded corners of the specified radius.

---

## Target 8: Theme Resource Enhancements

The theme system currently provides `NewThemedResource` (foreground-colored) and `NewErrorThemedResource` (error-colored) for adapting icon resources to theme colors. There is no way to create a resource themed to an arbitrary color name, nor to the warning or success colors.

This target adds general-purpose colored resource creation and new theme color name constants.

### Requirements

1. **`NewColoredResource(src fyne.Resource, name fyne.ThemeColorName) *ThemedResource`** — creates a themed resource that renders using the specified theme color name. The `ColorName` field on `ThemedResource` is set to the provided name.

2. **`NewWarningThemedResource(src fyne.Resource) *ThemedResource`** — creates a themed resource using the theme's warning color (`ColorNameWarning`).

3. **`NewSuccessThemedResource(src fyne.Resource) *ThemedResource`** — creates a themed resource using the theme's success color (`ColorNameSuccess`).

4. **New theme color names and helper functions**:
   - `theme.ColorNameHeaderBackground` — a `fyne.ThemeColorName` constant with value `"headerBackground"`, for collection header backgrounds.
   - `theme.ColorNameHyperlink` — a `fyne.ThemeColorName` constant with value `"hyperlink"`, for hyperlink text.
   - `theme.HeaderBackgroundColor() color.Color` — returns the current theme's header background color.
   - `theme.HyperlinkColor() color.Color` — returns the current theme's hyperlink color.

---

## Completion Criteria

- All new types, functions, and methods are importable from their documented packages
- Existing APIs remain unchanged (backward compatibility)
- `GridWrap` supports scrolling, selection, item refresh, and keyboard navigation
- Table headers render correctly with default and custom content
- Boolean binding operators compose correctly with existing bindings
- Tree data binding supports hierarchical data with proper listener notification semantics
- Dialog improvements maintain backward compatibility while exposing new concrete types
- Theme resource helpers produce correctly colored resources
