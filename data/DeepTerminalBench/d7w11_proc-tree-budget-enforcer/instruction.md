You are given a snapshot of process information from a monitoring daemon. The daemon periodically dumps `/proc`-style data into `/app/proc_snapshot/`. Each subdirectory is named by PID and contains:

- `stat` — space-delimited, same layout as Linux `/proc/[pid]/stat`. Key fields: field 1 = pid, field 2 = comm (in parentheses), field 3 = state, field 4 = ppid, field 24 = rss (in pages).
- `status` — key-value lines (like `/proc/[pid]/status`). Includes a custom `CpuPercent` field.
- `cmdline` — null-byte separated command line.
- `fd/` — directory whose entries represent open file descriptors.
- `children` — space-separated list of direct child PIDs.

Resource budget policies live in `/app/config/budgets.toml`. Each TOML section defines a budget rule. The section name is the rule name. A `match` key holds a glob pattern for process names. The `[default]` section (no `match` key) applies to processes not matching any other rule. Fields per rule: `max_rss_kb`, `max_cpu_percent`, `max_fd_count`, `max_children`, `max_tree_rss_kb`, `action` (one of `log`, `warn`, `kill`).

Write `/app/proc_budget.py` (Python, stdlib only) that:

1. Parses every PID directory and builds an in-memory process tree from ppid relationships.
2. Extracts per-process: pid, ppid, comm, state, rss (pages → KB, 4 KB page size), cpu_percent, fd count, cmdline.
3. Matches each process to a budget rule (first matching glob wins, fall back to `[default]`).
4. Checks per-process limits: rss, cpu, fd count, direct children count.
5. Checks tree-level RSS (`max_tree_rss_kb`): cumulative RSS of subtree. Only flag the subtree root, not descendants.
6. Detects zombies (state `Z`) and orphans (ppid not in snapshot).
7. Writes `/app/output/violations.csv` — columns: `pid,process_name,rule,metric,current_value,limit,action`.
8. Writes `/app/output/process_tree.txt` — indented tree (2 spaces per level). Each line: `PID COMM STATE RSS_KB CPU% FD_COUNT`. Roots at depth 0. Siblings sorted by PID.
9. Writes `/app/output/summary.json` with keys: `total_processes`, `total_violations`, `zombies` (list of pids), `orphans` (list of pids), `tree_violations` (count), `actions` (object: action → count), `top_rss` (top 5 by RSS descending, each `{pid, name, rss_kb}`).
10. Exit codes: 0 = clean, 1 = violations, 2 = bad/missing config, 3 = missing snapshot dir.
11. `--json-report` flag writes `/app/output/full_report.json` with complete process list and matched rules.
12. Handle multiple roots (disconnected trees) and circular parent references (treat as roots, no infinite loops).
