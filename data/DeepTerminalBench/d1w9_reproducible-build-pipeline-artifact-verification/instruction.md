# reprobuild — a reproducible C build tool

There's a multi-file C project in `/app/` along with a `build.yaml` configuration file. You need to write a Python tool called `reprobuild` that can compile it deterministically and verify that builds are reproducible across runs.

The project consists of a math library, a utilities library, and a main executable that links both. Here's what the build spec looks like (check `build.yaml` for the actual configuration):

```yaml
project:
  name: "example"
  version: "1.0.0"

targets:
  libmath:
    type: static_library    # static_library or executable
    sources:
      - src/math/add.c
      - src/math/multiply.c
    headers:
      - include/math/ops.h
    include_dirs:
      - include
    cflags: ["-O2", "-Wall"]

  libutils:
    type: static_library
    sources:
      - src/utils/string_helpers.c
      - src/utils/memory_pool.c
    headers:
      - include/utils/helpers.h
      - include/utils/pool.h
    include_dirs:
      - include
    cflags: ["-O2", "-Wall"]

  main_app:
    type: executable
    sources:
      - src/main.c
    include_dirs:
      - include
    dependencies:
      - libmath
      - libutils
    cflags: ["-O2"]
    ldflags: ["-lm"]

environment:
  cc: gcc
  ar: ar
  fixed_timestamp: "2024-01-01"
```

## What reprobuild.py needs to do

Put the tool at `/app/reprobuild.py`. It should support five subcommands:

```
python3 reprobuild.py build [--config build.yaml] [--build-dir build/] [--target TARGET]
python3 reprobuild.py verify [--config build.yaml] [--build-dir build/] [--manifest manifest.json]
python3 reprobuild.py clean [--build-dir build/]
python3 reprobuild.py manifest [--config build.yaml] [--build-dir build/]
python3 reprobuild.py archive [--config build.yaml] [--build-dir build/] [--output archive.tar]
```

### Making builds deterministic

This is the core challenge. A "reproducible build" means you can build the same source twice and get bit-identical output. For gcc, that requires:

* Override `__DATE__` and `__TIME__` — use `-D__DATE__="Jan 01 2024"` and `-D__TIME__="00:00:00"` (derived from the `fixed_timestamp` in build.yaml)
* Normalize paths embedded in debug info with `-ffile-prefix-map=<absolute_build_path>=.`
* Eliminate random internal suffixes with `-frandom-seed=<hash_of_source_path>` (use a different seed per compilation unit)
* When creating static libraries: `ar rcs` with members listed in sorted order
* When linking executables: objects and library arguments in sorted order

Each `.o` file goes into the build directory, mirroring the source tree layout (so `src/math/add.c` produces `build/src/math/add.o`).

### Content-addressable cache

After compiling something, compute its SHA-256 and stash a copy under `build/.cache/<first_8_hex_chars>/<filename>`. On subsequent builds, if the inputs haven't changed and the cache has a match, skip recompilation.

### Incremental build with dependency tracking

Maintain a dependency database at `build/.deps.json` that maps each object file to the hashes of all its inputs (source file, all transitively-included headers, compiler flags). Recompile when any of these change. Dependencies must propagate: if a header changes, all `.o` files depending on it need rebuilding; if an `.o` changes, its library is rebuilt; if a library changes, executables linking it are relinked.

For header scanning, parse `#include "..."` directives recursively (ignore `#include <...>` system headers).

### Build manifest

The `manifest` command generates `manifest.json` with this structure:

```json
{
  "project": {
    "name": "example",
    "version": "1.0.0"
  },
  "build_id": "<sha256_of_all_artifact_hashes_sorted>",
  "timestamp": "2024-01-01T00:00:00Z",
  "environment": {
    "cc": "gcc",
    "cc_version": "<output of gcc --version, first line>",
    "ar": "ar",
    "ar_version": "<output of ar --version, first line>",
    "os": "<platform.system()>",
    "arch": "<platform.machine()>"
  },
  "targets": {
    "libmath": {
      "type": "static_library",
      "output": "build/libmath.a",
      "sha256": "<hash>",
      "objects": [
        {
          "source": "src/math/add.c",
          "object": "build/src/math/add.o",
          "sha256": "<hash>",
          "source_sha256": "<hash>",
          "dependencies": ["include/math/ops.h"],
          "dependency_hashes": {"include/math/ops.h": "<hash>"}
        }
      ]
    }
  },
  "dependency_graph": {
    "main_app": ["libmath", "libutils"],
    "libmath": [],
    "libutils": []
  }
}
```

The `build_id` is computed as SHA-256 of the sorted concatenation of every artifact's SHA-256 hash (both target-level and object-level). All paths in the manifest must be relative to the project root.

### Verification

`verify` reads an existing `manifest.json`, wipes the build directory, does a full rebuild, and compares every artifact hash. It writes `verify_report.json`:

```json
{
  "verified": true,
  "build_id_match": true,
  "original_build_id": "abc123...",
  "verification_build_id": "abc123...",
  "artifacts": [
    {
      "path": "build/libmath.a",
      "expected_sha256": "...",
      "actual_sha256": "...",
      "match": true
    }
  ],
  "mismatches": [],
  "total_artifacts": 6,
  "matched_artifacts": 6
}
```

### Deterministic archive

`archive` produces a plain `.tar` file (no gzip) containing all build artifacts plus the manifest. Requirements for determinism:

- Entries sorted alphabetically (directories and files interleaved)
- All timestamps set to 1704067200 (Jan 1 2024 00:00:00 UTC)
- File permissions: 0644; directory permissions: 0755
- Owner/group: root/root (uid=gid=0)

Running `archive` twice must produce byte-identical files.

## Files already in /app/

- `build.yaml` — the build specification
- `src/` — six C source files in three subdirectories
- `include/` — four header files in two subdirectories

## Expected outputs after running the full pipeline

- `/app/build/` with compiled artifacts
- `/app/build/.cache/` — content-addressable cache
- `/app/build/.deps.json` — dependency database
- `/app/manifest.json` — build manifest
- `/app/verify_report.json` — verification report
- `/app/archive.tar` — deterministic archive

The intended execution sequence is:

1. `python3 reprobuild.py build`
2. `python3 reprobuild.py manifest`
3. `python3 reprobuild.py archive --output archive.tar`
4. `python3 reprobuild.py build` (should be all cache hits)
5. `python3 reprobuild.py verify --manifest manifest.json`

Only Python 3 standard library and PyYAML are available. Handle missing directories gracefully.
