There's an FSM engine at /app/fsm/fsm_engine.py that loads a machine definition (TOML) and processes event sequences piped as JSON on stdin.

Run it like: `python3 /app/fsm/fsm_engine.py --machine /app/fsm/machines/vending.toml < events.json`

It outputs a JSON array of transition records with fields: from_state, event, to_state, action, guard_result, timestamp. Context for guard evaluation comes from environment variables prefixed FSM_CTX_ (e.g., FSM_CTX_has_stock=true).

Machine definitions live in /app/fsm/machines/*.toml and test scenarios in /app/fsm/scenarios/*.json. Take a look at those files for the exact schemas — machines define states, initial_state, terminal_states, and transitions (with optional guard conditions and priority). Scenarios specify events, context, and optionally expected_final_state and expected_trace.

Write /app/fsm_test_runner.py that automates batch testing of all machines against all applicable scenarios.

Start by discovering all .toml files in machines/ and .json files in scenarios/. Scenarios that have a "machine" field target that specific machine only; ones without it should run against every machine.

For each (machine, scenario) pair, invoke the FSM engine via subprocess, passing scenario context as FSM_CTX_ environment variables. Set a 30-second timeout per run and handle engine crashes gracefully.

After each run, validate the transition log:
* Every transition must exist in the machine's transition table
* The first from_state must equal initial_state
* If expected_final_state is set, the last to_state must match
* If expected_trace is set, compare the actual trace (in "from->to" format) against it

Compute coverage per machine, aggregated across all its scenario runs — state coverage (visited / total), transition coverage (exercised / defined), event coverage (triggered / unique events in table), guard coverage (evaluated / unique guards).

Also do structural analysis per machine: detect dead states (no outgoing transitions), unreachable states (not reachable from initial_state via BFS on the transition graph), non-deterministic transitions (same from+event with same/no guard maps to multiple targets), and guard conflicts (same from+event with overlapping guards and no priority disambiguation).

Flag issues with these severity levels: critical for invalid_transition and deadlock (stuck in non-terminal state with pending events), warning for nondeterminism, guard_conflict, and unreachable_state, info for trace_mismatch and unexpected_final_state.

Generate three output files:

**/app/output/test_report.json** with 2-space indent, containing: machines list (name, counts, dead/unreachable states, nondeterministic_transitions), scenarios list (per-run results), coverage (by_machine), issues list (type/machine/scenario/severity/description), and summary (totals, averages).

**/app/output/coverage_matrix.csv** — one row per machine, columns: machine_name, states_total, states_visited, state_coverage, transitions_total, transitions_exercised, transition_coverage, events_total, events_triggered, event_coverage, guards_total, guards_evaluated, guard_coverage, dead_states, unreachable_states. Sorted alphabetically by machine_name. Float values formatted to 4 decimal places.

**/app/output/issue_log.csv** — columns: severity, type, machine, scenario, description. Sort by severity descending (critical first), then by type, machine, scenario.

Use exit code 0 on success, 1 if required directories are missing, 2 if no machines found. Stick to the standard library only.
