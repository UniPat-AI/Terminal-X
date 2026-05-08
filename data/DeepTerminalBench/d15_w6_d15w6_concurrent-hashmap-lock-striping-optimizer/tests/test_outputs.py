"""
test_outputs.py -- Tests for the Concurrent Hash Map Lock Striping Optimizer.

Tests verify:
1. Correctness (thread safety, data integrity, no lost updates)
2. Performance SLOs (throughput, latency, contention, utilization, hit rate, stats overhead)
3. Optimization implementation (lock striping, RWLock, incremental rehash, per-stripe LRU)
4. Output artifacts (benchmark_results.json, optimization_report.md)
"""
import json
import os
import re
import sys
import subprocess
import time


# -- Helpers -----------------------------------------------------------------

def get_benchmark_results():
    """Load benchmark results, running benchmark if needed."""
    results_path = "/app/output/benchmark_results.json"
    if not os.path.exists(results_path):
        proc = subprocess.run(
            ["python3", "/app/benchmark.py", "--threads", "8", "--ops", "50000",
             "--keys", "5000", "--read-ratio", "0.8", "--output", "/app/output"],
            capture_output=True, text=True, timeout=120, cwd="/app"
        )
        if not os.path.exists(results_path):
            raise RuntimeError(
                f"Benchmark did not produce results. "
                f"stdout={proc.stdout[-500:]}, stderr={proc.stderr[-500:]}"
            )
    with open(results_path) as f:
        return json.load(f)


def read_source(filename):
    """Read a source file from /app/."""
    path = f"/app/{filename}"
    if not os.path.exists(path):
        return ""
    with open(path) as f:
        return f.read()


def get_non_comment_lines(src):
    """Get source lines excluding comments and docstrings."""
    lines = []
    in_docstring = False
    for line in src.split('\n'):
        stripped = line.strip()
        if stripped.startswith('"""') or stripped.startswith("'''"):
            if in_docstring:
                in_docstring = False
                continue
            if stripped.count('"""') == 2 or stripped.count("'''") == 2:
                continue
            in_docstring = True
            continue
        if in_docstring:
            continue
        if stripped.startswith('#'):
            continue
        lines.append(line)
    return '\n'.join(lines)


# -- Correctness Tests -------------------------------------------------------

def test_benchmark_results_exist():
    """benchmark_results.json must exist."""
    results = get_benchmark_results()
    assert isinstance(results, dict), "benchmark_results.json must be a JSON object"


def test_all_ops_completed():
    """All requested operations must complete."""
    results = get_benchmark_results()
    assert results["total_ops"] == 50000, \
        f"Operations completed ({results['total_ops']}) != 50000"


def test_no_data_loss():
    """Cache size should be positive after workload."""
    results = get_benchmark_results()
    assert results["cache_size"] > 0, "Cache should contain entries after workload"


def test_hit_rate_positive():
    """Hit rate should be positive (cache is working)."""
    results = get_benchmark_results()
    assert results["hit_rate"] > 0, "Hit rate is 0 -- cache not working"


def test_read_write_ratio_correct():
    """Read/write ratio should be close to configured 80/20."""
    results = get_benchmark_results()
    rw = results["read_write_ratio"]
    assert 2.0 < rw < 8.0, \
        f"Read/write ratio {rw} seems wrong for 80/20 config (expected ~4.0)"


def test_total_hits_and_misses():
    """Total hits + misses should equal total reads."""
    results = get_benchmark_results()
    total_reads = results["total_hits"] + results["total_misses"]
    total_writes = results["total_writes"]
    assert total_reads + total_writes == results["total_ops"], \
        f"hits+misses+writes ({total_reads + total_writes}) != total_ops ({results['total_ops']})"


def test_worker_utilizations_present():
    """Per-worker utilization data should be in results."""
    results = get_benchmark_results()
    utils = results.get("worker_utilizations", {})
    assert len(utils) == 8, f"Expected 8 worker utilizations, got {len(utils)}"


def test_latency_ordering():
    """p50 <= p95 <= p99 latencies."""
    results = get_benchmark_results()
    assert results["p50_latency_ms"] <= results["p95_latency_ms"], \
        "p50 should be <= p95"
    assert results["p95_latency_ms"] <= results["p99_latency_ms"], \
        "p95 should be <= p99"


# -- Performance SLO Tests ---------------------------------------------------

def test_slo_throughput():
    """SLO: 50000 ops with 8 threads in < 4.0 seconds."""
    results = get_benchmark_results()
    assert results["total_time_sec"] < 4.0, \
        f"Throughput SLO failed: {results['total_time_sec']:.3f}s >= 4.0s"


def test_slo_p99_latency():
    """SLO: P99 operation latency < 500ms."""
    results = get_benchmark_results()
    assert results["p99_latency_ms"] < 500, \
        f"P99 latency SLO failed: {results['p99_latency_ms']:.3f}ms >= 500ms"


def test_slo_contention():
    """SLO: Lock contention ratio < 10% of total runtime."""
    results = get_benchmark_results()
    assert results["contention_ratio"] < 0.10, \
        f"Contention SLO failed: {results['contention_ratio']:.3f} >= 0.10"


def test_slo_utilization():
    """SLO: Average worker utilization > 75%."""
    results = get_benchmark_results()
    assert results["avg_worker_utilization"] > 0.75, \
        f"Utilization SLO failed: {results['avg_worker_utilization']:.3f} <= 0.75"


def test_slo_hit_rate():
    """SLO: Cache hit rate > 30%."""
    results = get_benchmark_results()
    assert results["hit_rate"] > 0.30, \
        f"Hit rate SLO failed: {results['hit_rate']:.4f} <= 0.30"


def test_slo_stats_overhead():
    """SLO: Stats percentile computation < 5ms per call."""
    results = get_benchmark_results()
    assert results["stats_overhead_ms"] < 5.0, \
        f"Stats overhead SLO failed: {results['stats_overhead_ms']:.3f}ms >= 5.0ms"


def test_critical_slos_passed():
    """Throughput, contention, and utilization SLOs must all pass."""
    results = get_benchmark_results()
    assert results["total_time_sec"] < 4.0, "Throughput SLO failed"
    assert results["contention_ratio"] < 0.10, "Contention SLO failed"
    assert results["avg_worker_utilization"] > 0.75, "Utilization SLO failed"


# -- Output Artifact Tests ---------------------------------------------------

def test_optimization_report_exists():
    """optimization_report.md must exist."""
    report_path = "/app/output/optimization_report.md"
    assert os.path.exists(report_path), "optimization_report.md not found"


def test_optimization_report_content():
    """Report must document at least 6 distinct optimizations."""
    report_path = "/app/output/optimization_report.md"
    if not os.path.exists(report_path):
        assert False, "optimization_report.md not found"
    with open(report_path) as f:
        content = f.read()
    sections = re.findall(r'^#+\s+.+', content, re.MULTILINE)
    assert len(sections) >= 6, \
        f"Report has {len(sections)} sections, need at least 6 optimizations documented"


def test_optimization_report_has_metrics():
    """Report should include quantitative before/after metrics."""
    report_path = "/app/output/optimization_report.md"
    if not os.path.exists(report_path):
        assert False, "optimization_report.md not found"
    with open(report_path) as f:
        content = f.read().lower()
    has_numbers = bool(re.search(r'\d+\.?\d*\s*(ms|sec|s\b|%)', content))
    assert has_numbers, "Report should contain quantitative metrics (ms, sec, %)"


def test_benchmark_results_fields():
    """benchmark_results.json must have all required metric fields."""
    results = get_benchmark_results()
    required_fields = [
        "total_ops", "total_time_sec", "throughput_ops_per_sec",
        "hit_rate", "total_hits", "total_misses", "total_writes",
        "p50_latency_ms", "p95_latency_ms", "p99_latency_ms",
        "avg_worker_utilization", "worker_utilizations",
        "contention_ratio", "stats_overhead_ms",
        "rehash_count", "cache_size", "read_write_ratio",
    ]
    missing = [f for f in required_fields if f not in results]
    assert len(missing) == 0, f"Missing fields in benchmark_results.json: {missing}"


# -- Source Code Optimization Tests ------------------------------------------

def test_no_forbidden_imports():
    """Must use threading only -- no multiprocessing or asyncio."""
    for module in ["hash_map.py", "cache_policy.py", "server.py", "stats.py", "rehash.py"]:
        src = get_non_comment_lines(read_source(module))
        assert "import multiprocessing" not in src, \
            f"{module} uses forbidden import: multiprocessing"
        assert "import asyncio" not in src, \
            f"{module} uses forbidden import: asyncio"


def test_benchmark_not_modified():
    """benchmark.py must not be modified from original."""
    src = read_source("benchmark.py")
    assert "def run_benchmark" in src, "benchmark.py missing run_benchmark"
    assert "DO NOT MODIFY" in src, "benchmark.py missing DO NOT MODIFY marker"


def test_public_api_preserved():
    """Core classes must exist with original names."""
    hm_src = read_source("hash_map.py")
    assert "class ConcurrentHashMap" in hm_src, "ConcurrentHashMap class missing"

    cp_src = read_source("cache_policy.py")
    assert "class CachePolicy" in cp_src, "CachePolicy class missing"

    sv_src = read_source("server.py")
    assert "class CacheServer" in sv_src, "CacheServer class missing"

    st_src = read_source("stats.py")
    assert "class StatsCollector" in st_src, "StatsCollector class missing"


def test_lock_striping_or_partitioning():
    """hash_map.py should use lock striping or partitioned locks instead of single global lock."""
    src = get_non_comment_lines(read_source("hash_map.py"))
    has_striping = any(term in src for term in [
        "stripe", "partition", "segment", "_locks", "lock_array",
        "num_locks", "num_stripes", "stripe_index", "bucket_lock",
        "shard", "RLock()", "_stripe",
    ])
    assert has_striping, \
        "hash_map.py should use lock striping/partitioning instead of single global lock"


def test_no_global_lock_in_hashmap():
    """hash_map.py should not rely on a single self._lock for all operations."""
    src = get_non_comment_lines(read_source("hash_map.py"))
    lines = src.split('\n')
    # Count distinct methods that use 'with self._lock:'
    methods_with_global_lock = set()
    current_method = None
    for line in lines:
        if 'def ' in line:
            current_method = line.strip()
        if current_method and 'with self._lock:' in line:
            methods_with_global_lock.add(current_method)
    # If 4+ methods all use self._lock, it's still single global lock
    assert len(methods_with_global_lock) < 4, \
        f"hash_map.py still uses self._lock in {len(methods_with_global_lock)} methods -- not partitioned"


def test_no_linear_scan_on_get():
    """hash_map.py get() should not scan ALL buckets for expired entries."""
    src = get_non_comment_lines(read_source("hash_map.py"))
    # Look for _scan_expired_entries call in get method
    get_match = re.search(r'def get\(.*?\).*?(?=\n    def |\Z)', src, re.DOTALL)
    if get_match:
        get_body = get_match.group()
        assert '_scan_expired_entries' not in get_body, \
            "get() should not call _scan_expired_entries (O(n) scan under lock)"


def test_no_sleep_busywait_in_hashmap():
    """hash_map.py should not use time.sleep for busy-wait during rehash."""
    src = get_non_comment_lines(read_source("hash_map.py"))
    # Check get() and put() methods for time.sleep
    for method_name in ['get', 'put']:
        method_match = re.search(
            rf'def {method_name}\(.*?\).*?(?=\n    def |\Z)', src, re.DOTALL
        )
        if method_match:
            method_body = method_match.group()
            assert 'time.sleep' not in method_body, \
                f"{method_name}() should not use time.sleep busy-wait"


def test_per_worker_or_striped_stats():
    """stats.py should use per-worker or lock-striped stats instead of single global lock."""
    src = get_non_comment_lines(read_source("stats.py"))
    has_per_worker = any(term in src for term in [
        "thread_local", "threading.local", "per_worker", "_worker_data",
        "worker_stats", "_local", "worker_lock", "stripe",
        "collections.deque", "bisect", "atomic",
    ])
    assert has_per_worker, \
        "stats.py should use per-worker or lock-striped stats collection"


def test_no_sort_in_percentile():
    """stats.py percentile computation should not sort the full list every call."""
    src = get_non_comment_lines(read_source("stats.py"))
    # Find get_read_percentiles method
    method_match = re.search(
        r'def get_read_percentiles\(.*?\).*?(?=\n    def |\Z)', src, re.DOTALL
    )
    if method_match:
        method_body = method_match.group()
        assert 'sorted(' not in method_body and '.sort()' not in method_body, \
            "get_read_percentiles should not sort full list each call"


def test_lru_not_global_lock():
    """cache_policy.py should not use single global lock for all operations."""
    src = get_non_comment_lines(read_source("cache_policy.py"))
    lines = src.split('\n')
    methods_with_global_lock = set()
    current_method = None
    for line in lines:
        if 'def ' in line:
            current_method = line.strip()
        if current_method and 'with self._lock:' in line:
            methods_with_global_lock.add(current_method)
    # If 3+ methods use self._lock, it's still single global
    assert len(methods_with_global_lock) < 3, \
        f"cache_policy.py still uses self._lock in {len(methods_with_global_lock)} methods"


def test_condition_or_event_for_rehash():
    """Rehash waiting should use Condition/Event instead of sleep busy-wait."""
    rehash_src = get_non_comment_lines(read_source("rehash.py"))
    hm_src = get_non_comment_lines(read_source("hash_map.py"))
    combined = rehash_src + "\n" + hm_src

    has_condition = any(term in combined for term in [
        "threading.Condition", "Condition(", ".wait(", "threading.Event",
        "Event()", ".notify", "_cond", "_event",
    ])
    # OR: no rehash waiting at all (incremental rehash doesn't need it)
    has_incremental = any(term in combined for term in [
        "incremental", "_migrated", "migrate_bucket", "lazy_rehash",
        "progressive", "gradual",
    ])
    assert has_condition or has_incremental, \
        "Should use Condition/Event for rehash wait, or implement incremental rehash"


def test_batch_operations_optimized():
    """batch_get/batch_put should not call individual get/put in loop."""
    src = get_non_comment_lines(read_source("hash_map.py"))
    # Check batch_get
    batch_get_match = re.search(
        r'def batch_get\(.*?\).*?(?=\n    def |\Z)', src, re.DOTALL
    )
    if batch_get_match:
        body = batch_get_match.group()
        # Should NOT call self.get() in a loop
        assert 'self.get(' not in body, \
            "batch_get should not call self.get() individually"

    # Check batch_put
    batch_put_match = re.search(
        r'def batch_put\(.*?\).*?(?=\n    def |\Z)', src, re.DOTALL
    )
    if batch_put_match:
        body = batch_put_match.group()
        assert 'self.put(' not in body, \
            "batch_put should not call self.put() individually"


def test_hashmap_has_required_methods():
    """ConcurrentHashMap must have get, put, delete, contains, size, keys methods."""
    src = read_source("hash_map.py")
    for method in ["def get(", "def put(", "def delete(", "def contains(",
                    "def size(", "def keys("]:
        assert method in src, f"ConcurrentHashMap missing {method}"


def test_cache_policy_has_required_methods():
    """CachePolicy must have on_access, on_insert, on_delete, evict methods."""
    src = read_source("cache_policy.py")
    for method in ["def on_access(", "def on_insert(", "def on_delete(",
                    "def evict("]:
        assert method in src, f"CachePolicy missing {method}"


def test_stats_has_required_methods():
    """StatsCollector must have record_operation, get_read_percentiles, measure_overhead."""
    src = read_source("stats.py")
    for method in ["def record_operation(", "def get_read_percentiles(",
                    "def measure_overhead("]:
        assert method in src, f"StatsCollector missing {method}"


def test_no_unsafe_eval_exec():
    """No use of unsafe eval, exec, or subprocess for core operations."""
    for module in ["hash_map.py", "cache_policy.py", "server.py", "stats.py", "rehash.py"]:
        src = get_non_comment_lines(read_source(module))
        for danger in ["eval(", "exec(", "os.system("]:
            assert danger not in src, f"{module} uses unsafe {danger}"


# -- Validation Tests --------------------------------------------------------

def test_total_time_reasonable():
    """Total time should be positive and reasonable."""
    results = get_benchmark_results()
    assert 0.01 < results["total_time_sec"] < 60, \
        f"Total time {results['total_time_sec']}s seems unreasonable"


def test_p99_latency_positive():
    """P99 latency should be non-negative."""
    results = get_benchmark_results()
    assert results["p99_latency_ms"] >= 0, "P99 latency should be non-negative"


def test_contention_ratio_valid():
    """Contention ratio should be between 0 and 1."""
    results = get_benchmark_results()
    assert 0 <= results["contention_ratio"] <= 1.0, \
        f"Contention ratio {results['contention_ratio']} out of range [0, 1]"


def test_utilization_valid():
    """Utilization should be between 0 and 1."""
    results = get_benchmark_results()
    assert 0 <= results["avg_worker_utilization"] <= 1.0, \
        f"Utilization {results['avg_worker_utilization']} out of range [0, 1]"


def test_hit_rate_valid():
    """Hit rate should be between 0 and 1."""
    results = get_benchmark_results()
    assert 0 <= results["hit_rate"] <= 1.0, \
        f"Hit rate {results['hit_rate']} out of range [0, 1]"


def test_throughput_positive():
    """Throughput should be a positive number."""
    results = get_benchmark_results()
    assert results["throughput_ops_per_sec"] > 0, "Throughput should be positive"


def test_worker_utilization_balanced():
    """Worker utilizations should be roughly balanced."""
    results = get_benchmark_results()
    utils = results.get("worker_utilizations", {})
    if len(utils) < 2:
        assert False, "Not enough worker utilization data"
    values = list(utils.values())
    min_util = min(values)
    max_util = max(values)
    assert max_util - min_util < 0.5, \
        f"Worker utilization imbalanced: min={min_util:.3f}, max={max_util:.3f}"
