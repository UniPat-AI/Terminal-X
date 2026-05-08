This round adds build plan dry-runs, content-hash deduplication in the store, and corrects the chain hash computation.

## Correction: Chain Hash Computation

The chain hash (introduced in round 4 for the `audit` command and used by `export` in round 6) currently concatenates fingerprint strings in topological order. This is now corrected: the chain hash must also include the **profile name** (if active) as the first element.

Updated chain hash computation:
1. If a profile is active, start with the profile name string encoded as UTF-8 bytes.
2. If no profile is active, start with the empty string (zero bytes).
3. Then concatenate each target's fingerprint string (64 hex chars, UTF-8 bytes) in topological order.
4. Compute SHA-256 of the full concatenation.

This correction ensures that the same source code built with different profiles produces different chain hashes. Previously, if two profiles happened to produce the same individual fingerprints (unlikely but possible in edge cases), their chain hashes would be identical.

This affects: `audit` and `export` commands.

## Extension: Build Plan (Dry Run)

New command: `buildvault plan <manifest_path>`

Compute and display a build plan without executing any compilation or modifying the store.

Print one line of JSON to stdout:

```json
{"plan":[{"name":"...","action":"build","reason":"no cache entry","fingerprint":"...","deps_ready":true}],"total_build":2,"total_cached":1,"total_targets":3}
```

Field definitions:
- `plan`: array of planned actions in topological build order. Each entry:
  - `name`: target name.
  - `action`: one of `"build"` (needs compilation) or `"cached"` (cache hit exists).
  - `reason`: human-readable explanation. For `"build"`: one of `"no cache entry"` or `"deps changed"`. `"no cache entry"` means no prior store entry exists for that target name. `"deps changed"` means at least one prior store entry exists for that target name, but no entry matches the current fingerprint. For `"cached"`: always `"cache hit"`.
  - `fingerprint`: the computed input fingerprint.
  - `deps_ready`: `true` if all direct dependencies are either cached or would be built before this target in the plan. Always `true` in a valid topological order.
- `total_build`: number of targets with `action: "build"`.
- `total_cached`: number of targets with `action: "cached"`.
- `total_targets`: total number of targets in the plan.

The `plan` command accepts `--profile` and `--targets` (same semantics as `build`).

To determine the `action`, the `plan` command checks the store:
- If the store contains an entry at the target's fingerprint (the directory `<store_root>/objects/<fp[:2]>/<fp>/` exists with `metadata.json`), the action is `"cached"`.
- Otherwise, the action is `"build"`.

The `reason` for `"build"` is determined as follows:
- If no store entry exists for any version of this target (no entry in `objects/` with matching `name` in metadata), the reason is `"no cache entry"`.
- If store entries exist for this target name but none match the current fingerprint, the reason is `"deps changed"`.

The `plan` command does NOT modify the store or compile anything.
If a target's fingerprint depends on an uncached dependency that would be built earlier in the same plan, the plan command may use a deterministic placeholder for that dependency output hash; it must still emit a 64-character fingerprint string and must not compile to discover the real dependency output hash.

## Extension: Store Deduplication

The artifact store now deduplicates artifacts with identical content. When storing a new artifact:

1. Compute the artifact's output hash (SHA-256) as before.
2. Check if any existing store entry already has the same output hash (by scanning `metadata.json` files).
3. If a duplicate is found, the new entry's `artifact` file is a **hard link** (or copy if hard link fails) to the existing entry's artifact file, rather than a separate copy.
4. The `metadata.json` is always unique per fingerprint (never shared).

This deduplication is transparent — it does not change any command's output format or behavior. It only affects storage efficiency.

The `gc` command must account for hard-linked files: when computing `freed_bytes`, count the file size only if the hard link count would drop to zero after removal (i.e., no other store entry references the same inode). In practice: for each artifact being removed, check if any retained entry has the same output hash. If so, the artifact's bytes are not freed (another entry still references that content). If not, count the full file size.

The `status` command's `store_size_bytes` counts each unique inode only once (not once per hard link). Use the file's actual disk consumption, not the apparent size multiplied by hard link count.

## Existing Commands

All other commands retain their behavior from previous rounds, with the corrected chain hash and the new deduplication behavior. The `plan` command is new.
