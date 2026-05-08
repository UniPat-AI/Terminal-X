# High-Performance Serialization Library Development Roadmap

## Overview

This library is a high-performance, header-only C++ serialization framework supporting JSON, BEVE, CSV, and TOML formats. It leverages C++23 compile-time reflection to automatically serialize and deserialize aggregate structs, and provides a `glz::meta<T>` specialization mechanism for fine-grained control over serialization behavior.

---

## Goals

Our primary goal for this release is to introduce a **reflection modification system** (`glz::meta<T>::modify`) that lets users rename fields, add aliases, and attach computed accessors without re-declaring the full object metadata. This is the single largest architectural addition — it threads through the reflection, serialization, and schema generation layers, and subsequent features integrate with it.

Alongside the reflection work, we plan to add **aggregate-level post-deserialization validation** (`self_constraint`) that runs after all members have been populated, enabling cross-field business rules. We are also introducing an **array wrapper** (`as_array`) that serializes aggregate members as positional JSON arrays while keeping struct storage, and **renaming the dynamically-typed container** from its legacy name to `generic` with richer helper methods.

Independent of the core reflection changes, we are landing several **CSV format improvements**: a skip-value mechanism for ignoring unwanted columns/rows, first-class `char` type support, and fixes for signed-integer minimum parsing and named enum handling. We are also changing the default JSON write behavior to **automatically exclude member function pointers** from serialized output, since they cannot produce meaningful values.

The following capabilities are planned for this release:

- **Target 1: Modify Reflection** — Allow partial metadata overlays that rename, alias, or extend reflected fields without full redeclaration
- **Target 2: Self Constraints** — Validate aggregate invariants after deserialization completes, with friendly error messages
- **Target 3: Array Wrapper for Struct Members** — Serialize nested struct members as positional JSON arrays
- **Target 4: Generic Dynamic Container** — Replace the legacy dynamically-typed JSON container with a cleaner name and richer API
- **Target 5: CSV Format Enhancements** — Add skip-value support, char-type parsing, and fix signed-integer and named-enum handling
- **Target 6: Member Function Exclusion** — Automatically skip member function pointers during serialization

---

## Target 1: Modify Reflection

The current metadata system requires users to declare the complete `glz::meta<T>::value` tuple if they want any customization — even renaming a single field means redeclaring every field. This is fragile and verbose for types with many members.

We plan to introduce `glz::meta<T>::modify`, a partial overlay that operates on the automatically-reflected member set. Users provide only the entries they want to change (renames, aliases, computed accessors), and the library merges them with the auto-reflected base at compile time. A type with `modify` defined should satisfy the `glz::glaze_object_t` concept and not satisfy `glz::reflectable`.

A typical use case: given a struct with fields `x` and `y`, the user declares `modify` with `("renamed_x", &T::x, "x_alias", [](auto& self) -> auto& { return self.x; }, "alias_y", [](auto& self) -> auto& { return self.y; })`. Serializing would produce keys `"renamed_x"`, `"y"`, `"x_alias"`, `"alias_y"` — the first entry renames the base field, and the lambda entries add extra alias keys.

### Requirements

1. **`glz::meta<T>::modify` declaration** — A constexpr member of `glz::meta<T>` that accepts the same `glz::object(...)` syntax as `value`, but instead of replacing the reflected fields, it overlays on top of them.
   - Each entry in the modify tuple is either a **member pointer** (e.g., `&T::x`) or a **lambda accessor** (e.g., `[](auto& self) -> auto& { return self.x; }`).
   - An entry preceded by a string key renames that field or adds an alias under the given key.
   - A bare member pointer (without a preceding string key) uses the member's reflected name.
   - The overlay merges entries into the base reflected set: if the entry targets an existing base member (by pointer or by key), it **replaces** that base entry's key; if it targets no existing base member (e.g., a lambda accessor with a new key), it is **appended** as an extra entry after all base entries.

2. **Concepts** — Three new concepts must be provided (importable from the core meta header):
   - `glz::local_modify_t<T>` — true when `T::glaze::modify` exists
   - `glz::global_modify_t<T>` — true when `glz::meta<T>::modify` exists
   - `glz::modify_t<T>` — true when either of the above holds
   - A type satisfying `modify_t` should also satisfy `glz::glaze_t` (the glaze-enabled concept).

3. **Serialization behavior** — When writing JSON for a type with `modify`:
   - Base fields appear first (in reflected order), with their keys potentially renamed by `modify` entries.
   - Extra entries (those not matching any base member) appear after the base fields, in the order declared in the modify tuple.
   - Alias entries (lambdas referencing the same underlying member as a base entry) serialize the same value under a different key.

4. **Deserialization behavior** — When reading JSON for a type with `modify`:
   - All keys (original, renamed, and alias) are accepted during parsing.
   - When multiple keys map to the same underlying member (e.g., `"renamed_x"` and `"x_alias"` both target `x`), the **last key encountered in the JSON input** wins (i.e., later keys overwrite earlier ones).

5. **JSON Schema** — `glz::write_json_schema<T>()` must reflect the modify overlay: renamed keys replace the original field names, and extra/alias keys appear in the schema. The original field name should not appear if it was renamed.

6. **Partial write** — `glz::write_json<partial>(value, buffer)` with JSON pointer paths must work with the modified key names (e.g., `"/renamed_x"` rather than `"/x"`).

---

## Target 2: Self Constraints

Per-field constraints (via `read_constraint`) validate individual members as they are parsed, but some business rules depend on **combinations** of fields — for example, "if name starts with 'A', age must be > 10". These cannot be expressed until the entire object has been deserialized.

We plan to introduce `glz::self_constraint`, a mechanism that attaches a validation lambda to the aggregate itself. The lambda runs once all members have been populated; if it returns `false`, deserialization fails with `error_code::constraint_violated` and a user-supplied diagnostic message.

A typical use case: define a constexpr lambda that checks multiple fields (e.g., password length ≥ 12 and matches confirmation), attach it as `glz::meta<T>::self_constraint = glz::self_constraint<lambda, "message">`, and any `glz::read_json` call that violates the constraint will return `error_code::constraint_violated` with the message accessible via `glz::format_error`.

### Requirements

1. **`glz::self_constraint<Constraint, Message>`** — A constexpr variable template (declared in `include/glaze/core/constraint.hpp`) that produces a callable wrapping the constraint lambda and message.
   - `Constraint` is a constexpr-capable callable that accepts the aggregate type by `const T&` (or `T&`) and returns `bool` (true = valid).
   - `Message` is a `glz::string_literal` providing the error message.

2. **`glz::meta<T>::self_constraint`** — A `static constexpr auto` member of `glz::meta<T>` that stores the result of `glz::self_constraint<...>`.

3. **Deserialization integration** — After all members of `T` are successfully parsed, the self constraint lambda is invoked:
   - If it returns `true`, deserialization succeeds normally.
   - If it returns `false`, the context error is set to `glz::error_code::constraint_violated`, and the custom error message is set to the provided `Message` string.
   - The constraint runs regardless of the order of keys in the input JSON.

4. **Error reporting** — `glz::format_error(ec, buffer)` must include the constraint's message string in its output.

---

## Target 3: Array Wrapper for Struct Members

When a struct is nested inside another, it normally serializes as a JSON object with named keys. In some protocols (e.g., CSV-like row data embedded in JSON), it is more natural to serialize the nested struct as a **positional array** — each field maps to an array element by position rather than by name.

We plan to introduce `glz::as_array<&T::member>`, a wrapper usable inside `glz::meta<T>::value` declarations that tells the serializer to treat the designated member as a positional array.

A typical use case: given an outer struct with `id` and `person` fields where `person` is a struct with `name`, `surname`, `city`, `street`, the JSON representation would be `{"id": 1, "person": ["Joe", "Doe", "London", "Chamber St"]}`.

### Requirements

1. **`glz::as_array<&T::member>`** — A constexpr variable template (declared in the core common header) that produces a callable. When invoked with the parent struct, it returns an `as_array_wrapper<Member>` wrapping the designated member.

2. **`glz::as_array_wrapper<T>`** — A final struct template with:
   - `static constexpr auto glaze_reflect = false;`
   - A reference member `T& value;`

3. **Usage in `glz::meta`** — The wrapper is placed in the `glz::object(...)` value tuple in place of a direct member pointer: `glz::object("id", &T::id, "person", glz::as_array<&T::person>)`.

4. **Serialization** — When writing JSON, the wrapped member is serialized as a JSON array (elements in declared field order).

5. **Deserialization** — When reading JSON, a JSON array is mapped positionally to the wrapped struct's fields.

---

## Target 4: Generic Dynamic Container

The library provides a dynamically-typed JSON value container that can hold null, number, string, boolean, array, or object data. Its current name (`json_t`) is a legacy artifact that does not reflect its use across multiple formats. We plan to rename it to `generic` and add convenience helper methods.

### Requirements

1. **`glz::generic`** — The renamed struct (declared in `include/glaze/json/generic.hpp`) replaces the former `json_t`. It must be importable via `#include "glaze/json/generic.hpp"` and also via the umbrella `#include "glaze/json.hpp"`.

2. **Type aliases** — The struct provides:
   - `array_t` = `std::vector<generic>`
   - `object_t` = `std::map<std::string, generic, std::less<>>`
   - `null_t` = `std::nullptr_t`
   - `val_t` = `std::variant<null_t, double, std::string, bool, array_t, object_t>`
   - A `val_t data{}` member.

3. **Type query methods** — The following `[[nodiscard]] bool` methods with `const noexcept` qualification:
   - `is_array()`, `is_object()`, `is_number()`, `is_string()`, `is_boolean()`, `is_null()`

4. **Free functions** — Corresponding free functions in namespace `glz`: `is_array(const generic&)`, `is_object(...)`, `is_number(...)`, `is_string(...)`, `is_boolean(...)`, `is_null(...)`.

5. **Accessors** — Template methods `get<T>()`, `get_if<T>()`, `as<T>()`, `holds<T>()` matching the `std::variant` access patterns. Typed convenience accessors: `get_array()`, `get_object()`, `get_number()`, `get_string()`, `get_boolean()`.

6. **Container operations** — `empty()` returns true for empty objects, arrays, strings, and null. `size()` returns the count of items (for objects/arrays) or the string length.

7. **Operator overloads** — `operator[]` for integral index (array access) and string-like key (object access, auto-creates object from null on non-const access). Assignment operators for null, double, integers (stored as double), string types, bool, array_t, object_t.

8. **Initializer-list constructors** — Construction from `std::initializer_list<std::pair<const char*, generic>>` (object) and `std::initializer_list<generic>` (array).

9. **`dump()` method** — Returns `expected<std::string, error_ctx>` containing the JSON serialization.

10. **Backward compatibility** — A deprecated alias `using json_t = generic;` must be provided in the same header.

11. **Meta specialization** — `glz::meta<glz::generic>` with `name = "glz::generic"` and `value = &T::data`.

---

## Target 5: CSV Format Enhancements

The CSV reader currently lacks support for skipping unwanted columns, parsing single-character fields, and has bugs with signed integer minimum values and named enum deserialization.

### Requirements

1. **`glz::skip` support in CSV** — When `glz::skip{}` appears in a `glz::meta<T>::value` declaration, the corresponding CSV column (in column-wise mode) or row (in row-wise mode) should be silently consumed and discarded during parsing.
   - A `skip_value<CSV>` specialization must be provided (in `include/glaze/csv/skip.hpp`) that advances the iterator past the current field value without storing it.
   - Quoted fields (starting with `"`) must be correctly skipped, including escaped double-quotes (`""`).
   - Unquoted fields are skipped by advancing to the next delimiter (`,`, `\n`, `\r`).

2. **`char` type parsing in CSV** — The CSV reader must support `char` (and `char`-like) types as a first-class column type.
   - An unquoted single character (e.g., `A`) is read directly.
   - A quoted single character (e.g., `"A"`) is read by stripping the quotes.
   - A quoted escaped double-quote (`""""`) is read as the literal `"` character.
   - An empty field is read as the default-constructed `char` value (`'\0'`).
   - An unquoted multi-character field (e.g., `AB`) must produce `error_code::syntax_error`.
   - An unquoted numeric string (e.g., `65`) must produce `error_code::syntax_error` — it is not interpreted as an ASCII code.

3. **Signed integer minimum values** — CSV parsing of signed integer types must correctly handle their minimum values (e.g., `-128` for `int8_t`, `-2147483648` for `int32_t`). The current implementation fails for these edge cases.

4. **Named enum support in CSV** — CSV column-wise deserialization of enums with named values (declared via `glz::enumerate(...)`) must work correctly, reading the name strings and mapping them to the corresponding enum values.

---

## Target 6: Member Function Exclusion

When a `glz::meta<T>::value` tuple includes a member function pointer (e.g., `&T::get_description`), the serializer currently attempts to include it in the output, producing malformed JSON. Member function pointers cannot yield meaningful serialized values and should be excluded by default.

### Requirements

1. **Default behavior** — When serializing a type whose `glz::meta<T>::value` contains a member function pointer entry, that entry is **silently skipped** in the JSON output. No key or value is emitted for it.

2. **Opt-in legacy behavior** — A custom options struct extending `glz::opts` with a `bool write_member_functions = true` field can be passed to `glz::write<CustomOpts>(...)` to restore the old behavior (including the member function pointer entry in the output). Under this legacy mode, the entry's key and colon are written to the output, but the value portion is empty (the existing serializer for member function pointers is a no-op that writes zero bytes as the value). For example, a struct with `name = "test_item"` and a member function registered under key `"description"` would produce `{"name":"test_item","description":}` — note the absence of any value after the colon.

---

## Completion Criteria

- All new types, functions, and wrappers importable from their documented header paths
- Existing APIs remain unchanged (backward compatibility), except for the intentional `json_t` → `generic` rename (with deprecated alias)
- CSV skip, char parsing, signed-integer, and named-enum fixes all operational
- Member function pointers excluded from default serialization output
