# Round 3: Build Cache & Clean Correctness Fixes

The team has filed three bug reports against the build cache and clean subsystems. Each bug causes stale builds or unintended data loss. All three must be fixed.

## Bug 1: Manifest Changes Don't Trigger Rebuilds

**Steps to reproduce:**
```bash
forge build --all                          # builds everything
# Edit packages/libbase/package.forge (e.g., change version from 1.0.0 to 1.0.1)
forge build --all                          # expected: rebuild libbase
                                           # actual:   "[libbase:release] Up to date (cached)"
```

**Root cause:** The cache freshness check (`get_src_mtime`) computes the newest modification time by scanning files under `src/` and the `Makefile`, but it ignores `package.forge`. Changes to the manifest (version, deps, build command, etc.) therefore never invalidate the cache.

**Required fix:** `get_src_mtime` must also consider the `package.forge` file's modification time. Any change to the manifest should trigger a rebuild.

## Bug 2: Profile-Specific Clean Removes All Profiles

**Steps to reproduce:**
```bash
forge build --all --profile debug
forge build --all --profile release
forge clean --all --profile debug          # expected: only debug artifacts removed
ls packages/libbase/build/release/         # actual:   directory is gone
```

**Root cause:** `clean_package()` unconditionally removes the entire `build/` directory. It doesn't accept or use a profile parameter. Additionally, `cmd_clean --all` always calls `clean_cache()` which removes **all** cache stamps — even when a `--profile` flag limits the intended scope to a single profile.

**Required fix:**
1. `clean_package()` must accept an optional profile parameter. When a profile is specified, it should only remove `build/<profile>/` (and corresponding `.o` files if any), leaving other profile directories intact. When no profile is specified (or cleaning without `--profile`), the existing behavior of removing the entire `build/` directory is correct.
2. When `--profile` is specified with `forge clean --all`, only invalidate cache stamps for that profile. Without `--profile`, continue removing all stamps.
3. `forge clean --package NAME --profile PROF` should also respect the profile scope.

## Bug 3: Single-Package Clean Doesn't Invalidate Cache

**Steps to reproduce:**
```bash
forge build --all
forge clean --package libbase              # removes libbase build artifacts
forge build --all                          # expected: rebuild libbase
                                           # actual:   "[libbase:release] Up to date (cached)"
```

**Root cause:** `cmd_clean` with `--package NAME` calls `clean_package()` to remove build artifacts but never calls `invalidate_cache()`. The stale cache stamp still exists, so the next build skips the package.

**Required fix:** After cleaning a single package, invalidate its cache stamp(s). When `--profile` is also specified, only invalidate that profile's stamp. Without `--profile`, invalidate all profile stamps for that package.

## Constraints

- All fixes must preserve the existing behavior for cases that currently work correctly (e.g., `forge build --all`, parallel builds, graph export, artifact packing).
- The internal test suite (`tests/run_tests.sh`) must continue to pass.
- Do not change the Makefile templates or the build command invocation.
