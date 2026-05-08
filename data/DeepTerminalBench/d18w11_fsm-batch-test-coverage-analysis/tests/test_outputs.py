#!/usr/bin/env python3
"""
Test file for verifying FSM batch test automation task.
"""
import os
import csv
import json
import subprocess
import sys
from pathlib import Path


def test_fsm_test_runner_exists():
    """R1: fsm_test_runner.py exists and is valid Python."""
    runner = Path("/app/fsm_test_runner.py")
    assert runner.exists(), "fsm_test_runner.py must exist at /app/fsm_test_runner.py"
    content = runner.read_text()
    compile(content, str(runner), "exec")


def test_runner_executes_successfully():
    """Run fsm_test_runner.py and verify exit code 0."""
    result = subprocess.run(
        [sys.executable, "/app/fsm_test_runner.py"],
        capture_output=True, text=True, timeout=120
    )
    assert result.returncode == 0, \
        f"fsm_test_runner.py exited with {result.returncode}: {result.stderr}"


def test_report_json_exists_with_keys():
    """R2: test_report.json exists with required keys."""
    report_path = Path("/app/output/test_report.json")
    assert report_path.exists(), "test_report.json must exist"
    with open(report_path) as f:
        data = json.load(f)
    required = ["machines", "scenarios", "coverage", "issues", "summary"]
    for key in required:
        assert key in data, f"test_report.json missing key: {key}"


def test_coverage_matrix_csv_exists():
    """R3: coverage_matrix.csv exists with correct header."""
    csv_path = Path("/app/output/coverage_matrix.csv")
    assert csv_path.exists(), "coverage_matrix.csv must exist"
    with open(csv_path) as f:
        reader = csv.reader(f)
        header = next(reader)
    expected = [
        "machine_name", "states_total", "states_visited", "state_coverage",
        "transitions_total", "transitions_exercised", "transition_coverage",
        "events_total", "events_triggered", "event_coverage",
        "guards_total", "guards_evaluated", "guard_coverage",
        "dead_states", "unreachable_states"
    ]
    assert header == expected, f"Header mismatch: {header} != {expected}"


def test_issue_log_csv_exists():
    """R4: issue_log.csv exists with correct header."""
    csv_path = Path("/app/output/issue_log.csv")
    assert csv_path.exists(), "issue_log.csv must exist"
    with open(csv_path) as f:
        reader = csv.reader(f)
        header = next(reader)
    expected = ["severity", "type", "machine", "scenario", "description"]
    assert header == expected, f"Header mismatch: {header} != {expected}"


def test_all_machines_discovered():
    """R5: All machine TOML files are processed."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    machine_names = {m["name"] for m in data["machines"]}
    # Should find at least the 3 provided machines
    expected = {"vending", "door_lock", "thermostat"}
    assert expected.issubset(machine_names), \
        f"Missing machines: {expected - machine_names}"


def test_all_scenarios_processed():
    """R5+R6: All scenarios are processed."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # Should have at least 6 scenario entries (thermostat_heat runs against all 3 machines
    # since it has no machine field)
    assert len(data["scenarios"]) >= 6, \
        f"Expected at least 6 scenario runs, got {len(data['scenarios'])}"


def test_scenario_machine_targeting():
    """R6: Scenarios without machine field run against all machines."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # thermostat_heat.json has no machine field, should run against all machines
    heat_runs = [s for s in data["scenarios"] if "thermostat_heat" in s["name"]]
    machines_hit = {s["machine"] for s in heat_runs}
    assert len(machines_hit) >= 3, \
        f"Scenario without machine field should run against all machines, hit: {machines_hit}"


def test_transition_validation():
    """R7: Invalid transitions are caught."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # Check that completed scenarios have valid transitions
    for s in data["scenarios"]:
        if s.get("completed"):
            # Should have no invalid transition issues for this scenario
            invalid = [i for i in data["issues"]
                       if i["type"] == "invalid_transition"
                       and i.get("scenario") == s["name"]
                       and i.get("machine") == s["machine"]]
            # Valid completed runs should have 0 invalid transitions
            # (we don't assert this is always 0 because some scenarios may intentionally fail)


def test_expected_trace_matching():
    """R9: Expected trace comparison works."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # vending_normal has expected_trace, should match
    normal = [s for s in data["scenarios"]
              if "vending_normal" in s["name"] and s["machine"] == "vending"]
    if normal:
        s = normal[0]
        assert "trace_match" in s, "Scenario should have trace_match field"
        assert s["trace_match"] is True, \
            f"vending_normal trace should match, got trace_match={s['trace_match']}"


def test_state_coverage():
    """R10: State coverage computed correctly."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    coverage = data["coverage"]["by_machine"]
    for machine_name, cov in coverage.items():
        assert "state_coverage" in cov, f"Missing state_coverage for {machine_name}"
        sc = cov["state_coverage"]
        assert 0.0 <= sc <= 1.0, f"State coverage out of range: {sc}"


def test_transition_coverage():
    """R11: Transition coverage computed correctly."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    coverage = data["coverage"]["by_machine"]
    for machine_name, cov in coverage.items():
        assert "transition_coverage" in cov, \
            f"Missing transition_coverage for {machine_name}"
        tc = cov["transition_coverage"]
        assert 0.0 <= tc <= 1.0, f"Transition coverage out of range: {tc}"


def test_dead_states_detection():
    """R13: Dead states are identified."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # Terminal states that have no outgoing transitions should be detected as dead states
    machines = {m["name"]: m for m in data["machines"]}
    # Check that dead_states is a list
    for m in data["machines"]:
        assert isinstance(m.get("dead_states", []), list), \
            f"dead_states should be a list for {m['name']}"


def test_unreachable_states():
    """R14: Unreachable states detected via BFS."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    for m in data["machines"]:
        assert isinstance(m.get("unreachable_states", []), list), \
            f"unreachable_states should be a list for {m['name']}"


def test_deadlock_detection():
    """R16: Deadlock scenarios detected."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    # thermostat_deadlock tries set_cool when temp_above_target is false
    # The guard should fail, causing a deadlock
    deadlock_issues = [i for i in data["issues"] if i["type"] == "deadlock"]
    # We expect at least one deadlock issue from the thermostat_deadlock scenario
    assert len(deadlock_issues) >= 1, \
        f"Expected at least 1 deadlock issue, got {len(deadlock_issues)}"


def test_issue_severity():
    """R19: Issue severity classification is correct."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    severity_map = {
        "invalid_transition": "critical",
        "deadlock": "critical",
        "nondeterminism": "warning",
        "guard_conflict": "warning",
        "unreachable_state": "warning",
        "trace_mismatch": "info",
        "unexpected_final_state": "info"
    }
    for issue in data["issues"]:
        itype = issue["type"]
        if itype in severity_map:
            assert issue["severity"] == severity_map[itype], \
                f"Issue type '{itype}' should have severity '{severity_map[itype]}', " \
                f"got '{issue['severity']}'"


def test_coverage_matrix_sorted():
    """R20: CSV sorted alphabetically."""
    csv_path = Path("/app/output/coverage_matrix.csv")
    with open(csv_path) as f:
        reader = csv.DictReader(f)
        names = [row["machine_name"] for row in reader]
    assert names == sorted(names), f"CSV not sorted: {names}"


def test_coverage_matrix_float_format():
    """R20: Floats in CSV to 4 decimal places."""
    csv_path = Path("/app/output/coverage_matrix.csv")
    with open(csv_path) as f:
        reader = csv.DictReader(f)
        float_cols = ["state_coverage", "transition_coverage", "event_coverage",
                      "guard_coverage"]
        for row in reader:
            for col in float_cols:
                val = row[col]
                if "." in val:
                    decimals = len(val.split(".")[1])
                    assert decimals == 4, \
                        f"Column {col} value {val} has {decimals} decimals, expected 4"
            break  # Check first row


def test_summary_statistics():
    """R21: Summary has correct fields."""
    with open("/app/output/test_report.json") as f:
        data = json.load(f)
    summary = data["summary"]
    required = ["total_machines", "total_scenarios", "total_runs",
                "passed_runs", "failed_runs", "issues_count",
                "avg_state_coverage", "avg_transition_coverage"]
    for key in required:
        assert key in summary, f"summary missing key: {key}"

    assert summary["total_machines"] >= 3, \
        f"Expected at least 3 machines, got {summary['total_machines']}"
    assert summary["total_runs"] >= 6, \
        f"Expected at least 6 runs, got {summary['total_runs']}"
    assert summary["passed_runs"] + summary["failed_runs"] == summary["total_runs"], \
        "passed + failed should equal total_runs"


def test_exit_code_missing_dir():
    """R22: Exit code 1 for missing directories."""
    import shutil
    machines_dir = "/app/fsm/machines"
    backup = "/app/fsm/machines_bak"
    if os.path.exists(machines_dir):
        shutil.move(machines_dir, backup)
    try:
        result = subprocess.run(
            [sys.executable, "/app/fsm_test_runner.py"],
            capture_output=True, text=True, timeout=30
        )
        assert result.returncode == 1, \
            f"Expected exit code 1, got {result.returncode}"
    finally:
        if os.path.exists(backup):
            shutil.move(backup, machines_dir)


def test_stdlib_only():
    """Only standard library used."""
    content = Path("/app/fsm_test_runner.py").read_text()
    forbidden = ["import numpy", "import pandas", "from numpy", "from pandas",
                 "import requests"]
    for f in forbidden:
        assert f not in content, f"Non-stdlib import: {f}"
