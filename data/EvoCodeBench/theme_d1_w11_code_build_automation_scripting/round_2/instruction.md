# Round 2: Parallel Build Pipeline, Build Profiles & Graph Export

ForgeKit currently builds every package sequentially. With eight packages and growing, full rebuilds are slow. The team wants parallel builds, the ability to target different build profiles, and a way to visualize the dependency graph.

## 1. Parallel Build Execution

`forge build --all` must accept an optional **`-j N`** flag (where `N >= 1`) to build independent packages concurrently. When `-j` is omitted, the default is sequential (equivalent to `-j 1`).

### Scheduling

Packages must still respect dependency ordering: a package may only begin building after all of its dependencies have completed. With `-j N`, up to `N` packages may build concurrently.

For example, given the current dependency graph, `libcrypto` and `libnet` can build simultaneously since they only depend on `libbase`. Once `libcrypto` finishes, `libstore` and `svc-gateway` become eligible (since `svc-gateway` depends on `libnet` and `libcrypto`, both already completed). Services like `svc-auth` and `svc-worker` must wait for `libstore` to complete.

### Output Buffering

When parallel builds run, each package's build output must be buffered and printed together under a clearly labeled header once that package finishes:

```
=== [libcrypto] ===
<all build output for libcrypto>
=== [libnet] ===
<all build output for libnet>
```

The order in which completed packages print their buffered output does not matter, but output from different packages must never be interleaved.

### Failure Handling

If any package fails during a parallel build:
- Other packages that were already building concurrently continue to completion (do not kill them).
- No further packages whose dependencies are satisfied are started.
- The exit status of `forge build --all` is non-zero.
- The error message must name every package that failed, e.g. `Build failed for: libcrypto, svc-auth`.

### Single-Package Build

`forge build --package NAME -j N` still builds in dependency order but should also use parallelism for the dependency chain of that package.

## 2. Build Profiles

Add a `--profile PROFILE` flag to `forge build`, `forge test`, `forge clean`, and `forge artifact pack`. The supported profiles are `debug` and `release`. When `--profile` is omitted, the default is `release`. Profile-aware clean operations should remove artifacts and cache entries only for the selected profile; for example, `forge clean --all --profile debug` must not remove `build/release/` artifacts.

### Compilation Flags

The build system must pass profile-specific flags through the `FORGE_CFLAGS` environment variable (in addition to existing dependency include paths):

| Profile   | Additional CFLAGS              |
|-----------|-------------------------------|
| `debug`   | `-g -O0 -DDEBUG`             |
| `release` | `-O2 -DNDEBUG -s`            |

The internal `setup_build_env` helper should accept an optional profile argument (`setup_build_env PKG PROFILE`) so tests and other shell modules can inspect the profile-specific environment without invoking the full CLI.

### Separate Build Directories

Each profile builds into a **separate** directory: `packages/<pkg>/build/<profile>/`. For example:
- `packages/libbase/build/debug/libbase.a`
- `packages/libbase/build/release/libbase.a`

The Makefiles already use `BUILD_DIR = build` which can be overridden. The build system should set `BUILD_DIR=build/<profile>` when invoking `make`.

### Profile-Namespaced Cache

Cache stamps must be namespaced by profile. A rebuild of `libbase` in `debug` mode must not invalidate or satisfy the cache for `libbase` in `release` mode. The cache file naming should incorporate the profile, e.g. `<pkg>-<profile>.stamp`.

### Profile-Aware Artifacts

When packing artifacts, the archive name must include the profile: `<pkg>-<version>-<profile>.tar.gz`. The artifact must be built from `build/<profile>/` rather than `build/`.

### Profile-Aware Linking

When building services that link against library dependencies, the linker paths (`FORGE_LDFLAGS`) and library archive paths (`FORGE_LIBS`) must point to the correct profile-specific build directories. Building `svc-auth` in `debug` mode must link against `libcrypto/build/debug/libcrypto.a`, not `libcrypto/build/release/libcrypto.a`.

## 3. Dependency Graph Export

Add a new command: `forge graph`

### DOT Format Output

`forge graph` outputs the full package dependency graph in Graphviz DOT format to stdout:

```dot
digraph forgekit {
  rankdir=LR;
  "libbase";
  "libcrypto" -> "libbase";
  "libnet" -> "libbase";
  "libstore" -> "libbase";
  "libstore" -> "libcrypto";
  "svc-auth" -> "libcrypto";
  "svc-auth" -> "libstore";
  "svc-gateway" -> "libnet";
  "svc-gateway" -> "libcrypto";
  "svc-worker" -> "libnet";
  "svc-worker" -> "libstore";
  "svc-scheduler" -> "libstore";
  "svc-scheduler" -> "libnet";
  "svc-scheduler" -> "libcrypto";
}
```

Packages with no dependencies must still appear as standalone nodes. Edges go from dependent to dependency (i.e. `"A" -> "B"` means A depends on B).

### Reverse Dependency Query

`forge graph --reverse PKG` outputs only the packages that depend (directly or transitively) on `PKG`, in DOT format. For example, `forge graph --reverse libbase` would show all packages since everything eventually depends on libbase, while `forge graph --reverse libnet` shows only `svc-gateway`, `svc-worker`, `svc-scheduler`, and their edges to `libnet`.

The subgraph must include:
- The queried package as a node
- Every package that transitively depends on it
- Only the edges between those packages (not edges to packages outside the subgraph)

## 4. Updated CLI

The `forge` usage help should reflect all new flags and commands. The updated synopsis:

```
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
```
