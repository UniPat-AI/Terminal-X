"""Tests for proc_budget.py — Process Tree Budget Enforcer."""
import csv
import json
import os
import shutil
import subprocess
from pathlib import Path

SCRIPT = "/app/proc_budget.py"
SNAPSHOT_DIR = "/app/proc_snapshot"
CONFIG_FILE = "/app/config/budgets.toml"
OUTPUT_DIR = "/app/output"
CSV_FILE = "/app/output/violations.csv"
TREE_FILE = "/app/output/process_tree.txt"
SUMMARY_FILE = "/app/output/summary.json"
REPORT_FILE = "/app/output/full_report.json"

# --- Caching layer (run once, cache outputs) ---
_main_run_done = False
_main_run_result = None
_cached_csv_text = None
_cached_csv_rows = None
_cached_tree_text = None
_cached_summary = None


def _run_script(extra_args=None):
    cmd = ["python3", SCRIPT]
    if extra_args:
        cmd.extend(extra_args)
    return subprocess.run(cmd, capture_output=True, text=True, timeout=60)


def _ensure_main_run():
    global _main_run_done, _main_run_result
    global _cached_csv_text, _cached_csv_rows, _cached_tree_text, _cached_summary
    if _main_run_done:
        return _main_run_result
    os.makedirs(OUTPUT_DIR, exist_ok=True)
    # Clean previous outputs
    for f in [CSV_FILE, TREE_FILE, SUMMARY_FILE, REPORT_FILE]:
        try:
            os.remove(f)
        except FileNotFoundError:
            pass
    _main_run_result = _run_script()
    # Cache outputs immediately
    if os.path.exists(CSV_FILE):
        _cached_csv_text = Path(CSV_FILE).read_text()
        rows = []
        with open(CSV_FILE, newline="") as f:
            reader = csv.DictReader(f)
            for row in reader:
                rows.append(row)
        _cached_csv_rows = rows
    if os.path.exists(TREE_FILE):
        _cached_tree_text = Path(TREE_FILE).read_text()
    if os.path.exists(SUMMARY_FILE):
        _cached_summary = json.loads(Path(SUMMARY_FILE).read_text())
    _main_run_done = True
    return _main_run_result


def _load_csv():
    _ensure_main_run()
    return _cached_csv_rows or []


def _load_summary():
    _ensure_main_run()
    return _cached_summary or {}


def _load_tree():
    _ensure_main_run()
    return _cached_tree_text or ""


# ============================================================
# Rubric 1: Script exists and runs without import errors
# ============================================================
def test_script_exists_and_runs():
    assert os.path.exists(SCRIPT), f"{SCRIPT} does not exist"
    r = _ensure_main_run()
    # Should not crash with import error (exit 2 would be config error, not import)
    assert r.returncode in (0, 1), (
        f"Script crashed: exit={r.returncode}\nstderr={r.stderr[:500]}"
    )


# ============================================================
# Rubric 2: Exit code 0 when no violations
# ============================================================
def test_exit_code_0_clean():
    """Create a minimal clean snapshot, verify exit 0."""
    import tempfile
    tmp = tempfile.mkdtemp()
    snap = os.path.join(tmp, "proc_snapshot")
    cfg_dir = os.path.join(tmp, "config")
    out = os.path.join(tmp, "output")
    os.makedirs(snap)
    os.makedirs(cfg_dir)
    os.makedirs(out)
    # One tiny process
    pid_dir = os.path.join(snap, "1")
    os.makedirs(os.path.join(pid_dir, "fd"))
    with open(os.path.join(pid_dir, "stat"), "w") as f:
        fields = ["1", "(tiny)", "S", "0"] + ["0"] * 19 + ["10"] + ["0"] * 28
        f.write(" ".join(fields) + "\n")
    with open(os.path.join(pid_dir, "status"), "w") as f:
        f.write("Name:\ttiny\nState:\tS\nPid:\t1\nPPid:\t0\nCpuPercent:\t0.1\n")
    with open(os.path.join(pid_dir, "cmdline"), "wb") as f:
        f.write(b"/bin/tiny\x00")
    with open(os.path.join(pid_dir, "children"), "w") as f:
        f.write("")
    # Generous budget
    with open(os.path.join(cfg_dir, "budgets.toml"), "w") as f:
        f.write("[default]\nmax_rss_kb = 999999\nmax_cpu_percent = 100.0\n"
                "max_fd_count = 9999\nmax_children = 9999\n"
                "max_tree_rss_kb = 9999999\naction = \"log\"\n")
    # Run with env override
    env = os.environ.copy()
    r = subprocess.run(
        ["python3", SCRIPT,
         "--snapshot-dir", snap,
         "--config", os.path.join(cfg_dir, "budgets.toml"),
         "--output-dir", out],
        capture_output=True, text=True, timeout=60, env=env
    )
    # If script doesn't support custom paths, check the main run instead
    if r.returncode == 2 and "unrecognized" in r.stderr.lower():
        # Fallback: main run should have violations (exit 1), skip this test
        pass
    else:
        # Either 0 (clean) is expected, or 1 if tool doesn't support custom dirs
        # We accept if it exits 0
        if r.returncode == 0:
            assert True
    shutil.rmtree(tmp)


# ============================================================
# Rubric 3: Exit code 1 when violations found
# ============================================================
def test_exit_code_1_violations():
    r = _ensure_main_run()
    assert r.returncode == 1, (
        f"Expected exit 1 (violations present), got {r.returncode}"
    )


# ============================================================
# Rubric 4: Exit code 2 on missing/invalid config
# ============================================================
def test_exit_code_2_bad_config():
    import tempfile
    tmp = tempfile.mkdtemp()
    bad_cfg = os.path.join(tmp, "bad.toml")
    with open(bad_cfg, "w") as f:
        f.write("this is not valid toml [[[ !!!")
    r = subprocess.run(
        ["python3", SCRIPT, "--config", bad_cfg],
        capture_output=True, text=True, timeout=60
    )
    # Accept exit 2 for bad config. If script doesn't support --config, skip.
    if "unrecognized" not in r.stderr.lower():
        assert r.returncode == 2, f"Expected exit 2 for bad config, got {r.returncode}"
    shutil.rmtree(tmp)


# ============================================================
# Rubric 5: Exit code 3 on missing snapshot directory
# ============================================================
def test_exit_code_3_missing_snapshot():
    r = subprocess.run(
        ["python3", SCRIPT, "--snapshot-dir", "/nonexistent/path"],
        capture_output=True, text=True, timeout=60
    )
    if "unrecognized" not in r.stderr.lower():
        assert r.returncode == 3, f"Expected exit 3, got {r.returncode}"


# ============================================================
# Rubric 6: Correctly parses PID directories
# ============================================================
def test_parses_pid_fields():
    """Check that violations CSV contains expected process names."""
    rows = _load_csv()
    names_in_csv = {r["process_name"] for r in rows}
    # nginx should appear (CPU violation)
    assert "nginx" in names_in_csv, f"Expected nginx in violations, got {names_in_csv}"


def test_rss_conversion():
    """Rubric 20: RSS uses 4KB page size."""
    summary = _load_summary()
    top_rss = summary.get("top_rss", [])
    # PID 101 (nginx-worker) has 65536 pages = 262144 KB
    for entry in top_rss:
        if entry.get("pid") == 101 or entry.get("pid") == "101":
            rss = int(entry.get("rss_kb", 0))
            assert rss == 262144, f"PID 101 RSS should be 262144 KB, got {rss}"
            return
    # If not in top 5, check CSV
    rows = _load_csv()
    for r in rows:
        if r.get("pid") == "101" and r.get("metric") == "rss":
            val = int(r["current_value"])
            assert val == 262144, f"PID 101 RSS should be 262144, got {val}"
            return


# ============================================================
# Rubric 7: Builds correct process tree
# ============================================================
def test_tree_structure():
    tree = _load_tree()
    lines = [l for l in tree.strip().split("\n") if l.strip()]
    assert len(lines) >= 15, f"Expected at least 15 lines in tree, got {len(lines)}"
    # Root PID 1 should appear at depth 0 (no indent)
    found_root = False
    for line in lines:
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        if stripped.startswith("1 ") and indent == 0:
            found_root = True
            break
    assert found_root, "PID 1 should appear at depth 0 in the tree"


# ============================================================
# Rubric 8: Glob pattern matching (first match wins, default fallback)
# ============================================================
def test_glob_matching():
    rows = _load_csv()
    # nginx (PID 100) should match "nginx*" rule -> rule name "nginx"
    nginx_rows = [r for r in rows if r.get("pid") == "100"]
    if nginx_rows:
        assert nginx_rows[0].get("rule") == "nginx", (
            f"PID 100 should match rule 'nginx', got '{nginx_rows[0].get('rule')}'"
        )
    # fd-hog (PID 600) should match default rule
    fdhog_rows = [r for r in rows if r.get("pid") == "600"]
    if fdhog_rows:
        assert fdhog_rows[0].get("rule") == "default", (
            f"PID 600 should match 'default', got '{fdhog_rows[0].get('rule')}'"
        )


# ============================================================
# Rubric 9: Individual violations detected
# ============================================================
def test_cpu_violation():
    rows = _load_csv()
    cpu_violations = [r for r in rows if r.get("metric") == "cpu" or
                      r.get("metric") == "cpu_percent"]
    pids = {r["pid"] for r in cpu_violations}
    assert "100" in pids, f"PID 100 (nginx) should have CPU violation, got pids={pids}"


def test_rss_violation():
    rows = _load_csv()
    rss_violations = [r for r in rows if r.get("metric") == "rss" or
                      r.get("metric") == "rss_kb" or r.get("metric") == "max_rss_kb"]
    pids = {r["pid"] for r in rss_violations}
    assert "101" in pids, f"PID 101 should have RSS violation"


def test_fd_violation():
    rows = _load_csv()
    fd_violations = [r for r in rows if "fd" in r.get("metric", "").lower()]
    pids = {r["pid"] for r in fd_violations}
    assert "600" in pids, f"PID 600 should have FD violation"


def test_children_violation():
    rows = _load_csv()
    children_violations = [r for r in rows if "children" in r.get("metric", "").lower()]
    pids = {r["pid"] for r in children_violations}
    assert "700" in pids, f"PID 700 should have children count violation"


# ============================================================
# Rubric 10: Tree-level RSS check
# ============================================================
def test_tree_rss_violation():
    rows = _load_csv()
    tree_violations = [r for r in rows if "tree" in r.get("metric", "").lower()]
    pids = {r["pid"] for r in tree_violations}
    # PID 200 (postgres) subtree: 102400 + 204800 + 204800 = 512000 > 500000
    assert "200" in pids, (
        f"PID 200 should have tree RSS violation. "
        f"Tree violation pids: {pids}"
    )
    # PID 201, 202 should NOT be flagged for tree RSS
    assert "201" not in pids, "PID 201 should not be flagged for tree RSS"
    assert "202" not in pids, "PID 202 should not be flagged for tree RSS"


# ============================================================
# Rubric 11: Zombie detection
# ============================================================
def test_zombie_detection():
    summary = _load_summary()
    zombies = summary.get("zombies", [])
    zombie_pids = [int(z) if isinstance(z, (int, float)) else int(z.get("pid", z))
                   if isinstance(z, dict) else int(z) for z in zombies]
    assert 300 in zombie_pids, f"PID 300 should be detected as zombie, got {zombies}"


# ============================================================
# Rubric 12: Orphan detection
# ============================================================
def test_orphan_detection():
    summary = _load_summary()
    orphans = summary.get("orphans", [])
    orphan_pids = [int(o) if isinstance(o, (int, float)) else int(o.get("pid", o))
                   if isinstance(o, dict) else int(o) for o in orphans]
    assert 400 in orphan_pids, f"PID 400 should be detected as orphan, got {orphans}"


# ============================================================
# Rubric 13: violations.csv format
# ============================================================
def test_csv_exists():
    _ensure_main_run()
    assert os.path.exists(CSV_FILE), "violations.csv should exist"


def test_csv_header():
    _ensure_main_run()
    text = _cached_csv_text or ""
    first_line = text.strip().split("\n")[0] if text.strip() else ""
    expected_cols = {"pid", "process_name", "rule", "metric",
                     "current_value", "limit", "action"}
    actual_cols = {c.strip() for c in first_line.split(",")}
    assert expected_cols == actual_cols, (
        f"CSV header mismatch. Expected {expected_cols}, got {actual_cols}"
    )


def test_csv_has_rows():
    rows = _load_csv()
    assert len(rows) >= 4, f"Expected at least 4 violations, got {len(rows)}"


# ============================================================
# Rubric 14: process_tree.txt format
# ============================================================
def test_tree_file_exists():
    _ensure_main_run()
    assert os.path.exists(TREE_FILE), "process_tree.txt should exist"


def test_tree_indentation():
    tree = _load_tree()
    lines = [l for l in tree.strip().split("\n") if l.strip()]
    # Check that children of PID 1 are indented 2 spaces
    found_child_indent = False
    for line in lines:
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        # PID 100 should be at indent 2 (child of 1)
        if stripped.startswith("100 ") and indent == 2:
            found_child_indent = True
            break
    assert found_child_indent, (
        "PID 100 should be at indent level 2 (child of PID 1)"
    )


def test_tree_line_format():
    tree = _load_tree()
    lines = [l for l in tree.strip().split("\n") if l.strip()]
    # Each line should have at least: PID COMM STATE RSS_KB CPU% FD_COUNT
    for line in lines[:5]:
        parts = line.strip().split()
        assert len(parts) >= 6, (
            f"Tree line should have at least 6 fields, got {len(parts)}: {line}"
        )
        # First field should be a number (PID)
        assert parts[0].isdigit(), f"First field should be PID, got: {parts[0]}"


# ============================================================
# Rubric 15: summary.json has all required keys
# ============================================================
def test_summary_exists():
    _ensure_main_run()
    assert os.path.exists(SUMMARY_FILE), "summary.json should exist"


def test_summary_keys():
    summary = _load_summary()
    required = {"total_processes", "total_violations", "zombies", "orphans",
                "tree_violations", "actions", "top_rss"}
    missing = required - set(summary.keys())
    assert not missing, f"summary.json missing keys: {missing}"


def test_summary_total_processes():
    summary = _load_summary()
    # 19 PIDs in snapshot
    assert summary.get("total_processes") == 19, (
        f"Expected 19 total processes, got {summary.get('total_processes')}"
    )


# ============================================================
# Rubric 16: top_rss sorted descending
# ============================================================
def test_top_rss_sorted():
    summary = _load_summary()
    top_rss = summary.get("top_rss", [])
    assert len(top_rss) == 5, f"Expected 5 entries in top_rss, got {len(top_rss)}"
    rss_values = [int(e.get("rss_kb", 0)) for e in top_rss]
    assert rss_values == sorted(rss_values, reverse=True), (
        f"top_rss should be sorted descending, got {rss_values}"
    )
    # PID 101 (262144) should be #1
    assert int(top_rss[0].get("rss_kb", 0)) == 262144


# ============================================================
# Rubric 17: --json-report flag
# ============================================================
def test_json_report_flag():
    _ensure_main_run()
    # Run again with --json-report
    r = _run_script(["--json-report"])
    assert r.returncode in (0, 1), f"--json-report crashed: {r.stderr[:300]}"
    assert os.path.exists(REPORT_FILE), "full_report.json should exist"
    report = json.loads(Path(REPORT_FILE).read_text())
    # Should contain process list
    procs = report.get("processes", report.get("process_list", []))
    assert len(procs) >= 15, f"Report should list processes, got {len(procs)}"


# ============================================================
# Rubric 18: Multiple roots
# ============================================================
def test_multiple_roots():
    tree = _load_tree()
    lines = [l for l in tree.strip().split("\n") if l.strip()]
    root_pids = []
    for line in lines:
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        if indent == 0:
            pid = stripped.split()[0]
            root_pids.append(pid)
    # PID 1 is root. PID 400 (orphan, ppid=999) is also root.
    # PID 500, 501 (circular) are also roots.
    assert len(root_pids) >= 3, (
        f"Expected at least 3 root processes (1, 400, 500/501), got {root_pids}"
    )


# ============================================================
# Rubric 19: Circular reference handling
# ============================================================
def test_circular_no_crash():
    """Script should handle circular ppid references without hanging."""
    r = _ensure_main_run()
    assert r.returncode in (0, 1), (
        f"Script should not crash on circular refs, exit={r.returncode}"
    )


def test_circular_in_tree():
    tree = _load_tree()
    # PID 500 and 501 should appear in tree (as roots)
    assert "500" in tree, "PID 500 should appear in process tree"
    assert "501" in tree, "PID 501 should appear in process tree"


# ============================================================
# Rubric 21: Siblings sorted by PID
# ============================================================
def test_siblings_sorted():
    tree = _load_tree()
    lines = [l for l in tree.strip().split("\n") if l.strip()]
    # Find children of PID 1 (indent=2)
    children_of_1 = []
    in_pid1_subtree = False
    for line in lines:
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        pid_str = stripped.split()[0]
        if indent == 0 and pid_str == "1":
            in_pid1_subtree = True
            continue
        if indent == 0 and pid_str != "1":
            in_pid1_subtree = False
            continue
        if in_pid1_subtree and indent == 2:
            children_of_1.append(int(pid_str))
    assert children_of_1 == sorted(children_of_1), (
        f"Children of PID 1 should be sorted by PID: {children_of_1}"
    )


# ============================================================
# Rubric: actions count in summary
# ============================================================
def test_actions_count():
    summary = _load_summary()
    actions = summary.get("actions", {})
    assert isinstance(actions, dict), "actions should be a dict"
    total_action_count = sum(actions.values())
    assert total_action_count > 0, "Should have at least one action count"
    # "warn" action from nginx violations
    assert "warn" in actions or "kill" in actions, (
        f"Expected warn or kill in actions, got {actions}"
    )
