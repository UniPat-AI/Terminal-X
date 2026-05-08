Extend `buildvault` with three new commands: `lock`, `check`, and `lock-diff`. These commands enable teams to capture a "known good" state of all build artifacts with full provenance metadata, verify that the current source state still reproduces that exact state with detailed change analysis, and compare two lockfile snapshots.

## New Command: `buildvault lock <manifest_path>`

Build all targets (using cache if available, same behavior as `build`), then output a lockfile JSON to stdout.

Lockfile format (compact JSON, one line):

```json
{"version":1,"created":"2024-01-15T10:30:00Z","targets":{"target-name":{"fingerprint":"abcd...","output_hash":"ef01...","source_hashes":{"src/foo.c":"1111..."},"dep_fingerprints":{"dep-name":"5555..."},"env_values":{"CC_VERSION":"12.3"},"compiler":"gcc","flags":["-O2"]}}}
```

Field definitions:

- `version`: always the integer `1`.
- `created`: the current UTC timestamp in RFC3339 format.
- Each target entry (keyed by target name) includes:
  - `fingerprint`: the input fingerprint (same as computed during build).
  - `output_hash`: the SHA-256 hex digest of the built artifact.
  - `source_hashes`: a map from each source file path (as listed in the manifest) to its SHA-256 hex digest.
  - `dep_fingerprints`: a map from each direct dependency name to that dependency's input fingerprint. Empty map `{}` if the target has no dependencies.
  - `env_values`: a map from each environment variable name in `env_capture` to its current value (empty string if unset). Empty map `{}` if the target has no `env_capture` entries.
  - `compiler`: the compiler string from the manifest.
  - `flags`: the flags array from the manifest (preserving manifest order).
- The `lock` command prints the same stderr progress messages as `build` (`[cache hit]`, `[building]`, `[stored]`).
- On build failure, behavior is the same as `build`: print `[failed] <name>: <detail>` and exit 1.

## New Command: `buildvault check <manifest_path> --lockfile <lockfile_path>`

Build all targets (using cache if available), then compare the current state against the lockfile. Produce a detailed change analysis.

Print one line of JSON to stdout:

```json
{"all_match":true,"targets":[{"name":"target-name","fingerprint_match":true,"output_match":true,"change_reasons":[],"impacted_by":[]}]}
```

Field definitions:

- `all_match`: `true` only if every target matches on both fingerprint and output hash.
- `targets`: array of target results in topological build order.
- For each target:
  - `name`: the target name.
  - `fingerprint_match`: `true` if the current fingerprint equals the lockfile's fingerprint for this target.
  - `output_match`: `true` if the current output hash equals the lockfile's output hash for this target.
  - `change_reasons`: a sorted array of strings explaining WHY this target's fingerprint changed. Possible values (each included only if the condition is true):
    - `"compiler_changed"`: the current compiler string differs from the lockfile's `compiler` for this target.
    - `"dep_changed"`: at least one direct dependency's current fingerprint differs from the lockfile's `dep_fingerprints` entry, OR a dependency exists in the current manifest but not in the lockfile's `dep_fingerprints`, OR a dependency exists in the lockfile's `dep_fingerprints` but not in the current manifest.
    - `"env_changed"`: at least one captured environment variable's current value differs from the lockfile's `env_values` entry, OR an env var exists in the current `env_capture` but not in the lockfile's `env_values`, OR an env var exists in the lockfile's `env_values` but not in the current `env_capture`.
    - `"flags_changed"`: the current flags array differs from the lockfile's `flags` (order-sensitive comparison).
    - `"source_changed"`: at least one source file's current SHA-256 hash differs from the lockfile's `source_hashes` entry, OR a source file exists in the current manifest but not in the lockfile's `source_hashes`, OR a source file exists in the lockfile's `source_hashes` but not in the current manifest.
    Empty array `[]` if the fingerprint matches.
  - `impacted_by`: a sorted array of dependency names (strings) that have changed and transitively caused this target's fingerprint to change. If this target's `fingerprint_match` is `true`, `impacted_by` must be the empty array `[]`, even when one of its dependencies has its own changed fingerprint but the dependency output hash used by this target did not change. If this target's `fingerprint_match` is `false`, a dependency D appears in this target T's `impacted_by` when: (a) D is a direct or transitive dependency of T, and (b) D's own fingerprint does not match the lockfile's fingerprint for D. Empty array `[]` if no upstream dependency caused this target's fingerprint change.

- If the lockfile does not contain an entry for a target, that target's `fingerprint_match` and `output_match` are both `false`, `change_reasons` is `["new_target"]`, and `impacted_by` lists all direct and transitive dependencies that are also not in the lockfile (sorted alphabetically, may be empty).

## New Command: `buildvault lock-diff <lockfile_a_path> <lockfile_b_path>`

Compare two lockfiles without building anything. No compilation is performed.

Print one line of JSON to stdout:

```json
{"added":["name"],"removed":["name"],"changed":[{"name":"...","reasons":["source_changed"],"impacted_by":["dep"]}],"unchanged":["name"]}
```

Field definitions:

- `added`: sorted array of target names present in lockfile B but not in lockfile A.
- `removed`: sorted array of target names present in lockfile A but not in lockfile B.
- `changed`: array of targets present in both lockfiles whose fingerprint differs. Each entry has:
  - `name`: the target name.
  - `reasons`: a sorted array of change reason strings, using the same categories as `check` (`source_changed`, `dep_changed`, `env_changed`, `compiler_changed`, `flags_changed`). Determined by comparing the provenance fields between lockfile A and lockfile B (same comparison logic as `check`).
  - `impacted_by`: a sorted array of dependency names whose fingerprints differ between the two lockfiles AND that are direct or transitive dependencies of this target (using the dependency structure from lockfile B's `dep_fingerprints`). To compute transitive dependencies from a lockfile, follow the `dep_fingerprints` keys recursively.
- `unchanged`: sorted array of target names present in both lockfiles with identical fingerprints.
- The `changed` array is sorted alphabetically by target name.

## Error Handling for New Commands

- Invalid lockfile JSON: exit 1, stderr: `error: invalid lockfile: <parse_error_detail>`
- Lockfile file not found: exit 1, stderr: `error: lockfile not found: <path>`
- For `lock-diff`, if either lockfile has invalid JSON or is not found, the same error handling applies (check A first, then B).
- All other manifest-related errors (invalid JSON, missing file, duplicate names, cycles, etc.) behave identically to existing commands.

## Existing Commands

All existing commands (`build`, `verify`, `inspect`, `audit`, `gc`) retain their exact behavior from the previous round. No changes to their input formats, output formats, or error handling.
