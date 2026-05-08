This round introduces build profiles and corrects the flag ordering behavior in fingerprint computation.

## Correction: Flag Ordering in Fingerprint Computation

The previous specification stated that flags are sorted alphabetically before being included in the fingerprint hash. This is now corrected: flags must be hashed in **manifest order** — the exact order they appear in the JSON `flags` array. Sorting flags was incorrect because flag ordering is semantically significant in real compiler invocations (e.g., `-Dfoo -Ufoo` differs from `-Ufoo -Dfoo`).

Specifically, step 3 of the input fingerprint computation now reads:

> 3. For each flag in `flags`, in manifest order (not sorted): the flag string as UTF-8 bytes, followed by one newline byte (`0x0A`).

This change affects all commands that compute fingerprints: `build`, `verify`, `inspect`, `audit`, `gc`, `lock`, and `check`. Existing cached artifacts computed under the old sorted-flag fingerprinting scheme will no longer match and will be rebuilt.

The `lock-diff` command compares lockfiles as-is and is unaffected by this change (it already compares stored fingerprint strings directly).

## Extension: Build Profiles

The manifest format is extended with an optional `profiles` section:

```json
{
  "store_root": "./store",
  "profiles": {
    "release": {
      "flags_append": ["-O2", "-DNDEBUG"],
      "flags_remove": ["-g"],
      "env_capture_append": ["RELEASE_KEY"]
    },
    "debug": {
      "flags_append": ["-g", "-O0", "-DDEBUG"],
      "compiler": "g++"
    }
  },
  "targets": [...]
}
```

### Profile Structure

- `profiles` (object, optional): a map from profile name (string) to profile definition.
- Each profile definition is an object with these optional fields:
  - `compiler` (string): overrides the target's `compiler` when this profile is active.
  - `flags_append` (array of strings): flags appended to the target's `flags` array.
  - `flags_remove` (array of strings): flags removed from the target's `flags` array before appending. Removal happens first: each string in `flags_remove` causes ALL matching entries in the target's `flags` to be removed. Then `flags_append` entries are appended in order.
  - `env_capture_append` (array of strings): additional environment variable names appended to the target's `env_capture` array (duplicates with existing entries are ignored — the union of both lists is used).

### Profile Activation

Profiles are activated via a `--profile <name>` flag on the following commands: `build`, `verify`, `inspect`, `audit`, `gc`, `lock`, `check`. The `--profile <name>` flag may appear anywhere after the subcommand among that command's arguments.

When `--profile <name>` is specified:
1. The named profile must exist in the manifest's `profiles` section. If it does not, exit with code 1 and print to stderr: `error: unknown profile: '<name>'`
2. For each target, the effective configuration is computed by applying the profile's overrides to the target's base configuration:
   - If the profile has `compiler`, it replaces the target's `compiler`.
   - The target's effective `flags` are computed as: start with the target's `flags`, remove all entries matching any string in the profile's `flags_remove`, then append all entries from the profile's `flags_append`.
   - The target's effective `env_capture` is the union of the target's `env_capture` and the profile's `env_capture_append` (no duplicates, order: target's entries first in their original order, then profile's entries in their order, skipping any already present).
3. The effective configuration is used for compilation, fingerprinting, and all other computations for that command invocation.

When `--profile` is not specified, behavior is identical to the previous round (no profile overrides applied). The `profiles` section in the manifest is simply ignored.

The `lock-diff` command does NOT accept `--profile` (it compares two lockfiles without building).

### Profile in Lockfile

When `lock` is invoked with `--profile`, the lockfile JSON gains an additional top-level field:

```json
{"version":1,"created":"...","profile":"release","targets":{...}}
```

- `profile` (string): the name of the profile used when creating this lockfile.
- When `lock` is invoked without `--profile`, the `profile` field is absent from the lockfile JSON (not present as `null` or empty string — simply omitted).

### Profile in Check

When `check` is invoked with `--profile`, the check compares using the profile-adjusted configuration. If the lockfile was created with a different profile (or no profile), mismatches are expected and reported normally through the existing `change_reasons` mechanism.

The `check` command does not add any new `change_reasons` values for profile differences. Profile changes manifest through the existing reason categories: `compiler_changed` (if the profile overrides compiler), `flags_changed` (if the profile modifies flags), `env_changed` (if the profile adds env_capture entries with different values).

### Profile Validation Errors

- Manifest with `profiles` that is not a JSON object: exit 1, stderr: `error: invalid manifest: profiles must be an object`
- Profile definition that is not a JSON object: exit 1, stderr: `error: invalid manifest: profile '<name>' must be an object`
- `flags_append` or `flags_remove` that is not an array: exit 1, stderr: `error: invalid manifest: profile '<name>' flags_append must be an array` (or `flags_remove`)
- `env_capture_append` that is not an array: exit 1, stderr: `error: invalid manifest: profile '<name>' env_capture_append must be an array`
- `compiler` in profile that is not a string: exit 1, stderr: `error: invalid manifest: profile '<name>' compiler must be a string`

These validation errors are checked during manifest loading, regardless of whether a profile is actually activated.

## Existing Commands

All existing commands retain their behavior from previous rounds, with the following adjustments:

1. The flag ordering correction applies to all fingerprint computations.
2. The `--profile` flag is accepted by all commands except `lock-diff`.
3. The lockfile `profile` field is added when `lock` uses a profile.
