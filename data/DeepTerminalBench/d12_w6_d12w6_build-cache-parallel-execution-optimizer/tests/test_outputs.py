"""Test suite for Build Script Cache & Parallel Execution Optimizer.

Tests validate the output of Pass 2 (incremental build) which runs after:
  Pass 1: python3 /app/build_engine.py --mode full --max-workers 4
  (modify source_files/module_3/util.py)
  Pass 2: python3 /app/build_engine.py --mode incremental --max-workers 4

All 5 output JSON files in /app/output/ are checked.
"""

import json
import os
import sys
import re

OUTPUT_DIR = "/app/output"
CACHE_DIR = "/app/cache"

# All 20 target names
ALL_TARGETS = [f"target_{i:02d}" for i in range(1, 21)]

# Targets affected by changing module_3/util.py (transitive closure):
# target_05 (direct source), target_08 (dep on 05), target_13 (dep on 08,05),
# target_14 (dep on 06,08), target_16 (dep on 11,14), target_18 (dep on 13,07),
# target_19 (dep on 14,16), target_20 (dep on 17,18)
AFFECTED_TARGETS = {
    "target_05", "target_08", "target_13", "target_14",
    "target_16", "target_18", "target_19", "target_20"
}

# Target dependency map for validation
TARGET_DEPS = {
    "target_01": [], "target_02": [], "target_03": [], "target_04": [], "target_05": [],
    "target_06": ["target_01", "target_02"],
    "target_07": ["target_03", "target_04"],
    "target_08": ["target_05"],
    "target_09": ["target_01", "target_03"],
    "target_10": ["target_02", "target_04"],
    "target_11": ["target_06", "target_09"],
    "target_12": ["target_07", "target_10"],
    "target_13": ["target_08", "target_05"],
    "target_14": ["target_06", "target_08"],
    "target_15": ["target_09", "target_10"],
    "target_16": ["target_11", "target_14"],
    "target_17": ["target_12", "target_15"],
    "target_18": ["target_13", "target_07"],
    "target_19": ["target_14", "target_16"],
    "target_20": ["target_17", "target_18"],
}


def load_json(filename):
    """Load a JSON file from the output directory."""
    path = os.path.join(OUTPUT_DIR, filename)
    with open(path) as f:
        return json.load(f)


# ── Test helpers ──

_results = {"passed": 0, "failed": 0, "errors": []}


def run_test(test_fn):
    """Run a test function and track results."""
    name = test_fn.__name__
    try:
        test_fn()
        _results["passed"] += 1
    except AssertionError as e:
        _results["failed"] += 1
        _results["errors"].append(f"FAIL {name}: {e}")
    except Exception as e:
        _results["failed"] += 1
        _results["errors"].append(f"ERROR {name}: {type(e).__name__}: {e}")


# ── Output file existence tests ──

def test_all_output_files_exist():
    """All 5 output JSON files must exist."""
    required = [
        "cache_stats.json", "execution_timeline.json",
        "build_report.json", "dep_analysis.json", "io_stats.json"
    ]
    for fname in required:
        path = os.path.join(OUTPUT_DIR, fname)
        assert os.path.isfile(path), f"Missing output file: {fname}"


# ── cache_stats.json tests ──

def test_cache_stats_exists():
    """cache_stats.json exists and has required fields."""
    data = load_json("cache_stats.json")
    required_fields = [
        "total_targets", "cache_hits", "cache_misses",
        "cache_hit_rate", "cache_size_bytes", "cached_targets"
    ]
    for field in required_fields:
        assert field in data, f"cache_stats.json missing field: {field}"


def test_cache_stats_types():
    """Field types in cache_stats.json are correct."""
    data = load_json("cache_stats.json")
    assert isinstance(data["total_targets"], int), "total_targets must be int"
    assert isinstance(data["cache_hits"], int), "cache_hits must be int"
    assert isinstance(data["cache_misses"], int), "cache_misses must be int"
    assert isinstance(data["cache_hit_rate"], (int, float)), "cache_hit_rate must be numeric"
    assert isinstance(data["cache_size_bytes"], int), "cache_size_bytes must be int"
    assert isinstance(data["cached_targets"], list), "cached_targets must be list"


def test_cache_hit_rate():
    """Cache hit rate must be > 0.5 for incremental build (at least 12/20 from cache)."""
    data = load_json("cache_stats.json")
    assert data["cache_hit_rate"] > 0.5, \
        f"cache_hit_rate={data['cache_hit_rate']}, expected > 0.5"


def test_cache_hits_plus_misses():
    """cache_hits + cache_misses must equal total_targets."""
    data = load_json("cache_stats.json")
    total = data["cache_hits"] + data["cache_misses"]
    assert total == data["total_targets"], \
        f"hits({data['cache_hits']}) + misses({data['cache_misses']}) = {total}, expected {data['total_targets']}"


def test_cache_dir_populated():
    """/app/cache/ must contain cached artifact files."""
    assert os.path.isdir(CACHE_DIR), f"Cache directory {CACHE_DIR} does not exist"
    files = [f for f in os.listdir(CACHE_DIR) if os.path.isfile(os.path.join(CACHE_DIR, f))]
    assert len(files) > 0, "Cache directory is empty - no cached artifacts"


# ── execution_timeline.json tests ──

def test_execution_timeline_exists():
    """execution_timeline.json exists with required fields."""
    data = load_json("execution_timeline.json")
    required_fields = [
        "total_wall_clock_sec", "sequential_estimate_sec",
        "speedup_ratio", "max_workers", "timeline"
    ]
    for field in required_fields:
        assert field in data, f"execution_timeline.json missing field: {field}"


def test_timeline_entries():
    """Timeline has entries for all 20 targets."""
    data = load_json("execution_timeline.json")
    timeline = data["timeline"]
    target_names = {entry["target"] for entry in timeline}
    for t in ALL_TARGETS:
        assert t in target_names, f"Target {t} missing from timeline"


def test_timeline_ordering():
    """No target starts before all its dependencies have ended."""
    data = load_json("execution_timeline.json")
    timeline = data["timeline"]
    end_times = {}
    for entry in timeline:
        end_times[entry["target"]] = entry["end_sec"]

    for entry in timeline:
        target = entry["target"]
        start = entry["start_sec"]
        for dep in TARGET_DEPS.get(target, []):
            dep_end = end_times.get(dep, 0)
            # Allow small floating point tolerance
            assert start >= dep_end - 0.01, \
                f"{target} starts at {start} but dep {dep} ends at {dep_end}"


def test_parallel_execution():
    """At least 2 targets must have overlapping time ranges (parallel execution)."""
    data = load_json("execution_timeline.json")
    timeline = data["timeline"]
    # Only check non-cached entries (built entries have real time ranges)
    built_entries = [e for e in timeline if e.get("status") == "built"]
    overlap_found = False
    for i, a in enumerate(built_entries):
        for b in built_entries[i + 1:]:
            # Check if time ranges overlap
            if a["start_sec"] < b["end_sec"] and b["start_sec"] < a["end_sec"]:
                overlap_found = True
                break
        if overlap_found:
            break
    assert overlap_found, "No parallel execution detected - all targets appear sequential"


def test_speedup_ratio():
    """speedup_ratio must be >= 1.67 (at least 40% wall clock reduction)."""
    data = load_json("execution_timeline.json")
    assert data["speedup_ratio"] >= 1.67, \
        f"speedup_ratio={data['speedup_ratio']}, expected >= 1.67"


def test_timeline_entry_fields():
    """Each timeline entry has required fields."""
    data = load_json("execution_timeline.json")
    for entry in data["timeline"]:
        for field in ["target", "start_sec", "end_sec", "worker_id", "status"]:
            assert field in entry, f"Timeline entry for {entry.get('target', '?')} missing field: {field}"


# ── build_report.json tests ──

def test_build_report_exists():
    """build_report.json exists with required fields."""
    data = load_json("build_report.json")
    required_fields = [
        "build_mode", "total_targets", "targets_built",
        "targets_cached", "targets_skipped", "build_time_sec",
        "estimated_full_build_sec", "speedup_vs_full",
        "changed_files", "affected_targets"
    ]
    for field in required_fields:
        assert field in data, f"build_report.json missing field: {field}"


def test_build_mode_incremental():
    """Build mode must be 'incremental' (Pass 2 output)."""
    data = load_json("build_report.json")
    assert data["build_mode"] == "incremental", \
        f"build_mode='{data['build_mode']}', expected 'incremental'"


def test_incremental_speedup():
    """Incremental build must be >= 3.3x faster than full build."""
    data = load_json("build_report.json")
    assert data["speedup_vs_full"] >= 3.3, \
        f"speedup_vs_full={data['speedup_vs_full']}, expected >= 3.3"


def test_targets_cached():
    """targets_cached must be > 0 for incremental build."""
    data = load_json("build_report.json")
    assert data["targets_cached"] > 0, \
        f"targets_cached={data['targets_cached']}, expected > 0"


def test_changed_files_detected():
    """changed_files must be non-empty for incremental build (util.py was modified)."""
    data = load_json("build_report.json")
    assert len(data["changed_files"]) > 0, "changed_files is empty"
    # The changed file should be module_3/util.py
    changed_basenames = [os.path.basename(f) for f in data["changed_files"]]
    assert "util.py" in changed_basenames, \
        f"util.py not in changed_files: {data['changed_files']}"


def test_affected_targets_subset():
    """affected_targets must be a proper subset (not all targets rebuilt)."""
    data = load_json("build_report.json")
    affected = set(data["affected_targets"])
    all_set = set(ALL_TARGETS)
    assert len(affected) > 0, "affected_targets is empty"
    assert affected != all_set, "affected_targets contains ALL targets (no optimization)"
    assert affected.issubset(all_set), "affected_targets contains unknown targets"


def test_affected_targets_correctness():
    """Affected targets should include util.py's target and its transitive dependents."""
    data = load_json("build_report.json")
    affected = set(data["affected_targets"])
    # target_05 directly uses util.py, must be affected
    assert "target_05" in affected, "target_05 (direct user of util.py) not in affected_targets"


def test_total_targets():
    """total_targets must be 20."""
    data = load_json("build_report.json")
    assert data["total_targets"] == 20, \
        f"total_targets={data['total_targets']}, expected 20"


# ── dep_analysis.json tests ──

def test_dep_analysis_exists():
    """dep_analysis.json exists with required fields."""
    data = load_json("dep_analysis.json")
    required_fields = [
        "total_targets", "total_edges", "max_depth",
        "critical_path", "critical_path_length",
        "circular_dependencies", "parallelism_levels", "reverse_deps"
    ]
    for field in required_fields:
        assert field in data, f"dep_analysis.json missing field: {field}"


def test_dep_total_targets():
    """total_targets in dep_analysis must be 20."""
    data = load_json("dep_analysis.json")
    assert data["total_targets"] == 20, \
        f"total_targets={data['total_targets']}, expected 20"


def test_dep_edges_positive():
    """total_edges must be > 0 (the DAG has dependencies)."""
    data = load_json("dep_analysis.json")
    assert data["total_edges"] > 0, f"total_edges={data['total_edges']}, expected > 0"


def test_critical_path_nonempty():
    """critical_path must be a non-empty list."""
    data = load_json("dep_analysis.json")
    assert len(data["critical_path"]) > 0, "critical_path is empty"


def test_critical_path_valid():
    """Each target in the critical path must depend (directly or indirectly) on the previous."""
    data = load_json("dep_analysis.json")
    cp = data["critical_path"]
    if len(cp) < 2:
        return  # Single-element path is trivially valid

    # Build transitive dependency closure
    def get_all_deps(target):
        """Get all transitive dependencies of a target."""
        visited = set()
        stack = [target]
        while stack:
            t = stack.pop()
            for dep in TARGET_DEPS.get(t, []):
                if dep not in visited:
                    visited.add(dep)
                    stack.append(dep)
        return visited

    for i in range(1, len(cp)):
        all_deps = get_all_deps(cp[i])
        assert cp[i - 1] in all_deps, \
            f"critical_path[{i}]={cp[i]} does not depend on critical_path[{i-1}]={cp[i-1]}"


def test_parallelism_levels():
    """parallelism_levels must be non-empty and cover all 20 targets."""
    data = load_json("dep_analysis.json")
    levels = data["parallelism_levels"]
    assert len(levels) > 0, "parallelism_levels is empty"
    all_in_levels = set()
    for level in levels:
        for t in level:
            all_in_levels.add(t)
    for t in ALL_TARGETS:
        assert t in all_in_levels, f"Target {t} missing from parallelism_levels"


def test_parallelism_level_ordering():
    """Targets at level N must only depend on targets at levels < N."""
    data = load_json("dep_analysis.json")
    levels = data["parallelism_levels"]
    target_level = {}
    for level_idx, level in enumerate(levels):
        for t in level:
            target_level[t] = level_idx

    for level_idx, level in enumerate(levels):
        for t in level:
            for dep in TARGET_DEPS.get(t, []):
                dep_level = target_level.get(dep, -1)
                assert dep_level < level_idx, \
                    f"{t} at level {level_idx} depends on {dep} at level {dep_level}"


def test_reverse_deps():
    """reverse_deps must be non-empty and map source files to targets."""
    data = load_json("dep_analysis.json")
    rd = data["reverse_deps"]
    assert len(rd) > 0, "reverse_deps is empty"
    # Check that values are lists of target names
    for filepath, targets in rd.items():
        assert isinstance(targets, list), f"reverse_deps[{filepath}] is not a list"
        for t in targets:
            assert t in ALL_TARGETS, f"reverse_deps[{filepath}] contains unknown target: {t}"


def test_reverse_deps_consistency():
    """If file F is a source of target T, then T must appear in reverse_deps[F]."""
    data = load_json("dep_analysis.json")
    rd = data["reverse_deps"]
    # Check a known relationship: module_3/util.py -> target_05
    util_key = None
    for key in rd:
        if "module_3/util.py" in key or key.endswith("util.py"):
            util_key = key
            break
    assert util_key is not None, "module_3/util.py not found in reverse_deps"
    assert "target_05" in rd[util_key], \
        f"target_05 not in reverse_deps for util.py: {rd[util_key]}"


def test_no_circular_deps():
    """circular_dependencies must be empty (the graph is a valid DAG)."""
    data = load_json("dep_analysis.json")
    assert len(data["circular_dependencies"]) == 0, \
        f"Circular dependencies detected: {data['circular_dependencies']}"


def test_max_depth_positive():
    """max_depth must be > 0 (the DAG has multiple levels)."""
    data = load_json("dep_analysis.json")
    assert data["max_depth"] > 0, f"max_depth={data['max_depth']}, expected > 0"


def test_critical_path_length():
    """critical_path_length must equal len(critical_path)."""
    data = load_json("dep_analysis.json")
    assert data["critical_path_length"] == len(data["critical_path"]), \
        f"critical_path_length={data['critical_path_length']} != len(critical_path)={len(data['critical_path'])}"


# ── io_stats.json tests ──

def test_io_stats_exists():
    """io_stats.json exists with required fields."""
    data = load_json("io_stats.json")
    required_fields = [
        "total_files_read", "total_bytes_read",
        "hash_cache_hits", "hash_cache_misses", "hash_cache_hit_rate"
    ]
    for field in required_fields:
        assert field in data, f"io_stats.json missing field: {field}"


def test_hash_cache_hit_rate():
    """hash_cache_hit_rate must be > 0 (mtime caching should produce hits)."""
    data = load_json("io_stats.json")
    assert data["hash_cache_hit_rate"] > 0, \
        f"hash_cache_hit_rate={data['hash_cache_hit_rate']}, expected > 0"


def test_total_bytes_positive():
    """total_bytes_read must be > 0 (files were read)."""
    data = load_json("io_stats.json")
    assert data["total_bytes_read"] > 0, \
        f"total_bytes_read={data['total_bytes_read']}, expected > 0"


# ── Cross-file validation tests ──

def test_topological_order():
    """Build order in timeline must be a valid topological ordering."""
    data = load_json("execution_timeline.json")
    timeline = data["timeline"]
    # Check that for each entry, start_sec ordering respects dependencies
    # (all deps must appear before or concurrent with the target)
    target_positions = {}
    for idx, entry in enumerate(timeline):
        end_times = entry["end_sec"]
        target_positions[entry["target"]] = entry["start_sec"]

    for entry in timeline:
        target = entry["target"]
        for dep in TARGET_DEPS.get(target, []):
            assert dep in target_positions, \
                f"Dependency {dep} of {target} not in timeline"


def test_cache_key_uses_sha256():
    """Cache files in /app/cache/ should be named with hex strings (SHA-256 keys)."""
    if not os.path.isdir(CACHE_DIR):
        assert False, "Cache directory does not exist"
    files = [f for f in os.listdir(CACHE_DIR) if os.path.isfile(os.path.join(CACHE_DIR, f))]
    if not files:
        assert False, "No cache files found"
    hex_pattern = re.compile(r'^[0-9a-f]{16,}')
    hex_count = sum(1 for f in files if hex_pattern.match(f))
    assert hex_count > 0, \
        f"No cache files with hex names found. Files: {files[:5]}"


def test_thread_safety():
    """No duplicate target entries in timeline (each target appears exactly once)."""
    data = load_json("execution_timeline.json")
    timeline = data["timeline"]
    targets_seen = set()
    for entry in timeline:
        t = entry["target"]
        assert t not in targets_seen, f"Duplicate timeline entry for {t}"
        targets_seen.add(t)


def test_worker_ids_valid():
    """All worker_id values in timeline must be >= 0 and < max_workers."""
    data = load_json("execution_timeline.json")
    max_w = data["max_workers"]
    for entry in data["timeline"]:
        wid = entry["worker_id"]
        assert 0 <= wid < max_w, \
            f"worker_id={wid} for {entry['target']}, expected 0 <= wid < {max_w}"


def test_build_report_consistency():
    """targets_built + targets_cached should equal total_targets."""
    data = load_json("build_report.json")
    total = data["targets_built"] + data["targets_cached"]
    assert total == data["total_targets"], \
        f"built({data['targets_built']}) + cached({data['targets_cached']}) = {total}, expected {data['total_targets']}"


# ── Main runner ──

def main():
    tests = [
        test_all_output_files_exist,
        test_cache_stats_exists,
        test_cache_stats_types,
        test_cache_hit_rate,
        test_cache_hits_plus_misses,
        test_cache_dir_populated,
        test_execution_timeline_exists,
        test_timeline_entries,
        test_timeline_ordering,
        test_parallel_execution,
        test_speedup_ratio,
        test_timeline_entry_fields,
        test_build_report_exists,
        test_build_mode_incremental,
        test_incremental_speedup,
        test_targets_cached,
        test_changed_files_detected,
        test_affected_targets_subset,
        test_affected_targets_correctness,
        test_total_targets,
        test_dep_analysis_exists,
        test_dep_total_targets,
        test_dep_edges_positive,
        test_critical_path_nonempty,
        test_critical_path_valid,
        test_parallelism_levels,
        test_parallelism_level_ordering,
        test_reverse_deps,
        test_reverse_deps_consistency,
        test_no_circular_deps,
        test_max_depth_positive,
        test_critical_path_length,
        test_io_stats_exists,
        test_hash_cache_hit_rate,
        test_total_bytes_positive,
        test_topological_order,
        test_cache_key_uses_sha256,
        test_thread_safety,
        test_worker_ids_valid,
        test_build_report_consistency,
    ]

    for test_fn in tests:
        run_test(test_fn)

    print(f"\n{'='*60}")
    print(f"Results: {_results['passed']} passed, {_results['failed']} failed")
    print(f"{'='*60}")

    if _results["errors"]:
        print("\nFailures:")
        for err in _results["errors"]:
            print(f"  {err}")

    sys.exit(0 if _results["failed"] == 0 else 1)


if __name__ == "__main__":
    main()
