# Round 7: Cache and Journal Correctness Fixes

Three bugs have been reported against the content-hash cache and the build journal.

## Bug 1: Content Hash Ignores Build Profile

**Steps to reproduce:**
```bash
forge build --all --profile release     # builds with -O2 -DNDEBUG -s
forge build --all --profile debug       # builds with -g -O0 -DDEBUG
forge cache status --package libbase --profile debug
                                        # expected: debug has its own cache state
                                        # actual: cache checks can reuse a source hash
                                        #         computed without profile context
```

**Root cause:** The source hash only considers file contents (src/, Makefile, package.forge). It does not include the selected build profile, even though different profiles use different compiler flags and maintain separate cache stamps.

**Required fix:** Include the profile name in the source hash computation. Since different profiles produce different compiler flags, the profile is already encoded in the cache stamp filename. However, the source hash itself must also incorporate the profile string so profile-specific cache entries are never compared against an identical profile-agnostic content hash. Add the profile string as an additional input to the hash computation.

The cache helper API must support `get_src_hash PACKAGE [PROFILE]`. If `PROFILE` is omitted, it should preserve the existing default profile behavior.

## Bug 2: Journal Events Missing in Parallel Builds

**Steps to reproduce:**
```bash
forge journal clear
forge build --all -j 4
forge journal | wc -l      # expected: at least 16 events (start+complete for 8 packages)
                            # actual: fewer events, some are lost
```

**Root cause:** Parallel build workers append to the journal file concurrently. Without proper serialization, writes can interleave and corrupt entries, or events can be silently lost when multiple processes write simultaneously.

**Required fix:** All journal writes must use `flock` on a lockfile (`.forge_journal/.lock`) to serialize appends. Each write should: acquire exclusive lock, append the JSON line, release lock. This must work correctly even with `-j 4` parallelism.

## Bug 3: Cache Status Reports Wrong State After `--changed` Build

**Steps to reproduce:**
```bash
forge build --all
touch packages/libbase/src/base.c       # actually modify content
echo "// changed" >> packages/libbase/src/base.c
forge build --changed                    # rebuilds libbase + dependents
forge cache status                       # expected: all "cached"
                                         # actual: dependents still show "stale"
```

**Root cause:** When `forge build --changed` rebuilds dependents of a changed package, the cache stamp for each dependent is updated with the dependent's own source hash but does not record the **new** dependency hashes. The stored dep hashes still reflect the pre-change state, so the next cache check sees a mismatch and reports stale.

**Required fix:** When updating a package's cache stamp after a successful build, always record the **current** source hashes of all transitive dependencies -- not the hashes from before the build started. The stamp update must happen after all dependencies have been rebuilt and their stamps updated.

## Constraints

- All fixes must preserve existing behavior for cases that currently work correctly.
- The internal test suite must continue to pass.
