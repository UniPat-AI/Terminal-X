# Linter Rule Engine Development Roadmap

## Overview

Over the past several releases, we have been incubating a significant number of new lint rules and behavior enhancements behind the `preview` flag, allowing users to opt in and provide feedback before we commit to stable behavior. This release marks the graduation of over twenty rules and several behavior changes from preview to stable status. The common thread across Targets 1 through 4 is graduating these rules so they are available without the `--preview` flag, and making any previously preview-conditional behaviors unconditional.

Beyond the stabilizations, we are introducing a new preview-stage rule (`RUF061`) that addresses a common anti-pattern in pytest usage. We are also making two important behavior changes unconditional: expanding `FBT001`'s detection to cover boolean subtypes within union annotations, and teaching `S603` to recognize literal strings as trusted input for subprocess calls.

The linter uses a rule lifecycle system where new rules are first introduced in a preview stage, requiring users to opt in with a `--preview` flag. Once a rule is mature, it graduates to stable status and becomes available by default when its category is selected. Some preview-era behaviors are additionally gated by conditional guard functions throughout the checker modules; these guards must also be removed when the corresponding behavior graduates to stable.

---

## Goals

We are preparing the next release of the linter. The central theme of this release is **graduating a large set of lint rules and behaviors from preview to stable status**, along with introducing a new preview rule and lifecycle changes for deprecated rules.

The following capabilities are planned for this release:

- **Target 1: FURB Rule Stabilizations** — Five `refurb`-family rules that have been maturing in preview are ready for stable promotion, making them available without requiring preview mode.
- **Target 2: Pylint, Pytest, and Logging Rule Stabilizations** — Eight rules across the `pylint`, `flake8-pytest-style`, and `flake8-logging` namespaces are graduating from preview to stable.
- **Target 3: Internal Namespace Rule Stabilizations** — Five rules in the linter's internal namespace (`RUF` prefix) are ready for promotion, along with stabilizing the slice-recognition behavior in `RUF005` and file-level directive checking in `RUF100`.
- **Target 4: Pyupgrade Stabilizations and UP007/UP045 Split** — Four `pyupgrade` rules graduate from preview, and the `typing.Optional` detection previously handled by `UP007` is fully delegated to the dedicated `UP045` rule without requiring preview mode.
- **Target 5: New Preview Rule RUF061 (Legacy-Form Pytest Raises)** — A new rule to detect non-context-manager usage of `pytest.raises`, `pytest.warns`, and `pytest.deprecated_call`, offering automated conversion to `with` blocks.
- **Target 6: Rule Behavior Stabilizations** — The `FBT001` rule expands to detect boolean subtypes in union annotations (e.g., `bool | int`), and `S603` now accepts literal strings as trusted input.

---

## Target 1: FURB Rule Stabilizations

Users have been testing five `refurb`-family rules in preview mode and they are now ready for unconditional availability. Without this change, users who select the `FURB` category without enabling preview mode will not benefit from these checks.

### Requirements

Promote the following five rules from preview to stable status, so they fire when the `FURB` category is selected without `--preview`:

1. **`FURB122` — `ForLoopWrites`**: detects `for` loops that write to a file handle and can be replaced with `writelines`.
2. **`FURB132` — `CheckAndRemoveFromSet`**: detects `if x in s: s.remove(x)` patterns that can be replaced with `s.discard(x)`.
3. **`FURB157` — `VerboseDecimalConstructor`**: detects verbose `Decimal` construction from floats (e.g., `Decimal("0.1")` instead of `Decimal(0.1)`).
4. **`FURB162` — `FromisoformatReplaceZ`**: detects `.replace("Z", "+00:00")` before `fromisoformat`.
5. **`FURB166` — `IntOnSlicedStr`**: detects `int(s[2:], 16)` patterns that can use `int(s, 16)`.

1. **Usage example**: After stabilization, `ruff check --select FURB myfile.py` will report FURB122 violations on for-loop file writes without requiring the `--preview` flag.

---

## Target 2: Pylint, Pytest, and Logging Rule Stabilizations

Eight rules across the `pylint`, `flake8-pytest-style`, and `flake8-logging` namespaces are graduating. Several of these rules had associated preview guard functions that conditioned broader linter behaviors; those guards must also be removed.

### Requirements

Promote the following eight rules from preview to stable status:

1. **`PLC0415` — `ImportOutsideTopLevel`**: detects imports inside functions instead of at the top of the module.
2. **`PLR1733` — `UnnecessaryDictIndexLookup`**: detects redundant dictionary index lookups when iterating with `.items()`.
3. **`PLW0177` — `NanComparison`**: detects comparisons to `float("nan")` which always evaluate to `False`.
4. **`PLW1641` — `EqWithoutHash`**: detects classes that define `__eq__` without defining `__hash__`.
5. **`PT028` — `PytestParameterWithDefaultArgument`**: detects pytest fixture parameters with default values.
6. **`PT030` — `PytestWarnsTooBroad`**: detects overly broad `pytest.warns()` calls.
7. **`PT031` — `PytestWarnsWithMultipleStatements`**: detects `pytest.warns()` blocks with multiple statements.
8. **`LOG014` — `ExcInfoOutsideExceptHandler`**: detects `exc_info` usage in logging calls outside of an `except` block.

In addition, any preview-gated logic that conditioned broader semantic error detection and unsupported syntax detection on the preview flag must be made unconditional — these checks should now always run.

1. **Usage example**: After stabilization, `ruff check --select PL myfile.py` will report PLW1641 on a class defining `__eq__` without `__hash__`, without requiring the `--preview` flag.

---

## Target 3: Internal Namespace Rule Stabilizations

Five rules in the linter's internal namespace (`RUF` prefix) are ready for promotion. Additionally, two behavior changes previously behind preview guards — recognizing slices in `RUF005` literal concatenation, and checking file-level `noqa` directives in `RUF100` — are being stabilized.

### Requirements

Promote the following five rules from preview to stable status:

1. **`RUF028` — `InvalidFormatterSuppressionComment`**: detects invalid formatter suppression comments.
2. **`RUF049` — `DataclassEnum`**: detects `@dataclass` applied to `Enum` subclasses.
3. **`RUF053` — `ClassWithMixedTypeVars`**: detects classes mixing old-style and new-style type variables.
4. **`RUF057` — `UnnecessaryRound`**: detects calls to `round()` on integer expressions where rounding has no effect.
5. **`RUF058` — `StarmapZip`**: detects `starmap(f, zip(a, b))` patterns.

In addition, the following behavior changes previously gated behind preview mode must become unconditional:

- **`RUF005` slice recognition**: The literal concatenation check should always recognize slices, not just list literals and variables.
- **`RUF100` file-level directive checking**: The unused-noqa check should always verify file-level `noqa` comments, not just inline comments.
- **`FURB129` fix safety**: The fix for `readlines-in-for` should always be marked as safe, not just in preview mode.

1. **Usage example**: After stabilization, `ruff check --select RUF myfile.py` on a file with `x = round(42)` will report a RUF057 violation without requiring `--preview`.

---

## Target 4: Pyupgrade Stabilizations and UP007/UP045 Split

Four `pyupgrade` rules graduate from preview. Most importantly, the `typing.Optional` detection that was previously handled by `UP007` in non-preview mode is now unconditionally delegated to the dedicated `UP045` rule. This means `typing.Optional[int]` will trigger `UP045` (not `UP007`) regardless of whether preview mode is enabled.

### Requirements

Promote the following four rules from preview to stable status:

1. **`UP045` — `NonPEP604AnnotationOptional`**: detects `typing.Optional[X]` and suggests `X | None`.
2. **`UP046` — `NonPEP695GenericClass`**: detects non-PEP 695 generic class definitions.
3. **`UP047` — `NonPEP695GenericFunction`**: detects non-PEP 695 generic function definitions.
4. **`UP049` — `PrivateTypeParameter`**: detects private type parameters.

Additionally, the delegation of `typing.Optional` detection from `UP007` to `UP045` must become unconditional. Currently, in non-preview mode, `typing.Optional[int]` triggers `UP007`; in preview mode, it triggers `UP045` instead. After this change, `typing.Optional[int]` must always trigger `UP045` (not `UP007`), regardless of preview mode.

1. **Usage example**: After stabilization, `ruff check --select UP myfile.py` on a file with `x: typing.Optional[str]` will report UP045 (not UP007), without requiring `--preview`.

---

## Target 5: New Preview Rule RUF061 (Legacy-Form Pytest Raises)

Test suites commonly use the legacy call form of `pytest.raises(Exception, func, arg1, arg2)` instead of the recommended context-manager form `with pytest.raises(Exception): func(arg1, arg2)`. The legacy form is less readable and prevents access to the exception info object. We plan to add a new rule that detects this anti-pattern.

### Requirements

Create and register a new lint rule `RUF061` (`LegacyFormPytestRaises`) in the `RUF` namespace as a preview rule. The rule must:

1. **Detection**: Detect calls to `pytest.raises()` and `pytest.warns()` where a callable is passed as the second positional argument, and calls to `pytest.deprecated_call()` where a callable is passed as the first positional argument (since `deprecated_call` has no preceding exception/warning class parameter). These are all "legacy forms". Report these as violations recommending the context-manager form. The context-manager form (e.g., `with pytest.raises(...)`) should not be flagged.

2. **Automated fix**: Provide an automated fix that converts the legacy call form to a `with` block:
   - `pytest.raises(E, func, a, b)` → `with pytest.raises(E):\n    func(a, b)`
   - When the result is assigned to a variable (e.g., `excinfo = pytest.raises(E, func, a)`), convert to `with pytest.raises(E) as excinfo:\n    func(a)`
   - When `.match(pattern)` is chained on the call, incorporate the match appropriately

3. **Registration**: The rule should be registered under code `061` in the `RUF` namespace, classified as a preview rule. It should only fire when `--preview` is enabled and `RUF061` is selected.

1. **Usage example**: Running `ruff check --preview --select RUF061 test_file.py` on a file containing `pytest.raises(ValueError, my_func, arg)` will report a RUF061 violation suggesting conversion to `with pytest.raises(ValueError): my_func(arg)`.

---

## Target 6: Rule Behavior Stabilizations

Two rule-specific behavior changes that were previously gated behind the preview flag are being made unconditional.

### Requirements

1. **FBT001 — Boolean subtype detection in union annotations**:

`FBT001` (`BooleanTypeHintPositionalArgument`) currently flags only plain `bool` annotations in non-preview mode, but in preview mode it also flags annotations that contain `bool` as a subtype, such as `bool | int` or `typing.Optional[bool]`. This broader detection must now apply unconditionally, regardless of preview mode. Any code paths or matching logic that are only used for the narrower non-preview behavior and become unreachable after this change should be removed.

2. **S603 — Literal strings as trusted input**:

`S603` (`SubprocessWithoutShellEqualsTrue`) currently flags all subprocess calls without `shell=True`, regardless of whether the command is a literal string. In preview mode, literal strings and lists/tuples of literal strings are recognized as trusted input and not flagged. This trusted-input recognition must now apply unconditionally, regardless of preview mode.

3. **Usage example**: After this change, `ruff check --select FBT001 myfile.py` will flag `def f(x: bool | int)` without requiring `--preview`. Similarly, `ruff check --select S603 myfile.py` will not flag `subprocess.call(["ls", "-l"])` since the arguments are literal strings.

---

## Completion Criteria

- All 21 stabilized rules fire when their category is selected without `--preview`
- `typing.Optional[X]` triggers `UP045` (not `UP007`) without preview mode
- `RUF061` detects legacy-form `pytest.raises` calls when preview mode is enabled
- `FBT001` detects `bool | int` annotations without preview mode
- `S603` does not flag subprocess calls with literal string arguments
- Existing stable rules remain backward compatible
