"""Regression Detector - Classifies regression types from comparison results.
BUG 2: Set-based collection of regression types without ordering.
BUG 5: Random sampling for quick-check subset selection.
"""
import random


# Regression type constants
REGRESSION_TYPES = [
    "schema_change",
    "missing_field",
    "type_change",
    "value_drift",
    "ordering_change",
    "header_change",
    "status_code_change",
    "content_type_change",
]


def classify_difference(diff):
    """Classify a single difference into a regression type."""
    diff_type = diff.get("type", "")

    if diff_type == "missing_field":
        return "missing_field"
    elif diff_type == "extra_field":
        return "schema_change"
    elif diff_type == "type_change":
        return "type_change"
    elif diff_type == "value_change":
        path = diff.get("path", "")
        baseline_val = diff.get("baseline_value", "")
        current_val = diff.get("current_value", "")

        # Check for specific regression patterns
        if "status_code" in path.lower():
            return "status_code_change"
        elif "content_type" in path.lower():
            return "content_type_change"
        elif "header" in path.lower() or "cache_control" in path.lower():
            return "header_change"
        elif _is_ordering_diff(baseline_val, current_val):
            return "ordering_change"
        else:
            return "value_drift"
    elif diff_type == "array_length_change":
        return "schema_change"
    else:
        return "value_drift"


def _is_ordering_diff(baseline_val, current_val):
    """Check if the difference is just a reordering of list elements."""
    try:
        if isinstance(baseline_val, str) and baseline_val.startswith('['):
            import json
            b = json.loads(baseline_val)
            c = json.loads(current_val)
            if isinstance(b, list) and isinstance(c, list):
                return sorted(str(x) for x in b) == sorted(str(x) for x in c)
    except (json.JSONDecodeError, TypeError):
        pass
    return False


def detect_regressions(comparison_results):
    """Detect and classify regressions across all endpoints.
    BUG 2: Uses a set to collect regression types, losing ordering.
    """
    endpoint_regressions = {}

    for endpoint, result in comparison_results.items():
        if result["matches"]:
            continue

        # BUG 2: Using a set for regression types - iteration order is
        # nondeterministic with PYTHONHASHSEED
        regression_types = set()
        regression_details = []

        for diff in result["differences"]:
            reg_type = classify_difference(diff)
            regression_types.add(reg_type)
            regression_details.append({
                "path": diff.get("path", ""),
                "regression_type": reg_type,
                "details": diff,
            })

        endpoint_regressions[endpoint] = {
            "endpoint": endpoint,
            "has_regressions": True,
            "regression_count": len(regression_details),
            # BUG 2: Converting set to list without sorting
            "regression_types": list(regression_types),
            "regressions": regression_details,
        }

    return endpoint_regressions


def quick_check(endpoints, sample_size=5):
    """Select a subset of endpoints for quick regression checking.
    BUG 5: Uses random.sample without fixed seed, so the subset
    varies between runs.
    """
    if len(endpoints) <= sample_size:
        return endpoints

    # BUG 5: No fixed seed - random sampling is nondeterministic
    subset = random.sample(endpoints, sample_size)
    return subset


def summarize_regressions(endpoint_regressions):
    """Create a summary of all regressions found."""
    total_endpoints = 0
    total_regressions = 0
    type_counts = {}

    for endpoint, data in endpoint_regressions.items():
        total_endpoints += 1
        total_regressions += data["regression_count"]
        for reg_type in data["regression_types"]:
            type_counts[reg_type] = type_counts.get(reg_type, 0) + 1

    return {
        "endpoints_with_regressions": total_endpoints,
        "total_regression_count": total_regressions,
        "regression_type_distribution": type_counts,
    }
