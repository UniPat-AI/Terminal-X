#!/usr/bin/env python3
"""
Finite State Machine Engine.

Usage: python3 fsm_engine.py --machine <machine.toml> < events.json
Output: JSON array of transition records to stdout.

Each record: {from_state, event, to_state, action, guard_result, timestamp}

Context variables are read from environment variables prefixed with FSM_CTX_.
"""

import json
import os
import sys
import time

try:
    import tomllib
except ImportError:
    try:
        import tomli as tomllib
    except ImportError:
        print("Error: tomllib not available", file=sys.stderr)
        sys.exit(1)


def load_machine(path):
    """Load FSM definition from TOML file."""
    with open(path, "rb") as f:
        machine = tomllib.load(f)
    return machine


def get_context():
    """Read context from FSM_CTX_ environment variables."""
    ctx = {}
    for key, value in os.environ.items():
        if key.startswith("FSM_CTX_"):
            name = key[8:]  # strip prefix
            # Parse value types
            if value.lower() == "true":
                ctx[name] = True
            elif value.lower() == "false":
                ctx[name] = False
            else:
                try:
                    ctx[name] = int(value)
                except ValueError:
                    try:
                        ctx[name] = float(value)
                    except ValueError:
                        ctx[name] = value
    return ctx


def evaluate_guard(guard, context):
    """Evaluate a guard condition against the context."""
    if not guard:
        return True

    # Handle negation
    if guard.startswith("!"):
        inner = guard[1:]
        return not evaluate_guard(inner, context)

    # Handle comparison operators
    for op in [">=", "<=", "!=", "==", ">", "<"]:
        if op in guard:
            parts = guard.split(op, 1)
            left = parts[0].strip()
            right = parts[1].strip()
            left_val = context.get(left, left)
            try:
                right_val = int(right)
            except ValueError:
                try:
                    right_val = float(right)
                except ValueError:
                    right_val = context.get(right, right)

            if op == ">=":
                return left_val >= right_val
            elif op == "<=":
                return left_val <= right_val
            elif op == "!=":
                return left_val != right_val
            elif op == "==":
                return left_val == right_val
            elif op == ">":
                return left_val > right_val
            elif op == "<":
                return left_val < right_val

    # Simple boolean lookup
    return bool(context.get(guard, False))


def run_fsm(machine, events, context):
    """Run the FSM with given events and context."""
    states = machine.get("states", [])
    initial = machine.get("initial_state", states[0] if states else "")
    terminal = set(machine.get("terminal_states", []))
    transitions = machine.get("transitions", [])

    current_state = initial
    log = []
    t = 0.0

    for event in events:
        if current_state in terminal:
            break

        # Find matching transitions
        candidates = []
        for trans in transitions:
            if trans["from"] == current_state and trans["event"] == event:
                guard = trans.get("guard", "")
                guard_result = evaluate_guard(guard, context)
                if guard_result:
                    candidates.append((trans, guard_result))

        if not candidates:
            # No valid transition - stuck
            log.append({
                "from_state": current_state,
                "event": event,
                "to_state": current_state,
                "action": "NO_TRANSITION",
                "guard_result": False,
                "timestamp": round(t, 4)
            })
            break

        # Sort by priority (highest first)
        candidates.sort(key=lambda x: x[0].get("priority", 0), reverse=True)
        chosen, guard_result = candidates[0]

        record = {
            "from_state": current_state,
            "event": event,
            "to_state": chosen["to"],
            "action": chosen.get("action", ""),
            "guard_result": guard_result,
            "timestamp": round(t, 4)
        }
        log.append(record)
        current_state = chosen["to"]
        t += 0.1

    return log


def main():
    import argparse
    parser = argparse.ArgumentParser(description="FSM Engine")
    parser.add_argument("--machine", required=True, help="Path to machine TOML")
    args = parser.parse_args()

    machine = load_machine(args.machine)
    context = get_context()

    input_data = json.loads(sys.stdin.read())
    events = input_data.get("events", [])

    log = run_fsm(machine, events, context)
    print(json.dumps(log, indent=2))


if __name__ == "__main__":
    main()
