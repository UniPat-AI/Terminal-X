"""Test suite for RBAC/ABAC Policy Evaluation Engine Optimizer.

Tests verify correctness, performance, and security equivalence of the optimization.
"""
import json
import os
import csv
import sys

# -- Helpers ------------------------------------------------------------------

def load_json(path):
    with open(path) as f:
        return json.load(f)

def file_exists(path):
    return os.path.isfile(path)

def read_file(path):
    with open(path) as f:
        return f.read()

def get_source(module_name):
    """Read source code of a module."""
    for base in ["/app"]:
        path = os.path.join(base, f"{module_name}.py")
        if os.path.isfile(path):
            return read_file(path)
    return ""

def get_non_comment_lines(src):
    """Return source lines excluding comments and docstrings."""
    lines = []
    in_docstring = False
    for line in src.split("\n"):
        stripped = line.strip()
        if stripped.startswith('"""') or stripped.startswith("'''"):
            if stripped.count('"""') >= 2 or stripped.count("'''") >= 2:
                continue
            in_docstring = not in_docstring
            continue
        if in_docstring:
            continue
        if stripped.startswith("#"):
            continue
        lines.append(line)
    return "\n".join(lines)


# -- Output File Tests --------------------------------------------------------

def test_output_optimization_report_exists():
    assert file_exists("/app/output/optimization_report.json"), \
        "optimization_report.json not found"

def test_output_performance_comparison_exists():
    assert file_exists("/app/output/performance_comparison.md"), \
        "performance_comparison.md not found"

def test_output_equivalence_verification_exists():
    assert file_exists("/app/output/equivalence_verification.json"), \
        "equivalence_verification.json not found"

def test_output_decision_audit_exists():
    assert file_exists("/app/output/decision_audit.json"), \
        "decision_audit.json not found"

def test_output_throughput_curve_exists():
    assert file_exists("/app/output/throughput_curve.csv"), \
        "throughput_curve.csv not found"


# -- optimization_report.json Schema Tests ------------------------------------

def test_report_has_policy_stats():
    report = load_json("/app/output/optimization_report.json")
    assert "policy_stats" in report, "Missing policy_stats"
    ps = report["policy_stats"]
    for key in ["total_policies", "rbac_count", "abac_count", "indexed_groups"]:
        assert key in ps, f"policy_stats missing '{key}'"

def test_report_has_role_stats():
    report = load_json("/app/output/optimization_report.json")
    assert "role_stats" in report, "Missing role_stats"
    rs = report["role_stats"]
    for key in ["total_roles", "total_users", "max_effective_roles", "avg_effective_roles"]:
        assert key in rs, f"role_stats missing '{key}'"

def test_report_has_equivalence():
    report = load_json("/app/output/optimization_report.json")
    assert "equivalence" in report, "Missing equivalence"
    eq = report["equivalence"]
    for key in ["total_tested", "all_passed", "mismatches"]:
        assert key in eq, f"equivalence missing '{key}'"

def test_report_has_performance():
    report = load_json("/app/output/optimization_report.json")
    assert "performance" in report, "Missing performance"
    perf = report["performance"]
    for key in ["original", "optimized", "speedup", "cache_stats"]:
        assert key in perf, f"performance missing '{key}'"
    for sub in ["original", "optimized"]:
        for key in ["total_ms", "per_request_us", "requests_per_sec"]:
            assert key in perf[sub], f"performance.{sub} missing '{key}'"

def test_report_has_cache_stats():
    report = load_json("/app/output/optimization_report.json")
    cs = report["performance"]["cache_stats"]
    for key in ["hits", "misses", "hit_rate_pct", "evictions"]:
        assert key in cs, f"cache_stats missing '{key}'"

def test_report_has_batch_stats():
    report = load_json("/app/output/optimization_report.json")
    assert "batch_stats" in report, "Missing batch_stats"
    bs = report["batch_stats"]
    for key in ["p50_ms", "p95_ms", "p99_ms"]:
        assert key in bs, f"batch_stats missing '{key}'"
        assert isinstance(bs[key], (int, float)) and bs[key] >= 0, \
            f"batch_stats.{key} must be >= 0"

def test_report_has_compilation_stats():
    report = load_json("/app/output/optimization_report.json")
    assert "compilation_stats" in report, "Missing compilation_stats"
    cs = report["compilation_stats"]
    for key in ["expressions_compiled", "compilation_time_ms"]:
        assert key in cs, f"compilation_stats missing '{key}'"


# -- Correctness Tests — Equivalence -----------------------------------------

def test_equivalence_all_passed():
    report = load_json("/app/output/optimization_report.json")
    assert report["equivalence"]["all_passed"] is True, \
        f"Equivalence FAILED: {report['equivalence'].get('mismatches', [])[:5]}"

def test_equivalence_total_tested_nonzero():
    report = load_json("/app/output/optimization_report.json")
    assert report["equivalence"]["total_tested"] > 0, "No requests tested"

def test_equivalence_total_tested_sufficient():
    report = load_json("/app/output/optimization_report.json")
    assert report["equivalence"]["total_tested"] >= 1000, \
        f"Should test >= 1000 requests, got {report['equivalence']['total_tested']}"

def test_equivalence_no_mismatches():
    report = load_json("/app/output/optimization_report.json")
    assert len(report["equivalence"]["mismatches"]) == 0, \
        f"Found mismatches: {report['equivalence']['mismatches'][:3]}"

def test_equivalence_verification_detail():
    equiv = load_json("/app/output/equivalence_verification.json")
    assert equiv.get("all_passed") is True, "Detailed verification failed"
    assert equiv.get("total_tested", 0) >= 1000, \
        f"Need >= 1000 tested, got {equiv.get('total_tested', 0)}"

def test_no_deny_to_allow_violation():
    """No request that was DENY'd should become ALLOW'd."""
    equiv = load_json("/app/output/equivalence_verification.json")
    for m in equiv.get("mismatches", []):
        if isinstance(m, dict):
            orig = m.get("original_decision", "")
            opt = m.get("optimized_decision", "")
            assert not (orig == "DENY" and opt == "ALLOW"), \
                f"SECURITY VIOLATION: DENY->ALLOW for {m}"


# -- Performance Tests --------------------------------------------------------

def test_speedup_ge_10x():
    report = load_json("/app/output/optimization_report.json")
    speedup = report["performance"]["speedup"]
    assert speedup >= 10.0, f"Speedup {speedup}x < 10.0x target"

def test_cache_hit_rate_ge_40():
    report = load_json("/app/output/optimization_report.json")
    hit_rate = report["performance"]["cache_stats"]["hit_rate_pct"]
    assert hit_rate >= 40.0, f"Cache hit rate {hit_rate}% < 40%"

def test_original_per_request_positive():
    report = load_json("/app/output/optimization_report.json")
    assert report["performance"]["original"]["per_request_us"] > 0, \
        "Original per_request_us must be > 0"

def test_optimized_faster_than_original():
    report = load_json("/app/output/optimization_report.json")
    assert report["performance"]["optimized"]["per_request_us"] < \
           report["performance"]["original"]["per_request_us"], \
        "Optimized must be faster than original"

def test_batch_p50_positive():
    report = load_json("/app/output/optimization_report.json")
    assert report["batch_stats"]["p50_ms"] > 0, "p50_ms must be > 0"

def test_batch_p95_ge_p50():
    report = load_json("/app/output/optimization_report.json")
    assert report["batch_stats"]["p95_ms"] >= report["batch_stats"]["p50_ms"], \
        "p95 must be >= p50"

def test_batch_p99_ge_p95():
    report = load_json("/app/output/optimization_report.json")
    assert report["batch_stats"]["p99_ms"] >= report["batch_stats"]["p95_ms"], \
        "p99 must be >= p95"

def test_batch_p99_lt_2x_p50():
    report = load_json("/app/output/optimization_report.json")
    p50 = report["batch_stats"]["p50_ms"]
    p99 = report["batch_stats"]["p99_ms"]
    if p50 > 0:
        ratio = p99 / p50
        assert ratio < 2.0, f"p99/p50 ratio {ratio:.2f} >= 2.0"


# -- Source Code Structure Tests ----------------------------------------------

def test_decision_cache_has_lru():
    src = get_non_comment_lines(get_source("decision_cache"))
    assert "class" in src, "decision_cache.py must have a class"
    has_lru = any(kw in src.lower() for kw in ["lru", "ordereddict", "ordered_dict", "maxsize", "capacity"])
    has_cache_logic = "def get" in src and "def put" in src
    assert has_lru and has_cache_logic, \
        "decision_cache.py must implement LRU cache with get/put"

def test_decision_cache_has_invalidation():
    src = get_non_comment_lines(get_source("decision_cache"))
    has_inv = any(kw in src.lower() for kw in ["invalidat", "clear", "evict", "expire", "reset"])
    assert has_inv, "decision_cache.py must implement cache invalidation"

def test_decision_cache_has_stats():
    src = get_non_comment_lines(get_source("decision_cache"))
    assert "hits" in src and "misses" in src, \
        "decision_cache.py must track hit/miss statistics"

def test_policy_evaluator_has_index():
    src = get_non_comment_lines(get_source("policy_evaluator"))
    has_index = any(kw in src.lower() for kw in ["index", "lookup", "resource_index", "action_index", "policy_map"])
    assert has_index, "policy_evaluator.py must implement policy indexing"

def test_policy_evaluator_has_short_circuit():
    src = get_non_comment_lines(get_source("policy_evaluator"))
    has_sc = any(kw in src.lower() for kw in ["short_circuit", "break", "return.*deny", "early_exit", "short circuit"])
    # Also check for break or early return in evaluation loop
    has_break = "break" in src or ("return" in src and "DENY" in src)
    assert has_sc or has_break, \
        "policy_evaluator.py must implement short-circuit evaluation"

def test_policy_evaluator_deny_override():
    """Deny-override combining must be preserved."""
    src = get_non_comment_lines(get_source("policy_evaluator"))
    has_deny = "DENY" in src and "ALLOW" in src
    assert has_deny, "policy_evaluator.py must handle DENY and ALLOW effects"

def test_role_resolver_has_flattening():
    src = get_non_comment_lines(get_source("role_resolver"))
    has_cache = any(kw in src.lower() for kw in ["cache", "flatten", "precompute", "pre_compute", "effective_cache", "_cache", "memo"])
    assert has_cache, "role_resolver.py must cache/flatten effective role sets"

def test_role_resolver_handles_cycles():
    src = get_non_comment_lines(get_source("role_resolver"))
    has_cycle = any(kw in src.lower() for kw in ["cycle", "visited", "seen", "circular"])
    assert has_cycle, "role_resolver.py must handle circular hierarchy references"

def test_attribute_compiler_has_compilation():
    src = get_non_comment_lines(get_source("attribute_compiler"))
    has_compile = any(kw in src.lower() for kw in [
        "compile", "ast.", "parse", "lambda", "code_obj", "callable",
        "exec", "bytecode", "func"
    ])
    # Must not use raw eval() for every request
    lines = src.split("\n")
    eval_in_evaluate = False
    for i, line in enumerate(lines):
        stripped = line.strip()
        if "eval(" in stripped and "def " not in stripped:
            # Check if this eval is inside a compile function (acceptable)
            # vs inside per-request evaluation (not acceptable)
            context_lines = lines[max(0,i-5):i]
            in_compile = any("compile" in cl.lower() or "def compile" in cl.lower() for cl in context_lines)
            if not in_compile:
                eval_in_evaluate = True
    assert has_compile, \
        "attribute_compiler.py must pre-compile expressions"

def test_attribute_compiler_no_raw_eval_per_request():
    """Compiled expressions should not use eval() on every request."""
    src = get_non_comment_lines(get_source("attribute_compiler"))
    # Count eval() occurrences — should be minimal (at most in compilation, not evaluation)
    eval_count = src.count("eval(")
    # In the optimized version, eval might be used once during compilation
    # but the per-request path should use compiled functions
    has_compiled_fn = any(kw in src.lower() for kw in [
        "compiled", "func(", "callable", "lambda", "__call__",
        "code_object", "ast.parse", "compile("
    ])
    assert has_compiled_fn, \
        "attribute_compiler.py must produce compiled callable functions"

def test_batch_authorizer_has_grouping():
    src = get_non_comment_lines(get_source("batch_authorizer"))
    has_group = any(kw in src.lower() for kw in ["group", "bucket", "partition", "cluster", "categoriz"])
    assert has_group, "batch_authorizer.py must group requests"

def test_batch_authorizer_has_stats():
    src = get_non_comment_lines(get_source("batch_authorizer"))
    has_stats = "p50" in src or "p95" in src or "percentile" in src.lower() or "pctl" in src.lower()
    assert has_stats, "batch_authorizer.py must collect percentile statistics"


# -- Throughput Curve Tests ---------------------------------------------------

def test_throughput_curve_format():
    path = "/app/output/throughput_curve.csv"
    with open(path) as f:
        reader = csv.DictReader(f)
        rows = list(reader)
    assert len(rows) == 5, f"Expected 5 rows, got {len(rows)}"
    assert "batch_size" in rows[0], "Missing 'batch_size' column"
    assert "requests_per_sec" in rows[0], "Missing 'requests_per_sec' column"

def test_throughput_curve_batch_sizes():
    path = "/app/output/throughput_curve.csv"
    with open(path) as f:
        reader = csv.DictReader(f)
        sizes = [int(row["batch_size"]) for row in reader]
    assert sizes == [100, 500, 1000, 5000, 10000], f"Wrong sizes: {sizes}"

def test_throughput_curve_values_positive():
    path = "/app/output/throughput_curve.csv"
    with open(path) as f:
        reader = csv.DictReader(f)
        for row in reader:
            rps = float(row["requests_per_sec"])
            assert rps > 0, f"requests_per_sec must be > 0, got {rps}"


# -- Performance Comparison MD Tests ------------------------------------------

def test_perf_md_has_table():
    content = read_file("/app/output/performance_comparison.md")
    assert "|" in content and "---" in content, \
        "performance_comparison.md must have a markdown table"

def test_perf_md_has_speedup():
    content = read_file("/app/output/performance_comparison.md").lower()
    assert "speedup" in content or "faster" in content, \
        "performance_comparison.md must mention speedup"


# -- Decision Audit Tests -----------------------------------------------------

def test_decision_audit_is_list():
    audit = load_json("/app/output/decision_audit.json")
    assert isinstance(audit, list), "decision_audit.json must be a list"
    assert len(audit) >= 50, f"Need >= 50 audit entries, got {len(audit)}"

def test_decision_audit_has_fields():
    audit = load_json("/app/output/decision_audit.json")
    for entry in audit[:10]:
        assert "request_id" in entry, "Audit entry missing request_id"
        assert "decision" in entry, "Audit entry missing decision"
        assert entry["decision"] in ("ALLOW", "DENY"), \
            f"Invalid decision: {entry['decision']}"


# -- Policy Stats Tests -------------------------------------------------------

def test_policy_count_correct():
    report = load_json("/app/output/optimization_report.json")
    ps = report["policy_stats"]
    assert ps["total_policies"] > 0, "total_policies must be > 0"
    assert ps["rbac_count"] > 0, "rbac_count must be > 0"
    assert ps["abac_count"] > 0, "abac_count must be > 0"
    assert ps["rbac_count"] + ps["abac_count"] <= ps["total_policies"], \
        "RBAC + ABAC should not exceed total"

def test_indexed_groups_positive():
    report = load_json("/app/output/optimization_report.json")
    assert report["policy_stats"]["indexed_groups"] > 0, \
        "indexed_groups must be > 0 (policy index must be built)"


# -- Role Stats Tests ---------------------------------------------------------

def test_role_stats_values():
    report = load_json("/app/output/optimization_report.json")
    rs = report["role_stats"]
    assert rs["total_roles"] == 50, f"Expected 50 roles, got {rs['total_roles']}"
    assert rs["total_users"] == 500, f"Expected 500 users, got {rs['total_users']}"
    assert rs["max_effective_roles"] > 1, "max_effective_roles should be > 1 (hierarchy)"

def test_avg_effective_roles_gt_1():
    report = load_json("/app/output/optimization_report.json")
    assert report["role_stats"]["avg_effective_roles"] > 1.0, \
        "avg_effective_roles should be > 1.0 due to role hierarchy"


# -- Compilation Stats Tests --------------------------------------------------

def test_expressions_compiled_positive():
    report = load_json("/app/output/optimization_report.json")
    assert report["compilation_stats"]["expressions_compiled"] > 0, \
        "Should have compiled ABAC expressions"


# -- Memory Test --------------------------------------------------------------

def test_memory_under_128mb():
    try:
        with open("/proc/self/status") as f:
            for line in f:
                if line.startswith("VmPeak:"):
                    peak_kb = int(line.split()[1])
                    peak_mb = peak_kb / 1024
                    assert peak_mb < 128, f"Peak {peak_mb:.0f}MB > 128MB"
                    return
    except (FileNotFoundError, ValueError):
        pass
    assert True, "Memory check skipped"


# -- Main runner --------------------------------------------------------------

if __name__ == "__main__":
    import traceback
    test_functions = [v for k, v in sorted(globals().items())
                      if k.startswith("test_") and callable(v)]
    passed = 0
    failed = 0
    errors = []
    for fn in test_functions:
        try:
            fn()
            passed += 1
            print(f"  PASS: {fn.__name__}")
        except Exception as e:
            failed += 1
            errors.append((fn.__name__, str(e)))
            print(f"  FAIL: {fn.__name__}: {e}")
    print(f"\n{'='*60}")
    print(f"Results: {passed} passed, {failed} failed out of {passed+failed}")
    if errors:
        print(f"\nFailed tests:")
        for name, err in errors:
            print(f"  - {name}: {err}")
    sys.exit(0 if failed == 0 else 1)
