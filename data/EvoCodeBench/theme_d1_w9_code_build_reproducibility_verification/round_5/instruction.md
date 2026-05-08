This round adds selective builds, a cache status command, and target-level build constraints.

## Extension: Selective Builds

The `build`, `lock`, and `check` commands now accept an optional `--targets <name1>,<name2>,...` flag that restricts the operation to only the named targets and their transitive dependencies.

When `--targets` is specified:
1. Parse the comma-separated list of target names.
2. For each named target, verify it exists in the manifest. If any target name is unknown, exit with code 1 and print to stderr: `error: unknown target: '<name>'`
3. Compute the set of targets to build: the named targets plus ALL their transitive dependencies (direct and indirect).
4. Build only the targets in this set, in topological order.
5. The JSON output includes only the targets that were built.

For `build`: the JSON output's `targets` array contains only the built targets.

For `lock`: the lockfile's `targets` map contains only the built targets.

For `check`: the check is performed only against the built targets. Targets in the lockfile but not in the build set are ignored. The `all_match` field reflects only the checked targets. The `targets` array in the output contains only the checked targets. The `impacted_by` field still reflects transitive dependencies within the build set.

`verify`, `inspect`, `audit`, `gc` do NOT accept `--targets` (they always operate on all targets).

The `--targets` and `--profile` flags can be combined. Order of flags does not matter.

## New Command: `buildvault status <manifest_path>`

Display the cache state for all targets without building anything. For each target, check whether the store contains an entry at the target's current fingerprint.

Print one line of JSON to stdout:

```json
{"targets":[{"name":"...","fingerprint":"...","cached":true,"stale_entries":1}],"total_cached":2,"total_uncached":1,"store_size_bytes":102400}
```

Field definitions:
- `targets`: array in topological build order. Each entry:
  - `name`: target name.
  - `fingerprint`: the current input fingerprint (computed same as for `build`).
  - `cached`: `true` if the store has an entry at this fingerprint.
  - `stale_entries`: number of store entries whose `metadata.json` has `"name"` matching this target name but whose fingerprint does NOT match the current fingerprint. These are old cached versions of this target.
- `total_cached`: count of targets with `cached: true`.
- `total_uncached`: count of targets with `cached: false`.
- `store_size_bytes`: total size in bytes of all files under `<store_root>/objects/` (recursively).

The `status` command accepts `--profile` (computes fingerprints with profile applied).

The `status` command does NOT accept `--targets` (always shows all targets).

Behavior when the store directory does not exist: all targets are `uncached` with `stale_entries: 0`, `store_size_bytes: 0`.

## Extension: Target Constraints

Each target in the manifest may now include an optional `constraints` field:

```json
{
  "name": "release-build",
  "sources": ["main.c"],
  "compiler": "gcc",
  "flags": ["-O2"],
  "output": "main",
  "constraints": {
    "require_profiles": ["release"],
    "incompatible_profiles": ["debug"]
  }
}
```

- `require_profiles` (array of strings, optional): If present and non-empty, this target can only be built when one of the listed profiles is active. If `build` (or any build-triggering command) is invoked without `--profile` or with a profile not in this list, exit with code 1 and print to stderr: `error: target '<name>' requires profile: <profile1>, <profile2>`
- `incompatible_profiles` (array of strings, optional): If present and non-empty, this target cannot be built when any of the listed profiles is active. If `build` is invoked with a `--profile` that appears in this list, exit with code 1 and print to stderr: `error: target '<name>' incompatible with profile: '<profile_name>'`

Constraint checks happen after profile application but before building. All targets are checked before any builds begin. If multiple targets have constraint violations, report the first one in topological order.
If a single target violates both `require_profiles` and `incompatible_profiles`, report the `require_profiles` violation first.

Constraint violations also apply to `verify`, `inspect`, `audit`, `gc`, `lock`, `check`, and `status`.

When using `--targets`, constraint checks apply only to targets in the build set (named targets + transitive deps).

## Existing Commands

All other behaviors from previous rounds are preserved unchanged.
