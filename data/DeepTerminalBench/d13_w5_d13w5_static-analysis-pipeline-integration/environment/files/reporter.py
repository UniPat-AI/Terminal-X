"""
Reporter Module (reporter.py)
Generates formatted analysis reports from static analysis results.

IMPORTANT: This module expects analysis results as dicts:
  {
    "name": str,           # analysis name
    "findings": [          # list of findings
      {
        "type": str,       # finding type (e.g., "unused_variable")
        "severity": str,   # "error", "warning", "info"
        "location": {      # source location
          "file": str,
          "line": int,
          "col": int
        },
        "message": str,    # human-readable message
        "variable": str,   # (optional) related variable name
        "confidence": str, # "high", "medium", "low"
      },
      ...
    ]
  }

Output formats:
  - "json": JSON report
  - "text": Human-readable text
  - "sarif": SARIF-like JSON format (simplified Static Analysis Results Interchange Format)
"""

import json
import os
from datetime import datetime


class ReportError(Exception):
    """Report generation error."""
    def __init__(self, message):
        self.message = message
        super().__init__(f"ReportError: {message}")


# ============= Finding Types =============

FINDING_TYPES = {
    "unused_variable": {
        "description": "Variable is defined but never used",
        "default_severity": "warning",
    },
    "uninitialized_read": {
        "description": "Variable may be read before initialization",
        "default_severity": "error",
    },
    "dead_store": {
        "description": "Value assigned to variable is never read",
        "default_severity": "warning",
    },
    "unreachable_code": {
        "description": "Code is unreachable (dead code after return)",
        "default_severity": "warning",
    },
    "constant_expression": {
        "description": "Expression always evaluates to a constant",
        "default_severity": "info",
    },
    "constant_condition": {
        "description": "Branch condition is always true or false",
        "default_severity": "warning",
    },
    "redundant_assignment": {
        "description": "Assignment is redundant (same value already held)",
        "default_severity": "info",
    },
    "unused_parameter": {
        "description": "Function parameter is never used",
        "default_severity": "warning",
    },
    "unreachable_branch": {
        "description": "Branch is never taken due to constant condition",
        "default_severity": "warning",
    },
    "available_expression": {
        "description": "Expression was previously computed and can be reused",
        "default_severity": "info",
    },
}


# ============= Report Generators =============

def generate_json_report(analysis_results, output_path=None):
    """
    Generate a JSON report from analysis results.

    analysis_results: list of dicts with "name" and "findings"
    output_path: optional file path to write to
    Returns: JSON string
    """
    report = {
        "version": "1.0",
        "tool": "sa-pipeline",
        "timestamp": datetime.now().isoformat(),
        "summary": {
            "total_findings": 0,
            "by_severity": {"error": 0, "warning": 0, "info": 0},
            "by_type": {},
            "analyses_run": [],
        },
        "findings": [],
    }

    all_findings = []
    for result in analysis_results:
        name = result.get("name", "unknown")
        report["summary"]["analyses_run"].append(name)

        for finding in result.get("findings", []):
            finding_copy = dict(finding)
            finding_copy["analysis"] = name
            all_findings.append(finding_copy)

    # Deduplicate: same type + same location = same finding
    seen = set()
    unique_findings = []
    for f in all_findings:
        loc = f.get("location", {})
        key = (f.get("type", ""), loc.get("file", ""), loc.get("line", 0), loc.get("col", 0), f.get("variable", ""))
        if key not in seen:
            seen.add(key)
            unique_findings.append(f)

    # Sort by severity (error first), then by line
    severity_order = {"error": 0, "warning": 1, "info": 2}
    unique_findings.sort(key=lambda f: (
        severity_order.get(f.get("severity", "info"), 3),
        f.get("location", {}).get("line", 0),
    ))

    report["findings"] = unique_findings
    report["summary"]["total_findings"] = len(unique_findings)

    for f in unique_findings:
        sev = f.get("severity", "info")
        report["summary"]["by_severity"][sev] = report["summary"]["by_severity"].get(sev, 0) + 1
        ftype = f.get("type", "unknown")
        report["summary"]["by_type"][ftype] = report["summary"]["by_type"].get(ftype, 0) + 1

    json_str = json.dumps(report, indent=2, default=str)

    if output_path:
        os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)
        with open(output_path, 'w') as f:
            f.write(json_str)

    return json_str


def generate_text_report(analysis_results, output_path=None):
    """
    Generate a human-readable text report.

    Returns: report string
    """
    lines = []
    lines.append("=" * 70)
    lines.append("  STATIC ANALYSIS REPORT")
    lines.append("=" * 70)
    lines.append("")

    all_findings = []
    analyses = []
    for result in analysis_results:
        name = result.get("name", "unknown")
        analyses.append(name)
        for finding in result.get("findings", []):
            finding_copy = dict(finding)
            finding_copy["analysis"] = name
            all_findings.append(finding_copy)

    # Deduplicate
    seen = set()
    unique = []
    for f in all_findings:
        loc = f.get("location", {})
        key = (f.get("type", ""), loc.get("file", ""), loc.get("line", 0), loc.get("col", 0), f.get("variable", ""))
        if key not in seen:
            seen.add(key)
            unique.append(f)

    # Summary
    lines.append(f"Analyses run: {', '.join(analyses)}")
    lines.append(f"Total findings: {len(unique)}")

    # Count by severity
    by_sev = {"error": 0, "warning": 0, "info": 0}
    for f in unique:
        sev = f.get("severity", "info")
        by_sev[sev] = by_sev.get(sev, 0) + 1

    lines.append(f"  Errors:   {by_sev['error']}")
    lines.append(f"  Warnings: {by_sev['warning']}")
    lines.append(f"  Info:     {by_sev['info']}")
    lines.append("")
    lines.append("-" * 70)
    lines.append("")

    # Group by severity
    severity_order = {"error": 0, "warning": 1, "info": 2}
    unique.sort(key=lambda f: (
        severity_order.get(f.get("severity", "info"), 3),
        f.get("location", {}).get("line", 0),
    ))

    for f in unique:
        loc = f.get("location", {})
        file_name = loc.get("file", "?")
        line = loc.get("line", "?")
        col = loc.get("col", "?")
        sev = f.get("severity", "info").upper()
        msg = f.get("message", "")
        ftype = f.get("type", "")

        lines.append(f"[{sev}] {file_name}:{line}:{col}")
        lines.append(f"  Type: {ftype}")
        lines.append(f"  {msg}")
        if f.get("variable"):
            lines.append(f"  Variable: {f['variable']}")
        lines.append("")

    lines.append("=" * 70)
    report = '\n'.join(lines)

    if output_path:
        os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)
        with open(output_path, 'w') as f:
            f.write(report)

    return report


def generate_sarif_report(analysis_results, output_path=None):
    """
    Generate a SARIF-like JSON report (simplified SARIF 2.1.0).

    Returns: JSON string
    """
    # Build rules from finding types
    rules = []
    for ftype, info in FINDING_TYPES.items():
        rules.append({
            "id": ftype,
            "shortDescription": {"text": info["description"]},
            "defaultConfiguration": {
                "level": _severity_to_sarif_level(info["default_severity"])
            },
        })

    all_findings = []
    for result in analysis_results:
        name = result.get("name", "unknown")
        for finding in result.get("findings", []):
            finding_copy = dict(finding)
            finding_copy["analysis"] = name
            all_findings.append(finding_copy)

    # Deduplicate
    seen = set()
    unique = []
    for f in all_findings:
        loc = f.get("location", {})
        key = (f.get("type", ""), loc.get("file", ""), loc.get("line", 0), loc.get("col", 0), f.get("variable", ""))
        if key not in seen:
            seen.add(key)
            unique.append(f)

    # Convert to SARIF results
    sarif_results = []
    for f in unique:
        loc = f.get("location", {})
        sarif_result = {
            "ruleId": f.get("type", "unknown"),
            "level": _severity_to_sarif_level(f.get("severity", "info")),
            "message": {"text": f.get("message", "")},
            "locations": [{
                "physicalLocation": {
                    "artifactLocation": {"uri": loc.get("file", "unknown")},
                    "region": {
                        "startLine": loc.get("line", 1),
                        "startColumn": loc.get("col", 1),
                    }
                }
            }],
        }
        if f.get("variable"):
            sarif_result["properties"] = {"variable": f["variable"]}
        sarif_results.append(sarif_result)

    sarif = {
        "$schema": "https://raw.githubusercontent.com/oasis-tcs/sarif-spec/master/Schemata/sarif-schema-2.1.0.json",
        "version": "2.1.0",
        "runs": [{
            "tool": {
                "driver": {
                    "name": "sa-pipeline",
                    "version": "1.0",
                    "rules": rules,
                }
            },
            "results": sarif_results,
        }],
    }

    json_str = json.dumps(sarif, indent=2, default=str)

    if output_path:
        os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)
        with open(output_path, 'w') as f:
            f.write(json_str)

    return json_str


def _severity_to_sarif_level(severity):
    """Convert severity string to SARIF level."""
    mapping = {
        "error": "error",
        "warning": "warning",
        "info": "note",
    }
    return mapping.get(severity, "note")


# ============= Report Dispatcher =============

FORMATS = {
    "json": generate_json_report,
    "text": generate_text_report,
    "sarif": generate_sarif_report,
}


def generate_report(analysis_results, fmt="json", output_path=None):
    """
    Generate a report in the specified format.

    analysis_results: list of dicts with "name" and "findings"
    fmt: "json", "text", or "sarif"
    output_path: optional file path

    Returns: report string
    """
    if fmt not in FORMATS:
        raise ReportError(f"Unknown format: {fmt}. Available: {', '.join(FORMATS.keys())}")

    return FORMATS[fmt](analysis_results, output_path)


def filter_findings(findings, min_severity="info"):
    """
    Filter findings by minimum severity level.

    min_severity: "error", "warning", or "info"
    Returns: filtered list
    """
    severity_levels = {"error": 0, "warning": 1, "info": 2}
    min_level = severity_levels.get(min_severity, 2)
    return [f for f in findings if severity_levels.get(f.get("severity", "info"), 2) <= min_level]
