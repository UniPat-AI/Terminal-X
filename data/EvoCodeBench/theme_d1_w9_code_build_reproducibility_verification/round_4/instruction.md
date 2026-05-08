This round changes the `verify` command's behavior and output format, and adds a chain hash to the `audit` command. The audit command also gains partial baseline comparison.

## Changed Command: `buildvault verify <manifest_path>`

The `verify` command's behavior is revised. It no longer performs two independent full builds. Instead:

1. Build all targets normally (using cache if available, same as `build`). This produces the "cached" result.
2. Clear the artifact store completely (delete all entries under `<store_root>/objects/`).
3. Rebuild all targets from scratch (no cache possible since the store was cleared). This produces the "fresh" result.
4. Restore the store entries from the fresh build (step 3 already stores them as part of the normal build process).

Print one line of JSON to stdout:

```json
{"reproducible":true,"fingerprint_stable":true,"targets":[{"name":"...","cached_hash":"...","fresh_hash":"...","cached_size":1234,"fresh_size":1234,"reproducible":true}],"chain_hash":"abcd1234..."}
```

Field changes from the previous format:
- `first_hash` is replaced by `cached_hash`: the SHA-256 hex digest of the output artifact from the cached/first build.
- `second_hash` is replaced by `fresh_hash`: the SHA-256 hex digest of the output artifact from the clean rebuild.
- `cached_size`: size in bytes of the cached build's output artifact file.
- `fresh_size`: size in bytes of the fresh build's output artifact file.
- `reproducible` (per-target and top-level) retains its meaning: `true` if `cached_hash` equals `fresh_hash`.
- `fingerprint_stable`: `true` if every target's fingerprint from the cached build is identical to its fingerprint from the fresh build. Since fingerprints are computed from inputs (sources, compiler, flags, env vars, dependency output hashes), they should normally be stable. A `false` value indicates that something in the build environment changed between passes (e.g., an env_capture variable changed). This field is computed by comparing the fingerprint maps from both passes.
- `chain_hash`: the chain hash computed from the **fresh** build's fingerprints (same algorithm as in the audit command below). This allows cross-verifying verify results against audit results.

Targets appear in topological build order.

The `verify` command prints stderr progress messages for both build passes. The first pass prints `[building]`/`[cache hit]`/`[stored]` as usual. Before the second pass, print to stderr: `[verify] rebuilding from clean state`. The second pass prints the same progress messages.

The `--profile` flag is accepted (same behavior as `build` — applies the profile to both build passes).

On build failure in either pass, behavior is the same as `build`: print `[failed]` and exit 1.

## Changed Command: `buildvault audit <manifest_path> --baseline <baseline_path>`

The `audit` command now computes and reports a **chain hash**. The chain hash is a single SHA-256 digest computed from all target fingerprints concatenated in topological build order. Specifically:

1. Build all targets (using cache if available).
2. For each target in topological order, take its fingerprint string (64 hex chars) and encode as UTF-8 bytes.
3. Concatenate all these byte sequences (no separator, no newline between them).
4. Compute SHA-256 of the concatenation.
5. The result is a 64-character lowercase hex string: the chain hash.

The audit output JSON adds `chain_hash`, partial comparison fields, and richer per-target data:

```json
{"matches":true,"chain_hash":"abcd1234...","extra_in_baseline":[],"extra_in_current":[],"targets":[{"name":"...","baseline_fingerprint":"...","current_fingerprint":"...","fingerprint_match":true,"baseline_output_hash":"...","current_output_hash":"...","output_match":true}]}
```

### Partial baseline handling

The audit command now handles baselines that do not exactly match the current manifest's target set:

- `extra_in_baseline`: array of objects (sorted alphabetically by name) for targets that appear in the baseline's `targets` map but are NOT present in the current manifest. Each object has: `{"name":"...","fingerprint":"...","output_hash":"..."}` taken from the baseline entry. These represent targets that were removed or renamed since the baseline was created.
- `extra_in_current`: array of objects (sorted alphabetically by name) for targets that appear in the current manifest but are NOT present in the baseline's `targets` map. Each object has: `{"name":"...","fingerprint":"...","output_hash":"..."}` taken from the current build results. These represent targets that were added since the baseline was created.
- The per-target `targets` array in the output contains ONLY targets that exist in BOTH the current manifest and the baseline. Targets that are only in one or the other appear only in `extra_in_baseline` or `extra_in_current`.
- If either `extra_in_baseline` or `extra_in_current` is non-empty, the top-level `matches` is `false` (even if all common targets match perfectly).

### Baseline chain hash

The baseline file format is extended to include an optional `chain_hash` field:

```json
{"chain_hash":"abcd1234...","targets":{"target-name":{"fingerprint":"abcd...","output_hash":"ef01..."}}}
```

Audit comparison behavior:
- If the baseline has a `chain_hash` field, the audit output includes a `chain_match` boolean field: `true` if the current chain hash equals the baseline's chain hash, `false` otherwise. The top-level `matches` is `true` only if `chain_match` is `true` AND all individual targets match AND there are no extra/missing targets.
- If the baseline does NOT have a `chain_hash` field, the `chain_match` field is omitted from the output. The `chain_hash` field is still present in the output (always computed). The top-level `matches` depends on individual target matches and extra/missing targets.

The `--profile` flag is accepted (same behavior as `build`).

## Existing Commands

All other commands (`build`, `inspect`, `gc`, `lock`, `check`, `lock-diff`) retain their exact behavior from previous rounds. The fingerprint correction from round 3 (flags in manifest order) and profile support remain in effect.
