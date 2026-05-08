#!/usr/bin/env python3
"""
Comprehensive test suite for K8s Cluster Incident Forensics task.
Tests validate output state after solve.sh has run.
Covers all 22 rubrics from task_3.json.
"""

import json
import os
import subprocess
import sys
import re

import pytest

OUTPUT_DIR = "/app/output"
APP_DIR = "/app"
SCRIPT = os.path.join(APP_DIR, "k8s_forensics.py")


# ============================================================
# Helper functions
# ============================================================

def load_json(filename):
    """Load a JSON file from the output directory."""
    path = os.path.join(OUTPUT_DIR, filename)
    assert os.path.exists(path), f"Output file {filename} does not exist at {path}"
    with open(path, "r") as f:
        return json.load(f)


def read_file(filepath):
    """Read a file and return its contents."""
    assert os.path.exists(filepath), f"File does not exist: {filepath}"
    with open(filepath, "r") as f:
        return f.read()


def file_exists(path):
    return os.path.isfile(path)


def read_script_source():
    """Read the k8s_forensics.py source code."""
    path = os.path.join(APP_DIR, "k8s_forensics.py")
    if not os.path.exists(path):
        return ""
    with open(path, "r") as f:
        return f.read()


# ============================================================
# R01: k8s_forensics.py exists and --help works
# ============================================================

class TestR01MainEntrypoint:
    def test_script_exists(self):
        """R01: /app/k8s_forensics.py must exist."""
        assert file_exists(SCRIPT), "k8s_forensics.py does not exist in /app/"

    def test_script_help(self):
        """R01: python3 /app/k8s_forensics.py --help should exit 0 and print usage."""
        result = subprocess.run(
            ["python3", SCRIPT, "--help"],
            capture_output=True, text=True, timeout=30
        )
        assert result.returncode == 0, f"--help exited with code {result.returncode}: {result.stderr}"
        output = result.stdout.lower()
        assert "data-dir" in output or "data_dir" in output, "--help output should mention --data-dir"
        assert "output-dir" in output or "output_dir" in output, "--help output should mention --output-dir"
        assert "namespace" in output, "--help output should mention --namespace"
        assert "cluster" in output, "--help output should mention --cluster"
        assert "time-range" in output or "time_range" in output, "--help output should mention --time-range"
        assert "severity" in output, "--help output should mention --severity"
        assert "mode" in output, "--help output should mention --mode"
        assert "correlation-window" in output or "correlation_window" in output, \
            "--help output should mention --correlation-window"
        assert "verbose" in output, "--help output should mention --verbose"


# ============================================================
# R02: Audit log parsing
# ============================================================

class TestR02AuditLogParsing:
    def test_timeline_has_audit_log_events(self):
        """R02: Timeline must include events sourced from audit_log."""
        timeline = load_json("incident_timeline.json")
        audit_events = [e for e in timeline if "audit_log" in e.get("data_sources", [])]
        assert len(audit_events) >= 5, \
            f"Expected >= 5 events from audit_log, got {len(audit_events)}"

    def test_audit_verbs_represented(self):
        """R02: Timeline should include events representing different audit verbs (delete, update, create)."""
        timeline = load_json("incident_timeline.json")
        audit_events = [e for e in timeline if "audit_log" in e.get("data_sources", [])]
        descriptions = " ".join(e.get("description", "").lower() for e in audit_events)
        event_types = set(e.get("event_type", "").lower() for e in audit_events)
        has_delete = "delete" in descriptions or "delet" in descriptions or "delete" in event_types
        has_create_or_update = ("creat" in descriptions or "updat" in descriptions
                                or "create" in event_types or "update" in event_types)
        assert has_delete, "Timeline should include delete operations from audit log"
        assert has_create_or_update, "Timeline should include create/update operations from audit log"


# ============================================================
# R03: YAML parsing without PyYAML
# ============================================================

class TestR03YAMLParsing:
    def test_no_pyyaml_import(self):
        """R03: Script must not import PyYAML."""
        source = read_script_source()
        assert source, "k8s_forensics.py not found or empty"
        # Check for PyYAML imports
        lines = source.split("\n")
        for line in lines:
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            assert not re.match(r'^\s*import\s+yaml\b', stripped), \
                f"Found 'import yaml' in source: {stripped}"
            assert not re.match(r'^\s*from\s+yaml\s+import', stripped), \
                f"Found 'from yaml import' in source: {stripped}"

    def test_timeline_has_events_yaml_source(self):
        """R03: Timeline must include events sourced from events YAML."""
        timeline = load_json("incident_timeline.json")
        yaml_events = [e for e in timeline if "events" in e.get("data_sources", [])
                        or "events_yaml" in e.get("data_sources", [])]
        assert len(yaml_events) >= 3, \
            f"Expected >= 3 events from events YAML, got {len(yaml_events)}"


# ============================================================
# R04: Pod phase transitions detected
# ============================================================

class TestR04PodPhaseTransitions:
    def test_pod_transitions_in_timeline(self):
        """R04: Timeline should contain pod phase transition events."""
        timeline = load_json("incident_timeline.json")
        pod_events = [e for e in timeline
                      if "pod" in e.get("resource_type", "").lower()
                      or "pod_snapshot" in e.get("data_sources", [])
                      or "pod_snapshots" in e.get("data_sources", [])
                      or "snapshots" in " ".join(e.get("data_sources", []))]
        # Some events should relate to CrashLoopBackOff, Failed, OOMKilled
        descriptions = " ".join(e.get("description", "").lower() for e in timeline)
        has_crash = "crashloopbackoff" in descriptions or "crash" in descriptions
        has_failed = "failed" in descriptions or "oomkill" in descriptions
        assert has_crash or has_failed, \
            "Timeline should contain CrashLoopBackOff or Failed/OOMKilled pod events"


# ============================================================
# R05: K8s quantity notation parsed
# ============================================================

class TestR05K8sQuantityNotation:
    def test_blast_radius_has_quota_data(self):
        """R05: blast_radius should include quota-related data from CSV with K8s quantities."""
        blast = load_json("blast_radius.json")
        # Check that the payment namespace is identified as affected
        by_cluster = blast.get("by_cluster", {})
        all_namespaces = []
        for cluster_data in by_cluster.values():
            all_namespaces.extend(cluster_data.get("namespaces", []))
        assert "payment" in all_namespaces, \
            "Payment namespace should be in blast radius (quota exhaustion detected)"


# ============================================================
# R06: incident_timeline.json format compliance
# ============================================================

class TestR06TimelineFormat:
    def test_timeline_exists(self):
        """R06: incident_timeline.json must exist."""
        assert file_exists(os.path.join(OUTPUT_DIR, "incident_timeline.json")), \
            "incident_timeline.json does not exist"

    def test_timeline_is_valid_json_array(self):
        """R06: incident_timeline.json must be a valid JSON array."""
        data = load_json("incident_timeline.json")
        assert isinstance(data, list), "incident_timeline.json must be a JSON array"

    def test_timeline_sorted_by_timestamp(self):
        """R06: Timeline events must be sorted by timestamp ascending."""
        data = load_json("incident_timeline.json")
        timestamps = [e.get("timestamp", "") for e in data]
        assert timestamps == sorted(timestamps), "Timeline events are not sorted by timestamp"

    def test_timeline_event_fields(self):
        """R06: Each timeline event must have all required fields."""
        data = load_json("incident_timeline.json")
        required_fields = ["event_id", "timestamp", "cluster", "namespace",
                           "resource_type", "resource_name", "event_type",
                           "description", "severity", "causal_parent",
                           "data_sources", "is_red_herring"]
        for event in data[:20]:
            for field in required_fields:
                assert field in event, f"Event missing field '{field}': {json.dumps(event)[:200]}"

    def test_timeline_has_sufficient_events(self):
        """R06: Timeline should have a reasonable number of events."""
        data = load_json("incident_timeline.json")
        assert len(data) >= 10, f"Expected >= 10 events in timeline, got {len(data)}"


# ============================================================
# R07: Root cause identifies RBAC change
# ============================================================

class TestR07RootCause:
    def test_root_cause_report_exists(self):
        """R07: root_cause_report.json must exist."""
        assert file_exists(os.path.join(OUTPUT_DIR, "root_cause_report.json")), \
            "root_cause_report.json does not exist"

    def test_root_cause_is_rbac(self):
        """R07: Root cause must identify an RBAC-related change (ClusterRoleBinding)."""
        data = load_json("root_cause_report.json")
        root_cause = data.get("root_cause", {})
        rc_text = json.dumps(root_cause).lower()
        has_rbac = ("rbac" in rc_text or "clusterrolebinding" in rc_text
                    or "role" in rc_text or "binding" in rc_text)
        assert has_rbac, \
            f"Root cause should identify RBAC/ClusterRoleBinding change. Got: {rc_text[:300]}"

    def test_root_cause_mentions_payment_service(self):
        """R07: Root cause should reference payment-service-binding."""
        data = load_json("root_cause_report.json")
        root_cause = data.get("root_cause", {})
        rc_text = json.dumps(root_cause).lower()
        assert "payment" in rc_text, \
            "Root cause should reference payment-service-binding"

    def test_root_cause_has_evidence(self):
        """R07: Root cause must have evidence array citing audit log."""
        data = load_json("root_cause_report.json")
        root_cause = data.get("root_cause", {})
        evidence = root_cause.get("evidence", [])
        assert len(evidence) >= 1, "Root cause must have at least 1 evidence entry"
        evidence_text = json.dumps(evidence).lower()
        assert "audit" in evidence_text, "Evidence should cite audit log"


# ============================================================
# R08: Causal chain has 6+ steps
# ============================================================

class TestR08CausalChain:
    def test_causal_chain_length(self):
        """R08: causal_chain must have at least 6 steps."""
        data = load_json("root_cause_report.json")
        chain = data.get("causal_chain", [])
        assert len(chain) >= 6, \
            f"Expected >= 6 causal chain steps, got {len(chain)}"

    def test_causal_chain_structure(self):
        """R08: Each causal chain step must have required fields."""
        data = load_json("root_cause_report.json")
        chain = data.get("causal_chain", [])
        for step in chain:
            assert "step" in step, f"Causal chain step missing 'step' field: {step}"
            assert "event_id" in step, f"Causal chain step missing 'event_id' field: {step}"
            assert "description" in step, f"Causal chain step missing 'description' field: {step}"

    def test_causal_chain_covers_cascade(self):
        """R08: Causal chain descriptions should cover key cascade stages."""
        data = load_json("root_cause_report.json")
        chain = data.get("causal_chain", [])
        chain_text = " ".join(s.get("description", "").lower() for s in chain)
        # Should mention RBAC/binding, permission/forbidden, crash/restart,
        # HPA/scale, quota, cross-cluster/timeout/order-service/frontend
        stages_found = 0
        if "rbac" in chain_text or "binding" in chain_text or "role" in chain_text:
            stages_found += 1
        if "permission" in chain_text or "forbidden" in chain_text or "403" in chain_text:
            stages_found += 1
        if "crash" in chain_text or "restart" in chain_text or "backoff" in chain_text:
            stages_found += 1
        if "hpa" in chain_text or "scale" in chain_text or "autoscal" in chain_text:
            stages_found += 1
        if "quota" in chain_text or "resource" in chain_text:
            stages_found += 1
        if ("cross" in chain_text or "timeout" in chain_text or "order" in chain_text
                or "frontend" in chain_text or "depend" in chain_text):
            stages_found += 1
        assert stages_found >= 4, \
            f"Causal chain should cover multiple cascade stages, found {stages_found}/6"


# ============================================================
# R09: blast_radius.json format and content
# ============================================================

class TestR09BlastRadius:
    def test_blast_radius_exists(self):
        """R09: blast_radius.json must exist."""
        assert file_exists(os.path.join(OUTPUT_DIR, "blast_radius.json")), \
            "blast_radius.json does not exist"

    def test_blast_radius_two_clusters(self):
        """R09: blast_radius must report 2 clusters affected."""
        data = load_json("blast_radius.json")
        total = data.get("total_clusters_affected", 0)
        assert total == 2, f"Expected 2 clusters affected, got {total}"

    def test_blast_radius_namespaces(self):
        """R09: blast_radius must list at least 4 affected namespaces."""
        data = load_json("blast_radius.json")
        total_ns = data.get("total_namespaces_affected", 0)
        assert total_ns >= 4, f"Expected >= 4 namespaces affected, got {total_ns}"

    def test_blast_radius_by_cluster(self):
        """R09: blast_radius.by_cluster should have entries for both clusters."""
        data = load_json("blast_radius.json")
        by_cluster = data.get("by_cluster", {})
        assert len(by_cluster) >= 2, \
            f"Expected by_cluster to have >= 2 entries, got {len(by_cluster)}"

    def test_blast_radius_has_network_policy_impacts(self):
        """R09: blast_radius must have network_policy_impacts array."""
        data = load_json("blast_radius.json")
        impacts = data.get("network_policy_impacts", [])
        assert isinstance(impacts, list), "network_policy_impacts must be a list"


# ============================================================
# R10: summary.md section headers
# ============================================================

class TestR10Summary:
    def test_summary_exists(self):
        """R10: summary.md must exist."""
        assert file_exists(os.path.join(OUTPUT_DIR, "summary.md")), \
            "summary.md does not exist"

    def test_summary_has_all_sections(self):
        """R10: summary.md must have all 8 required section headers."""
        content = read_file(os.path.join(OUTPUT_DIR, "summary.md"))
        required_sections = [
            "Executive Summary",
            "Incident Timeline",
            "Root Cause Analysis",
            "Blast Radius",
            "Network Policy Impact",
            "Resource Version Conflicts",
            "Compacted Resources",
            "Recommendations",
        ]
        for section in required_sections:
            pattern = r'#\s+' + re.escape(section)
            assert re.search(pattern, content, re.IGNORECASE), \
                f"summary.md missing section header: '# {section}'"


# ============================================================
# R11: Timestamp normalization (clock skew)
# ============================================================

class TestR11TimestampNormalization:
    def test_timestamps_sorted(self):
        """R11: All timestamps in timeline must be sorted correctly after normalization."""
        data = load_json("incident_timeline.json")
        timestamps = [e.get("timestamp", "") for e in data]
        assert timestamps == sorted(timestamps), \
            "Timeline timestamps not in sorted order (clock normalization may be wrong)"

    def test_cross_cluster_ordering(self):
        """R11: Events from different clusters should be interleaved correctly."""
        data = load_json("incident_timeline.json")
        clusters = set()
        for e in data:
            c = e.get("cluster", "")
            if c:
                clusters.add(c)
        if len(clusters) >= 2:
            # Verify that cluster_alpha and cluster_beta events are mixed
            cluster_sequence = [e.get("cluster", "") for e in data if e.get("cluster", "")]
            # After normalization, events should not be strictly grouped by cluster
            transitions = sum(1 for i in range(1, len(cluster_sequence))
                            if cluster_sequence[i] != cluster_sequence[i-1])
            assert transitions >= 1, \
                "Events from different clusters should be interleaved after timestamp normalization"


# ============================================================
# R12: Cross-cluster cascade detection
# ============================================================

class TestR12CrossClusterCascade:
    def test_cross_cluster_events_in_timeline(self):
        """R12: Timeline should include events from both clusters."""
        data = load_json("incident_timeline.json")
        clusters = set(e.get("cluster", "") for e in data)
        assert "cluster_alpha" in clusters, "Timeline should include cluster_alpha events"
        assert "cluster_beta" in clusters, "Timeline should include cluster_beta events"

    def test_causal_chain_spans_clusters(self):
        """R12: Causal chain or timeline should show cross-cluster dependency failures."""
        report = load_json("root_cause_report.json")
        chain = report.get("causal_chain", [])
        chain_text = " ".join(s.get("description", "").lower() for s in chain)
        has_cross_cluster = ("cross" in chain_text or "cluster_beta" in chain_text
                             or "order" in chain_text or "timeout" in chain_text
                             or "depend" in chain_text)
        assert has_cross_cluster, \
            "Causal chain should reference cross-cluster cascade (order-service depending on payment-service)"


# ============================================================
# R13: Etcd compacted resources identified
# ============================================================

class TestR13EtcdCompaction:
    def test_compacted_resources_in_timeline(self):
        """R13: Timeline or report should identify compacted resources."""
        timeline = load_json("incident_timeline.json")
        report = load_json("root_cause_report.json")

        # Check timeline for compacted annotation
        timeline_text = json.dumps(timeline).lower()
        report_text = json.dumps(report).lower()
        combined = timeline_text + " " + report_text

        has_compacted = ("compact" in combined
                         or "etcd" in combined
                         or "payment-service-binding" in combined)
        assert has_compacted, \
            "Timeline or report should reference etcd compacted resources (payment-service-binding)"


# ============================================================
# R14: Resource version conflicts detected
# ============================================================

class TestR14ResourceVersionConflicts:
    def test_version_conflicts_in_report(self):
        """R14: root_cause_report should include resource_version_conflicts."""
        data = load_json("root_cause_report.json")
        conflicts = data.get("resource_version_conflicts", [])
        assert isinstance(conflicts, list), "resource_version_conflicts must be a list"
        assert len(conflicts) >= 1, \
            f"Expected >= 1 resource version conflict, got {len(conflicts)}"

    def test_version_conflict_structure(self):
        """R14: Each conflict should have resource, versions, and actors."""
        data = load_json("root_cause_report.json")
        conflicts = data.get("resource_version_conflicts", [])
        if conflicts:
            conflict = conflicts[0]
            assert "resource" in conflict, "Conflict missing 'resource' field"
            assert "versions" in conflict, "Conflict missing 'versions' field"
            assert "actors" in conflict, "Conflict missing 'actors' field"


# ============================================================
# R15: Network policy impacts reported
# ============================================================

class TestR15NetworkPolicyImpacts:
    def test_network_policy_impacts_present(self):
        """R15: blast_radius should have network_policy_impacts with entries."""
        data = load_json("blast_radius.json")
        impacts = data.get("network_policy_impacts", [])
        assert len(impacts) >= 1, \
            f"Expected >= 1 network policy impact, got {len(impacts)}"

    def test_network_policy_impact_structure(self):
        """R15: Each impact should have policy_name, namespace, blocked_traffic."""
        data = load_json("blast_radius.json")
        impacts = data.get("network_policy_impacts", [])
        if impacts:
            impact = impacts[0]
            assert "policy_name" in impact, "Impact missing 'policy_name'"
            assert "namespace" in impact, "Impact missing 'namespace'"
            assert "blocked_traffic" in impact, "Impact missing 'blocked_traffic'"


# ============================================================
# R16: Red herrings flagged
# ============================================================

class TestR16RedHerrings:
    def test_red_herrings_flagged(self):
        """R16: At least 3 events should be flagged as red herrings."""
        data = load_json("incident_timeline.json")
        red_herrings = [e for e in data if e.get("is_red_herring") is True]
        assert len(red_herrings) >= 3, \
            f"Expected >= 3 red herring events, got {len(red_herrings)}"

    def test_red_herrings_not_in_causal_chain(self):
        """R16: Red herring events should not appear in the causal chain."""
        timeline = load_json("incident_timeline.json")
        report = load_json("root_cause_report.json")
        chain_event_ids = set(s.get("event_id", "") for s in report.get("causal_chain", []))
        red_herring_ids = set(e.get("event_id", "") for e in timeline
                              if e.get("is_red_herring") is True)
        overlap = chain_event_ids & red_herring_ids
        assert len(overlap) == 0, \
            f"Red herring events should not be in causal chain. Overlap: {overlap}"


# ============================================================
# R17: CLI filters work
# ============================================================

class TestR17CLIFilters:
    def test_help_mentions_filters(self):
        """R17: CLI --help should mention all filter options."""
        result = subprocess.run(
            ["python3", SCRIPT, "--help"],
            capture_output=True, text=True, timeout=30
        )
        output = result.stdout.lower()
        assert "namespace" in output, "--help should mention --namespace"
        assert "time-range" in output or "time_range" in output, "--help should mention --time-range"
        assert "severity" in output, "--help should mention --severity"


# ============================================================
# R18: Causal DAG is valid (no cycles)
# ============================================================

class TestR18CausalDAG:
    def test_no_cycles_in_causal_graph(self):
        """R18: causal_parent references must form a DAG (no cycles)."""
        data = load_json("incident_timeline.json")
        parent_map = {}
        for e in data:
            eid = e.get("event_id")
            parent = e.get("causal_parent")
            if eid:
                parent_map[eid] = parent

        # Check for cycles by following parent links
        for start_id in parent_map:
            visited = set()
            current = start_id
            while current and current in parent_map:
                if current in visited:
                    pytest.fail(f"Cycle detected in causal graph at {current}")
                visited.add(current)
                current = parent_map.get(current)

    def test_red_herrings_have_null_parent(self):
        """R18: Red herring events should have causal_parent: null."""
        data = load_json("incident_timeline.json")
        for e in data:
            if e.get("is_red_herring") is True:
                assert e.get("causal_parent") is None, \
                    f"Red herring {e.get('event_id')} should have causal_parent: null"

    def test_root_exists(self):
        """R18: There must be at least one event with causal_parent: null that is not a red herring."""
        data = load_json("incident_timeline.json")
        roots = [e for e in data
                 if e.get("causal_parent") is None and e.get("is_red_herring") is not True]
        assert len(roots) >= 1, "There must be at least one root event (causal_parent=null, not red herring)"


# ============================================================
# R19: Deleted resources in timeline
# ============================================================

class TestR19DeletedResources:
    def test_deleted_resources_present(self):
        """R19: Timeline should include events for resources that were deleted (visible only in audit log)."""
        data = load_json("incident_timeline.json")
        combined_text = json.dumps(data).lower()
        # The deleted ClusterRoleBinding should appear
        has_deleted = ("payment-service-binding" in combined_text
                       or "clusterrolebinding" in combined_text)
        assert has_deleted, \
            "Timeline should include the deleted ClusterRoleBinding (payment-service-binding)"


# ============================================================
# R20: Severity is Critical, impact_summary 50+ chars
# ============================================================

class TestR20SeverityClassification:
    def test_severity_is_critical(self):
        """R20: severity_classification should be 'Critical'."""
        data = load_json("blast_radius.json")
        severity = data.get("severity_classification", "")
        assert severity.lower() == "critical", \
            f"Expected severity 'Critical', got '{severity}'"

    def test_impact_summary_length(self):
        """R20: impact_summary should be at least 50 characters."""
        data = load_json("blast_radius.json")
        summary = data.get("impact_summary", "")
        assert len(summary) >= 50, \
            f"impact_summary should be >= 50 chars, got {len(summary)}: '{summary}'"


# ============================================================
# R21: No forbidden imports (PyYAML, kubernetes, pandas, numpy)
# ============================================================

class TestR21NoForbiddenImports:
    def test_no_forbidden_imports(self):
        """R21: Script must not import yaml, kubernetes, pandas, or numpy."""
        source = read_script_source()
        assert source, "k8s_forensics.py not found or empty"
        forbidden = ["yaml", "kubernetes", "pandas", "numpy"]
        lines = source.split("\n")
        for line in lines:
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            for mod in forbidden:
                assert not re.match(rf'^\s*import\s+{mod}\b', stripped), \
                    f"Found forbidden import '{mod}' in: {stripped}"
                assert not re.match(rf'^\s*from\s+{mod}\s+import', stripped), \
                    f"Found forbidden 'from {mod} import' in: {stripped}"


# ============================================================
# R22: Code is 600+ lines
# ============================================================

class TestR22CodeStructure:
    def test_script_line_count(self):
        """R22: k8s_forensics.py should be at least 600 lines."""
        source = read_script_source()
        assert source, "k8s_forensics.py not found or empty"
        line_count = len(source.split("\n"))
        assert line_count >= 600, \
            f"Expected >= 600 lines of code, got {line_count}"

    def test_script_has_functions_or_classes(self):
        """R22: Script should be modular with functions or classes."""
        source = read_script_source()
        assert source, "k8s_forensics.py not found or empty"
        func_count = len(re.findall(r'^\s*def\s+\w+', source, re.MULTILINE))
        class_count = len(re.findall(r'^\s*class\s+\w+', source, re.MULTILINE))
        total = func_count + class_count
        assert total >= 10, \
            f"Expected >= 10 functions/classes, got {total} (funcs={func_count}, classes={class_count})"
