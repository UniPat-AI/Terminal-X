#!/usr/bin/env python3
"""Comprehensive tests for the Microservice Crash Cascade Forensic Analyzer."""

import json
import os
import subprocess
import sys
import tempfile
import time

ANALYZER = "/app/repo/analyzer.py"
TESTS_DIR = "/tests"

PASS_COUNT = 0
FAIL_COUNT = 0


def run_analyzer(input_path, output_path):
    result = subprocess.run(
        ["python3", ANALYZER, input_path, output_path],
        capture_output=True, text=True, timeout=60
    )
    return result.returncode, result.stdout, result.stderr


def assert_eq(name, actual, expected):
    global PASS_COUNT, FAIL_COUNT
    if actual == expected:
        PASS_COUNT += 1
        print(f"  PASS: {name}")
    else:
        FAIL_COUNT += 1
        print(f"  FAIL: {name}")
        print(f"    Expected: {expected!r}")
        print(f"    Actual:   {actual!r}")


def assert_true(name, condition):
    global PASS_COUNT, FAIL_COUNT
    if condition:
        PASS_COUNT += 1
        print(f"  PASS: {name}")
    else:
        FAIL_COUNT += 1
        print(f"  FAIL: {name}")


def assert_approx(name, actual, expected, tol=0.01):
    global PASS_COUNT, FAIL_COUNT
    if abs(actual - expected) <= tol:
        PASS_COUNT += 1
        print(f"  PASS: {name}")
    else:
        FAIL_COUNT += 1
        print(f"  FAIL: {name}")
        print(f"    Expected: {expected!r} (±{tol})")
        print(f"    Actual:   {actual!r}")


def run_with_data(entries):
    with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as fin:
        json.dump(entries, fin)
        in_path = fin.name
    out_path = tempfile.mktemp(suffix='.json')
    try:
        ec, stdout, stderr = run_analyzer(in_path, out_path)
        if ec != 0:
            print(f"  Analyzer exited with code {ec}")
            print(f"  stderr: {stderr}")
            return None, ec
        with open(out_path) as f:
            report = json.load(f)
        return report, 0
    finally:
        os.unlink(in_path)
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# TEST 1: Sample cascade scenario - all 10 fields
# ===========================================================
def test_sample_cascade():
    print("\n=== TEST 1: Sample cascade scenario ===")
    in_path = os.path.join(TESTS_DIR, "sample_logs.json")
    out_path = tempfile.mktemp(suffix='.json')

    try:
        ec, _, stderr = run_analyzer(in_path, out_path)
        assert_eq("analyzer exits successfully", ec, 0)
        with open(out_path) as f:
            report = json.load(f)

        # Check all 10 top-level keys
        for key in ['timeline', 'root_cause', 'impact_summary', 'propagation_chain',
                     'dependency_graph', 'cascade_paths', 'trace_analysis', 'error_windows',
                     'service_health_scores', 'error_burst_detection']:
            assert_true(f"report has key '{key}'", key in report)

        # --- timeline ---
        tl = report['timeline']
        tl_levels = set(e['level'] for e in tl)
        assert_true("timeline only WARN/ERROR/FATAL", tl_levels.issubset({'WARN', 'ERROR', 'FATAL'}))
        # 3 WARN + 6 ERROR + 1 FATAL = 10
        assert_eq("timeline has 10 entries", len(tl), 10)
        # Check sort order (by parsed timestamp, then service)
        for i in range(len(tl) - 1):
            assert_true(f"timeline sorted at [{i}]",
                        tl[i]['timestamp'] <= tl[i+1]['timestamp'] or
                        (tl[i]['timestamp'] == tl[i+1]['timestamp'] and
                         tl[i]['service'] <= tl[i+1]['service']))

        # --- root_cause ---
        rc = report['root_cause']
        assert_eq("root cause service", rc['service'], "database-service")
        assert_eq("root cause error_code", rc['error_code'], "CONN_POOL_EXHAUSTED")

        # --- impact_summary ---
        ims = report['impact_summary']
        db = ims['database-service']
        assert_eq("db total_events", db['total_events'], 4)
        assert_eq("db error_count", db['error_count'], 2)
        assert_eq("db warn_count", db['warn_count'], 1)
        assert_eq("db error_codes", sorted(db['error_codes']), ["CONN_POOL_EXHAUSTED", "OOM"])

        us = ims['user-service']
        assert_eq("user total_events", us['total_events'], 3)
        assert_eq("user error_count", us['error_count'], 1)

        # --- propagation_chain ---
        pc = report['propagation_chain']
        assert_eq("prop chain", pc, [
            "database-service", "user-service", "api-gateway",
            "notification-service", "auth-service"
        ])

        # --- dependency_graph ---
        dg = report['dependency_graph']
        assert_eq("user-service depends on database-service",
                   dg['user-service'], ["database-service"])
        assert_eq("api-gateway depends on user-service",
                   dg['api-gateway'], ["user-service"])
        assert_eq("auth-service depends on database-service",
                   dg['auth-service'], ["database-service"])
        assert_true("database-service not a caller in dep_graph",
                    "database-service" not in dg)

        # --- cascade_paths ---
        cp = report['cascade_paths']
        assert_true("root cause not in cascade_paths",
                    "database-service" not in cp)
        assert_eq("cascade path to user-service is null (no path)", cp.get("user-service"), None)
        assert_eq("cascade path to api-gateway is null", cp.get("api-gateway"), None)
        assert_eq("cascade path to auth-service is null", cp.get("auth-service"), None)
        assert_eq("cascade path to notification-service is null", cp.get("notification-service"), None)

        # --- trace_analysis ---
        ta = report['trace_analysis']
        assert_true("trace-001 in trace_analysis", "trace-001" in ta)
        assert_true("trace-002 in trace_analysis", "trace-002" in ta)
        assert_true("trace-003 not in trace_analysis", "trace-003" not in ta)
        t002_svcs = set(e['service'] for e in ta['trace-002'])
        assert_true("trace-002 spans 3 services", len(t002_svcs) >= 3)

        # --- error_windows (floor-aligned) ---
        ew = report['error_windows']
        assert_true("error_windows is non-empty", len(ew) > 0)
        for w in ew:
            assert_true("window has window_start", 'window_start' in w)
            assert_true("window has error_count", 'error_count' in w)
            assert_true("window has services_affected", 'services_affected' in w)
            assert_true("window_start ends with Z", w['window_start'].endswith('Z'))
        # Sample logs: earliest entry is T10:05:28.000Z (DEBUG), floor to T10:05:25.000Z
        # Errors span from T10:05:31.000Z to T10:05:35.000Z
        # Windows: [25,30), [30,35), [35,40)
        # [25,30): no errors
        # [30,35): T31.000 db, T31.500 db, T32.500 user, T33.000 api, T34.000 notif, T34.500 auth = 6
        # [35,40): T35.000 auth = 1
        assert_eq("error_windows count", len(ew), 2)
        assert_eq("ew[0] start", ew[0]['window_start'], "2024-01-15T10:05:30.000Z")
        assert_eq("ew[0] end", ew[0]['window_end'], "2024-01-15T10:05:35.000Z")
        assert_eq("ew[0] error_count", ew[0]['error_count'], 6)
        assert_eq("ew[0] services", ew[0]['services_affected'],
                   ["api-gateway", "auth-service", "database-service", "notification-service", "user-service"])
        assert_eq("ew[1] start", ew[1]['window_start'], "2024-01-15T10:05:35.000Z")
        assert_eq("ew[1] error_count", ew[1]['error_count'], 1)

        # --- service_health_scores ---
        shs = report['service_health_scores']
        # database-service: 4 entries, 1 ERROR, 1 FATAL, 1 WARN
        # score = 100*(1-(2*1+1.5*1+0.5*1)/(4*2)) = 100*(1-4.0/8) = 50.0
        assert_approx("db health score", shs['database-service'], 50.0)
        # user-service: 3 entries, 1 ERROR, 1 WARN, 1 INFO
        # score = 100*(1-(2*0+1.5*1+0.5*1)/(3*2)) = 100*(1-2.0/6) = 66.67
        assert_approx("user health score", shs['user-service'], 66.67)

        # --- error_burst_detection ---
        ebd = report['error_burst_detection']
        # Errors in sample_logs sorted by UTC timestamp:
        # T10:05:31.000 db (CONN_POOL_EXHAUSTED)
        # T10:05:31.500 db (OOM) -- FATAL
        # T10:05:32.500 user (CONN_REFUSED)
        # T10:05:33.000 api (UPSTREAM_503)
        # T10:05:34.000 notif (TIMEOUT)
        # T10:05:34.500 auth (CACHE_MISS)
        # T10:05:35.000 auth (CONN_REFUSED)
        # Window from T31.000: within 2s => T31.000, T31.500, T32.500, T33.000 (4 entries) => burst
        # Window from T31.500: within 2s => T31.500, T32.500, T33.000 (3 entries) => extend
        # Window from T32.500: within 2s => T32.500, T33.000, T34.000, T34.500 (4 entries) => extend
        # Window from T33.000: within 2s => T33.000, T34.000, T34.500, T35.000 (4 entries) => extend
        # Window from T34.000: within 2s => T34.000, T34.500, T35.000 (3 entries) => extend
        # All entries are in one big burst
        assert_eq("burst count", len(ebd), 1)
        if len(ebd) == 1:
            assert_eq("burst error_count", ebd[0]['error_count'], 7)
            assert_eq("burst_start", ebd[0]['burst_start'], "2024-01-15T10:05:31.000Z")
            assert_eq("burst_end", ebd[0]['burst_end'], "2024-01-15T10:05:35.000Z")

    finally:
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# TEST 2: Empty input
# ===========================================================
def test_empty_input():
    print("\n=== TEST 2: Empty input ===")
    report, ec = run_with_data([])
    assert_eq("exits successfully", ec, 0)
    assert_eq("timeline empty", report['timeline'], [])
    assert_eq("root_cause null", report['root_cause'], None)
    assert_eq("impact_summary empty", report['impact_summary'], {})
    assert_eq("propagation_chain empty", report['propagation_chain'], [])
    assert_eq("dependency_graph empty", report['dependency_graph'], {})
    assert_eq("cascade_paths empty", report['cascade_paths'], {})
    assert_eq("trace_analysis empty", report['trace_analysis'], {})
    assert_eq("error_windows empty", report['error_windows'], [])
    assert_eq("service_health_scores empty", report['service_health_scores'], {})
    assert_eq("error_burst_detection empty", report['error_burst_detection'], [])


# ===========================================================
# TEST 3: No errors scenario
# ===========================================================
def test_no_errors():
    print("\n=== TEST 3: No errors ===")
    in_path = os.path.join(TESTS_DIR, "no_errors_logs.json")
    out_path = tempfile.mktemp(suffix='.json')
    try:
        ec, _, _ = run_analyzer(in_path, out_path)
        assert_eq("exits successfully", ec, 0)
        with open(out_path) as f:
            report = json.load(f)
        assert_eq("timeline empty", report['timeline'], [])
        assert_eq("root_cause null", report['root_cause'], None)
        assert_eq("propagation_chain empty", report['propagation_chain'], [])
        assert_eq("error_windows empty", report['error_windows'], [])
        assert_eq("error_burst_detection empty", report['error_burst_detection'], [])
        assert_eq("impact_summary has 2 services", len(report['impact_summary']), 2)
        # Health scores: 2 services with only INFO entries
        # score = 100*(1-0/(n*2)) = 100.0
        shs = report['service_health_scores']
        assert_eq("health scores count", len(shs), 2)
        for svc, score in shs.items():
            assert_approx(f"{svc} health = 100.0", score, 100.0)
    finally:
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# TEST 4: Timezone handling
# ===========================================================
def test_timezone_handling():
    print("\n=== TEST 4: Timezone handling ===")
    in_path = os.path.join(TESTS_DIR, "timezone_logs.json")
    out_path = tempfile.mktemp(suffix='.json')
    try:
        ec, _, _ = run_analyzer(in_path, out_path)
        assert_eq("exits successfully", ec, 0)
        with open(out_path) as f:
            report = json.load(f)
        rc = report['root_cause']
        # payment-svc at +05:30 = 09:00:00 UTC (earliest)
        assert_eq("root cause is payment-svc", rc['service'], "payment-svc")
        pc = report['propagation_chain']
        assert_eq("prop chain length", len(pc), 3)
        assert_eq("prop chain first", pc[0], "payment-svc")
        assert_eq("prop chain second", pc[1], "inventory-svc")
        assert_eq("prop chain third", pc[2], "order-svc")

        # error_windows floor-aligned: earliest is 09:00:00.000Z, floor to 09:00:00.000Z
        # Errors: T09:00:00.000 payment, T09:00:00.500 inventory, T09:00:01.000 order
        # Window [09:00:00,09:00:05): 3 errors
        ew = report['error_windows']
        assert_true("error_windows non-empty", len(ew) > 0)
        assert_eq("ew[0] start", ew[0]['window_start'], "2024-02-20T09:00:00.000Z")
        assert_eq("ew[0] error_count", ew[0]['error_count'], 3)
        for w in ew:
            assert_true("window_start is UTC Z", w['window_start'].endswith('Z'))
            assert_true("window_end is UTC Z", w['window_end'].endswith('Z'))
    finally:
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# TEST 5: Dependency graph construction
# ===========================================================
def test_dependency_graph():
    print("\n=== TEST 5: Dependency graph ===")
    entries = [
        {"timestamp": "2024-01-01T00:00:00Z", "service": "svc-a", "level": "ERROR",
         "message": "err", "error_code": "E1", "downstream": "svc-b"},
        {"timestamp": "2024-01-01T00:00:01Z", "service": "svc-a", "level": "WARN",
         "message": "warn", "downstream": "svc-c"},
        {"timestamp": "2024-01-01T00:00:02Z", "service": "svc-b", "level": "ERROR",
         "message": "err2", "error_code": "E2", "downstream": "svc-c"},
        {"timestamp": "2024-01-01T00:00:03Z", "service": "svc-c", "level": "ERROR",
         "message": "err3", "error_code": "E3"},
        {"timestamp": "2024-01-01T00:00:04Z", "service": "svc-a", "level": "ERROR",
         "message": "err4", "downstream": "svc-b"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)

    dg = report['dependency_graph']
    assert_eq("svc-a deps sorted", dg.get('svc-a'), ["svc-b", "svc-c"])
    assert_eq("svc-b deps", dg.get('svc-b'), ["svc-c"])
    assert_true("svc-c not a caller", 'svc-c' not in dg)


# ===========================================================
# TEST 6: Cascade paths (BFS)
# ===========================================================
def test_cascade_paths():
    print("\n=== TEST 6: Cascade paths (BFS) ===")
    entries = [
        # svc-a -> svc-b -> svc-c chain via downstream
        {"timestamp": "2024-01-01T00:00:00Z", "service": "svc-a", "level": "ERROR",
         "message": "err", "error_code": "E1", "downstream": "svc-b"},
        {"timestamp": "2024-01-01T00:00:01Z", "service": "svc-b", "level": "ERROR",
         "message": "err2", "error_code": "E2", "downstream": "svc-c"},
        {"timestamp": "2024-01-01T00:00:02Z", "service": "svc-c", "level": "ERROR",
         "message": "err3", "error_code": "E3"},
        # svc-a also depends on svc-d directly
        {"timestamp": "2024-01-01T00:00:01.500Z", "service": "svc-a", "level": "WARN",
         "message": "slow", "downstream": "svc-d"},
        {"timestamp": "2024-01-01T00:00:03Z", "service": "svc-d", "level": "ERROR",
         "message": "err4", "error_code": "E4"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)

    cp = report['cascade_paths']
    # Root cause is svc-a (first error at 00:00:00)
    assert_true("svc-a not in cascade_paths (root)", "svc-a" not in cp)
    # svc-b reachable from svc-a directly
    assert_eq("path to svc-b", cp.get("svc-b"), ["svc-a", "svc-b"])
    # svc-c reachable from svc-a -> svc-b -> svc-c
    assert_eq("path to svc-c", cp.get("svc-c"), ["svc-a", "svc-b", "svc-c"])
    # svc-d reachable from svc-a directly
    assert_eq("path to svc-d", cp.get("svc-d"), ["svc-a", "svc-d"])


# ===========================================================
# TEST 7: Cascade paths - no path exists
# ===========================================================
def test_cascade_paths_no_path():
    print("\n=== TEST 7: Cascade paths - no path ===")
    entries = [
        {"timestamp": "2024-01-01T00:00:00Z", "service": "svc-x", "level": "ERROR",
         "message": "err1", "error_code": "E1"},
        {"timestamp": "2024-01-01T00:00:01Z", "service": "svc-y", "level": "ERROR",
         "message": "err2", "error_code": "E2"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    cp = report['cascade_paths']
    # No dependency edges at all, so no path from svc-x to svc-y
    assert_eq("path to svc-y is null", cp.get("svc-y"), None)


# ===========================================================
# TEST 8: Error windows (floor-aligned boundaries)
# ===========================================================
def test_error_windows():
    print("\n=== TEST 8: Error windows (floor-aligned) ===")
    entries = [
        {"timestamp": "2024-01-01T00:00:02.000Z", "service": "svc-a", "level": "INFO", "message": "start"},
        {"timestamp": "2024-01-01T00:00:03.000Z", "service": "svc-a", "level": "ERROR", "message": "err1", "error_code": "E1"},
        {"timestamp": "2024-01-01T00:00:04.000Z", "service": "svc-b", "level": "ERROR", "message": "err2", "error_code": "E2"},
        {"timestamp": "2024-01-01T00:00:08.000Z", "service": "svc-a", "level": "ERROR", "message": "err3", "error_code": "E3"},
        {"timestamp": "2024-01-01T00:00:14.000Z", "service": "svc-c", "level": "FATAL", "message": "fatal1", "error_code": "F1"},
        {"timestamp": "2024-01-01T00:00:16.000Z", "service": "svc-a", "level": "INFO", "message": "info"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)

    ew = report['error_windows']
    # Earliest is T00:00:02.000Z. Floor to 5s boundary: sec=2, floor=0 => T00:00:00.000Z
    # Windows: [00,05), [05,10), [10,15), [15,20)
    # [00:00:00, 00:00:05): err1(svc-a, 03s), err2(svc-b, 04s) -> 2 errors
    # [00:00:05, 00:00:10): err3(svc-a, 08s) -> 1 error
    # [00:00:10, 00:00:15): fatal1(svc-c, 14s) -> 1 error
    assert_eq("error_windows count", len(ew), 3)

    w0 = ew[0]
    assert_eq("w0 start", w0['window_start'], "2024-01-01T00:00:00.000Z")
    assert_eq("w0 end", w0['window_end'], "2024-01-01T00:00:05.000Z")
    assert_eq("w0 error_count", w0['error_count'], 2)
    assert_eq("w0 services", w0['services_affected'], ["svc-a", "svc-b"])

    w1 = ew[1]
    assert_eq("w1 start", w1['window_start'], "2024-01-01T00:00:05.000Z")
    assert_eq("w1 error_count", w1['error_count'], 1)
    assert_eq("w1 services", w1['services_affected'], ["svc-a"])

    w2 = ew[2]
    assert_eq("w2 start", w2['window_start'], "2024-01-01T00:00:10.000Z")
    assert_eq("w2 error_count", w2['error_count'], 1)
    assert_eq("w2 services", w2['services_affected'], ["svc-c"])


# ===========================================================
# TEST 9: error_code null handling
# ===========================================================
def test_error_code_handling():
    print("\n=== TEST 9: error_code handling ===")
    entries = [
        {"timestamp": "2024-06-01T00:00:01Z", "service": "svc-x", "level": "ERROR", "message": "no code"},
        {"timestamp": "2024-06-01T00:00:02Z", "service": "svc-x", "level": "ERROR",
         "message": "has code", "error_code": "DISK_FULL"},
        {"timestamp": "2024-06-01T00:00:03Z", "service": "svc-x", "level": "WARN", "message": "warn"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    tl = report['timeline']
    assert_eq("timeline 3 entries", len(tl), 3)
    assert_eq("first error_code null", tl[0]['error_code'], None)
    assert_eq("second error_code", tl[1]['error_code'], "DISK_FULL")
    ims = report['impact_summary']['svc-x']
    assert_eq("error_codes excludes null", ims['error_codes'], ["DISK_FULL"])
    assert_eq("root cause error_code null", report['root_cause']['error_code'], None)


# ===========================================================
# TEST 10: Trace filtering
# ===========================================================
def test_trace_filtering():
    print("\n=== TEST 10: Trace filtering ===")
    entries = [
        {"timestamp": "2024-08-01T00:00:00Z", "service": "svc-a", "level": "ERROR",
         "message": "A1", "trace_id": "multi", "error_code": "E"},
        {"timestamp": "2024-08-01T00:00:01Z", "service": "svc-b", "level": "ERROR",
         "message": "B1", "trace_id": "multi", "error_code": "E"},
        {"timestamp": "2024-08-01T00:00:02Z", "service": "svc-c", "level": "INFO",
         "message": "C1", "trace_id": "single"},
        {"timestamp": "2024-08-01T00:00:03Z", "service": "svc-c", "level": "WARN",
         "message": "C2", "trace_id": "single"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    ta = report['trace_analysis']
    assert_true("multi included", "multi" in ta)
    assert_true("single excluded", "single" not in ta)
    assert_eq("multi has 2 entries", len(ta['multi']), 2)


# ===========================================================
# TEST 11: Simultaneous errors tie-breaking
# ===========================================================
def test_simultaneous_errors():
    print("\n=== TEST 11: Simultaneous errors ===")
    entries = [
        {"timestamp": "2024-09-01T12:00:00.000Z", "service": "svc-beta", "level": "ERROR",
         "message": "Beta err", "error_code": "BETA"},
        {"timestamp": "2024-09-01T12:00:00.000Z", "service": "svc-alpha", "level": "ERROR",
         "message": "Alpha err", "error_code": "ALPHA"},
        {"timestamp": "2024-09-01T12:00:01.000Z", "service": "svc-gamma", "level": "FATAL",
         "message": "Gamma fatal", "error_code": "GAMMA"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    assert_eq("root cause is svc-alpha (lexicographic)", report['root_cause']['service'], "svc-alpha")
    pc = report['propagation_chain']
    assert_eq("prop chain", pc, ["svc-alpha", "svc-beta", "svc-gamma"])

    # Timeline tie-break by service name
    tl = report['timeline']
    assert_eq("first timeline entry is svc-alpha", tl[0]['service'], "svc-alpha")
    assert_eq("second timeline entry is svc-beta", tl[1]['service'], "svc-beta")


# ===========================================================
# TEST 12: BFS lexicographic path preference
# ===========================================================
def test_bfs_lexicographic():
    print("\n=== TEST 12: BFS lexicographic path preference ===")
    entries = [
        {"timestamp": "2024-01-01T00:00:00Z", "service": "root", "level": "ERROR",
         "message": "err", "error_code": "E1", "downstream": "mid-a"},
        {"timestamp": "2024-01-01T00:00:00.100Z", "service": "root", "level": "WARN",
         "message": "w", "downstream": "mid-b"},
        {"timestamp": "2024-01-01T00:00:01Z", "service": "mid-a", "level": "ERROR",
         "message": "err2", "error_code": "E2", "downstream": "target"},
        {"timestamp": "2024-01-01T00:00:01.500Z", "service": "mid-b", "level": "ERROR",
         "message": "err3", "error_code": "E3", "downstream": "target"},
        {"timestamp": "2024-01-01T00:00:02Z", "service": "target", "level": "FATAL",
         "message": "fatal", "error_code": "F1"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)

    cp = report['cascade_paths']
    assert_eq("path to target via mid-a", cp.get("target"), ["root", "mid-a", "target"])
    assert_eq("path to mid-a direct", cp.get("mid-a"), ["root", "mid-a"])
    assert_eq("path to mid-b direct", cp.get("mid-b"), ["root", "mid-b"])


# ===========================================================
# TEST 13: Service health scores
# ===========================================================
def test_service_health_scores():
    print("\n=== TEST 13: Service health scores ===")
    entries = [
        # svc-a: 4 entries, 1 FATAL, 1 ERROR, 1 WARN, 1 INFO
        {"timestamp": "2024-03-01T00:00:00Z", "service": "svc-a", "level": "FATAL", "message": "f", "error_code": "F"},
        {"timestamp": "2024-03-01T00:00:01Z", "service": "svc-a", "level": "ERROR", "message": "e", "error_code": "E"},
        {"timestamp": "2024-03-01T00:00:02Z", "service": "svc-a", "level": "WARN", "message": "w"},
        {"timestamp": "2024-03-01T00:00:03Z", "service": "svc-a", "level": "INFO", "message": "i"},
        # svc-b: 2 entries, 2 FATAL
        {"timestamp": "2024-03-01T00:00:00Z", "service": "svc-b", "level": "FATAL", "message": "f1", "error_code": "F1"},
        {"timestamp": "2024-03-01T00:00:01Z", "service": "svc-b", "level": "FATAL", "message": "f2", "error_code": "F2"},
        # svc-c: 3 entries, 3 INFO (perfect health)
        {"timestamp": "2024-03-01T00:00:00Z", "service": "svc-c", "level": "INFO", "message": "i1"},
        {"timestamp": "2024-03-01T00:00:01Z", "service": "svc-c", "level": "INFO", "message": "i2"},
        {"timestamp": "2024-03-01T00:00:02Z", "service": "svc-c", "level": "INFO", "message": "i3"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)

    shs = report['service_health_scores']
    # svc-a: 100*(1-(2*1+1.5*1+0.5*1)/(4*2)) = 100*(1-4.0/8) = 50.0
    assert_approx("svc-a health", shs['svc-a'], 50.0)
    # svc-b: 100*(1-(2*2+1.5*0+0.5*0)/(2*2)) = 100*(1-4.0/4) = 0.0
    assert_approx("svc-b health", shs['svc-b'], 0.0)
    # svc-c: 100*(1-0/(3*2)) = 100.0
    assert_approx("svc-c health", shs['svc-c'], 100.0)


# ===========================================================
# TEST 14: Service health score - negative clamping
# ===========================================================
def test_health_score_clamping():
    print("\n=== TEST 14: Health score clamping ===")
    entries = [
        # svc-x: 1 entry that is FATAL => score = 100*(1-2/2)=0
        # Actually 100*(1-(2*1)/(1*2)) = 0
        {"timestamp": "2024-04-01T00:00:00Z", "service": "svc-x", "level": "FATAL", "message": "f", "error_code": "F"},
        # svc-y: 1 ERROR + 1 FATAL = 2 entries
        # score = 100*(1-(2*1+1.5*1)/(2*2)) = 100*(1-3.5/4) = 12.5
        {"timestamp": "2024-04-01T00:00:00Z", "service": "svc-y", "level": "FATAL", "message": "f", "error_code": "F"},
        {"timestamp": "2024-04-01T00:00:01Z", "service": "svc-y", "level": "ERROR", "message": "e", "error_code": "E"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    shs = report['service_health_scores']
    assert_approx("svc-x clamped to 0", shs['svc-x'], 0.0)
    assert_approx("svc-y = 12.5", shs['svc-y'], 12.5)


# ===========================================================
# TEST 15: Error burst detection - basic
# ===========================================================
def test_error_burst_basic():
    print("\n=== TEST 15: Error burst detection ===")
    entries = [
        # 3 errors within 1 second -> burst
        {"timestamp": "2024-05-01T00:00:00.000Z", "service": "svc-a", "level": "ERROR", "message": "e1", "error_code": "E1"},
        {"timestamp": "2024-05-01T00:00:00.500Z", "service": "svc-b", "level": "ERROR", "message": "e2", "error_code": "E2"},
        {"timestamp": "2024-05-01T00:00:01.000Z", "service": "svc-c", "level": "FATAL", "message": "f1", "error_code": "F1"},
        # Gap of 10 seconds
        {"timestamp": "2024-05-01T00:00:11.000Z", "service": "svc-a", "level": "ERROR", "message": "e3", "error_code": "E3"},
        # Only 1 error, not a burst
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    ebd = report['error_burst_detection']
    assert_eq("one burst", len(ebd), 1)
    if len(ebd) == 1:
        assert_eq("burst_start", ebd[0]['burst_start'], "2024-05-01T00:00:00.000Z")
        assert_eq("burst_end", ebd[0]['burst_end'], "2024-05-01T00:00:01.000Z")
        assert_eq("burst error_count", ebd[0]['error_count'], 3)
        assert_eq("burst services", ebd[0]['services_involved'], ["svc-a", "svc-b", "svc-c"])


# ===========================================================
# TEST 16: Error burst detection - no burst (< 3 errors in window)
# ===========================================================
def test_error_burst_none():
    print("\n=== TEST 16: No error burst ===")
    entries = [
        {"timestamp": "2024-05-01T00:00:00.000Z", "service": "svc-a", "level": "ERROR", "message": "e1", "error_code": "E1"},
        {"timestamp": "2024-05-01T00:00:05.000Z", "service": "svc-b", "level": "ERROR", "message": "e2", "error_code": "E2"},
        # 5 seconds apart, never 3 within 2s
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    assert_eq("no bursts", report['error_burst_detection'], [])


# ===========================================================
# TEST 17: Error burst detection - two separate bursts
# ===========================================================
def test_error_burst_two_bursts():
    print("\n=== TEST 17: Two separate bursts ===")
    entries = [
        # Burst 1: T0.0, T0.5, T1.0 (3 errors in 1s)
        {"timestamp": "2024-05-01T00:00:00.000Z", "service": "svc-a", "level": "ERROR", "message": "e1", "error_code": "E1"},
        {"timestamp": "2024-05-01T00:00:00.500Z", "service": "svc-a", "level": "ERROR", "message": "e2", "error_code": "E2"},
        {"timestamp": "2024-05-01T00:00:01.000Z", "service": "svc-b", "level": "ERROR", "message": "e3", "error_code": "E3"},
        # Gap: 10 seconds
        # Burst 2: T11.0, T11.5, T12.0, T12.5 (4 errors in 1.5s)
        {"timestamp": "2024-05-01T00:00:11.000Z", "service": "svc-c", "level": "FATAL", "message": "f1", "error_code": "F1"},
        {"timestamp": "2024-05-01T00:00:11.500Z", "service": "svc-d", "level": "ERROR", "message": "e4", "error_code": "E4"},
        {"timestamp": "2024-05-01T00:00:12.000Z", "service": "svc-c", "level": "ERROR", "message": "e5", "error_code": "E5"},
        {"timestamp": "2024-05-01T00:00:12.500Z", "service": "svc-d", "level": "ERROR", "message": "e6", "error_code": "E6"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    ebd = report['error_burst_detection']
    assert_eq("two bursts", len(ebd), 2)
    if len(ebd) == 2:
        assert_eq("burst1 count", ebd[0]['error_count'], 3)
        assert_eq("burst1 start", ebd[0]['burst_start'], "2024-05-01T00:00:00.000Z")
        assert_eq("burst2 count", ebd[1]['error_count'], 4)
        assert_eq("burst2 start", ebd[1]['burst_start'], "2024-05-01T00:00:11.000Z")
        assert_eq("burst2 services", ebd[1]['services_involved'], ["svc-c", "svc-d"])


# ===========================================================
# TEST 18: Error windows with timezone offset (floor-aligned)
# ===========================================================
def test_error_windows_timezone():
    print("\n=== TEST 18: Error windows with timezone ===")
    entries = [
        # T14:30:07.000+05:30 = T09:00:07.000Z, floor to T09:00:05.000Z
        {"timestamp": "2024-01-01T14:30:07.000+05:30", "service": "svc-a", "level": "ERROR", "message": "e1", "error_code": "E1"},
        {"timestamp": "2024-01-01T09:00:08.000Z", "service": "svc-b", "level": "ERROR", "message": "e2", "error_code": "E2"},
        {"timestamp": "2024-01-01T09:00:12.000Z", "service": "svc-c", "level": "FATAL", "message": "f1", "error_code": "F1"},
    ]
    report, ec = run_with_data(entries)
    assert_eq("exits successfully", ec, 0)
    ew = report['error_windows']
    # Earliest UTC: T09:00:07.000Z, floor to T09:00:05.000Z
    # [09:00:05, 09:00:10): e1(07s), e2(08s) = 2 errors
    # [09:00:10, 09:00:15): f1(12s) = 1 error
    assert_eq("ew count", len(ew), 2)
    assert_eq("ew0 start", ew[0]['window_start'], "2024-01-01T09:00:05.000Z")
    assert_eq("ew0 count", ew[0]['error_count'], 2)
    assert_eq("ew1 start", ew[1]['window_start'], "2024-01-01T09:00:10.000Z")
    assert_eq("ew1 count", ew[1]['error_count'], 1)


# ===========================================================
# TEST 19: Large-scale performance
# ===========================================================
def test_large_scale():
    print("\n=== TEST 19: Large-scale performance ===")
    subprocess.run(["python3", os.path.join(TESTS_DIR, "generate_large_test.py")], check=True)
    large_path = os.path.join(TESTS_DIR, "large_scale_logs.json")
    assert_true("large test data generated", os.path.exists(large_path))
    out_path = tempfile.mktemp(suffix='.json')
    try:
        start = time.time()
        ec, _, _ = run_analyzer(large_path, out_path)
        elapsed = time.time() - start
        assert_eq("exits successfully", ec, 0)
        assert_true(f"completes within 60s (took {elapsed:.1f}s)", elapsed < 60)
        with open(out_path) as f:
            report = json.load(f)
        assert_true("timeline non-empty", len(report['timeline']) > 0)
        assert_true("root_cause exists", report['root_cause'] is not None)
        assert_true("error_windows non-empty", len(report['error_windows']) > 0)
        assert_true("service_health_scores has entries", len(report['service_health_scores']) > 0)
        assert_true("error_burst_detection is list", isinstance(report['error_burst_detection'], list))
        tl_levels = set(e['level'] for e in report['timeline'])
        assert_true("timeline levels correct", tl_levels.issubset({'WARN', 'ERROR', 'FATAL'}))
    finally:
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# TEST 20: Output format
# ===========================================================
def test_output_format():
    print("\n=== TEST 20: Output format ===")
    entries = [
        {"timestamp": "2024-07-01T00:00:00Z", "service": "fmt-svc", "level": "ERROR",
         "message": "err", "error_code": "TEST"}
    ]
    with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as fin:
        json.dump(entries, fin)
        in_path = fin.name
    out_path = tempfile.mktemp(suffix='.json')
    try:
        ec, _, _ = run_analyzer(in_path, out_path)
        assert_eq("exits successfully", ec, 0)
        with open(out_path, 'r') as f:
            raw = f.read()
        assert_true("2-space indent", '\n  "' in raw or '\n  {' in raw)
        parsed = json.loads(raw)
        assert_true("valid JSON", isinstance(parsed, dict))
        # Must have all 10 keys
        for key in ['timeline', 'root_cause', 'impact_summary', 'propagation_chain',
                     'dependency_graph', 'cascade_paths', 'trace_analysis', 'error_windows',
                     'service_health_scores', 'error_burst_detection']:
            assert_true(f"has key '{key}'", key in parsed)
    finally:
        os.unlink(in_path)
        if os.path.exists(out_path):
            os.unlink(out_path)


# ===========================================================
# Main
# ===========================================================
if __name__ == '__main__':
    if not os.path.exists(ANALYZER):
        print(f"FATAL: Analyzer not found at {ANALYZER}")
        sys.exit(1)

    test_sample_cascade()
    test_empty_input()
    test_no_errors()
    test_timezone_handling()
    test_dependency_graph()
    test_cascade_paths()
    test_cascade_paths_no_path()
    test_error_windows()
    test_error_code_handling()
    test_trace_filtering()
    test_simultaneous_errors()
    test_bfs_lexicographic()
    test_service_health_scores()
    test_health_score_clamping()
    test_error_burst_basic()
    test_error_burst_none()
    test_error_burst_two_bursts()
    test_error_windows_timezone()
    test_large_scale()
    test_output_format()

    print(f"\n{'='*50}")
    print(f"Results: {PASS_COUNT} passed, {FAIL_COUNT} failed")
    print(f"{'='*50}")

    if FAIL_COUNT > 0:
        sys.exit(1)
    else:
        sys.exit(0)
