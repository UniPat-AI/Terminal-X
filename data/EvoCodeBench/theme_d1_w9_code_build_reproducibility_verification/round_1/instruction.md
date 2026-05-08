I need a deterministic build artifact verification tool called `buildvault` written in Go (the project skeleton with `go.mod` is already in `/app/`). This tool orchestrates compilation of multiple build targets defined in a JSON manifest, resolves inter-target dependencies, maintains a content-addressed artifact cache, and verifies that builds are reproducible. Here are the exact behavioral requirements:

## Manifest Format

The manifest is a JSON file with this structure:

```json
{
  "store_root": "./artifact_store",
  "targets": [
    {
      "name": "target-id",
      "sources": ["src/foo.c", "src/bar.c"],
      "compiler": "gcc",
      "flags": ["-O2", "-Wall"],
      "output": "foo",
      "deps": ["other-target"],
      "env_capture": ["CC_VERSION"]
    }
  ]
}
```

- `store_root` (string): path to the content-addressed artifact store directory. If relative, resolved against the manifest file's parent directory.
- `targets` (array): each element defines one build target.
  - `name` (string): unique identifier for the target.
  - `sources` (array of strings): source file paths relative to the manifest's directory.
  - `compiler` (string): compiler command to invoke (e.g., `gcc`, `g++`).
  - `flags` (array of strings): compilation flags.
  - `output` (string): output filename.
  - `deps` (array of strings, optional, default `[]`): names of other targets this target depends on.
  - `env_capture` (array of strings, optional, default `[]`): environment variable names whose values are included in the input fingerprint.

## Dependency Resolution

- When the manifest contains circular dependencies among targets, `buildvault` should exit with code 1 and print to stderr a line matching: `error: dependency cycle detected: X -> Y -> ... -> X` (showing one cycle, with node names joined by ` -> `).
- When a target's `deps` list references a target name not present in the manifest, exit with code 1 and print to stderr: `error: target '<name>' depends on unknown target '<dep>'`.
- When building, targets must be processed in a valid topological order: every dependency of a target is fully built before the target itself begins building.
- Diamond dependencies (e.g., A depends on B and C; both B and C depend on D) must be handled correctly — D is built exactly once, and its output hash is included in the fingerprints of both B and C.

## Input Fingerprinting

For each target, compute a deterministic SHA-256 input fingerprint by feeding the following data into a single hash computation, in this exact order:

1. For each source file in `sources`, sorted alphabetically by path: the raw file content bytes.
2. The `compiler` string, encoded as UTF-8 bytes.
3. For each flag in `flags`, sorted alphabetically: the flag string as UTF-8 bytes, followed by one newline byte (`0x0A`).
4. For each environment variable name in `env_capture`, sorted alphabetically by name: the string `KEY=VALUE\n` encoded as UTF-8, where `VALUE` is the current value of that environment variable (or empty string if unset).
5. For each direct dependency in `deps`, sorted alphabetically by target name: that dependency's **output artifact SHA-256 hash** as raw 32 bytes (not hex-encoded).

The resulting fingerprint is a 64-character lowercase hexadecimal string.

Note: step 5 means a target's fingerprint depends on the actual build outputs of its dependencies. The fingerprint can only be computed after all dependencies have been built.

## Content-Addressed Store Layout

```
<store_root>/
  objects/
    <fingerprint[0:2]>/
      <fingerprint>/
        artifact          # copy of the compiled output file
        metadata.json     # build metadata
```

`metadata.json` contains:

```json
{
  "name": "target-name",
  "fingerprint": "abcd1234...",
  "output_hash": "ef567890...",
  "compiler": "gcc",
  "flags": ["-O2"],
  "sources": ["src/foo.c"],
  "build_timestamp": "2024-01-15T10:30:00Z"
}
```

- `output_hash` is the SHA-256 hex digest of the output artifact file.
- `build_timestamp` is RFC3339 UTC.

## Commands

### `buildvault build <manifest_path>`

Build all targets in dependency order.

For each target, in topological order:
1. Compute its input fingerprint (after all deps are built).
2. If the store already has an entry at that fingerprint (directory `<store_root>/objects/<fp[:2]>/<fp>/` exists with `metadata.json`), print to stderr: `[cache hit] <name>` and use the stored `output_hash` for downstream fingerprint computation. Skip compilation.
3. Otherwise, print to stderr: `[building] <name>`, then execute the compilation command: `<compiler> <flags...> -o <output_path> <sources...>` where `<output_path>` is a path in a build scratch directory and `<sources...>` are the absolute paths to the source files.
4. On compilation failure: print to stderr `[failed] <name>: <error_detail>` and exit with code 1 immediately.
5. On success: compute the output artifact's SHA-256, store it in the content-addressed store, and print to stderr `[stored] <name> <fingerprint>`.

After all targets succeed, print exactly one line of JSON to stdout:

```json
{"targets":[{"name":"...","fingerprint":"...","output_hash":"...","cached":true}],"store_root":"..."}
```

- `store_root` is the absolute path to the store.
- Each target entry has `cached: true` if it was a cache hit, `false` if it was built fresh.

### `buildvault verify <manifest_path>`

Verify reproducibility by building all targets twice independently.

- Create two independent temporary working directories, each containing a copy of all source files referenced by the manifest (preserving relative directory structure).
- Build all targets in each temporary directory independently (no caching — purely fresh builds).
- Compare the SHA-256 hash of each target's output artifact between the two builds.

Print one line of JSON to stdout:

```json
{"reproducible":true,"targets":[{"name":"...","first_hash":"...","second_hash":"...","reproducible":true}]}
```

- Top-level `reproducible` is `true` only if every target is reproducible.
- Targets appear in the same order as the topological build order.

### `buildvault inspect <manifest_path>`

Display dependency graph information. No compilation is performed; fingerprints are computed using the current source file contents and environment, assuming all dependencies have empty (zero-filled 32-byte) output hashes.

Print one line of JSON to stdout:

```json
{"targets":[{"name":"...","sources":["..."],"deps":["..."],"transitive_deps":["..."],"fingerprint":"..."}],"build_order":["t1","t2"]}
```

- `transitive_deps`: all direct and indirect dependencies, sorted alphabetically, with no duplicates.
- `build_order`: a valid topological ordering of all target names.
- `deps` and `sources` reflect the manifest values as-is.
- Targets in the `targets` array appear in build order.

### `buildvault audit <manifest_path> --baseline <baseline_path>`

Build all targets (using cache if available), then compare against a known baseline.

Baseline file format:

```json
{"targets":{"target-name":{"fingerprint":"abcd...","output_hash":"ef01..."}}}
```

Print one line of JSON to stdout:

```json
{"matches":true,"targets":[{"name":"...","baseline_fingerprint":"...","current_fingerprint":"...","fingerprint_match":true,"baseline_output_hash":"...","current_output_hash":"...","output_match":true}]}
```

- Top-level `matches` is `true` only if ALL targets match on both `fingerprint_match` and `output_match`.
- If the baseline file does not contain an entry for a target, that target's `baseline_fingerprint` and `baseline_output_hash` are empty strings and both `_match` fields are `false`.

### `buildvault gc --manifest <manifest_path> <store_root>`

Garbage-collect the artifact store. Identify all fingerprints currently referenced by the manifest's targets (by computing their fingerprints after building), and remove every entry in the store whose fingerprint is not in that set.

Print one line of JSON to stdout:

```json
{"removed":3,"retained":2,"freed_bytes":48120}
```

- `freed_bytes` is the total size in bytes of all removed files (artifacts + metadata).

## Error Handling

- Invalid JSON in manifest: exit 1, stderr: `error: invalid manifest: <parse_error_detail>`
- Manifest file not found: exit 1, stderr: `error: manifest not found: <path>`
- Source file not found during validation: exit 1, stderr: `error: source file not found: <path> (target '<name>')`
- Duplicate target names: exit 1, stderr: `error: duplicate target name: '<name>'`
- All error messages go to stderr. JSON output goes to stdout.
- Exit code 0 on success, 1 on any error.

## General Constraints

- All output JSON should be compact (no pretty-printing), one line.
- Progress messages (`[cache hit]`, `[building]`, `[stored]`, `[failed]`) go to stderr.
- The tool must be invocable as `./buildvault <subcommand>` from within `/app/`.
