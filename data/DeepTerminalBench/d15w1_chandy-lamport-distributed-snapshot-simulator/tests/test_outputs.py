#!/usr/bin/env python3
"""
Test file for verifying the Chandy-Lamport distributed snapshot simulator.
Tests verify the program's output after solve.sh has been executed.
"""
import json
import os
import subprocess
from pathlib import Path


def test_program_compiles_and_runs():
    """Verify that snapshot_sim.go compiles and runs successfully."""
    result = subprocess.run(
        ["go", "run", "/app/snapshot_sim.go"],
        capture_output=True, text=True, timeout=60, cwd="/app"
    )
    assert result.returncode == 0, f"Program failed: {result.stderr}"


def test_snapshots_json_exists_and_valid():
    """Verify snapshots.json exists and is valid JSON."""
    path = Path("/app/output/snapshots.json")
    assert path.exists(), "snapshots.json not found"
    with open(path) as f:
        data = json.load(f)
    assert isinstance(data, list), "snapshots.json must be a JSON array"
    assert len(data) >= 2, "Should have at least 2 snapshots (snap1 and snap2)"


def test_final_states_json_exists_and_valid():
    """Verify final_states.json exists and is valid JSON."""
    path = Path("/app/output/final_states.json")
    assert path.exists(), "final_states.json not found"
    with open(path) as f:
        data = json.load(f)
    assert isinstance(data, dict), "final_states.json must be a JSON object"
    assert len(data) == 3, "Should have states for P1, P2, P3"


def test_event_log_json_exists_and_valid():
    """Verify event_log.json exists and is valid JSON."""
    path = Path("/app/output/event_log.json")
    assert path.exists(), "event_log.json not found"
    with open(path) as f:
        data = json.load(f)
    assert isinstance(data, list), "event_log.json must be a JSON array"
    assert len(data) > 0, "event_log should have entries"


def test_snapshots_have_required_fields():
    """Verify each snapshot has all required fields."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    required_fields = ["snapshot_id", "initiator", "process_states", "channel_states",
                       "is_complete", "is_consistent", "completion_event_seq", "global_virtual_time"]
    for snap in snapshots:
        for field in required_fields:
            assert field in snap, f"Snapshot {snap.get('snapshot_id', '?')} missing field: {field}"


def test_final_states_have_required_fields():
    """Verify final states have all required fields per process."""
    with open("/app/output/final_states.json") as f:
        states = json.load(f)
    required = ["balance", "lamport_clock", "total_sent", "total_received", "is_alive"]
    for pid, state in states.items():
        for field in required:
            assert field in state, f"Process {pid} missing field: {field}"


def test_event_log_entries_have_required_fields():
    """Verify event log entries have required fields."""
    with open("/app/output/event_log.json") as f:
        events = json.load(f)
    required = ["seq", "type", "process", "lamport_clock_after", "details"]
    for entry in events[:10]:  # Check first 10
        for field in required:
            assert field in entry, f"Event entry seq={entry.get('seq','?')} missing field: {field}"


def test_lamport_clocks_monotonic():
    """Verify Lamport clocks are monotonically increasing per process."""
    with open("/app/output/event_log.json") as f:
        events = json.load(f)
    per_process = {}
    for ev in events:
        proc = ev["process"]
        clock = ev["lamport_clock_after"]
        if proc in per_process:
            assert clock > per_process[proc], \
                f"Lamport clock not monotonic for {proc}: {per_process[proc]} -> {clock} at seq {ev['seq']}"
        per_process[proc] = clock


def test_lamport_clock_rules():
    """Verify Lamport clock update rules are correct."""
    with open("/app/output/event_log.json") as f:
        events = json.load(f)

    # Build a map of process -> sequence of (seq, clock) pairs
    per_process_clocks = {}
    for ev in events:
        proc = ev["process"]
        if proc not in per_process_clocks:
            per_process_clocks[proc] = []
        per_process_clocks[proc].append((ev["seq"], ev["lamport_clock_after"], ev["type"]))

    # For internal/send events: clock should increment by 1 from previous
    # For receive events: clock should be max(local, received) + 1
    # We can at least verify that clocks are positive and increasing
    for proc, entries in per_process_clocks.items():
        for i, (seq, clock, etype) in enumerate(entries):
            assert clock > 0, f"Clock must be positive for {proc} at seq {seq}"
            if i > 0:
                prev_clock = entries[i-1][1]
                if etype in ("internal", "send", "snapshot_init"):
                    assert clock == prev_clock + 1, \
                        f"For {etype} at {proc} seq {seq}: expected clock {prev_clock + 1}, got {clock}"


def test_balance_conservation():
    """Verify total balance is conserved (sum of all process balances + in-transit = initial total)."""
    with open("/app/topology.json") as f:
        topo = json.load(f)
    initial_total = sum(p["initial_balance"] for p in topo["processes"].values())

    with open("/app/output/final_states.json") as f:
        states = json.load(f)
    final_total = sum(s["balance"] for s in states.values())

    # All messages should be delivered by the end, so balances should sum to initial
    assert final_total == initial_total, \
        f"Balance not conserved: initial={initial_total}, final={final_total}"


def test_snap1_is_complete_and_consistent():
    """Verify snap1 (no crashes during capture) is complete and consistent."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap1 = None
    for s in snapshots:
        if s["snapshot_id"] == "snap1":
            snap1 = s
            break
    assert snap1 is not None, "snap1 not found"
    assert snap1["is_complete"] is True, "snap1 should be complete"
    assert snap1["is_consistent"] is True, "snap1 should be consistent (Chandy-Lamport guarantees this)"
    assert snap1["initiator"] == "P1", "snap1 initiator should be P1"


def test_snap1_process_states():
    """Verify snap1 captures correct process states."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap1 = next(s for s in snapshots if s["snapshot_id"] == "snap1")
    ps = snap1["process_states"]
    assert "P1" in ps, "P1 must be in snap1 process_states"
    assert "P2" in ps, "P2 must be in snap1 process_states"
    assert "P3" in ps, "P3 must be in snap1 process_states"

    # P1 records state at seq 5 (after sending m1 at seq 2 and internal at seq 1)
    # P1 balance: 100 - 10 = 90 (sent m1 with amount 10)
    assert ps["P1"]["balance"] == 90, f"P1 snap1 balance should be 90, got {ps['P1']['balance']}"


def test_snap1_channel_states():
    """Verify snap1 channel states capture in-transit messages correctly."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap1 = next(s for s in snapshots if s["snapshot_id"] == "snap1")
    cs = snap1["channel_states"]
    assert isinstance(cs, dict), "channel_states must be a dict"
    # There should be channel state entries for all channels


def test_snap1_global_virtual_time():
    """Verify snap1 global virtual time is computed correctly."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap1 = next(s for s in snapshots if s["snapshot_id"] == "snap1")
    assert snap1["global_virtual_time"] > 0, "global_virtual_time must be positive for complete snapshot"
    # It should be the minimum lamport clock across process states
    min_clock = min(ps["lamport_clock"] for ps in snap1["process_states"].values())
    assert snap1["global_virtual_time"] == min_clock, \
        f"global_virtual_time should be {min_clock}, got {snap1['global_virtual_time']}"


def test_snap2_affected_by_crash():
    """Verify snap2 handles process crash correctly."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap2 = next(s for s in snapshots if s["snapshot_id"] == "snap2")
    # P3 crashes at seq 19 which is after snap2 starts at seq 16
    # P3 recovers at seq 24 and should then record state for snap2
    assert snap2["initiator"] == "P2", "snap2 initiator should be P2"
    # After recovery, P3 participates, so snap2 should eventually complete
    assert "P3" in snap2["process_states"], "P3 should participate in snap2 after recovery"


def test_process_fail_and_recovery():
    """Verify process P3 failure and recovery are reflected in final states."""
    with open("/app/output/final_states.json") as f:
        states = json.load(f)
    # P3 recovers by the end, so is_alive should be true
    assert states["P3"]["is_alive"] is True, "P3 should be alive after recovery"


def test_all_processes_final_states():
    """Verify all three processes have valid final states."""
    with open("/app/output/final_states.json") as f:
        states = json.load(f)
    for pid in ["P1", "P2", "P3"]:
        assert pid in states, f"{pid} missing from final_states"
        assert states[pid]["lamport_clock"] > 0, f"{pid} lamport_clock must be positive"
        assert states[pid]["total_sent"] >= 0, f"{pid} total_sent must be non-negative"
        assert states[pid]["total_received"] >= 0, f"{pid} total_received must be non-negative"


def test_concurrent_snapshots_independent():
    """Verify snap1 and snap2 are tracked independently."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap_ids = [s["snapshot_id"] for s in snapshots]
    assert "snap1" in snap_ids, "snap1 must exist"
    assert "snap2" in snap_ids, "snap2 must exist"
    snap1 = next(s for s in snapshots if s["snapshot_id"] == "snap1")
    snap2 = next(s for s in snapshots if s["snapshot_id"] == "snap2")
    # They should have different process states (different points in time)
    if snap1["is_complete"] and snap2["is_complete"]:
        # At least one process should have different clock values
        assert snap1["process_states"]["P1"]["lamport_clock"] != snap2["process_states"]["P1"]["lamport_clock"], \
            "Snapshots at different times should have different clock values for P1"


def test_fifo_channel_ordering():
    """Verify that channel messages maintain FIFO ordering in channel states."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    for snap in snapshots:
        if not snap["is_complete"]:
            continue
        for channel, messages in snap["channel_states"].items():
            if len(messages) > 1:
                for i in range(1, len(messages)):
                    assert messages[i]["sender_clock"] >= messages[i-1]["sender_clock"], \
                        f"FIFO violation in {channel}: clocks {messages[i-1]['sender_clock']} -> {messages[i]['sender_clock']}"


def test_snap1_completion_event_seq():
    """Verify snap1 has a valid completion_event_seq."""
    with open("/app/output/snapshots.json") as f:
        snapshots = json.load(f)
    snap1 = next(s for s in snapshots if s["snapshot_id"] == "snap1")
    if snap1["is_complete"]:
        assert snap1["completion_event_seq"] > 0, "completion_event_seq must be positive for complete snapshot"
        assert snap1["completion_event_seq"] <= 33, "completion_event_seq must be within event range"
