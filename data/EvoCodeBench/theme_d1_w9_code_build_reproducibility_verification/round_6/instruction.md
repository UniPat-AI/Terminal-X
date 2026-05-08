This round adds build hooks and an artifact export command.

## Extension: Build Hooks

Each target in the manifest may now include optional `pre_build` and `post_build` fields:

```json
{
  "name": "app",
  "sources": ["main.c"],
  "compiler": "gcc",
  "flags": ["-O2"],
  "output": "app",
  "pre_build": "echo 'starting build'",
  "post_build": "strip ${OUTPUT}"
}
```

- `pre_build` (string, optional): A shell command executed before compilation. Executed via `sh -c "<command>"` with the working directory set to the manifest's directory.
- `post_build` (string, optional): A shell command executed after successful compilation but BEFORE the artifact is stored in the cache. Executed via `sh -c "<command>"` with the working directory set to the manifest's directory. The environment variable `OUTPUT` is set to the absolute path of the compiled artifact file.
Buildvault sets `OUTPUT` only for `post_build`; it does not set `OUTPUT` for `pre_build`.

Hook behavior:
- Hooks run only when a target is actually compiled (not on cache hits).
- Hook stdout and stderr must not be written to buildvault's JSON stdout; forward hook output to stderr or otherwise keep stdout reserved for buildvault's JSON response.
- If `pre_build` exits with a non-zero code, the target fails. Print to stderr: `[hook failed] <name>: pre_build exited with code <N>` and exit with code 1.
- If `post_build` exits with a non-zero code, the target fails. Print to stderr: `[hook failed] <name>: post_build exited with code <N>` and exit with code 1.
- The `pre_build` hook runs AFTER the target's fingerprint is computed but BEFORE compilation.
- The `post_build` hook runs AFTER compilation succeeds but BEFORE the output artifact is hashed and stored. This means `post_build` can modify the artifact (e.g., stripping symbols), and the stored artifact will reflect those modifications.
- Hooks are included in fingerprint computation: the `pre_build` string (or empty string if absent) is hashed after the dependency output hashes (step 6), and the `post_build` string (or empty string if absent) is hashed after that (step 7). Both are encoded as UTF-8 bytes with no trailing newline.

Updated fingerprint computation order:
1. Sources (sorted alphabetically by path): raw file content bytes.
2. Compiler string.
3. Flags in manifest order: each flag + `0x0A`.
4. Environment variables (sorted alphabetically): `KEY=VALUE\n`.
5. Dependencies (sorted alphabetically): output hash as raw 32 bytes.
6. `pre_build` string (UTF-8 bytes, empty string if field is absent).
7. `post_build` string (UTF-8 bytes, empty string if field is absent).

This means changing a hook command changes the fingerprint, invalidating the cache.

Hooks affect: `build`, `verify`, `lock`, `check`, `audit`, `gc` (any command that triggers compilation). The `inspect` command does NOT run hooks (it doesn't compile), but the inspect fingerprint now also includes hooks in steps 6-7.

The `status` command fingerprints also include hooks.

Hooks in lockfile: The lockfile entry for each target gains two new fields:
- `pre_build` (string): the pre_build command string (empty string if absent in manifest).
- `post_build` (string): the post_build command string (empty string if absent in manifest).

The `check` command's `change_reasons` gains a new possible value:
- `"hooks_changed"`: the pre_build or post_build strings differ between the current manifest and the lockfile entry.

The `lock-diff` command also recognizes `hooks_changed` when comparing entries between two lockfiles.

The `change_reasons` array remains sorted alphabetically (so `hooks_changed` falls between `flags_changed` and `source_changed`).

## New Command: `buildvault export <manifest_path> --output-dir <dir>`

Export all built artifacts to a flat directory.

1. Build all targets (using cache if available).
2. For each target in topological order, copy its output artifact to `<dir>/<output_filename>`.
3. Write a manifest summary to `<dir>/manifest.json`:

```json
{"targets":[{"name":"...","fingerprint":"...","output_hash":"...","output_file":"..."}],"chain_hash":"...","profile":"..."}
```

- `targets`: array in topological order. `output_file` is the filename (not full path).
- `chain_hash`: same chain hash as computed by `audit`.
- `profile`: the profile name if `--profile` was used, omitted otherwise.

If the output directory does not exist, create it. If it already exists, overwrite any conflicting files.

The `export` command accepts `--profile` and `--targets` (same semantics as `build`).
When `export` is used with `--targets`, the exported `manifest.json` and `chain_hash` are computed only from the selected target closure.

Print one line of JSON to stdout after export:

```json
{"exported":3,"total_bytes":48120,"output_dir":"/absolute/path/to/dir"}
```

- `exported`: number of targets exported.
- `total_bytes`: total size in bytes of all exported artifact files.
- `output_dir`: absolute path to the output directory.

On build failure, behavior is the same as `build`.

If `--output-dir` is not specified, exit with code 1 and stderr: `error: --output-dir is required for export`

## Existing Commands

All other commands retain their behavior from previous rounds, with the updated fingerprint computation (hooks in steps 6-7) and the new `hooks_changed` reason for `check` and `lock-diff`.
