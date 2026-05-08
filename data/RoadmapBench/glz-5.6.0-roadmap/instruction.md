# Compile-Time JSON Serialization Library Development Roadmap

## Overview

This library is a high-performance, header-only C++ JSON serialization framework that leverages modern C++ reflection (C++23) to provide zero-overhead, compile-time JSON reading and writing. Its development focuses on expanding the library's flexibility in key naming conventions, improving variant parsing intelligence, and enriching the JSON schema generation capabilities.

---

## Goals

Our primary goal for this release is to introduce **compile-time key transformers** — a system of naming convention converters that allow users to automatically transform struct field names during JSON serialization and deserialization. C++ structs conventionally use `snake_case` for member names, but JSON APIs often require `camelCase`, `PascalCase`, or other conventions. By providing a zero-overhead, inheritance-based mechanism for key renaming, we eliminate the need for manual `glz::meta` field-by-field mappings in most cases.

In parallel, we plan to improve **variant parsing intelligence**: when multiple object types in a `std::variant` have overlapping fields, the library should automatically select the most specific (smallest) matching type rather than failing with an error. This resolves a common pain point in progressive detail patterns and API versioning.

Additionally, two independent improvements are ready to land: (1) direct struct-to-`json_t` assignment, enabling users to assign C++ structs into a generic JSON document tree without manual serialization steps; and (2) enhanced JSON schema generation that automatically includes `title` and `required` fields, with a new customization point for per-type control over which fields are marked as required.

The following capabilities are planned for this release:

- **Target 1: Key Transformers** — Compile-time naming convention converters for automatic JSON key renaming
- **Target 2: Ambiguous Variant Resolution** — Intelligent smallest-object selection when multiple variant types match
- **Target 3: json_t Struct Assignment** — Direct assignment of C++ structs to the generic JSON document type
- **Target 4: JSON Schema Title and Required Fields** — Automatic title and required field generation in JSON schemas

---

## Target 1: Key Transformers

C++ struct member names conventionally use `snake_case`, but JSON APIs frequently require different naming conventions (`camelCase` for JavaScript APIs, `PascalCase` for .NET, `SCREAMING_SNAKE_CASE` for constants, etc.). Currently, users must manually specify renamed keys for every field in their `glz::meta` specialization. We plan to introduce a system of compile-time key transformers that automatically convert all field names according to a chosen naming convention.

The system has two layers: (1) standalone `constexpr` conversion functions that can be used anywhere, and (2) struct wrappers designed for inheritance-based integration with the existing `glz::meta` specialization mechanism. When a user's `glz::meta<T>` inherits from one of these transformer structs, all JSON keys for that type are automatically transformed during both serialization (`write_json`) and deserialization (`read_json`).

For example, a struct with `snake_case` members like `user_id` and `first_name` would automatically serialize to `{"userId":123,"firstName":"John"}` when its meta specialization inherits from the camelCase transformer.

### Requirements

1. **Conversion functions** — Eight `constexpr` free functions in namespace `glz`, each taking a `std::string_view` and returning `std::string`. They should be declared in a new header `include/glaze/util/key_transformers.hpp` and made available through the main `glaze.hpp` include:

   - `to_camel_case`: converts `snake_case` to `camelCase`. Underscores are removed and the following character is uppercased. Leading underscores uppercase the next character. Trailing underscores are dropped. Consecutive underscores collapse (only one capitalize).
     - `"hello_world"` → `"helloWorld"`, `"_leading_underscore"` → `"LeadingUnderscore"`, `"trailing_underscore_"` → `"trailingUnderscore"`, `"multiple___underscores"` → `"multipleUnderscores"`

   - `to_pascal_case`: converts `snake_case` to `PascalCase`. Like camelCase but the first character is always uppercased.
     - `"hello_world"` → `"HelloWorld"`, `"single"` → `"Single"`

   - `to_snake_case`: converts `camelCase` or `PascalCase` to `snake_case`. Inserts underscores before uppercase-to-lowercase transitions, handling acronyms by treating consecutive uppercase runs as a single word until the last character before a lowercase.
     - `"helloWorld"` → `"hello_world"`, `"XMLParser"` → `"xml_parser"`, `"IOSpeed"` → `"io_speed"`, `"HTTPSConnection"` → `"https_connection"`, `"getHTTPResponseCode"` → `"get_http_response_code"`, `"UPPERCASE"` → `"uppercase"`

   - `to_screaming_snake_case`: converts any case to `SCREAMING_SNAKE_CASE`. Same word-boundary detection as `to_snake_case`, but output is all uppercase with underscore separators.
     - `"helloWorld"` → `"HELLO_WORLD"`, `"hello_world"` → `"HELLO_WORLD"`, `"XMLParser"` → `"XML_PARSER"`

   - `to_kebab_case`: converts any case to `kebab-case`. Same word-boundary detection, but uses hyphens instead of underscores, output is lowercase.
     - `"helloWorld"` → `"hello-world"`, `"hello_world"` → `"hello-world"`, `"XMLParser"` → `"xml-parser"`

   - `to_screaming_kebab_case`: converts any case to `SCREAMING-KEBAB-CASE`. Same word-boundary detection, uses hyphens, output is uppercase.
     - `"helloWorld"` → `"HELLO-WORLD"`, `"hello_world"` → `"HELLO-WORLD"`

   - `to_lower_case`: simple lowercasing of all characters.
     - `"HelloWorld"` → `"helloworld"`, `"123ABC"` → `"123abc"`

   - `to_upper_case`: simple uppercasing of all characters.
     - `"HelloWorld"` → `"HELLOWORLD"`, `"123abc"` → `"123ABC"`

   Digits are treated as lowercase characters for word-boundary detection. In `to_snake_case` and related functions, an uppercase letter immediately following a digit starts a new word. In `to_camel_case`/`to_pascal_case`, a digit following an underscore is passed through as-is (digits cannot be uppercased).
     - `to_camel_case("variable_1")` → `"variable1"`, `to_camel_case("test_2_value")` → `"test2Value"`
     - `to_snake_case("variable1")` → `"variable1"`, `to_snake_case("test2Value")` → `"test2_value"`

   All functions must handle empty strings (returning empty) and single characters correctly. Single character examples: `to_camel_case("a")` → `"a"`, `to_pascal_case("a")` → `"A"`, `to_snake_case("A")` → `"a"`, `to_kebab_case("A")` → `"a"`.

2. **Struct wrappers for meta inheritance** — Eight structs in namespace `glz` (same header), each providing a `static constexpr std::string rename_key(const auto key)` method that delegates to the corresponding conversion function:
   - `glz::camel_case`, `glz::pascal_case`, `glz::snake_case`, `glz::screaming_snake_case`, `glz::kebab_case`, `glz::screaming_kebab_case`, `glz::lower_case`, `glz::upper_case`

   When `glz::meta<T>` inherits from one of these structs, the library's reflection system should detect the `rename_key` method and use it to transform all JSON keys at compile time for both `write_json` and `read_json`.

3. **Helper utilities** — The header should also provide basic `constexpr` character classification/conversion helpers used by the transformers: `ascii_toupper(char)`, `ascii_tolower(char)`, `is_upper(char)`, `is_lower(char)`, `is_digit(char)`, `is_alpha(char)`, `is_alnum(char)`.

---

## Target 2: Ambiguous Variant Resolution

When deserializing JSON into a `std::variant` containing multiple object types, the library scans the JSON keys to determine which variant alternative matches. Previously, if multiple types had overlapping fields (e.g., one type being a subset of another), the parser failed with `error_code::no_matching_variant_type`. This was problematic for common patterns like progressive detail levels (`BasicInfo` → `DetailedInfo` → `FullInfo`), API versioning, and optional field patterns.

We plan to resolve this by implementing a "smallest object wins" heuristic: when multiple object types in a variant match all their required fields, the type with the minimum number of reflected fields is automatically selected. This ensures the most specific type is chosen — if a JSON object only has fields `{"name": "Alice"}` and both `PersonBasic{name}` and `PersonFull{name, age, height}` match, `PersonBasic` is selected because its field count is smallest.

### Requirements

1. **Smallest object selection** — During JSON parsing of a variant with multiple object alternatives, when multiple types match the incoming JSON keys, automatically select the variant alternative with the fewest fields. This applies only when there are 2 or more object types (including nullable objects like `std::optional<ObjType>`) in the variant.

2. **Behavior specifics**:
   - The selection considers all currently matching ("possible") types after scanning all JSON keys
   - If no types match, the existing `error_code::no_matching_variant_type` error is preserved
   - If exactly one type matches, it is selected as before (no change in behavior)
   - For nullable wrappers (`std::optional<T>`, `std::unique_ptr<T>`, `std::shared_ptr<T>`), the field count of the wrapped type `T` is used
   - Non-object types in the variant (e.g., primitive types, strings) do not participate in the smallest-object comparison and should not be selected over object types
   - The field count used for comparison is always the total number of reflected fields for the type, regardless of how many fields appear in the JSON. Types where all fields are `std::optional` always remain matching candidates (they can accept any object JSON including `{}`). When no type has exactly zero fields, the smallest-wins heuristic still applies among all matching types.

3. **Supported patterns**:
   - Subset fields: `{value}` matches `SwitchBlock{value}` over `PDataBlock{p_id, value}`
   - Progressive detail: one field → `PersonBasic`, two fields → `PersonWithAge`, three fields → `PersonFull`
   - Vectors of variants: each element is independently resolved
   - Empty objects: `{}` matches the type with the fewest reflected fields (zero fields if one exists, otherwise the smallest matching type)
   - Types with `std::optional` fields, `std::map`, `std::vector` members
   - Types with explicit `glz::meta` specializations
   - Round-trip preservation: write then read back preserves the correct type

---

## Target 3: json_t Struct Assignment

The `glz::json_t` type represents a generic JSON document tree (objects, arrays, strings, numbers, booleans, null). Currently, users can assign primitive types and containers directly, but assigning a C++ struct requires manually serializing it first. We plan to add a templated `operator=` that allows any glaze-serializable struct to be directly assigned to a `json_t` node.

### Requirements

1. **Templated operator=** on `json_t` — Add a new assignment operator that accepts any type `T` satisfying all of:
   - `T` is not one of the types already handled by existing `operator=` overloads: `json_t`, `std::nullptr_t`, `double`, `bool`, `std::string`, `std::string_view`, `const char*`, `json_t::array_t`, `json_t::object_t`, or any integer type
   - `T` is serializable by glaze (i.e., `write_json(std::declval<T>())` is well-formed)

2. **Behavior**: The operator converts the struct into its JSON representation and stores it as a `json_t` tree. Returns `*this`.

3. **Usage**: After assignment, the `json_t` node contains the full nested structure of the struct, accessible via the existing `operator[]` path navigation. For example:
   - Given `struct Thing { int value1; std::string value2; };` and `Thing t{42, "hello"};`
   - `json["key"] = t;` makes `json["key"]["value1"]` accessible as a number and `json["key"]["value2"]` as a string
   - Works with nested structs, vectors, and other serializable members

---

## Target 4: JSON Schema Title and Required Fields

The library can generate JSON schemas from C++ types via `write_json_schema<T>()`. Currently, the generated schema lacks `title` and `required` fields, which are important for documentation and validation tooling. We plan to enhance schema generation to automatically include the reflected type name as `title` and mark non-nullable fields as `required`, with a new per-type customization point.

### Requirements

1. **Title field** — The top-level schema object should include a `"title"` field set to the reflected type name (`name_v<T>`). For example, a struct named `Thing` produces `"title":"Thing"` in its schema, and `std::monostate` produces `"title":"std::monostate"`.

2. **Required fields** — For object types, the schema should include a `"required"` array listing all field keys that are mandatory. The default logic: a field is required if the `error_on_missing_keys` option is true AND the field's value type is not nullable (not `std::optional` or similar). If `error_on_missing_keys` is false, no `required` array is emitted (unless a custom `requires_key` overrides this).

3. **Custom `requires_key` customization point** — Users can override the default required-field logic on a per-type basis by defining a static `requires_key(std::string_view key, bool is_nullable) -> bool` method in their `glz::meta<T>` specialization. When present, this method is called for each field during schema generation to determine whether it appears in the `required` array. When absent, the default logic from Req 2 applies.

4. **Schema integration** — For object types, the schema generator should evaluate each field for required-ness using the customization point described above, and collect matching field keys into the `required` array of the generated schema.

---

## Completion Criteria

- All new functions, structs, and headers are correctly placed and includable
- Key transformer functions produce correct output for all documented naming conventions
- Variant parsing correctly selects the smallest matching type for ambiguous cases
- json_t struct assignment works for simple, nested, and collection-containing structs
- JSON schema generation includes title and required fields with correct semantics
- Existing APIs remain unchanged (backward compatibility)
