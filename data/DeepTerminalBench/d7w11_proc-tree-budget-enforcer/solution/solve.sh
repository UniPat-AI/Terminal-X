#!/bin/bash
# terminal-bench-canary DO NOT REMOVE
set -e
cd /app
mkdir -p /app/output

cat > /app/proc_budget.py << 'PYEOF'
#!/usr/bin/env python3
"""Process Tree Budget Enforcer — parses proc snapshots and checks resource budgets."""
import argparse
import csv
import json
import os
import sys
from fnmatch import fnmatch


def parse_toml(path):
    """Minimal TOML parser for budget config files."""
    sections = {}
    current = None
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("[") and line.endswith("]"):
                current = line[1:-1].strip()
                sections[current] = {}
                continue
            if current is None:
                continue
            if "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            # Parse value
            if val.startswith('"') and val.endswith('"'):
                val = val[1:-1]
            elif val.startswith("'") and val.endswith("'"):
                val = val[1:-1]
            elif val.lower() == "true":
                val = True
            elif val.lower() == "false":
                val = False
            elif "." in val:
                try:
                    val = float(val)
                except ValueError:
                    pass
            else:
                try:
                    val = int(val)
                except ValueError:
                    pass
            sections[current][key] = val
    return sections


def parse_stat(path):
    """Parse a /proc/[pid]/stat file."""
    with open(path) as f:
        content = f.read().strip()
    # comm field is in parentheses and may contain spaces
    start = content.index("(")
    end = content.rindex(")")
    pid_str = content[:start].strip()
    comm = content[start + 1:end]
    rest = content[end + 1:].strip().split()
    # rest[0] = state (field 3), rest[1] = ppid (field 4)
    # rest index 21 = rss (field 24, since fields 3..24 map to rest[0..21])
    state = rest[0]
    ppid = int(rest[1])
    rss_pages = int(rest[21]) if len(rest) > 21 else 0
    return {
        "pid": int(pid_str),
        "comm": comm,
        "state": state,
        "ppid": ppid,
        "rss_pages": rss_pages,
        "rss_kb": rss_pages * 4,
    }


def parse_status(path):
    """Parse a /proc/[pid]/status file for CpuPercent."""
    data = {}
    with open(path) as f:
        for line in f:
            if ":" in line:
                key, val = line.split(":", 1)
                data[key.strip()] = val.strip()
    cpu = 0.0
    if "CpuPercent" in data:
        try:
            cpu = float(data["CpuPercent"])
        except ValueError:
            pass
    return {"cpu_percent": cpu}


def parse_cmdline(path):
    """Parse null-separated cmdline."""
    with open(path, "rb") as f:
        raw = f.read()
    parts = raw.split(b"\x00")
    return " ".join(p.decode("utf-8", errors="replace") for p in parts if p)


def parse_children(path):
    """Parse children file (space-separated PIDs)."""
    with open(path) as f:
        content = f.read().strip()
    if not content:
        return []
    return [int(p) for p in content.split() if p.strip().isdigit()]


def count_fds(fd_dir):
    """Count entries in fd/ directory."""
    if not os.path.isdir(fd_dir):
        return 0
    return len(os.listdir(fd_dir))


def load_processes(snapshot_dir):
    """Load all process info from snapshot directory."""
    processes = {}
    for entry in os.listdir(snapshot_dir):
        pid_path = os.path.join(snapshot_dir, entry)
        if not os.path.isdir(pid_path) or not entry.isdigit():
            continue
        pid = int(entry)
        stat_file = os.path.join(pid_path, "stat")
        status_file = os.path.join(pid_path, "status")
        cmdline_file = os.path.join(pid_path, "cmdline")
        children_file = os.path.join(pid_path, "children")
        fd_dir = os.path.join(pid_path, "fd")

        if not os.path.exists(stat_file):
            continue

        info = parse_stat(stat_file)
        if os.path.exists(status_file):
            info.update(parse_status(status_file))
        else:
            info["cpu_percent"] = 0.0
        info["cmdline"] = parse_cmdline(cmdline_file) if os.path.exists(cmdline_file) else ""
        info["declared_children"] = parse_children(children_file) if os.path.exists(children_file) else []
        info["fd_count"] = count_fds(fd_dir)
        processes[pid] = info
    return processes


def build_tree(processes):
    """Build parent-child tree, detect cycles, orphans, find roots."""
    children_map = {pid: [] for pid in processes}
    orphans = []
    all_pids = set(processes.keys())

    # Detect cycles using visited set
    visited = set()
    in_cycle = set()

    for pid, info in processes.items():
        ppid = info["ppid"]
        if ppid not in all_pids:
            if ppid != 0:  # ppid 0 is normal for init
                orphans.append(pid)
            continue
        # Check for cycle: follow ppid chain
        chain = []
        cur = pid
        seen = set()
        while cur in all_pids and cur not in seen:
            seen.add(cur)
            chain.append(cur)
            cur = processes[cur]["ppid"]
            if cur == pid:
                # Cycle detected
                in_cycle.update(chain)
                break

    # Build actual parent-child links (skip cycles)
    for pid, info in processes.items():
        ppid = info["ppid"]
        if pid in in_cycle:
            continue
        if ppid in all_pids and ppid not in in_cycle:
            children_map[ppid].append(pid)

    # Find roots: ppid not in snapshot, ppid=0, or in cycle
    roots = []
    for pid in processes:
        ppid = processes[pid]["ppid"]
        if pid in in_cycle:
            roots.append(pid)
        elif ppid not in all_pids or ppid == 0:
            roots.append(pid)

    # Sort children by PID
    for pid in children_map:
        children_map[pid].sort()

    roots.sort()
    return children_map, roots, orphans, in_cycle


def match_rule(comm, rules):
    """Match process name to budget rule. First match wins, fallback to default."""
    for name, rule in rules.items():
        if name == "default":
            continue
        pattern = rule.get("match", name)
        if fnmatch(comm, pattern):
            return name, rule
    if "default" in rules:
        return "default", rules["default"]
    return "default", {}


def compute_subtree_rss(pid, children_map, processes, memo, in_cycle):
    """Compute cumulative RSS of pid + all descendants."""
    if pid in memo:
        return memo[pid]
    if pid in in_cycle:
        memo[pid] = processes[pid]["rss_kb"]
        return memo[pid]
    total = processes[pid]["rss_kb"]
    for child in children_map.get(pid, []):
        total += compute_subtree_rss(child, children_map, processes, memo, in_cycle)
    memo[pid] = total
    return total


def check_violations(processes, children_map, rules, roots, in_cycle):
    """Check all processes against their matched rules."""
    violations = []
    tree_violation_pids = set()
    memo = {}

    for pid, info in processes.items():
        rule_name, rule = match_rule(info["comm"], rules)
        action = rule.get("action", "log")

        # Individual checks
        if "max_rss_kb" in rule and info["rss_kb"] > rule["max_rss_kb"]:
            violations.append({
                "pid": pid, "process_name": info["comm"], "rule": rule_name,
                "metric": "rss", "current_value": info["rss_kb"],
                "limit": rule["max_rss_kb"], "action": action
            })

        if "max_cpu_percent" in rule and info.get("cpu_percent", 0) > rule["max_cpu_percent"]:
            violations.append({
                "pid": pid, "process_name": info["comm"], "rule": rule_name,
                "metric": "cpu", "current_value": info["cpu_percent"],
                "limit": rule["max_cpu_percent"], "action": action
            })

        if "max_fd_count" in rule and info["fd_count"] > rule["max_fd_count"]:
            violations.append({
                "pid": pid, "process_name": info["comm"], "rule": rule_name,
                "metric": "fd_count", "current_value": info["fd_count"],
                "limit": rule["max_fd_count"], "action": action
            })

        # Children count
        actual_children = len(children_map.get(pid, []))
        if "max_children" in rule and actual_children > rule["max_children"]:
            violations.append({
                "pid": pid, "process_name": info["comm"], "rule": rule_name,
                "metric": "children", "current_value": actual_children,
                "limit": rule["max_children"], "action": action
            })

    # Tree-level RSS check: only flag root of violating subtree
    for pid in processes:
        rule_name, rule = match_rule(processes[pid]["comm"], rules)
        if "max_tree_rss_kb" not in rule:
            continue
        subtree_rss = compute_subtree_rss(pid, children_map, processes, memo, in_cycle)
        if subtree_rss > rule["max_tree_rss_kb"]:
            # Only flag if no ancestor is already flagged
            ppid = processes[pid]["ppid"]
            ancestor_flagged = False
            while ppid in processes and ppid not in in_cycle:
                if ppid in tree_violation_pids:
                    ancestor_flagged = True
                    break
                ppid = processes[ppid]["ppid"]
            if not ancestor_flagged:
                tree_violation_pids.add(pid)
                action = rule.get("action", "log")
                violations.append({
                    "pid": pid, "process_name": processes[pid]["comm"],
                    "rule": rule_name, "metric": "tree_rss",
                    "current_value": subtree_rss,
                    "limit": rule["max_tree_rss_kb"], "action": action
                })

    return violations, tree_violation_pids


def write_csv(violations, path):
    """Write violations to CSV."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=[
            "pid", "process_name", "rule", "metric",
            "current_value", "limit", "action"
        ])
        writer.writeheader()
        for v in violations:
            writer.writerow(v)


def write_tree(processes, children_map, roots, path, in_cycle):
    """Write indented process tree."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    lines = []

    def dfs(pid, depth):
        info = processes[pid]
        indent = "  " * depth
        line = (f"{indent}{pid} {info['comm']} {info['state']} "
                f"{info['rss_kb']} {info.get('cpu_percent', 0)} {info['fd_count']}")
        lines.append(line)
        for child in children_map.get(pid, []):
            dfs(child, depth + 1)

    for root in roots:
        dfs(root, 0)

    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def write_summary(processes, violations, zombies, orphans, tree_violation_pids, path):
    """Write summary JSON."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    # Action counts
    actions = {}
    for v in violations:
        a = v["action"]
        actions[a] = actions.get(a, 0) + 1

    # Top 5 by RSS
    sorted_procs = sorted(processes.values(), key=lambda p: p["rss_kb"], reverse=True)
    top_rss = [{"pid": p["pid"], "name": p["comm"], "rss_kb": p["rss_kb"]}
               for p in sorted_procs[:5]]

    summary = {
        "total_processes": len(processes),
        "total_violations": len(violations),
        "zombies": zombies,
        "orphans": orphans,
        "tree_violations": len(tree_violation_pids),
        "actions": actions,
        "top_rss": top_rss,
    }
    with open(path, "w") as f:
        json.dump(summary, f, indent=2)


def write_full_report(processes, violations, rules, path):
    """Write full JSON report."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    proc_list = []
    for pid, info in sorted(processes.items()):
        rule_name, rule = match_rule(info["comm"], rules)
        proc_list.append({
            "pid": info["pid"],
            "ppid": info["ppid"],
            "comm": info["comm"],
            "state": info["state"],
            "rss_kb": info["rss_kb"],
            "cpu_percent": info.get("cpu_percent", 0),
            "fd_count": info["fd_count"],
            "cmdline": info.get("cmdline", ""),
            "matched_rule": rule_name,
        })
    report = {
        "processes": proc_list,
        "violations": violations,
    }
    with open(path, "w") as f:
        json.dump(report, f, indent=2, default=str)


def main():
    parser = argparse.ArgumentParser(description="Process Tree Budget Enforcer")
    parser.add_argument("--snapshot-dir", default="/app/proc_snapshot")
    parser.add_argument("--config", default="/app/config/budgets.toml")
    parser.add_argument("--output-dir", default="/app/output")
    parser.add_argument("--json-report", action="store_true")
    args = parser.parse_args()

    snapshot_dir = args.snapshot_dir
    config_path = args.config
    output_dir = args.output_dir

    # Check snapshot directory
    if not os.path.isdir(snapshot_dir):
        print(f"Error: snapshot directory not found: {snapshot_dir}", file=sys.stderr)
        sys.exit(3)

    # Parse config
    if not os.path.exists(config_path):
        print(f"Error: config file not found: {config_path}", file=sys.stderr)
        sys.exit(2)
    try:
        rules = parse_toml(config_path)
    except Exception as e:
        print(f"Error: invalid config: {e}", file=sys.stderr)
        sys.exit(2)
    if not rules:
        print("Error: no rules found in config", file=sys.stderr)
        sys.exit(2)

    # Load processes
    processes = load_processes(snapshot_dir)
    if not processes:
        print("No processes found in snapshot", file=sys.stderr)
        sys.exit(0)

    # Build tree
    children_map, roots, orphans, in_cycle = build_tree(processes)

    # Detect zombies
    zombies = [pid for pid, info in processes.items() if info["state"] == "Z"]

    # Check violations
    violations, tree_violation_pids = check_violations(
        processes, children_map, rules, roots, in_cycle
    )

    # Write outputs
    csv_path = os.path.join(output_dir, "violations.csv")
    tree_path = os.path.join(output_dir, "process_tree.txt")
    summary_path = os.path.join(output_dir, "summary.json")
    report_path = os.path.join(output_dir, "full_report.json")

    write_csv(violations, csv_path)
    write_tree(processes, children_map, roots, tree_path, in_cycle)
    write_summary(processes, violations, zombies, orphans, tree_violation_pids, summary_path)

    if args.json_report:
        write_full_report(processes, violations, rules, report_path)

    if violations:
        sys.exit(1)
    else:
        sys.exit(0)


if __name__ == "__main__":
    main()
PYEOF

python3 /app/proc_budget.py
echo "Solution completed with exit code $?"
