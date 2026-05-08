"""Tests for 2D Particle Collision Simulator."""
import json
import math
import os
import subprocess
import pytest


def setup_module(module):
    """Build and run the simulator once before all tests."""
    result = subprocess.run(
        ["cargo", "build", "--release"],
        capture_output=True, text=True, timeout=300, cwd="/app"
    )
    assert result.returncode == 0, f"Build failed: {result.stderr}"

    result = subprocess.run(
        ["/app/target/release/particle_sim"],
        capture_output=True, text=True, timeout=120, cwd="/app"
    )
    assert result.returncode == 0, f"Simulation failed: {result.stderr}"

    with open("/app/output/stats.json") as f:
        module.stats = json.load(f)
    with open("/app/output/trajectories.json") as f:
        module.trajectories = json.load(f)
    with open("/app/particles.json") as f:
        module.config = json.load(f)


# ============ Build and Output Tests ============

def test_build():
    result = subprocess.run(
        ["cargo", "build", "--release"],
        capture_output=True, text=True, timeout=300, cwd="/app"
    )
    assert result.returncode == 0


def test_trajectories_exist():
    assert os.path.exists("/app/output/trajectories.json")
    with open("/app/output/trajectories.json") as f:
        data = json.load(f)
    assert isinstance(data, list)
    assert len(data) > 0


def test_stats_exist():
    assert os.path.exists("/app/output/stats.json")
    with open("/app/output/stats.json") as f:
        data = json.load(f)
    assert isinstance(data, dict)


def test_stats_fields():
    import test_outputs
    stats = test_outputs.stats
    for field in ["initial_energy", "final_energy", "energy_drift_pct",
                   "total_momentum_x", "total_momentum_y",
                   "collision_count", "particles_in_bounds", "total_particles"]:
        assert field in stats, f"Missing field: {field}"


# ============ Physics Tests ============

def test_energy_conservation():
    """Bug 5 (KE formula) + Bug 3 (integration order) + Bug 2 (collision):
    Total kinetic energy should be conserved within 1%."""
    import test_outputs
    stats = test_outputs.stats
    assert stats["energy_drift_pct"] < 1.0, \
        f"Energy drift {stats['energy_drift_pct']:.2f}% exceeds 1% threshold"


def test_initial_energy_reasonable():
    """Bug 5: Verify KE uses v^2, not v.

    Manual calculation: sum of 0.5 * m * (vx^2 + vy^2) for all particles.
    """
    import test_outputs
    config = test_outputs.config
    expected_ke = 0.0
    for p in config["particles"]:
        expected_ke += 0.5 * p["mass"] * (p["vx"]**2 + p["vy"]**2)

    stats = test_outputs.stats
    rel_error = abs(stats["initial_energy"] - expected_ke) / expected_ke
    assert rel_error < 0.001, \
        f"Initial energy {stats['initial_energy']:.4f} != expected {expected_ke:.4f} (KE formula bug?)"


def test_all_particles_in_bounds():
    """Bug 6 (boundary) + Bug 1 (grid): No particles should escape the domain."""
    import test_outputs
    stats = test_outputs.stats
    assert stats["particles_in_bounds"] == stats["total_particles"], \
        f"Only {stats['particles_in_bounds']}/{stats['total_particles']} particles in bounds"


def test_trajectory_particles_in_bounds():
    """Check that particles stay in bounds throughout the simulation."""
    import test_outputs
    config = test_outputs.config
    domain = config["domain"]

    for entry in test_outputs.trajectories:
        for p in entry["particles"]:
            assert domain["x_min"] - 2.0 <= p["x"] <= domain["x_max"] + 2.0, \
                f"Particle {p['id']} at step {entry['step']} out of x bounds: {p['x']}"
            assert domain["y_min"] - 2.0 <= p["y"] <= domain["y_max"] + 2.0, \
                f"Particle {p['id']} at step {entry['step']} out of y bounds: {p['y']}"


def test_collision_count_positive():
    """With 10 particles in a bounded domain, there should be collisions."""
    import test_outputs
    assert test_outputs.stats["collision_count"] > 0, \
        "No collisions detected (grid indexing bug?)"


def test_collision_count_deterministic():
    """Running the simulation again should produce the same collision count."""
    result = subprocess.run(
        ["/app/target/release/particle_sim"],
        capture_output=True, text=True, timeout=120, cwd="/app"
    )
    assert result.returncode == 0

    with open("/app/output/stats.json") as f:
        stats2 = json.load(f)

    import test_outputs
    assert stats2["collision_count"] == test_outputs.stats["collision_count"], \
        f"Non-deterministic: {stats2['collision_count']} vs {test_outputs.stats['collision_count']}"


def test_energy_positive():
    """Both initial and final energy should be positive."""
    import test_outputs
    assert test_outputs.stats["initial_energy"] > 0
    assert test_outputs.stats["final_energy"] > 0


def test_trajectory_has_multiple_snapshots():
    """Trajectory should have recordings at regular intervals."""
    import test_outputs
    assert len(test_outputs.trajectories) >= 10, \
        f"Expected >= 10 trajectory snapshots, got {len(test_outputs.trajectories)}"


def test_final_energy_close_to_initial():
    """Energy conservation check using absolute values."""
    import test_outputs
    stats = test_outputs.stats
    initial = stats["initial_energy"]
    final = stats["final_energy"]
    assert abs(final - initial) / initial < 0.01, \
        f"Energy not conserved: initial={initial:.4f}, final={final:.4f}"
