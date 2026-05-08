# Round 5: Content-Addressable Build Cache

The timestamp-based cache has a fundamental flaw: operations like `touch` that modify mtime without changing content cause unnecessary rebuilds. We're switching to content-addressable caching based on SHA256 hashes.

## Cache Key Computation

Replace the timestamp-based freshness check with a content hash. The cache key for a package is computed as:

```
SHA256(sorted concatenation of SHA256 hashes of all files in src/ + Makefile + package.forge)
```

More precisely:
1. For each file under `src/`, the `Makefile`, and `package.forge`, compute `sha256sum`.
2. Sort these hashes lexicographically.
3. Concatenate them (newline-separated) and compute a final SHA256 of the result.

This composite hash is the **source hash** for the package.

## Cache Validity

A build is cached when the stored source hash matches the current source hash **and** all transitive dependency source hashes also match. The cache stamp file (`.forge_cache/<pkg>-<profile>.hash`) stores the source hash at the time of the last successful build.

**Key behavioral change**: `touch`ing a file without changing its content does **not** invalidate the cache, because the SHA256 hash is unchanged. Only actual content modifications trigger rebuilds.

## Transitive Hash Propagation

When a dependency's source hash changes, all packages that depend on it must also rebuild -- even if their own source hash is unchanged. The cache validation must check:
1. This package's current source hash matches its stored hash
2. For each transitive dependency, the dependency's current source hash matches what was recorded when this package was last built

The cache stamp format stores all relevant hashes:
```
<own_source_hash>
<dep1_name>:<dep1_hash_at_build_time>
<dep2_name>:<dep2_hash_at_build_time>
...
```

## Cache Status Command

Add `forge cache status` which prints a per-package cache summary:

```
$ forge cache status
PACKAGE          PROFILE   STATUS
libbase          release   cached (abc123...)
libcrypto        release   stale  (src changed)
libnet           release   cached (def456...)
libstore         release   stale  (dep libcrypto changed)
svc-auth         release   stale  (dep libcrypto changed)
...
```

`forge cache status --package NAME` shows status for just that package.

The `STATUS` field is one of:
- `cached (<first 8 chars of hash>...)` -- cache is valid
- `stale (src changed)` -- this package's source hash differs
- `stale (dep NAME changed)` -- a dependency's hash differs (name the first changed dep)
- `no cache` -- no cache stamp exists

`forge cache status` respects `--profile` (default: release).

## Migration

Old `.stamp` files (from the timestamp-based cache) should be ignored -- treated as cache misses. The system should not crash or error on encountering them. When a package is rebuilt, the old `.stamp` file (if any) is replaced with the new `.hash` file.

## Updated CLI

```
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME|--changed] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  cache status [--package NAME] [--profile debug|release]
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
```
