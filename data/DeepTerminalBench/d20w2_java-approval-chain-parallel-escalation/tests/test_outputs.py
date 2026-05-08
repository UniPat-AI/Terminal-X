"""Tests for the Java approval chain engine with parallel branches, escalation, and audit trail."""

import json
import os
import subprocess
import pytest


EXPENSE_RESULT = "/app/output/expense_result.json"
ACCESS_RESULT = "/app/output/access_result.json"
JAVA_CP = "../classes:lib/*"


def load_json(path):
    with open(path, "r") as f:
        return json.load(f)


def find_result(data, request_id):
    """Find a result by request_id in the results array."""
    for r in data:
        if r["request_id"] == request_id:
            return r
    return None


def ensure_outputs():
    """Re-run engine if outputs are missing."""
    if not os.path.exists(EXPENSE_RESULT):
        subprocess.run(
            ["java", "-cp", JAVA_CP, "approval.Main",
             "/app/config/expense_chain.json", "/app/testdata/expense_requests.json", EXPENSE_RESULT],
            capture_output=True, cwd="/app/src",
        )
    if not os.path.exists(ACCESS_RESULT):
        subprocess.run(
            ["java", "-cp", JAVA_CP, "approval.Main",
             "/app/config/access_chain.json", "/app/testdata/access_requests.json", ACCESS_RESULT],
            capture_output=True, cwd="/app/src",
        )


@pytest.fixture(autouse=True)
def setup():
    os.makedirs("/app/output", exist_ok=True)
    ensure_outputs()


# ─── Engine basics ──────────────────────────────────────────────────

class TestEngineBasics:
    def test_expense_output_exists(self):
        assert os.path.exists(EXPENSE_RESULT), "expense_result.json missing"

    def test_access_output_exists(self):
        assert os.path.exists(ACCESS_RESULT), "access_result.json missing"

    def test_expense_is_array(self):
        data = load_json(EXPENSE_RESULT)
        assert isinstance(data, list)

    def test_expense_has_all_requests(self):
        data = load_json(EXPENSE_RESULT)
        ids = [r["request_id"] for r in data]
        assert "exp_001" in ids
        assert "exp_002" in ids
        assert "exp_003" in ids
        assert "exp_004" in ids


# ─── Output structure ───────────────────────────────────────────────

class TestOutputStructure:
    def test_result_has_required_keys(self):
        data = load_json(EXPENSE_RESULT)
        for r in data:
            assert "request_id" in r, "Missing request_id"
            assert "final_decision" in r, "Missing final_decision"
            assert "audit_trail" in r, "Missing audit_trail"

    def test_audit_trail_entries_have_fields(self):
        data = load_json(EXPENSE_RESULT)
        for r in data:
            for entry in r["audit_trail"]:
                assert "step" in entry, "Audit entry missing step"
                assert "approver_id" in entry, "Audit entry missing approver_id"
                assert "decision" in entry, "Audit entry missing decision"

    def test_audit_trail_steps_sequential(self):
        """Audit trail step numbers should be sequential starting from 1."""
        data = load_json(EXPENSE_RESULT)
        for r in data:
            steps = [e["step"] for e in r["audit_trail"]]
            expected = list(range(1, len(steps) + 1))
            assert steps == expected, f"Steps not sequential for {r['request_id']}: {steps}"

    def test_parallel_details_present(self):
        """Results that went through parallel nodes should have parallel_details."""
        data = load_json(EXPENSE_RESULT)
        exp_001 = find_result(data, "exp_001")
        assert "parallel_details" in exp_001, "exp_001 should have parallel_details"


# ─── Sequential chain (backward compat) ────────────────────────────

class TestSequentialChain:
    def test_exp_003_rejected_by_manager(self):
        """exp_003: manager rejects → chain stops immediately."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_003")
        assert r["final_decision"] == "rejected"

    def test_exp_003_only_one_audit_step(self):
        """exp_003: only manager step in audit trail (chain stopped)."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_003")
        # Manager is step 1, no further steps
        approvers = [e["approver_id"] for e in r["audit_trail"]]
        assert "manager" in approvers
        assert "cfo" not in approvers


# ─── Parallel approval branches ─────────────────────────────────────

class TestParallelBranches:
    def test_exp_001_approved_full_quorum(self):
        """exp_001: all 3 branches approve, quorum=2 met → approved, then cfo approves."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        assert r["final_decision"] == "approved"

    def test_exp_002_approved_partial_quorum(self):
        """exp_002: 2 of 3 branches approve (compliance rejects), quorum=2 met → approved."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_002")
        assert r["final_decision"] == "approved"

    def test_exp_004_rejected_quorum_not_met(self):
        """exp_004: only 1 of 3 branches approve, quorum=2 not met → rejected."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_004")
        assert r["final_decision"] == "rejected"

    def test_parallel_details_has_branches(self):
        """parallel_details should list branch outcomes."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        pd = r.get("parallel_details", [])
        # Should have at least one parallel node detail
        assert len(pd) > 0, "parallel_details should not be empty for exp_001"

    def test_parallel_details_branch_outcomes(self):
        """Each branch should have an id and outcome."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        pd = r.get("parallel_details", [])
        for detail in pd:
            if "branches" in detail:
                for branch in detail["branches"]:
                    assert "id" in branch, "Branch missing id"
                    assert "outcome" in branch, "Branch missing outcome"


# ─── Escalation rules ──────────────────────────────────────────────

class TestEscalation:
    def test_exp_001_delegate_escalation(self):
        """exp_001: legal_reviewer is pending → delegates to legal_backup who approves."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        approvers = [e["approver_id"] for e in r["audit_trail"]]
        assert "legal_backup" in approvers, (
            f"legal_backup should appear in audit trail after delegation, got {approvers}"
        )

    def test_exp_002_auto_approve_escalation(self):
        """exp_002: finance_director is pending → auto-approved by escalation."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_002")
        # Find the finance_director entry
        fd_entry = None
        for e in r["audit_trail"]:
            if e["approver_id"] == "finance_director":
                fd_entry = e
                break
        assert fd_entry is not None, "finance_director should be in audit trail"
        assert fd_entry["decision"] == "approved", (
            f"finance_director should be auto-approved, got {fd_entry['decision']}"
        )
        assert fd_entry.get("reason") is not None, "Auto-approve should have a reason"

    def test_acc_002_reject_escalation(self):
        """acc_002: security_analyst is pending → auto-rejected by escalation."""
        data = load_json(ACCESS_RESULT)
        r = find_result(data, "acc_002")
        sa_entry = None
        for e in r["audit_trail"]:
            if e["approver_id"] == "security_analyst":
                sa_entry = e
                break
        assert sa_entry is not None, "security_analyst should be in audit trail"
        assert sa_entry["decision"] == "rejected", (
            f"security_analyst should be auto-rejected, got {sa_entry['decision']}"
        )

    def test_acc_002_ciso_delegates(self):
        """acc_002: ciso is pending → delegates to deputy_ciso. But parallel fails first."""
        data = load_json(ACCESS_RESULT)
        r = find_result(data, "acc_002")
        # security_review parallel fails (quorum not met), so ciso should NOT be reached
        assert r["final_decision"] == "rejected"


# ─── Access chain tests ────────────────────────────────────────────

class TestAccessChain:
    def test_acc_001_all_approved(self):
        """acc_001: all approve → final approved."""
        data = load_json(ACCESS_RESULT)
        r = find_result(data, "acc_001")
        assert r["final_decision"] == "approved"

    def test_acc_002_rejected_parallel_quorum(self):
        """acc_002: security auto-rejected, IT approved → quorum 2 not met → rejected."""
        data = load_json(ACCESS_RESULT)
        r = find_result(data, "acc_002")
        assert r["final_decision"] == "rejected"

    def test_acc_003_rejected_it_rejects(self):
        """acc_003: security approved, IT rejected → quorum 2 not met → rejected."""
        data = load_json(ACCESS_RESULT)
        r = find_result(data, "acc_003")
        assert r["final_decision"] == "rejected"


# ─── Audit trail completeness ──────────────────────────────────────

class TestAuditTrail:
    def test_exp_001_audit_has_all_approvers(self):
        """exp_001 should have audit entries for manager, finance, compliance, legal, cfo."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        approvers = [e["approver_id"] for e in r["audit_trail"]]
        assert "manager" in approvers
        assert "finance_analyst" in approvers
        assert "cfo" in approvers

    def test_exp_001_audit_length(self):
        """exp_001 audit trail should have at least 6 entries (manager + 3 branches + escalation + cfo)."""
        data = load_json(EXPENSE_RESULT)
        r = find_result(data, "exp_001")
        assert len(r["audit_trail"]) >= 6, (
            f"Expected at least 6 audit entries, got {len(r['audit_trail'])}"
        )
