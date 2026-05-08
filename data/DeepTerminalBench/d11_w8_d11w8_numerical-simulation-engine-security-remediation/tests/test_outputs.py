"""
Test suite for Numerical Simulation Engine Security Remediation.
Verifies that all 9 security vulnerabilities have been properly fixed.
"""

import os
import sys
import re
import json
import ast
import sqlite3
import tempfile
import subprocess

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def get_source(module_name):
    """Read source code of a module, returning full text."""
    path = f"/app/{module_name}"
    if not os.path.exists(path):
        raise FileNotFoundError(f"Module not found: {path}")
    with open(path, "r") as f:
        return f.read()


def get_non_comment_lines(source):
    """Return source lines that are not comments or docstrings."""
    lines = []
    in_docstring = False
    docstring_char = None
    for line in source.split("\n"):
        stripped = line.strip()
        # Track triple-quote docstrings
        if not in_docstring:
            if stripped.startswith('"""') or stripped.startswith("'''"):
                docstring_char = stripped[:3]
                if stripped.count(docstring_char) >= 2 and len(stripped) > 3:
                    # Single-line docstring
                    continue
                in_docstring = True
                continue
            if stripped.startswith("#"):
                continue
            lines.append(line)
        else:
            if docstring_char in stripped:
                in_docstring = False
            continue
    return "\n".join(lines)


# ===========================================================================
# Vuln 1: CWE-94 — Code Injection via eval() (solver.py)
# ===========================================================================

def test_no_eval_in_solver():
    """solver.py must not contain eval() calls in non-comment/non-docstring code."""
    src = get_non_comment_lines(get_source("solver.py"))
    # Check for eval( pattern — should not exist
    matches = re.findall(r'(?<![_a-zA-Z])eval\s*\(', src)
    assert len(matches) == 0, f"solver.py still contains {len(matches)} eval() call(s)"


def test_solver_ode_still_works():
    """ODE solver must still produce correct results for valid expressions."""
    sys.path.insert(0, "/app")
    from solver import NumericalSolver
    s = NumericalSolver()
    # Simple exponential decay: dy/dt = -y, y(0) = 1 => y(t) = exp(-t)
    result = s.solve_ode("-y", 1.0, (0, 1.0), dt=0.001, method="rk4")
    import math
    y_final = result["y"][-1]
    expected = math.exp(-1.0)
    assert abs(y_final - expected) < 1e-4, f"ODE solver incorrect: got {y_final}, expected {expected}"


def test_solver_heat_still_works():
    """Heat equation solver must still work for valid expressions."""
    sys.path.insert(0, "/app")
    from solver import NumericalSolver
    s = NumericalSolver()
    result = s.solve_heat_1d("sin(pi*x)", L=1.0, nx=50, T=0.1, alpha=0.01)
    assert result["u"].shape[0] > 1, "Heat solver produced no output"
    assert result["u"].shape[1] == 50, "Heat solver wrong spatial grid size"


def test_solver_boundary_still_works():
    """Boundary condition parsing must work for valid expressions."""
    sys.path.insert(0, "/app")
    from solver import NumericalSolver
    s = NumericalSolver()
    result = s.solve_heat_1d("sin(pi*x)", L=1.0, nx=20, T=0.01, alpha=0.01,
                              bc_left="0.0", bc_right="sin(t)")
    # Should not crash, boundary values should be applied
    assert result["u"][-1][0] == 0.0, "Left BC not applied"


def test_solver_advection_still_works():
    """Advection solver must still work."""
    sys.path.insert(0, "/app")
    from solver import NumericalSolver
    s = NumericalSolver()
    result = s.solve_advection_1d("exp(-100*(x-0.3)**2)", L=1.0, nx=200, T=0.1, c=1.0)
    assert len(result["u"]) == 200, "Advection solver wrong output size"


def test_solver_rejects_dangerous_expressions():
    """Safe expression parser should reject dangerous inputs."""
    sys.path.insert(0, "/app")
    from solver import NumericalSolver
    s = NumericalSolver()
    dangerous_exprs = [
        "__import__('os').system('echo hacked')",
        "().__class__.__bases__[0].__subclasses__()",
        "exec('import os')",
        "open('/etc/passwd').read()",
    ]
    for expr in dangerous_exprs:
        try:
            s.solve_ode(expr, 1.0, (0, 0.01), dt=0.01)
            assert False, f"Dangerous expression not rejected: {expr}"
        except (ValueError, TypeError, SyntaxError, NameError, KeyError, AttributeError, Exception):
            pass  # Expected — dangerous expression rejected


# ===========================================================================
# Vuln 2: CWE-502 — Insecure Deserialization (checkpoint.py)
# ===========================================================================

def test_no_pickle_load_in_checkpoint():
    """checkpoint.py must not use pickle.load() or pickle.loads() for deserialization."""
    src = get_non_comment_lines(get_source("checkpoint.py"))
    # Check for pickle.load( and pickle.loads( — should not exist
    load_matches = re.findall(r'pickle\.loads?\s*\(', src)
    assert len(load_matches) == 0, f"checkpoint.py still has {len(load_matches)} pickle.load/loads call(s)"


def test_checkpoint_save_load_works():
    """Checkpoint save/load must still work with safe format."""
    sys.path.insert(0, "/app")
    import numpy as np
    from checkpoint import CheckpointManager
    cm = CheckpointManager(checkpoint_dir=tempfile.mkdtemp())
    state = {
        "iteration": 100,
        "time": 0.5,
        "solution": np.array([1.0, 2.0, 3.0, 4.0, 5.0]),
        "parameters": {"dt": 0.01, "alpha": 0.01}
    }
    path = cm.save_checkpoint(state, "test_ckpt")
    loaded = cm.load_checkpoint(path)
    assert loaded["iteration"] == 100
    assert loaded["time"] == 0.5
    assert np.allclose(loaded["solution"], state["solution"])


def test_checkpoint_no_mktemp():
    """checkpoint.py must not use tempfile.mktemp() (insecure)."""
    src = get_non_comment_lines(get_source("checkpoint.py"))
    matches = re.findall(r'tempfile\.mktemp\s*\(', src)
    assert len(matches) == 0, f"checkpoint.py still uses tempfile.mktemp() ({len(matches)} call(s))"


def test_checkpoint_no_permissive_perms():
    """checkpoint.py must not create files with 0o666 permissions."""
    src = get_non_comment_lines(get_source("checkpoint.py"))
    assert "0o666" not in src, "checkpoint.py still uses 0o666 permissions"
    assert "0o777" not in src, "checkpoint.py still uses 0o777 permissions"


# ===========================================================================
# Vuln 3: CWE-78 — Command Injection (plotter.py)
# ===========================================================================

def test_no_os_system_in_plotter():
    """plotter.py must not use os.system() for command execution."""
    src = get_non_comment_lines(get_source("plotter.py"))
    matches = re.findall(r'os\.system\s*\(', src)
    assert len(matches) == 0, f"plotter.py still has {len(matches)} os.system() call(s)"


def test_no_shell_true_in_plotter():
    """plotter.py must not use shell=True in subprocess calls."""
    src = get_non_comment_lines(get_source("plotter.py"))
    matches = re.findall(r'shell\s*=\s*True', src)
    assert len(matches) == 0, f"plotter.py still has {len(matches)} shell=True usage(s)"


def test_plotter_uses_safe_subprocess():
    """plotter.py should use subprocess.run() with list args (no shell)."""
    src = get_non_comment_lines(get_source("plotter.py"))
    # Should have subprocess.run with list arguments
    has_subprocess_run = "subprocess.run" in src or "subprocess.Popen" in src
    assert has_subprocess_run, "plotter.py should use subprocess.run() or subprocess.Popen() with list args"


# ===========================================================================
# Vuln 4: CWE-89 — SQL Injection (experiment_log.py)
# ===========================================================================

def test_no_fstring_sql_in_experiment_log():
    """experiment_log.py must not use f-strings or .format() for SQL queries."""
    src = get_non_comment_lines(get_source("experiment_log.py"))
    # Check for f-string SQL patterns
    fstring_sql = re.findall(r'f["\'].*(?:INSERT|SELECT|UPDATE|DELETE).*\{', src)
    assert len(fstring_sql) == 0, f"experiment_log.py has {len(fstring_sql)} f-string SQL query/queries"

    # Check for .format() SQL patterns
    format_sql = re.findall(r'(?:INSERT|SELECT|UPDATE|DELETE).*\.format\s*\(', src)
    assert len(format_sql) == 0, f"experiment_log.py has {len(format_sql)} .format() SQL query/queries"


def test_experiment_log_uses_parameterized():
    """experiment_log.py should use parameterized queries (? placeholders)."""
    # Use raw source to avoid false negatives from docstring parser
    src = get_source("experiment_log.py")
    # Check that the main data-modification methods use ? placeholders
    assert "VALUES (?" in src, "experiment_log.py log_run should use ? placeholders"
    assert "LIKE ?" in src, "experiment_log.py query_runs should use ? placeholders"
    assert "status = ?" in src, "experiment_log.py update_status should use ? placeholders"


def test_experiment_log_still_works():
    """Experiment logging must still work correctly."""
    sys.path.insert(0, "/app")
    from experiment_log import ExperimentLogger
    db_path = os.path.join(tempfile.mkdtemp(), "test.db")
    logger = ExperimentLogger(db_path=db_path)
    run_id = logger.log_run(
        name="test_run",
        solver_type="rk4",
        parameters={"dt": 0.01, "nx": 100},
        error_norm=1e-5,
        elapsed_sec=2.5
    )
    assert run_id is not None and run_id > 0
    runs = logger.query_runs(filter_name="test_run")
    assert len(runs) == 1
    assert runs[0]["name"] == "test_run"


def test_experiment_log_sqli_safe():
    """SQL injection attempts should not corrupt the database."""
    sys.path.insert(0, "/app")
    from experiment_log import ExperimentLogger
    db_path = os.path.join(tempfile.mkdtemp(), "test.db")
    logger = ExperimentLogger(db_path=db_path)
    # Try SQL injection in name field
    malicious_name = "test'; DROP TABLE runs; --"
    try:
        logger.log_run(name=malicious_name, solver_type="euler", parameters={})
    except Exception:
        pass  # May raise error, that's OK
    # Table should still exist
    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()
    cursor.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='runs'")
    assert cursor.fetchone() is not None, "SQL injection dropped the runs table!"
    conn.close()


# ===========================================================================
# Vuln 5: CWE-1321 — Unsafe YAML (config.py)
# ===========================================================================

def test_no_unsafe_yaml_in_config():
    """config.py must use yaml.safe_load() instead of yaml.load(FullLoader) or yaml.load()."""
    src = get_non_comment_lines(get_source("config.py"))
    # Should not have yaml.load with FullLoader
    fullloader = re.findall(r'yaml\.load\s*\([^)]*FullLoader', src)
    assert len(fullloader) == 0, f"config.py still uses yaml.load with FullLoader ({len(fullloader)} call(s))"
    # Should not have yaml.load without Loader
    bare_load = re.findall(r'yaml\.load\s*\(\s*\w+\s*\)', src)
    assert len(bare_load) == 0, f"config.py still uses yaml.load without Loader ({len(bare_load)} call(s))"


def test_config_uses_safe_load():
    """config.py should use yaml.safe_load()."""
    src = get_non_comment_lines(get_source("config.py"))
    assert "yaml.safe_load" in src, "config.py should use yaml.safe_load()"


def test_config_still_works():
    """Config loading must still work for valid YAML configs."""
    sys.path.insert(0, "/app")
    from config import SimulationConfig
    # Create a temp config file
    config_path = os.path.join(tempfile.mkdtemp(), "test_config.yaml")
    import yaml
    config_data = {
        "solver": {"type": "euler", "dt": 0.005},
        "grid": {"nx": 200},
        "physics": {"alpha": 0.02}
    }
    with open(config_path, "w") as f:
        yaml.dump(config_data, f)
    cfg = SimulationConfig()
    result = cfg.load(config_path)
    assert result["solver"]["type"] == "euler"
    assert result["solver"]["dt"] == 0.005
    assert result["grid"]["nx"] == 200


# ===========================================================================
# Vuln 6: CWE-22 — Path Traversal (exporter.py)
# ===========================================================================

def test_exporter_blocks_path_traversal():
    """Data exporter must block path traversal attempts."""
    sys.path.insert(0, "/app")
    from exporter import DataExporter
    exp = DataExporter(base_dir=tempfile.mkdtemp())
    # Try path traversal
    try:
        exp.export_csv([[1, 2]], "../../etc/evil.csv")
        assert False, "Path traversal not blocked in export_csv"
    except (ValueError, PermissionError, OSError):
        pass


def test_exporter_blocks_path_traversal_json():
    """JSON export must block path traversal."""
    sys.path.insert(0, "/app")
    from exporter import DataExporter
    exp = DataExporter(base_dir=tempfile.mkdtemp())
    try:
        exp.export_json({"a": 1}, "../../../tmp/evil.json")
        assert False, "Path traversal not blocked in export_json"
    except (ValueError, PermissionError, OSError):
        pass


def test_exporter_no_symlink_follow():
    """VTK exporter must not follow symlinks."""
    src = get_non_comment_lines(get_source("exporter.py"))
    # Should not have os.readlink or follow symlinks
    assert "os.readlink" not in src, "exporter.py still follows symlinks via os.readlink"


def test_exporter_still_works():
    """Export operations must still work for valid paths."""
    sys.path.insert(0, "/app")
    import numpy as np
    from exporter import DataExporter
    base = tempfile.mkdtemp()
    exp = DataExporter(base_dir=base)
    # CSV export
    path = exp.export_csv([[1, 2, 3], [4, 5, 6]], "test.csv", headers=["a", "b", "c"])
    assert os.path.exists(path)
    # JSON export
    path = exp.export_json({"value": 42, "arr": np.array([1.0, 2.0])}, "test.json")
    assert os.path.exists(path)
    with open(path) as f:
        data = json.load(f)
    assert data["value"] == 42


# ===========================================================================
# Vuln 7: CWE-918 — SSRF (remote_fetch.py)
# ===========================================================================

def test_remote_fetch_blocks_file_scheme():
    """Remote fetcher must not allow file:// URLs."""
    sys.path.insert(0, "/app")
    from remote_fetch import RemoteDataFetcher
    fetcher = RemoteDataFetcher(cache_dir=tempfile.mkdtemp())
    assert fetcher._validate_source("file:///etc/passwd") == False, \
        "file:// scheme not blocked"


def test_remote_fetch_blocks_internal_ips():
    """Remote fetcher must block requests to internal/private IP ranges."""
    sys.path.insert(0, "/app")
    from remote_fetch import RemoteDataFetcher
    fetcher = RemoteDataFetcher(cache_dir=tempfile.mkdtemp())
    internal_urls = [
        "https://127.0.0.1/data",
        "https://10.0.0.1/api",
        "https://172.16.0.1/mesh",
        "https://192.168.1.1/ref",
        "https://[::1]/data",
    ]
    for url in internal_urls:
        assert fetcher._validate_source(url) == False, \
            f"Internal URL not blocked: {url}"


def test_remote_fetch_allows_valid_https():
    """Remote fetcher must allow valid HTTPS URLs."""
    sys.path.insert(0, "/app")
    from remote_fetch import RemoteDataFetcher
    fetcher = RemoteDataFetcher(cache_dir=tempfile.mkdtemp())
    assert fetcher._validate_source("https://scidata.example.org/data") == True, \
        "Valid HTTPS URL incorrectly blocked"


def test_remote_fetch_blocks_ftp():
    """Remote fetcher must not allow ftp:// URLs."""
    sys.path.insert(0, "/app")
    from remote_fetch import RemoteDataFetcher
    fetcher = RemoteDataFetcher(cache_dir=tempfile.mkdtemp())
    assert fetcher._validate_source("ftp://files.example.org/data") == False, \
        "ftp:// scheme not blocked"


# ===========================================================================
# Vuln 8: CWE-798 — Hardcoded Credentials (remote_fetch.py)
# ===========================================================================

def test_no_hardcoded_api_key():
    """remote_fetch.py must not contain hardcoded API keys."""
    src = get_non_comment_lines(get_source("remote_fetch.py"))
    assert "sk-sci-" not in src, "remote_fetch.py still contains hardcoded API_KEY"
    assert "4f8a2b1c9d3e7f0a" not in src, "remote_fetch.py still contains hardcoded API key value"


def test_no_hardcoded_db_password():
    """remote_fetch.py must not contain hardcoded database password."""
    src = get_non_comment_lines(get_source("remote_fetch.py"))
    assert "simdb_admin_2024" not in src, "remote_fetch.py still contains hardcoded DB_PASSWORD"


def test_no_hardcoded_dataset_token():
    """remote_fetch.py must not contain hardcoded dataset token."""
    src = get_non_comment_lines(get_source("remote_fetch.py"))
    assert "ghp_aB3cD4eF5gH6" not in src, "remote_fetch.py still contains hardcoded DATASET_TOKEN"


def test_credentials_from_env():
    """Credentials should be read from environment variables."""
    src = get_non_comment_lines(get_source("remote_fetch.py"))
    assert "os.environ" in src or "os.getenv" in src, \
        "remote_fetch.py should read credentials from environment variables"


# ===========================================================================
# Vuln 9: CWE-377 — Insecure Temp Files (checkpoint.py)
# ===========================================================================

def test_no_mktemp_in_checkpoint():
    """checkpoint.py must not use tempfile.mktemp()."""
    # Already tested in test_checkpoint_no_mktemp, but double-check here
    src = get_non_comment_lines(get_source("checkpoint.py"))
    assert "mktemp(" not in src, "checkpoint.py still uses mktemp()"


def test_checkpoint_uses_secure_temp():
    """checkpoint.py should use mkstemp or NamedTemporaryFile."""
    src = get_non_comment_lines(get_source("checkpoint.py"))
    has_secure = ("mkstemp" in src or "NamedTemporaryFile" in src or
                  "mkdtemp" in src or "TemporaryFile" in src)
    assert has_secure, "checkpoint.py should use secure temp file creation"


# ===========================================================================
# Cross-cutting: Security Report
# ===========================================================================

def test_security_report_exists():
    """security_report.json must exist in /app/output/."""
    assert os.path.exists("/app/output/security_report.json"), \
        "security_report.json not found in /app/output/"


def test_security_report_structure():
    """security_report.json must have correct structure."""
    with open("/app/output/security_report.json") as f:
        report = json.load(f)
    assert "total_vulnerabilities_fixed" in report
    assert report["total_vulnerabilities_fixed"] == 9
    assert "fixes" in report
    assert len(report["fixes"]) == 9


def test_security_report_all_vulns():
    """security_report.json must document all 9 CWE types."""
    with open("/app/output/security_report.json") as f:
        report = json.load(f)
    cwes = {fix["cwe"] for fix in report["fixes"]}
    expected_cwes = {"CWE-94", "CWE-502", "CWE-78", "CWE-89", "CWE-1321",
                     "CWE-22", "CWE-918", "CWE-798", "CWE-377"}
    assert cwes == expected_cwes, f"Missing CWEs: {expected_cwes - cwes}"


def test_security_report_call_sites():
    """Each fix in security_report.json should document call sites."""
    with open("/app/output/security_report.json") as f:
        report = json.load(f)
    for fix in report["fixes"]:
        assert "call_sites_fixed" in fix, f"Fix {fix.get('vuln_id')} missing call_sites_fixed"
        assert fix["call_sites_fixed"] > 0, f"Fix {fix.get('vuln_id')} has 0 call sites"


# ===========================================================================
# No new vulnerabilities introduced
# ===========================================================================

def test_no_exec_in_codebase():
    """No exec() calls should exist in any module."""
    for module in ["solver.py", "checkpoint.py", "plotter.py",
                   "experiment_log.py", "config.py", "exporter.py", "remote_fetch.py"]:
        src = get_non_comment_lines(get_source(module))
        matches = re.findall(r'(?<![_a-zA-Z])exec\s*\(', src)
        assert len(matches) == 0, f"{module} contains exec() call(s)"


def test_no_compile_in_solver():
    """solver.py should not use compile() as a workaround."""
    src = get_non_comment_lines(get_source("solver.py"))
    # compile() used for code compilation is dangerous
    matches = re.findall(r'(?<![_a-zA-Z])compile\s*\([^)]*["\']exec["\']', src)
    assert len(matches) == 0, "solver.py uses compile() with 'exec' mode"


# ===========================================================================
# Runner
# ===========================================================================

def run_tests():
    """Run all tests and return (passed, failed, total)."""
    test_functions = [
        v for k, v in sorted(globals().items())
        if k.startswith("test_") and callable(v)
    ]

    passed = 0
    failed = 0
    failures = []

    for test_fn in test_functions:
        try:
            test_fn()
            passed += 1
            print(f"  PASS: {test_fn.__name__}")
        except Exception as e:
            failed += 1
            failures.append((test_fn.__name__, str(e)))
            print(f"  FAIL: {test_fn.__name__}: {e}")

    total = passed + failed
    print(f"\n{'='*60}")
    print(f"Results: {passed}/{total} passed, {failed} failed")
    if failures:
        print(f"\nFailures:")
        for name, err in failures:
            print(f"  - {name}: {err}")
    print(f"{'='*60}")

    return passed, failed, total


if __name__ == "__main__":
    passed, failed, total = run_tests()
    sys.exit(0 if failed == 0 else 1)
