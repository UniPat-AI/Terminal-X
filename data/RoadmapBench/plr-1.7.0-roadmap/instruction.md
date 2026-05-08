# High-Performance DataFrame Library — Python API Improvements Roadmap

## Overview

This library is a high-performance DataFrame processing framework with a Rust core and Python bindings. Its Python API layer provides ergonomic wrappers for core functionality including data manipulation, testing utilities, expression operations, and visualization.

---

## Goals

Our primary goal for this release is to strengthen the Python API layer's correctness and usability. The testing assertion framework — used extensively by downstream users for data validation — currently has gaps: the `not_equal` assertion variants silently accept mismatched input types instead of raising, and their error messages lack specificity. We plan to unify input validation across all four assertion functions and improve error message quality.

In parallel, several independent improvements are ready to land: expression input validation for the `replace`/`replace_strict` methods (currently silently misbehave with non-mapping single arguments), a bug fix for the `align_frames` function when alignment columns contain NULL values, a default parameter correction for `Series.entropy` to align with its `Expr` counterpart, and automatic tooltip generation for the built-in charting API. These are self-contained and can be implemented in any order, but the testing assertion framework is the most impactful change as it affects the largest number of downstream users.

The following capabilities are planned for this release:

- **Target 1: Testing Assertion Framework Improvements** — Ensure `assert_frame_not_equal` and `assert_series_not_equal` properly validate input types and produce clear error messages
- **Target 2: Expression Input Validation** — Raise explicit errors when `replace`/`replace_strict` receive invalid single-argument forms
- **Target 3: align_frames NULL Value Support** — Fix incorrect results when alignment columns contain NULL values
- **Target 4: Series Entropy Default Normalization** — Align `Series.entropy` default behavior with `Expr.entropy`
- **Target 5: Chart Auto-Tooltip** — Automatically add tooltips to all chart types for better interactivity

---

## Target 1: Testing Assertion Framework Improvements

The library provides four assertion functions for testing: `assert_series_equal`, `assert_series_not_equal`, `assert_frame_equal`, and `assert_frame_not_equal`. Currently, the `not_equal` variants have two issues: (1) they don't validate that both inputs are of the correct type (e.g., passing a DataFrame where a Series is expected silently produces wrong results), and (2) their error messages when inputs ARE equal are generic.

After this change, all four assertion functions should consistently reject mismatched input types upfront, and the `not_equal` variants should produce descriptive messages when the assertion fails (i.e., when the inputs are unexpectedly equal).

**Usage scenario**: A user calls `assert_series_not_equal(my_series, my_dataframe)` — instead of silently misbehaving, the function should immediately raise `AssertionError` with a message indicating unexpected input types.

### Requirements

1. **Series assertion type validation (`polars/testing/asserts/series.py`)**: Both `assert_series_equal` and `assert_series_not_equal` must validate that both `left` and `right` are `Series` instances before proceeding. If either input is not a `Series`, the function should raise `AssertionError` with a message matching the pattern `"inputs are different (unexpected input types)"` that includes the actual type names of both inputs.

2. **`assert_series_not_equal` error message**: When two Series are actually equal (the assertion fails), the error message should be `"Series are equal (but are expected not to be)"` instead of the current generic message.

3. **`assert_frame_not_equal` type checking (`polars/testing/asserts/frame.py`)**: `assert_frame_not_equal` must also validate input types before proceeding, raising `AssertionError` with `"inputs are different (unexpected input types)"` for mismatched types. Note that `assert_frame_equal` already performs this validation.

4. **`assert_frame_not_equal` error message**: When two DataFrames or LazyFrames are actually equal, the error message should distinguish between the two types: `"DataFrames are equal (but are expected not to be)"` for DataFrames, or `"LazyFrames are equal (but are expected not to be)"` for LazyFrames. The current generic `"frames are equal"` message should be replaced.

---

## Target 2: Expression Input Validation

The `Expr.replace` and `Expr.replace_strict` methods accept a syntactic shorthand where a single `Mapping` argument (dict) can be passed as the `old` parameter, with `new` omitted — the mapping's keys become the old values and its values become the new values. However, if a user accidentally passes a non-mapping single argument (e.g., a plain string), the methods currently fail with confusing internal errors instead of a clear validation message.

After this change, both methods should raise `TypeError` with a clear message when `new` is not provided and `old` is not a `Mapping`.

**Usage scenario**: `df.select(pl.col("a").replace("b"))` should raise `TypeError` with message: `` `new` argument is required if `old` argument is not a Mapping type ``.

### Requirements

1. **`Expr.replace` validation (`polars/expr/expr.py`)**: When `new` is not provided and `old` is not a `Mapping`, raise `TypeError` with the message `` `new` argument is required if `old` argument is not a Mapping type ``.

2. **`Expr.replace_strict` validation**: Apply the same validation logic as above to `Expr.replace_strict`. The error message should be identical.

---

## Target 3: align_frames NULL Value Support

The `align_frames` function aligns multiple DataFrames on a common column (or set of columns), filling missing rows with nulls. Currently, when the alignment column contains `NULL` values, the results are incorrect — NULL rows are not properly aligned across frames.

After this fix, `align_frames` should correctly handle NULL values in alignment columns by treating NULL as a matchable value.

**Usage scenario**: Given `df1` with keys `["x", "y", None]` and `df2` with keys `["x", None, "z", "y"]`, calling `pl.align_frames(df1, df2, on="key")` should produce aligned frames where the NULL rows are properly matched and all keys (`[None, "x", "y", "z"]`) appear in the output.

### Requirements

1. **Fix NULL handling in `align_frames` (`polars/functions/eager.py`)**: The internal join operation used by `align_frames` must treat NULL values as matchable (equal to each other) during alignment. Currently, NULL values are not matched, leading to incorrect output when alignment columns contain NULLs.

---

## Target 4: Series Entropy Default Normalization

The `Series.entropy` method computes the Shannon entropy of a Series. Its `normalize` parameter controls whether the input values are first normalized (divided by their sum) to form a proper probability distribution before computing entropy. Currently, `Series.entropy` defaults to `normalize=False`, while the expression-level counterpart `Expr.entropy` defaults to `normalize=True`. This inconsistency is confusing for users who expect both APIs to behave the same way.

After this change, `Series.entropy` should default to `normalize=True`, matching `Expr.entropy`.

**Usage scenario**: `pl.Series([0.25, 0.25, 0.25, 0.25]).entropy()` should return the normalized entropy value by default, consistent with `pl.col("a").entropy()`.

### Requirements

1. **Change default parameter (`polars/series/series.py`)**: In the `Series.entropy` method signature, change the default value of the `normalize` keyword argument from `False` to `True`.

---

## Target 5: Chart Auto-Tooltip

The library's built-in charting API (backed by Altair) currently requires users to manually specify tooltip columns for interactive charts. This is inconvenient because in most cases, users want to see all plotted values when hovering.

After this change, all chart types should automatically include a tooltip showing all encoded columns, unless the user explicitly provides a custom tooltip.

**Usage scenario**: `df.plot.bar(x="category", y="value")` should automatically show both `category` and `value` in the tooltip when hovering, without the user needing to specify `tooltip=...`.

### Requirements

1. **Create `_add_tooltip` helper (`polars/dataframe/plotting.py`)**: Add a module-level function `_add_tooltip(encodings, /, **kwargs)` that:
   - Checks if `"tooltip"` is NOT present in `kwargs`
   - If absent, sets `encodings["tooltip"]` to a list containing all existing encoding values (from `encodings.values()`) followed by all kwargs values (from `kwargs.values()`)
   - If `"tooltip"` IS present in kwargs, does nothing (user-specified tooltip takes precedence)

2. **Integrate auto-tooltip into DataFrame chart methods**: The `bar()`, `line()`, and `point()` methods on `DataFramePlot`, as well as chart types accessed via `__getattr__`, should use `_add_tooltip` to automatically add tooltips. Any existing manual tooltip handling in these methods should be replaced with the automatic approach.

3. **Apply to Series plots (`polars/series/plotting.py`)**: Series plot methods (`hist()`, `kde()`, `line()`, and dynamic chart types via `__getattr__`) should also include automatic tooltips using `_add_tooltip`.

---

## Completion Criteria

- All modified assertion functions validate input types consistently
- `replace` and `replace_strict` raise `TypeError` on invalid single-argument calls
- `align_frames` correctly handles NULL values in alignment columns
- `Series.entropy` defaults to `normalize=True`
- Charts automatically include tooltips for all encoded columns
- Existing APIs remain unchanged (backward compatibility) except for the documented default parameter change in `Series.entropy`
