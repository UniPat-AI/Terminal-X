# Linter and Formatter Development Roadmap

## Overview

This release strengthens our Python linting capabilities in two complementary directions. First, we are adding entirely new lint rules that catch real-world bugs: dictionary iteration without `.items()` silently iterates only over keys, and misplaced formatter suppression comments lead to formatting surprises. Second, we are sharpening several existing rules that have known blind spots—commented-out code detection, unnecessary iterable allocation, and native literal simplification all have patterns they currently miss.

On the formatter side, the release marks the graduation of our 2024 style guide from preview to stable. Among the style changes, the condensed dummy-body formatting is the most visible: functions and classes whose entire body is `...` are collapsed onto a single line, significantly reducing vertical noise in protocol definitions, overload declarations, and stub files.

The existing rule infrastructure in the linter follows a consistent pattern: each rule is a struct implementing a violation trait, registered via a code-to-rule mapping function, and wired into the AST checker. The `crates/ruff_linter/src/codes.rs` file contains the `code_to_rule` dispatch table, and each rule's implementation lives in its own file under `crates/ruff_linter/src/rules/{category}/rules/`. New rules should follow this established pattern.

---

## Goals

We are preparing the next release of the linter/formatter tool. The central theme of this release is strengthening lint rule coverage for common Python pitfalls and promoting the formatter to a stable 2024-style guide.

The following capabilities are planned for this release:

- **Target 1: Dictionary Iteration Lint Rule** — Python developers often forget `.items()` when unpacking key-value pairs in a for loop, leading to confusing runtime errors; a dedicated lint rule would catch this at analysis time.
- **Target 2: Invalid Formatter Suppression Comment Detection** — Our formatter has stricter requirements on suppression comment placement than other tools, but users have no way to know when their `# fmt: off` comments are being silently ignored.
- **Target 3: Enhanced Commented-Out Code Detection** — The eradicate rule currently misses commented-out `case` statements (Python 3.10+ match/case) and single-line control flow constructs like `# try: do_something()`.
- **Target 4: Unnecessary Iterable Allocation for First Element (Pop Variant)** — The existing rule only detects `list(x)[0]`; we plan to extend it to also flag `list(x).pop(0)`, which is an equivalent anti-pattern.
- **Target 5: Native Literal Simplification for Unary Operators** — The existing rule flags `int(1)` as unnecessarily wrapping a literal, but misses `int(+1)` and `int(-1)`, which are equally redundant.
- **Target 6: Condensed Dummy Body Formatting** — Functions and classes with only `...` as their body currently take two lines; the new style collapses them onto a single line for reduced vertical space.

---

## Target 1: Dictionary Iteration Lint Rule

When Python developers iterate over a dictionary with tuple unpacking (`for k, v in some_dict:`), they likely intend to iterate over key-value pairs but forget to call `.items()`. This silently iterates over keys only, which causes a `ValueError` at runtime unless the keys happen to be 2-element tuples.

### Requirements

Implement a new lint rule registered under Pylint error code `E1141` in the Preview rule group. Follow the existing rule registration and implementation pattern described in the Background section (Pylint rules category).

1. **Rule behavior:**

The rule triggers when a `for` loop unpacks exactly two variables from a bare dictionary reference (e.g., `for k, v in d:`) without calling `.items()`.

- Flag `for k, v in d:` where `d` resolves to a `dict`-typed binding
- **Not** flag when `.items()` is already called (`for k, v in d.items():`)
- **Not** flag when the dictionary's keys are known to be 2-element tuples (directly unpackable without `.items()`)
- **Not** flag non-dict iterables (e.g., `enumerate()`, `zip()`, or other iterables)

2. **Violation message:** `"Unpacking a dictionary in iteration without calling .items()"`

3. **Fix:** Provide an automatic fix that appends `.items()` to the iterator expression. Fix title: `"Add a call to .items()"`

---

## Target 2: Invalid Formatter Suppression Comment Detection

Our formatter supports `# fmt: off`, `# fmt: on`, `# fmt: skip`, and `# yapf: disable`/`# yapf: enable` suppression comments, but their placement rules are stricter than other formatters. When users place these comments in invalid locations, the formatter silently ignores them, causing confusion. We plan to add a lint rule that proactively flags these invalid placements.

### Requirements

Implement a new lint rule registered under Ruff code `028` in the Preview rule group. Follow the existing rule registration pattern.

1. **Rule behavior:**

The rule identifies formatter suppression comments (`# fmt: off`, `# fmt: on`, `# fmt: skip`, `# yapf: disable`/`# yapf: enable`) placed in locations where the formatter will silently ignore them. Each diagnostic should explain the specific reason the comment is invalid.

Invalid placements to detect include:
- Suppression comment inside an expression, pattern, argument list, or other non-statement context
- `# fmt: skip` comment on its own line (it must be trailing a statement to be effective)
- `# fmt: off`/`# fmt: on` between decorators
- `# fmt: off` inside a statement after code on the same line
- Indentation mismatch between suppression comment and the code block it targets

2. **Violation message format:** `"This suppression comment is invalid because {reason}"`

3. **Fix:** Each invalid comment should be auto-fixable by removing the comment. Fix title: `"Remove this comment"`

---

## Target 3: Enhanced Commented-Out Code Detection

The `ERA001` (eradicate) rule detects commented-out code so developers can clean up dead comments. Currently, its regex patterns miss two categories of commented-out code:

1. **Python 3.10+ `case` statements**: Comments like `# case 1:` in match/case blocks are not recognized as code.
2. **Single-line control flow**: Comments like `# try: do_something()` and `# except Exception as e: handle(e)` where the entire statement fits on one line after the colon are not detected.

### Requirements

Update the existing ERA001 commented-out code detection to recognize the two additional categories described above.

1. **New patterns to detect:**
- `# case 1:` and `# case 1: print()` — commented-out `case` clauses (both standalone and with code after the colon)
- `# try: get(1, 2, 3)` — single-line `try` with a function call or expression after the colon
- `# else: print()` — single-line `else` with code after the colon
- `# except: print()` and `# except Exception as e: print(e)` — both bare `except:` and typed except, with code after the colon
- `# finally: close_handle()` — single-line `finally` with code after the colon

2. **False positive avoidance — must NOT match:**
- `# try: use cache` — natural language after the colon, not a function call or expression
- `# else: we should return` — natural language
- `# in that case:` — natural language containing the word "case", not a `case` keyword in match/case context
- `# call function except: without cache` — natural language containing "except" within a sentence

The key heuristic for single-line forms is that content after the colon should look like executable Python (function calls, expressions), not natural language. Multi-line variants (just the keyword and colon, no trailing code) must continue to be detected as before.

---

## Target 4: Unnecessary Iterable Allocation for First Element (Pop Variant)

The existing `RUF015` rule detects patterns like `list(x)[0]` where an entire iterable is allocated just to access the first element, and suggests `next(iter(x))` instead. We plan to extend this rule to also catch the `.pop(0)` variant.

### Requirements

Extend the existing `RUF015` rule's detection to also catch the `.pop(0)` variant.

1. **Currently detected patterns (must continue to work):**
- `list(x)[0]`, `tuple(x)[0]`, `[i for i in x][0]`, `list(i for i in x)[0]`

2. **New patterns to detect:**
- `list(x).pop(0)`, `[i for i in x].pop(0)`, `list(i for i in x).pop(0)`

For the `.pop(0)` case, only flag when:
- The method called is `pop`
- Exactly one argument is passed: the integer literal `0`
- The receiver is a `list(...)` call or list comprehension (note: `tuple` is excluded here because `tuple` has no `.pop()` method)

The diagnostic and suggested fix should be the same as for the subscript case.

---

## Target 5: Native Literal Simplification for Unary Operators

The `UP018` rule flags unnecessary `int()`, `float()`, `str()`, `bytes()`, and `bool()` calls wrapping literal values (e.g., `int(1)` → `1`). Currently it only detects direct literals, but misses cases where the literal has a unary operator: `int(+1)`, `int(-1)`, `float(+1.0)`, `float(-1.0)`.

### Requirements

Extend the existing `UP018` rule to also handle cases where the literal argument has a unary operator.

1. **Currently detected (must continue to work):** `int(1)`, `float(1.0)`, `str("hello")`, `bytes(b"hello")`, `bool(True)`

2. **New patterns to detect:**
- `int(+1)` → simplify to `+1`
- `int(-1)` → simplify to `-1`
- `float(+1.0)` → simplify to `+1.0`
- `float(-1.0)` → simplify to `-1.0`

Only unary `+` and `-` applied to number literals should be matched. Other unary operators (like `~`) or non-number operands should not trigger the rule.

---

## Target 6: Condensed Dummy Body Formatting

Functions and classes whose entire body is the ellipsis literal (`...`) currently occupy two lines in the formatter output. The new 2024 style collapses these onto a single line, reducing vertical noise in protocol definitions, overload signatures, and stub files.

### Requirements

Update the formatter so that functions, async functions, and classes whose entire body is the ellipsis literal (`...`) have the body rendered on the same line as the signature:

```python
# Before (current style):
class Empty:
    ...

@overload
def f(x: int) -> int:
    ...

# After (new style):
class Empty: ...

@overload
def f(x: int) -> int: ...
```

Additional formatting rules for dummy bodies:
- `@overload` decorated functions with dummy bodies may omit the blank line between consecutive overload signatures
- Protocol class methods with dummy bodies should also be inlined
- Regular (non-overload) top-level functions with dummy bodies should still have blank lines between them

This change applies to the default (non-preview) formatting mode and should produce stable output (formatting already-formatted code should be idempotent).

---

## Completion Criteria

- All new lint rules produce correct diagnostics when run with `--preview` mode enabled
- Enhanced rules detect the expanded set of patterns while maintaining backward compatibility with previously-detected patterns
- The formatter produces stable, idempotent output for dummy-body constructs
- All changes are wired into the existing checker infrastructure following the established rule registration pattern
- Existing tests continue to pass (no regressions in previously-supported patterns)
