#!/usr/bin/env python3
"""
Test file for verifying build dependency forensics task completion.
"""
import os
import json
import subprocess
from pathlib import Path


def test_dependency_graph_exists():
    """dependency_graph.json must exist and be valid JSON."""
    path = Path("/app/output/dependency_graph.json")
    assert path.exists(), "dependency_graph.json not found"
    data = json.loads(path.read_text())
    assert isinstance(data, dict), "dependency_graph.json must be a JSON object"


def test_dependency_graph_has_12_modules():
    """dependency_graph.json must contain exactly 12 module keys."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    assert len(data) == 12, f"Expected 12 modules, got {len(data)}: {sorted(data.keys())}"


def test_dependency_graph_module_names():
    """All 12 expected modules must be present as keys."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    expected = {"core", "network", "utils", "auth", "crypto", "storage",
                "api", "logging_mod", "config", "scheduler", "legacy_compat", "plugins"}
    actual = set(data.keys())
    missing = expected - actual
    extra = actual - expected
    assert not missing, f"Missing modules: {missing}"
    assert not extra, f"Unexpected modules: {extra}"


def test_dependency_graph_no_net_utils():
    """dependency_graph.json must NOT reference 'net_utils' (renamed to 'network')."""
    content = Path("/app/output/dependency_graph.json").read_text()
    assert "net_utils" not in content, "Found 'net_utils' reference - should be 'network'"


def test_dependency_graph_includes_legacy_compat():
    """legacy_compat must be present in the dependency graph."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    assert "legacy_compat" in data, "legacy_compat missing from dependency graph"


def test_dependency_graph_values_are_string_arrays():
    """All dependency values must be arrays of strings."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    for mod, deps in data.items():
        assert isinstance(deps, list), f"{mod}: dependencies must be a list, got {type(deps)}"
        for dep in deps:
            assert isinstance(dep, str), f"{mod}: dependency must be string, got {type(dep)}: {dep}"


def test_dependency_graph_no_self_loops():
    """No module should depend on itself."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    for mod, deps in data.items():
        assert mod not in deps, f"Self-loop detected: {mod} depends on itself"


def test_dependency_graph_no_invalid_refs():
    """All dependency references must point to existing modules."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    all_modules = set(data.keys())
    for mod, deps in data.items():
        for dep in deps:
            assert dep in all_modules, f"{mod} depends on '{dep}' which is not a known module"


def test_dependency_graph_core_has_no_deps():
    """Core module should have no dependencies (it's the base)."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    assert data.get("core") == [] or data.get("core") is not None, "core must exist"
    if "core" in data:
        assert len(data["core"]) == 0, f"core should have no dependencies, got {data['core']}"


def test_dependency_graph_network_depends_on_core():
    """Network module should depend on core (visible in all build logs)."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    assert "core" in data.get("network", []), "network should depend on core"


def test_dependency_graph_crypto_auth_mutual():
    """crypto and auth should show mutual dependency (crypto->auth or auth->crypto)."""
    data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    crypto_deps = data.get("crypto", [])
    auth_deps = data.get("auth", [])
    has_crypto_to_auth = "auth" in crypto_deps
    has_auth_to_crypto = "crypto" in auth_deps
    assert has_crypto_to_auth or has_auth_to_crypto, \
        "Expected mutual dependency between crypto and auth"


def test_build_order_exists():
    """build_order.txt must exist with 12 lines."""
    path = Path("/app/output/build_order.txt")
    assert path.exists(), "build_order.txt not found"
    lines = [l.strip() for l in path.read_text().strip().split('\n') if l.strip()]
    assert len(lines) == 12, f"Expected 12 lines, got {len(lines)}"


def test_build_order_valid_modules():
    """build_order.txt must contain exactly the 12 expected modules."""
    lines = [l.strip() for l in Path("/app/output/build_order.txt").read_text().strip().split('\n') if l.strip()]
    expected = {"core", "network", "utils", "auth", "crypto", "storage",
                "api", "logging_mod", "config", "scheduler", "legacy_compat", "plugins"}
    actual = set(lines)
    assert actual == expected, f"Module mismatch. Missing: {expected - actual}, Extra: {actual - expected}"


def test_build_order_topological():
    """build_order.txt must be a valid topological sort w.r.t. dependency_graph.json (allowing cycle breaking)."""
    dep_data = json.loads(Path("/app/output/dependency_graph.json").read_text())
    lines = [l.strip() for l in Path("/app/output/build_order.txt").read_text().strip().split('\n') if l.strip()]

    # Load cycles report to know which edges were broken
    cycles_path = Path("/app/output/cycles_report.json")
    broken_edges = set()
    if cycles_path.exists():
        cycles = json.loads(cycles_path.read_text())
        for c in cycles:
            if "broken_edge" in c and isinstance(c["broken_edge"], list) and len(c["broken_edge"]) == 2:
                broken_edges.add(tuple(c["broken_edge"]))

    position = {mod: idx for idx, mod in enumerate(lines)}
    for mod, deps in dep_data.items():
        for dep in deps:
            if (dep, mod) in broken_edges or (mod, dep) in broken_edges:
                continue  # skip broken cycle edges
            if dep in position and mod in position:
                assert position[dep] < position[mod], \
                    f"Topological violation: {dep} (pos {position[dep]}) should come before {mod} (pos {position[mod]})"


def test_cycles_report_exists():
    """cycles_report.json must exist and be valid JSON array."""
    path = Path("/app/output/cycles_report.json")
    assert path.exists(), "cycles_report.json not found"
    data = json.loads(path.read_text())
    assert isinstance(data, list), "cycles_report.json must be a JSON array"


def test_cycles_report_detects_crypto_auth():
    """cycles_report.json must detect the crypto-auth cycle."""
    data = json.loads(Path("/app/output/cycles_report.json").read_text())
    found_cycle = False
    for entry in data:
        cycle = entry.get("cycle", [])
        cycle_lower = [c.lower() for c in cycle]
        if "crypto" in cycle_lower and "auth" in cycle_lower:
            found_cycle = True
            break
    assert found_cycle, "crypto-auth cycle not detected in cycles_report.json"


def test_cycles_report_has_required_fields():
    """Each cycle entry must have cycle, broken_edge, and evidence fields."""
    data = json.loads(Path("/app/output/cycles_report.json").read_text())
    for i, entry in enumerate(data):
        assert "cycle" in entry, f"Cycle entry {i} missing 'cycle' field"
        assert "broken_edge" in entry, f"Cycle entry {i} missing 'broken_edge' field"
        assert "evidence" in entry, f"Cycle entry {i} missing 'evidence' field"


def test_symlink_repair_exists():
    """symlink_repair.sh must exist and be valid bash."""
    path = Path("/app/output/symlink_repair.sh")
    assert path.exists(), "symlink_repair.sh not found"
    result = subprocess.run(
        ["bash", "-n", str(path)],
        capture_output=True, text=True
    )
    assert result.returncode == 0, f"symlink_repair.sh syntax error: {result.stderr}"


def test_symlink_repair_has_ln_commands():
    """symlink_repair.sh must contain ln -sf commands."""
    content = Path("/app/output/symlink_repair.sh").read_text()
    assert "ln -sf" in content or "ln -s -f" in content, \
        "symlink_repair.sh must contain ln -sf commands"


def test_symlink_repair_targets_shared():
    """symlink_repair.sh should reference the shared library location."""
    content = Path("/app/output/symlink_repair.sh").read_text()
    assert "lib/shared/" in content or "shared/" in content, \
        "symlink_repair.sh should point to the shared/ directory where libraries were moved"


def test_symlink_repair_execution():
    """Running symlink_repair.sh should succeed."""
    path = Path("/app/output/symlink_repair.sh")
    result = subprocess.run(
        ["bash", str(path)],
        capture_output=True, text=True, timeout=30
    )
    assert result.returncode == 0, f"symlink_repair.sh failed: {result.stderr}"


def test_forensics_summary_exists():
    """forensics_summary.md must exist and be non-empty."""
    path = Path("/app/output/forensics_summary.md")
    assert path.exists(), "forensics_summary.md not found"
    content = path.read_text()
    assert len(content) > 100, "forensics_summary.md is too short"


def test_forensics_summary_has_sections():
    """forensics_summary.md must have required sections."""
    content = Path("/app/output/forensics_summary.md").read_text().lower()
    assert "corrupted entries" in content or "corrupted" in content, \
        "forensics_summary.md missing 'Corrupted Entries Found' section"
    assert "evidence" in content and ("cross-reference" in content or "cross reference" in content or "evidence" in content), \
        "forensics_summary.md missing 'Evidence Cross-Reference' section"
    assert "confidence" in content, \
        "forensics_summary.md missing 'Confidence Assessment' section"


def test_forensics_summary_confidence_levels():
    """forensics_summary.md must use the three confidence levels."""
    content = Path("/app/output/forensics_summary.md").read_text().lower()
    assert "confirmed" in content, "Missing 'confirmed' confidence level"
    assert "probable" in content, "Missing 'probable' confidence level"
    assert "inferred" in content, "Missing 'inferred' confidence level"


def test_all_output_files_exist():
    """All 5 required output files must exist."""
    required = [
        "/app/output/dependency_graph.json",
        "/app/output/build_order.txt",
        "/app/output/cycles_report.json",
        "/app/output/symlink_repair.sh",
        "/app/output/forensics_summary.md"
    ]
    for f in required:
        assert Path(f).exists(), f"Required output file missing: {f}"
