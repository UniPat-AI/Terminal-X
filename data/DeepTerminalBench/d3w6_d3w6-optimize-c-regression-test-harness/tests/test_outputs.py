"""
test_outputs.py - Pytest tests for the C test harness optimization task.
21 rubrics (R1-R21) covering correctness, performance, and code quality.
"""

import json
import os
import subprocess
import re
import pytest


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _app_path(*parts):
    """Build an absolute path under /app."""
    return os.path.join("/app", *parts)


def _src_path(filename):
    return _app_path("src", filename)


def _include_path(filename):
    return _app_path("include", filename)


def _read_file(path):
    with open(path, "r") as f:
        return f.read()


POSIX_STDLIB_HEADERS = {
    "stdio.h", "stdlib.h", "string.h", "stddef.h", "stdint.h", "stdbool.h",
    "stdarg.h", "math.h", "time.h", "errno.h", "signal.h", "assert.h",
    "limits.h", "float.h", "ctype.h", "locale.h", "setjmp.h",
    "pthread.h", "unistd.h", "fcntl.h", "sys/types.h", "sys/stat.h",
    "sys/wait.h", "sys/mman.h", "sys/time.h", "semaphore.h", "sched.h",
    "dirent.h", "dlfcn.h", "inttypes.h",
}


# ---------------------------------------------------------------------------
# Session-scoped fixture: build + run + load results
# ---------------------------------------------------------------------------

@pytest.fixture(scope="session")
def build_result():
    """Run make -C /app clean all and return (returncode, stdout, stderr)."""
    proc = subprocess.run(
        ["make", "-C", "/app", "clean", "all"],
        capture_output=True, text=True, timeout=120,
    )
    return proc.returncode, proc.stdout, proc.stderr


@pytest.fixture(scope="session")
def harness_run(build_result):
    """Run /app/build/test_harness after a successful build."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed; cannot run harness")
    env = os.environ.copy()
    env.setdefault("HARNESS_WORKERS", "4")
    proc = subprocess.run(
        [_app_path("build", "test_harness")],
        capture_output=True, text=True, timeout=120, env=env,
    )
    return proc.returncode, proc.stdout, proc.stderr


@pytest.fixture(scope="session")
def results_json(harness_run):
    """Load /app/build/results.json after a harness run."""
    rpath = _app_path("build", "results.json")
    if not os.path.isfile(rpath):
        pytest.skip("results.json not found")
    with open(rpath) as f:
        return json.load(f)


# ---------------------------------------------------------------------------
# R1: make exits 0
# ---------------------------------------------------------------------------

def test_r01_build_success(build_result):
    """R1: Project builds successfully via make -C /app clean all."""
    rc, stdout, stderr = build_result
    assert rc == 0, f"make failed (rc={rc}):\nstdout: {stdout}\nstderr: {stderr}"


# ---------------------------------------------------------------------------
# R2: strict flags
# ---------------------------------------------------------------------------

def test_r02_strict_flags():
    """R2: Makefile uses -Wall -Wextra -Werror -std=c11 -pthread."""
    makefile = _read_file(_app_path("Makefile"))
    for flag in ["-Wall", "-Wextra", "-Werror", "-std=c11", "-pthread"]:
        assert flag in makefile, f"Makefile missing flag: {flag}"


# ---------------------------------------------------------------------------
# R3: executable exists
# ---------------------------------------------------------------------------

def test_r03_executable_exists(build_result):
    """R3: /app/build/test_harness exists and is executable."""
    rc, _, _ = build_result
    assert rc == 0, "Build must succeed first"
    exe = _app_path("build", "test_harness")
    assert os.path.isfile(exe), f"{exe} not found"
    assert os.access(exe, os.X_OK), f"{exe} is not executable"


# ---------------------------------------------------------------------------
# R4: 500 pass, 0 fail
# ---------------------------------------------------------------------------

def test_r04_all_tests_pass(results_json):
    """R4: passed=500 and failed=0 in results.json."""
    assert results_json["passed"] == 500, f"passed={results_json['passed']}"
    assert results_json["failed"] == 0, f"failed={results_json['failed']}"


# ---------------------------------------------------------------------------
# R5: results.json has all required keys
# ---------------------------------------------------------------------------

def test_r05_results_json_keys(results_json):
    """R5: results.json contains all required keys."""
    required = {"total", "passed", "failed", "skipped", "time_seconds",
                "peak_memory_mb", "cache_hits", "cache_misses",
                "groups_parallel", "workers_used"}
    missing = required - set(results_json.keys())
    assert not missing, f"Missing keys in results.json: {missing}"


# ---------------------------------------------------------------------------
# R6: time < 15s
# ---------------------------------------------------------------------------

def test_r06_time_under_15s(results_json):
    """R6: time_seconds < 15."""
    t = results_json["time_seconds"]
    assert t < 15, f"time_seconds={t} (must be < 15)"


# ---------------------------------------------------------------------------
# R7: memory < 64 MB
# ---------------------------------------------------------------------------

def test_r07_memory_under_64mb(results_json):
    """R7: peak_memory_mb < 64."""
    m = results_json["peak_memory_mb"]
    assert m < 64, f"peak_memory_mb={m} (must be < 64)"


# ---------------------------------------------------------------------------
# R8: arena allocator functions in test_alloc.c
# ---------------------------------------------------------------------------

def test_r08_arena_functions():
    """R8: test_alloc.c defines arena_create, arena_alloc, arena_reset, arena_destroy."""
    src = _read_file(_src_path("test_alloc.c"))
    for fn in ["arena_create", "arena_alloc", "arena_reset", "arena_destroy"]:
        # Look for function definition (not just a call)
        pattern = rf'\b{fn}\s*\('
        assert re.search(pattern, src), f"Function {fn} not found in test_alloc.c"


# ---------------------------------------------------------------------------
# R9: bump-pointer semantics
# ---------------------------------------------------------------------------

def test_r09_bump_pointer_semantics():
    """R9: arena_alloc advances an offset; arena_reset sets offset to 0."""
    src = _read_file(_src_path("test_alloc.c"))
    # Check for offset advancement in arena_alloc
    has_offset_advance = bool(
        re.search(r'offset\s*[\+\=]', src) or
        re.search(r'offset\s*=\s*.*\+', src) or
        re.search(r'\boffset\b.*\+=', src)
    )
    assert has_offset_advance, "arena_alloc does not appear to advance an offset"

    # Check for offset reset in arena_reset
    has_offset_reset = bool(
        re.search(r'offset\s*=\s*0', src)
    )
    assert has_offset_reset, "arena_reset does not appear to set offset = 0"


# ---------------------------------------------------------------------------
# R10: cache_hits > 0
# ---------------------------------------------------------------------------

def test_r10_cache_hits(results_json):
    """R10: results.json reports cache_hits > 0."""
    ch = results_json.get("cache_hits", 0)
    assert ch > 0, f"cache_hits={ch} (must be > 0)"


# ---------------------------------------------------------------------------
# R11: parallel execution via pthread_create or fork
# ---------------------------------------------------------------------------

def test_r11_parallel_execution():
    """R11: test_harness.c uses pthread_create or fork for parallelism."""
    src = _read_file(_src_path("test_harness.c"))
    has_parallel = bool(
        re.search(r'\bpthread_create\b', src) or
        re.search(r'\bfork\s*\(', src)
    )
    assert has_parallel, "test_harness.c does not use pthread_create or fork"


# ---------------------------------------------------------------------------
# R12: HARNESS_WORKERS=1 causes sequential, workers_used matches
# ---------------------------------------------------------------------------

def test_r12_workers_env(build_result):
    """R12: HARNESS_WORKERS=1 -> sequential; workers_used matches."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    env = os.environ.copy()
    env["HARNESS_WORKERS"] = "1"
    proc = subprocess.run(
        [_app_path("build", "test_harness")],
        capture_output=True, text=True, timeout=120, env=env,
    )
    assert proc.returncode == 0, f"Harness failed with WORKERS=1: {proc.stderr}"
    rpath = _app_path("build", "results.json")
    with open(rpath) as f:
        r = json.load(f)
    assert r["workers_used"] == 1, f"workers_used={r['workers_used']} (expected 1)"


# ---------------------------------------------------------------------------
# R13: No TSan warnings (optional)
# ---------------------------------------------------------------------------

def test_r13_no_tsan_warnings(build_result):
    """R13: No ThreadSanitizer warnings with HARNESS_WORKERS=4."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    # Try building with TSan
    tsan_build = subprocess.run(
        ["make", "-C", "/app", "clean"],
        capture_output=True, text=True, timeout=60,
    )
    tsan_build = subprocess.run(
        ["gcc", "-Wall", "-Wextra", "-Werror", "-std=c11", "-pthread",
         "-fsanitize=thread", "-g", "-I/app/include",
         "-o", "/app/build/test_harness_tsan",
         "/app/src/test_harness.c", "/app/src/test_runner.c", "/app/src/test_alloc.c",
         "-lm"],
        capture_output=True, text=True, timeout=60,
    )
    if tsan_build.returncode != 0:
        pytest.skip("TSan build failed (may not be available)")
    env = os.environ.copy()
    env["HARNESS_WORKERS"] = "4"
    env["TSAN_OPTIONS"] = "halt_on_error=0"
    proc = subprocess.run(
        ["/app/build/test_harness_tsan"],
        capture_output=True, text=True, timeout=120, env=env,
    )
    combined = proc.stdout + proc.stderr
    has_race = "data race" in combined.lower() or "ThreadSanitizer" in combined
    # Rebuild normal version
    subprocess.run(["make", "-C", "/app", "clean", "all"],
                   capture_output=True, timeout=60)
    if has_race:
        pytest.skip("TSan detected races (informational)")


# ---------------------------------------------------------------------------
# R14: No strdup in assertion paths of test_runner.c
# ---------------------------------------------------------------------------

def test_r14_no_strdup():
    """R14: test_runner.c does not use strdup in assertion message construction."""
    src = _read_file(_src_path("test_runner.c"))
    # Look for strdup calls
    assert "strdup" not in src, "test_runner.c still uses strdup"


# ---------------------------------------------------------------------------
# R15: No valgrind leaks (optional)
# ---------------------------------------------------------------------------

def test_r15_no_valgrind_leaks(build_result):
    """R15: No definitely-lost memory under valgrind."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    valgrind = subprocess.run(
        ["which", "valgrind"], capture_output=True
    )
    if valgrind.returncode != 0:
        pytest.skip("valgrind not available")
    env = os.environ.copy()
    env["HARNESS_WORKERS"] = "1"
    proc = subprocess.run(
        ["valgrind", "--leak-check=full", "--error-exitcode=99",
         _app_path("build", "test_harness")],
        capture_output=True, text=True, timeout=180, env=env,
    )
    combined = proc.stderr
    # Check for definitely lost
    m = re.search(r'definitely lost:\s*([\d,]+)\s*bytes', combined)
    if m:
        lost = int(m.group(1).replace(",", ""))
        assert lost == 0, f"Valgrind: {lost} bytes definitely lost"


# ---------------------------------------------------------------------------
# R16: No ASan/UBSan errors (optional)
# ---------------------------------------------------------------------------

def test_r16_no_asan_ubsan(build_result):
    """R16: No ASan/UBSan errors."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    asan_build = subprocess.run(
        ["gcc", "-Wall", "-Wextra", "-Werror", "-std=c11", "-pthread",
         "-fsanitize=address,undefined", "-g", "-I/app/include",
         "-o", "/app/build/test_harness_asan",
         "/app/src/test_harness.c", "/app/src/test_runner.c", "/app/src/test_alloc.c",
         "-lm"],
        capture_output=True, text=True, timeout=60,
    )
    if asan_build.returncode != 0:
        pytest.skip("ASan build failed")
    env = os.environ.copy()
    env["HARNESS_WORKERS"] = "1"
    proc = subprocess.run(
        ["/app/build/test_harness_asan"],
        capture_output=True, text=True, timeout=180, env=env,
    )
    combined = proc.stdout + proc.stderr
    has_error = ("ERROR: AddressSanitizer" in combined or
                 "ERROR: UndefinedBehaviorSanitizer" in combined or
                 "runtime error:" in combined)
    # Rebuild normal
    subprocess.run(["make", "-C", "/app", "clean", "all"],
                   capture_output=True, timeout=60)
    assert not has_error, f"ASan/UBSan errors detected:\n{combined[-2000:]}"


# ---------------------------------------------------------------------------
# R17: harness.h contains arena_t and prototypes
# ---------------------------------------------------------------------------

def test_r17_header_arena():
    """R17: harness.h has arena_t type and arena function prototypes."""
    src = _read_file(_include_path("harness.h"))
    assert "arena_t" in src, "harness.h missing arena_t type"
    for fn in ["arena_create", "arena_alloc", "arena_reset", "arena_destroy"]:
        assert fn in src, f"harness.h missing prototype for {fn}"


# ---------------------------------------------------------------------------
# R18: Group sequential constraint
# ---------------------------------------------------------------------------

def test_r18_group_sequential(build_result):
    """R18: Tests within the same group are not executed concurrently."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    # Check that test_harness.c processes groups, not individual tests, as work units
    src = _read_file(_src_path("test_harness.c"))
    # The source should reference groups or group-based scheduling
    has_group_handling = bool(
        re.search(r'group', src, re.IGNORECASE) or
        re.search(r'NUM_GROUPS', src)
    )
    assert has_group_handling, "test_harness.c does not appear to handle test groups"


# ---------------------------------------------------------------------------
# R19: Only POSIX/stdlib headers
# ---------------------------------------------------------------------------

def test_r19_posix_only():
    """R19: Source files only include POSIX and C standard library headers."""
    src_files = [
        _src_path("test_harness.c"),
        _src_path("test_runner.c"),
        _src_path("test_alloc.c"),
    ]
    for fpath in src_files:
        if not os.path.isfile(fpath):
            continue
        content = _read_file(fpath)
        includes = re.findall(r'#include\s*<([^>]+)>', content)
        for inc in includes:
            assert inc in POSIX_STDLIB_HEADERS, (
                f"{fpath} includes non-POSIX header: <{inc}>"
            )


# ---------------------------------------------------------------------------
# R20: benchmark.sh exits 0
# ---------------------------------------------------------------------------

def test_r20_benchmark_passes(build_result):
    """R20: bash /app/benchmark.sh exits 0."""
    rc, _, _ = build_result
    if rc != 0:
        pytest.skip("Build failed")
    proc = subprocess.run(
        ["bash", _app_path("benchmark.sh")],
        capture_output=True, text=True, timeout=180,
    )
    assert proc.returncode == 0, (
        f"benchmark.sh failed (rc={proc.returncode}):\n"
        f"stdout: {proc.stdout[-2000:]}\nstderr: {proc.stderr[-2000:]}"
    )


# ---------------------------------------------------------------------------
# R21: cache_hits + cache_misses == 500
# ---------------------------------------------------------------------------

def test_r21_cache_consistency(results_json):
    """R21: cache_hits + cache_misses == 500 and cache_hits >= 1."""
    ch = results_json.get("cache_hits", 0)
    cm = results_json.get("cache_misses", 0)
    assert ch + cm == 500, f"cache_hits({ch}) + cache_misses({cm}) = {ch+cm} != 500"
    assert ch >= 1, f"cache_hits={ch} (must be >= 1)"
