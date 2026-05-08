# High-Performance Serialization Library Development Roadmap

## Overview

This library is a header-only C++ serialization framework designed for maximum throughput and minimal binary size. It uses compile-time reflection and template metaprogramming to generate optimized serializers and deserializers for JSON, binary (BEVE), and CBOR formats. Types are registered via `glz::meta` specializations, and all format-specific logic is dispatched at compile time.

---

## Goals

Our primary goal is to introduce a complete YAML 1.2 Core Schema reader and writer. All types that already have `glz::meta` specializations should work automatically with YAML — no additional boilerplate required. YAML will be a separate module (not included in the main umbrella header) to avoid unnecessary compile-time cost. This is the strategic centerpiece of this release, adding a fourth serialization format to the library's capabilities.

In parallel, we plan to extend `std::expected<T, E>` serialization support to the BEVE and CBOR binary formats. Currently, only JSON handles `std::expected`, and even JSON lacks support for the `std::expected<void, E>` specialization. We will address all three formats uniformly, using the same `{"unexpected": error}` encoding convention.

Additionally, we will improve the enum reflection hashing system. Enums with adversarial value distributions currently fail to compile when the perfect hash seed search is exhausted. We plan to introduce graceful fallback strategies so that all enums compile and serialize correctly, regardless of their value distributions.

The following capabilities are planned for this release:

- **Target 1: YAML 1.2 Support** — Add a full YAML reader and writer supporting block and flow styles, all scalar types, YAML Core Schema tags, and document markers
- **Target 2: `std::expected` Support Extension** — Extend `std::expected<T, E>` serialization to BEVE and CBOR formats, and add `std::expected<void, E>` handling to JSON
- **Target 3: Enum Hashing Improvements** — Add fallback hashing strategies and a fast path for two-element enums

---

## Target 1: YAML 1.2 Support

The library currently supports JSON, BEVE, and CBOR formats. Users working in DevOps, configuration management, and data pipeline contexts need YAML support without sacrificing the library's zero-boilerplate philosophy. Any type that can be serialized to JSON via `glz::meta` should also be serializable to YAML with no additional code.

This target adds a complete YAML 1.2 Core Schema implementation — both reading and writing — as a separate module. After implementation, a user can write `glz::write_yaml(obj, buffer)` to serialize any registered type to YAML, and `glz::read_yaml(obj, yaml_string)` to parse YAML back. YAML output should produce human-readable block-style mappings and sequences by default, with flow-style output available via configuration.

### Requirements

1. **Public header**: A new header `glaze/yaml.hpp` that includes all YAML functionality. This header must **not** be included by the main `glaze/glaze.hpp` header — users must explicitly include it to opt in.

2. **Configuration options**: A `glz::yaml::yaml_opts` struct in `glaze/yaml/opts.hpp` with these fields:
   - `uint32_t format` — set to the `YAML` format constant (add `inline constexpr uint32_t YAML = 450;` to `glaze/core/opts.hpp`, alongside the existing format constants)
   - `bool error_on_unknown_keys{true}` — when true, error on unrecognized keys during deserialization
   - `bool skip_null_members{true}` — when true, omit null/empty optional members from output
   - `uint8_t indent_width{2}` — number of spaces per indentation level for writing
   - `bool flow_style{false}` — when true, use flow style (compact inline) for collections instead of block style

3. **Write API** (all in `namespace glz`):
   - `write_yaml(T&& value, Buffer& buffer)` — serialize `value` into an existing buffer; returns `error_ctx`; accepts an optional template NTTP `Opts` defaulting to `yaml::yaml_opts{}`
   - `write_yaml(T&& value)` — serialize `value` and return `expected<std::string, error_ctx>`
   - `write_file_yaml(T&& value, sv file_path)` — serialize `value` to a file; returns `error_ctx`

4. **Read API** (all in `namespace glz`):
   - `read_yaml(T&& value, Buffer&& buffer)` — deserialize YAML content from `buffer` into `value`; returns `error_ctx`
   - `read_file_yaml(T&& value, sv file_path)` — read YAML from a file and deserialize into `value`; returns `error_ctx`

5. **Block style output**: By default (when `flow_style` is false), the writer should produce:
   - Mappings (structs and maps) as block mappings with `key: value` on separate lines, indented by `indent_width` spaces per level
   - Sequences (vectors, arrays, lists) as block sequences with `- item` on separate lines
   - Example: `struct {string name; int age; vector<string> tags}` with values `{"Alice", 30, {"dev", "musician"}}` should produce:
     ```
     name: Alice
     age: 30
     tags:
       - dev
       - musician
     ```

6. **Flow style output**: When `flow_style` is true, collections use inline notation:
   - Sequences: `[item1, item2, item3]`
   - Mappings: `{key1: val1, key2: val2}`

7. **Scalar reading**: The YAML reader must support:
   - **Double-quoted strings** with full escape sequence processing: `\n`, `\t`, `\r`, `\\`, `\"`, `\0`, `\a`, `\b`, `\e`, `\f`, `\v`, `\/`, `\x{HH}`, `\u{HHHH}`, `\U{HHHHHHHH}`, `\N` (next line U+0085), `\_` (NBSP U+00A0), `\L` (line separator U+2028), `\P` (paragraph separator U+2029), `\ ` (space)
   - **Single-quoted strings** where the only escape is `''` → `'` (all other characters including backslashes are preserved literally)
   - **Plain scalars** (unquoted) — terminated by context-dependent indicators

8. **Numeric literal support**: The reader must handle:
   - Hex integers: `0x1A2B` (case-insensitive digits)
   - Octal integers: `0o755`
   - Binary integers: `0b1010`
   - Underscores in numeric literals as visual separators (e.g., `1_000_000`, `0xFF_FF`), which should be ignored during parsing
   - Scientific notation: `1.5e10`, `-3.14e-2`
   - Special float values: `.inf`, `-.inf`, `.nan` (case-sensitive as shown)

9. **Boolean values**: The reader must accept all of: `true`, `false`, `True`, `False`, `TRUE`, `FALSE`, `yes`, `no`, `on`, `off` (writing always uses `true`/`false`)

10. **Null values**: The reader must accept `null`, `Null`, `NULL`, and `~` as null representations for `std::optional`, `std::shared_ptr`, `std::unique_ptr`, and `std::nullptr_t`

11. **YAML Core Schema tags**: Support these tags during reading to validate type expectations:
    - `!!str`, `!!int`, `!!float`, `!!bool`, `!!null`, `!!seq`, `!!map`
    - When a tag is present and mismatches the target C++ type (e.g., `!!int` on a string field), the reader should set an error
    - Verbatim tags like `!<tag:yaml.org,2002:str>` should also be recognized
    - Unknown or custom tags (e.g., `!!custom`, `!local_tag`) should produce an error

12. **Block scalars**: Support literal block (`|`) and folded block (`>`) with chomping modifiers:
    - `|` (literal): preserves newlines as-is
    - `>` (folded): replaces single newlines with spaces
    - Strip (`-`): remove all trailing newlines
    - Keep (`+`): preserve all trailing newlines

13. **Document markers**: Recognize `---` (document start) and `...` (document end) markers. Skip `---` at the beginning if present; stop parsing at `...`.

14. **Type support**: All types that work with JSON serialization must also work with YAML:
    - Structs with `glz::meta` specializations (including custom key names via meta)
    - `std::vector`, `std::deque`, `std::list`, `std::forward_list`, `std::set`, `std::unordered_set`
    - `std::array<T, N>`
    - `std::map`, `std::unordered_map` (including maps with non-string keys like `int`)
    - `std::optional`, `std::shared_ptr`, `std::unique_ptr` (nullable types)
    - `std::variant` (tries each alternative in order)
    - `std::tuple`, `std::pair` (`std::pair` is serialized as a single-entry mapping `{first: second}`, not as a sequence)
    - Enum types with `glz::meta` specializations
    - `char` and `unsigned char`

15. **Comments**: The reader should skip `#` comments (from `#` to end of line)

16. **Error handling**: On malformed input, set `error_ctx` with an appropriate error code. Specific error conditions:
    - Unterminated quoted strings
    - Invalid escape sequences in double-quoted strings
    - Type mismatches (e.g., trying to read an array into a struct, or vice versa)
    - Unclosed flow collection brackets (`[` without `]`, `{` without `}`)
    - Invalid numeric values for a numeric target type

17. **Unsupported features**: Anchors (`&`) and aliases (`*`) are not required. If the reader encounters `&` or `*` at anchor/alias positions, it should set an error indicating the feature is unsupported.

---

## Target 2: `std::expected` Support Extension

The library currently supports `std::expected<T, E>` in JSON serialization but lacks support for the `std::expected<void, E>` specialization, and has no `std::expected` support at all in the BEVE and CBOR binary formats. Users who use `std::expected` as an error-handling pattern need uniform serialization across all formats.

This target extends `std::expected` handling to cover `std::expected<void, E>` in JSON, and adds full `std::expected<T, E>` (including `void`) support to both BEVE and CBOR. After implementation, writing a `std::expected<void, int>` holding a value produces an empty container representation, and writing one in the error state produces `{"unexpected": error_value}`.

### Requirements

1. **JSON — `std::expected<void, E>` handling**:
   - Writing `std::expected<void, E>` that holds a value (engaged): produce `{}`
   - Writing `std::expected<void, E>` in error state: produce `{"unexpected": <error_value>}` (same convention as non-void expected)
   - Reading `{}` into `std::expected<void, E>`: set to the value (engaged) state
   - Reading `{"unexpected": <error_value>}` into `std::expected<void, E>`: set to error state with the parsed error value
   - Non-void `std::expected<T, E>` behavior must remain unchanged

2. **BEVE — `std::expected<T, E>` support** (new `from<BEVE, T>` and `to<BEVE, T>` specializations for `is_expected` types):
   - Writing engaged `std::expected<T, E>` where T is non-void: serialize the value directly
   - Writing engaged `std::expected<void, E>`: serialize as an empty BEVE object (object tag with zero entries)
   - Writing error state: serialize via the `{"unexpected": error}` object convention
   - Reading: recognize an object with a single `"unexpected"` key as the error wrapper; empty objects for void value types call `value.emplace()`; non-object data is parsed as the value type
   - The existing `nullable_t` serialization specialization must be constrained with `not is_expected<T>` to avoid ambiguity

3. **CBOR — `std::expected<T, E>` support** (new `from<CBOR, T>` and `to<CBOR, T>` specializations for `is_expected` types):
   - Same encoding semantics as BEVE: engaged values serialized directly (or as empty CBOR map for void), errors as `{"unexpected": error}` map
   - Reading: recognize a map with a single `"unexpected"` key as the error wrapper; empty maps for void value types call `value.emplace()`
   - The existing `nullable_t` serialization specialization must be constrained with `not is_expected<T>` to avoid ambiguity

---

## Target 3: Enum Hashing Improvements

The library's enum-to-string serialization relies on compile-time perfect hashing to map enum values to their string names. For enums with adversarial value distributions (e.g., values like `{0, 400000000}` that share common power-of-2 factors), the hash seed search can fail, causing a hard compilation error. Additionally, enums with exactly two values incur unnecessary overhead from the full hash table machinery.

This target introduces graceful fallback strategies when perfect hashing fails, and a specialized fast path for two-element enums. After implementation, all enums — regardless of value distribution — should compile and serialize correctly.

### Requirements

1. **Two-element fast path**: When an enum has exactly N=2 values, add a new `two_element` variant to the `int_hash_type` enum that avoids the full hash table machinery. Enums with two values must serialize and deserialize correctly, and `get_enum_name` must return the correct name or an empty string for unrecognized values.

2. **Small-enum fallback**: When the `modular_shifted` hash seed search fails and the enum has a small number of values (N ≤ 16), add a new `linear_search` variant to `int_hash_type` that provides correct lookup without requiring a perfect hash. All such enums must compile and serialize correctly.

3. **Large-enum fallback**: When the `modular_shifted` hash seed search fails and N > 16, add a new `binary_search` variant to `int_hash_type` that provides correct lookup for large enums. All such enums must compile and serialize correctly.

4. **Graceful compilation**: Enums with adversarial value distributions that previously caused compilation failures (due to exhausted hash seed search) must now compile and serialize correctly using the fallback strategies above.

5. **Bounds-check fix**: Standalone enum strings at the end of input (with no trailing characters after the closing quote) must be parsed correctly without out-of-bounds access. Currently, such inputs can cause incorrect behavior in the `length_range == 1` path.

6. **Variant ID hashing**: The same `two_element`, `linear_search`, and `binary_search` fallback logic must also be applied to the variant integer ID hashing path (used for discriminating `std::variant` alternatives by integer IDs).

---

## Completion Criteria

- All new YAML functions (`write_yaml`, `read_yaml`, `write_file_yaml`, `read_file_yaml`) are callable from user code after including `glaze/yaml.hpp`
- YAML supports all types that work with the existing JSON format
- `std::expected<T, E>` (including `void`) serializes and deserializes correctly in JSON, BEVE, and CBOR
- All enums compile and serialize correctly regardless of value distribution
- Existing APIs remain unchanged (backward compatibility)
