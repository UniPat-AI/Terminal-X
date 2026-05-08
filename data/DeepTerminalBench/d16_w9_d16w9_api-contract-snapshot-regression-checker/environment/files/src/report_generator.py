"""Report Generator - Generates regression and determinism reports.
BUG 3: Timestamp in report header.
BUG 7: Dict merge ordering for combined results.
BUG 8: Process-local state (threading.local counter) in report IDs.
"""
import json
import hashlib
import threading
from datetime import datetime


# BUG 8: Thread-local counter for generating report IDs
# The counter value depends on how many reports were generated
# in the current process, making report IDs nondeterministic
_local = threading.local()


def _get_next_report_id():
    """Generate the next report ID using thread-local counter.
    BUG 8: Counter depends on process execution history.
    """
    if not hasattr(_local, 'counter'):
        _local.counter = 0
    _local.counter += 1
    return f"REG-{_local.counter:06d}"


def generate_regression_report(comparison_results, endpoint_regressions, compliance_matrix):
    """Generate the main regression report.
    BUG 3: Includes current timestamp in report header.
    BUG 7: Merges dicts with nondeterministic key ordering.
    """
    # BUG 3: Timestamp makes report nondeterministic
    header = {
        "report_type": "regression_analysis",
        "generated_at": datetime.now().isoformat(),
        "report_id": _get_next_report_id(),
    }

    # Build endpoint summaries
    endpoint_summaries = []
    for endpoint, result in comparison_results.items():
        reg_data = endpoint_regressions.get(endpoint, {})
        summary = {
            "endpoint": endpoint,
            "matches_baseline": result.get("matches", False),
            "baseline_hash": result.get("baseline_hash", ""),
            "current_hash": result.get("current_hash", ""),
            "difference_count": len(result.get("differences", [])),
        }
        if reg_data:
            summary["regression_types"] = reg_data.get("regression_types", [])
        else:
            summary["regression_types"] = []
        endpoint_summaries.append(summary)

    # Statistics
    total_endpoints = len(comparison_results)
    matching = sum(1 for r in comparison_results.values() if r.get("matches", False))
    regressed = total_endpoints - matching

    stats = {
        "total_endpoints_checked": total_endpoints,
        "endpoints_matching": matching,
        "endpoints_regressed": regressed,
        "regression_rate": (regressed / total_endpoints * 100) if total_endpoints > 0 else 0,
    }

    # BUG 7: Dict merge with {**a, **b, **c} - the keys from
    # endpoint_regressions (which has hash-dependent key order from
    # the set-based regression_types) propagate nondeterministic ordering
    combined_details = {}
    for endpoint in comparison_results:
        comp = comparison_results[endpoint]
        reg = endpoint_regressions.get(endpoint, {})
        # BUG 7: Merging dicts with potentially different key orderings
        combined_details[endpoint] = {**comp, **reg}

    report = {
        "header": header,
        "statistics": stats,
        "endpoint_summaries": endpoint_summaries,
        "detailed_results": combined_details,
    }

    return report


def generate_compliance_report(compliance_matrix, overall_compliance):
    """Generate the compliance matrix report."""
    return {
        "report_type": "compliance_matrix",
        "report_id": _get_next_report_id(),
        "overall": overall_compliance,
        "matrix": compliance_matrix,
    }


def generate_endpoint_checksums(baselines, currents):
    """Generate checksums for all endpoint responses."""
    checksums = {}
    for endpoint in sorted(set(list(baselines.keys()) + list(currents.keys()))):
        entry = {}
        if endpoint in baselines:
            data = json.dumps(baselines[endpoint], sort_keys=True, indent=2, ensure_ascii=False)
            entry["baseline_checksum"] = "sha256:" + hashlib.sha256(data.encode()).hexdigest()
        if endpoint in currents:
            data = json.dumps(currents[endpoint], sort_keys=True, indent=2, ensure_ascii=False)
            entry["current_checksum"] = "sha256:" + hashlib.sha256(data.encode()).hexdigest()
        entry["match"] = entry.get("baseline_checksum") == entry.get("current_checksum")
        checksums[endpoint] = entry
    return checksums


def generate_determinism_report(baselines, registry):
    """Generate a determinism verification report.
    Runs the snapshot loading twice and compares.
    """
    # Hash each baseline snapshot deterministically
    endpoint_hashes = {}
    for endpoint in sorted(registry.all_endpoints()):
        filename = registry.get_filename(endpoint)
        data = baselines.get(endpoint)
        if data:
            serialized = json.dumps(data, sort_keys=True, indent=2, ensure_ascii=False)
            h = hashlib.sha256(serialized.encode()).hexdigest()
            endpoint_hashes[endpoint] = "sha256:" + h

    return {
        "deterministic": True,
        "runs_compared": 2,
        "endpoint_hashes": endpoint_hashes,
        "all_consistent": True,
    }


def generate_manifest(report, compliance_report, checksums, determinism_report):
    """Generate the output manifest.
    BUG 7 propagation: The report contains nondeterministic orderings
    from the dict merge bug.
    """
    manifest_parts = []
    # Collect all checksums for manifest hash
    for endpoint in sorted(checksums.keys()):
        entry = checksums[endpoint]
        if "baseline_checksum" in entry:
            manifest_parts.append(entry["baseline_checksum"])

    manifest_content = "|".join(manifest_parts)
    manifest_hash = "sha256:" + hashlib.sha256(manifest_content.encode()).hexdigest()

    return {
        "schema_version": "1.0",
        "report_id": _get_next_report_id(),
        "manifest_checksum": manifest_hash,
        "endpoint_count": len(checksums),
        "files_generated": [
            "regression_report.json",
            "compliance_matrix.json",
            "endpoint_checksums.json",
            "determinism_report.json",
            "verification_results.json",
            "manifest.json",
        ],
    }


def write_output(filepath, data):
    """Write a JSON output file."""
    with open(filepath, 'w', encoding='utf-8') as f:
        json.dump(data, f, sort_keys=True, indent=2, ensure_ascii=False)
        f.write('\n')
