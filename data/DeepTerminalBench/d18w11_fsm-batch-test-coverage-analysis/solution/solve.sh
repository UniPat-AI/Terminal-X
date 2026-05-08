#!/bin/bash
# terminal-bench-canary DO NOT REMOVE

set -e
cd /app

# Copy solution files
cp -r /solution/* /app/ 2>/dev/null || true
chmod +x /app/*.sh 2>/dev/null || true
chmod +x /app/*.py 2>/dev/null || true

mkdir -p /app/output

cat > /app/fsm_test_runner.py << 'FSM_RUNNER'
#!/usr/bin/env python3
"""
FSM Batch Test Automation Runner.
Discovers machine definitions and test scenarios, runs FSM engine,
validates transitions, computes coverage, detects issues.
"""

import csv
import json
import os
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

try:
    import tomllib
except ImportError:
    try:
        import tomli as tomllib
    except ImportError:
        print("Error: tomllib not available", file=sys.stderr)
        sys.exit(1)


def discover_files(machines_dir, scenarios_dir):
    """Discover all machine TOML and scenario JSON files."""
    machines = sorted(Path(machines_dir).glob("*.toml"))
    scenarios = sorted(Path(scenarios_dir).glob("*.json"))
    return machines, scenarios


def parse_machine(path):
    """Parse a machine TOML file."""
    with open(path, "rb") as f:
        machine = tomllib.load(f)

    name = path.stem
    states = machine.get("states", [])
    initial = machine.get("initial_state", states[0] if states else "")
    terminal = set(machine.get("terminal_states", []))
    transitions = machine.get("transitions", [])

    # Extract unique events and guards
    events = set()
    guards = set()
    for t in transitions:
        events.add(t["event"])
        g = t.get("guard", "")
        if g:
            guards.add(g)

    return {
        "name": name,
        "states": states,
        "initial_state": initial,
        "terminal_states": terminal,
        "transitions": transitions,
        "events": events,
        "guards": guards,
        "path": str(path)
    }


def parse_scenario(path):
    """Parse a scenario JSON file."""
    with open(path) as f:
        data = json.load(f)
    data["name"] = path.stem
    data["path"] = str(path)
    return data


def run_fsm(machine, scenario):
    """Run FSM engine for a (machine, scenario) pair."""
    env = os.environ.copy()
    # Set context as FSM_CTX_ env vars
    context = scenario.get("context", {})
    for key, value in context.items():
        env[f"FSM_CTX_{key}"] = str(value).lower() if isinstance(value, bool) else str(value)

    events_input = json.dumps({
        "events": scenario.get("events", []),
        "description": scenario.get("description", "")
    })

    try:
        result = subprocess.run(
            [sys.executable, "/app/fsm/fsm_engine.py",
             "--machine", machine["path"]],
            input=events_input,
            capture_output=True, text=True,
            timeout=30, env=env
        )

        if result.returncode != 0:
            return {"status": "error", "log": [], "error": result.stderr}

        try:
            log = json.loads(result.stdout)
            return {"status": "success", "log": log, "error": None}
        except json.JSONDecodeError:
            return {"status": "error", "log": [], "error": "Invalid JSON output"}

    except subprocess.TimeoutExpired:
        return {"status": "timeout", "log": [], "error": "Timeout after 30s"}
    except Exception as e:
        return {"status": "error", "log": [], "error": str(e)}


def validate_run(machine, scenario, run_result):
    """Validate a run's transition log against the machine definition."""
    issues = []
    log = run_result.get("log", [])

    if run_result["status"] != "success" or not log:
        return {
            "completed": False,
            "final_state": None,
            "events_processed": 0,
            "events_total": len(scenario.get("events", [])),
            "stuck_at": None,
            "trace_match": None,
            "expected_state_match": None,
            "issues": issues
        }

    # Build transition lookup from machine definition
    valid_transitions = set()
    for t in machine["transitions"]:
        valid_transitions.add((t["from"], t["event"], t["to"]))

    events_total = len(scenario.get("events", []))
    events_processed = len(log)

    # Check first state
    if log and log[0]["from_state"] != machine["initial_state"]:
        issues.append({
            "type": "invalid_transition",
            "severity": "critical",
            "description": f"First state '{log[0]['from_state']}' != initial '{machine['initial_state']}'"
        })

    # Validate each transition
    for record in log:
        key = (record["from_state"], record["event"], record["to_state"])
        if key not in valid_transitions:
            if record.get("action") == "NO_TRANSITION":
                # This is a stuck/deadlock situation
                pass
            else:
                issues.append({
                    "type": "invalid_transition",
                    "severity": "critical",
                    "description": f"Invalid transition: {record['from_state']} --{record['event']}--> {record['to_state']}"
                })

    # Check final state
    final_state = log[-1]["to_state"] if log else None
    expected_final = scenario.get("expected_final_state")
    expected_state_match = None
    if expected_final:
        expected_state_match = (final_state == expected_final)
        if not expected_state_match:
            issues.append({
                "type": "unexpected_final_state",
                "severity": "info",
                "description": f"Expected final state '{expected_final}', got '{final_state}'"
            })

    # Check expected trace
    expected_trace = scenario.get("expected_trace")
    trace_match = None
    if expected_trace:
        actual_trace = [f"{r['from_state']}->{r['to_state']}" for r in log
                        if r.get("action") != "NO_TRANSITION"]
        trace_match = (actual_trace == expected_trace)
        if not trace_match:
            issues.append({
                "type": "trace_mismatch",
                "severity": "info",
                "description": f"Trace mismatch: expected {expected_trace}, got {actual_trace}"
            })

    # Check for deadlock
    stuck_at = None
    last_record = log[-1] if log else None
    if last_record and last_record.get("action") == "NO_TRANSITION":
        stuck_state = last_record["from_state"]
        if stuck_state not in machine["terminal_states"]:
            stuck_at = stuck_state
            issues.append({
                "type": "deadlock",
                "severity": "critical",
                "description": f"Deadlocked in non-terminal state '{stuck_state}' on event '{last_record['event']}'"
            })

    completed = (len(issues) == 0 or
                 all(i["severity"] == "info" for i in issues))

    return {
        "completed": completed,
        "final_state": final_state,
        "events_processed": events_processed,
        "events_total": events_total,
        "stuck_at": stuck_at,
        "trace_match": trace_match,
        "expected_state_match": expected_state_match,
        "issues": issues
    }


def analyze_machine_structure(machine):
    """Analyze machine for structural issues."""
    issues = []
    states = set(machine["states"])
    transitions = machine["transitions"]
    initial = machine["initial_state"]

    # Build adjacency for BFS
    graph = defaultdict(set)
    outgoing = defaultdict(set)
    trans_by_from_event = defaultdict(list)

    for t in transitions:
        graph[t["from"]].add(t["to"])
        outgoing[t["from"]].add(t["event"])
        key = (t["from"], t["event"])
        trans_by_from_event[key].append(t)

    # Dead states: no outgoing transitions
    dead_states = []
    for s in states:
        if s not in outgoing or len(outgoing[s]) == 0:
            dead_states.append(s)

    # BFS from initial state for reachability
    reachable = set()
    queue = [initial]
    while queue:
        current = queue.pop(0)
        if current in reachable:
            continue
        reachable.add(current)
        for neighbor in graph.get(current, []):
            if neighbor not in reachable:
                queue.append(neighbor)

    unreachable_states = [s for s in states if s not in reachable]

    for s in unreachable_states:
        issues.append({
            "type": "unreachable_state",
            "severity": "warning",
            "description": f"State '{s}' is not reachable from initial state '{initial}'"
        })

    # Non-deterministic transitions
    nondeterministic = []
    for key, trans_list in trans_by_from_event.items():
        if len(trans_list) > 1:
            # Check if guards disambiguate
            no_guard = [t for t in trans_list if not t.get("guard")]
            if len(no_guard) > 1:
                nondeterministic.append(key)
                issues.append({
                    "type": "nondeterminism",
                    "severity": "warning",
                    "description": f"Non-deterministic: {key[0]} + {key[1]} has {len(no_guard)} transitions without guards"
                })

            # Guard conflicts: same guard without priority
            guards_seen = defaultdict(list)
            for t in trans_list:
                g = t.get("guard", "")
                p = t.get("priority", 0)
                guards_seen[g].append((t, p))
            for g, items in guards_seen.items():
                if len(items) > 1:
                    priorities = [p for _, p in items]
                    if len(set(priorities)) < len(priorities):
                        issues.append({
                            "type": "guard_conflict",
                            "severity": "warning",
                            "description": f"Guard conflict: {key[0]} + {key[1]} guard='{g}' has duplicate priorities"
                        })

    return {
        "dead_states": dead_states,
        "unreachable_states": unreachable_states,
        "nondeterministic_transitions": len(nondeterministic),
        "issues": issues
    }


def compute_coverage(machine, all_run_logs):
    """Compute coverage metrics for a machine across all scenario runs."""
    states = set(machine["states"])
    transitions_defined = set()
    events_defined = set(machine["events"])
    guards_defined = set(machine["guards"])

    for t in machine["transitions"]:
        transitions_defined.add((t["from"], t["event"], t["to"]))

    states_visited = set()
    transitions_exercised = set()
    events_triggered = set()
    guards_evaluated = set()

    for log in all_run_logs:
        for record in log:
            if record.get("action") == "NO_TRANSITION":
                continue
            states_visited.add(record["from_state"])
            states_visited.add(record["to_state"])
            events_triggered.add(record["event"])
            trans_key = (record["from_state"], record["event"], record["to_state"])
            transitions_exercised.add(trans_key)

    # Guard coverage - count from transition logs
    for log in all_run_logs:
        for record in log:
            if record.get("guard_result") is not None:
                # We visited a transition that might have a guard
                for t in machine["transitions"]:
                    if (t["from"] == record["from_state"] and
                            t["event"] == record["event"] and
                            t["to"] == record["to_state"]):
                        g = t.get("guard", "")
                        if g:
                            guards_evaluated.add(g)

    state_cov = len(states_visited & states) / len(states) if states else 0.0
    trans_cov = (len(transitions_exercised & transitions_defined) /
                 len(transitions_defined) if transitions_defined else 0.0)
    event_cov = (len(events_triggered & events_defined) /
                 len(events_defined) if events_defined else 0.0)
    guard_cov = (len(guards_evaluated & guards_defined) /
                 len(guards_defined) if guards_defined else 0.0)

    return {
        "state_coverage": state_cov,
        "transition_coverage": trans_cov,
        "event_coverage": event_cov,
        "guard_coverage": guard_cov,
        "states_visited": len(states_visited & states),
        "transitions_exercised": len(transitions_exercised & transitions_defined),
        "events_triggered": len(events_triggered & events_defined),
        "guards_evaluated": len(guards_evaluated & guards_defined)
    }


def main():
    machines_dir = "/app/fsm/machines"
    scenarios_dir = "/app/fsm/scenarios"

    if not os.path.isdir(machines_dir) or not os.path.isdir(scenarios_dir):
        print("Error: required directories missing", file=sys.stderr)
        sys.exit(1)

    machine_files, scenario_files = discover_files(machines_dir, scenarios_dir)

    if not machine_files:
        print("Error: no machine files found", file=sys.stderr)
        sys.exit(2)

    # Parse all machines and scenarios
    machines = {}
    for mf in machine_files:
        m = parse_machine(mf)
        machines[m["name"]] = m

    scenarios = []
    for sf in scenario_files:
        s = parse_scenario(sf)
        scenarios.append(s)

    # Determine (machine, scenario) pairs
    pairs = []
    for scenario in scenarios:
        target_machine = scenario.get("machine")
        if target_machine:
            if target_machine in machines:
                pairs.append((machines[target_machine], scenario))
        else:
            # Run against all machines
            for m in sorted(machines.values(), key=lambda x: x["name"]):
                pairs.append((m, scenario))

    # Run all pairs
    all_issues = []
    scenario_results = []
    machine_run_logs = defaultdict(list)  # machine_name -> [logs]

    for machine, scenario in pairs:
        run_result = run_fsm(machine, scenario)
        validation = validate_run(machine, scenario, run_result)

        scenario_entry = {
            "name": scenario["name"],
            "machine": machine["name"],
            "completed": validation["completed"],
            "final_state": validation["final_state"],
            "events_processed": validation["events_processed"],
            "events_total": validation["events_total"],
            "stuck_at": validation["stuck_at"],
            "trace_match": validation["trace_match"],
            "expected_state_match": validation["expected_state_match"]
        }
        scenario_results.append(scenario_entry)

        # Collect logs for coverage
        if run_result["status"] == "success":
            machine_run_logs[machine["name"]].append(run_result["log"])

        # Collect issues
        for issue in validation["issues"]:
            issue["machine"] = machine["name"]
            issue["scenario"] = scenario["name"]
            all_issues.append(issue)

    # Structural analysis per machine
    machines_report = []
    for name, machine in sorted(machines.items()):
        struct = analyze_machine_structure(machine)

        machine_entry = {
            "name": name,
            "states_count": len(machine["states"]),
            "transitions_count": len(machine["transitions"]),
            "events_count": len(machine["events"]),
            "guards_count": len(machine["guards"]),
            "dead_states": struct["dead_states"],
            "unreachable_states": struct["unreachable_states"],
            "nondeterministic_transitions": struct["nondeterministic_transitions"]
        }
        machines_report.append(machine_entry)

        for issue in struct["issues"]:
            issue["machine"] = name
            issue["scenario"] = ""
            all_issues.append(issue)

    # Coverage per machine
    coverage_by_machine = {}
    for name, machine in sorted(machines.items()):
        logs = machine_run_logs.get(name, [])
        cov = compute_coverage(machine, logs)
        coverage_by_machine[name] = cov

    # Summary
    passed = sum(1 for s in scenario_results if s["completed"])
    failed = len(scenario_results) - passed

    avg_state_cov = 0.0
    avg_trans_cov = 0.0
    if coverage_by_machine:
        avg_state_cov = sum(c["state_coverage"] for c in coverage_by_machine.values()) / len(coverage_by_machine)
        avg_trans_cov = sum(c["transition_coverage"] for c in coverage_by_machine.values()) / len(coverage_by_machine)

    summary = {
        "total_machines": len(machines),
        "total_scenarios": len(scenarios),
        "total_runs": len(scenario_results),
        "passed_runs": passed,
        "failed_runs": failed,
        "issues_count": len(all_issues),
        "avg_state_coverage": round(avg_state_cov, 4),
        "avg_transition_coverage": round(avg_trans_cov, 4)
    }

    # Write test_report.json
    os.makedirs("/app/output", exist_ok=True)
    report = {
        "machines": machines_report,
        "scenarios": scenario_results,
        "coverage": {"by_machine": {
            name: {
                "state_coverage": round(c["state_coverage"], 4),
                "transition_coverage": round(c["transition_coverage"], 4),
                "event_coverage": round(c["event_coverage"], 4),
                "guard_coverage": round(c["guard_coverage"], 4)
            }
            for name, c in coverage_by_machine.items()
        }},
        "issues": all_issues,
        "summary": summary
    }

    with open("/app/output/test_report.json", "w") as f:
        json.dump(report, f, indent=2)

    # Write coverage_matrix.csv
    csv_columns = [
        "machine_name", "states_total", "states_visited", "state_coverage",
        "transitions_total", "transitions_exercised", "transition_coverage",
        "events_total", "events_triggered", "event_coverage",
        "guards_total", "guards_evaluated", "guard_coverage",
        "dead_states", "unreachable_states"
    ]

    with open("/app/output/coverage_matrix.csv", "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(csv_columns)
        for name in sorted(machines.keys()):
            m = machines[name]
            cov = coverage_by_machine.get(name, {})
            struct = None
            for mr in machines_report:
                if mr["name"] == name:
                    struct = mr
                    break
            row = [
                name,
                len(m["states"]),
                cov.get("states_visited", 0),
                f"{cov.get('state_coverage', 0.0):.4f}",
                len(m["transitions"]),
                cov.get("transitions_exercised", 0),
                f"{cov.get('transition_coverage', 0.0):.4f}",
                len(m["events"]),
                cov.get("events_triggered", 0),
                f"{cov.get('event_coverage', 0.0):.4f}",
                len(m["guards"]),
                cov.get("guards_evaluated", 0),
                f"{cov.get('guard_coverage', 0.0):.4f}",
                len(struct["dead_states"]) if struct else 0,
                len(struct["unreachable_states"]) if struct else 0
            ]
            writer.writerow(row)

    # Write issue_log.csv
    severity_order = {"critical": 0, "warning": 1, "info": 2}
    sorted_issues = sorted(all_issues, key=lambda i: (
        severity_order.get(i.get("severity", "info"), 3),
        i.get("type", ""),
        i.get("machine", ""),
        i.get("scenario", "")
    ))

    with open("/app/output/issue_log.csv", "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["severity", "type", "machine", "scenario", "description"])
        for issue in sorted_issues:
            writer.writerow([
                issue.get("severity", "info"),
                issue.get("type", ""),
                issue.get("machine", ""),
                issue.get("scenario", ""),
                issue.get("description", "")
            ])

    print(f"Test runner completed: {passed} passed, {failed} failed, {len(all_issues)} issues")
    sys.exit(0)


if __name__ == "__main__":
    main()
FSM_RUNNER

# Run the test runner
python3 /app/fsm_test_runner.py

echo "Solution completed"
