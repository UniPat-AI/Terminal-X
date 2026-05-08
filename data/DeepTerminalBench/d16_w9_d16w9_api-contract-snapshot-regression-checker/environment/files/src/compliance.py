"""Compliance - Builds contract compliance matrix.
BUG 6: Float formatting for compliance percentages.
"""
import json


def check_schema_compliance(data, schema):
    """Check if data matches the expected schema from the contract."""
    violations = []

    if schema is None:
        return violations

    expected_type = schema.get("type")
    if expected_type == "object":
        if not isinstance(data, dict):
            violations.append({
                "violation": "type_mismatch",
                "expected": "object",
                "actual": type(data).__name__,
            })
            return violations

        required = schema.get("required", [])
        properties = schema.get("properties", {})

        for field in required:
            if field not in data:
                violations.append({
                    "violation": "missing_required_field",
                    "field": field,
                })

        for field, prop_schema in properties.items():
            if field in data:
                field_violations = _check_field_type(
                    data[field], prop_schema, field
                )
                violations.extend(field_violations)

    elif expected_type == "array":
        if not isinstance(data, list):
            violations.append({
                "violation": "type_mismatch",
                "expected": "array",
                "actual": type(data).__name__,
            })

    return violations


def _check_field_type(value, schema, field_name):
    """Check if a field value matches its schema type."""
    violations = []
    expected_type = schema.get("type")

    type_map = {
        "string": str,
        "integer": int,
        "number": (int, float),
        "boolean": bool,
        "array": list,
        "object": dict,
    }

    if expected_type in type_map:
        expected_class = type_map[expected_type]
        if not isinstance(value, expected_class):
            # Special case: int is valid for number
            if expected_type == "number" and isinstance(value, (int, float)):
                pass
            else:
                violations.append({
                    "violation": "field_type_mismatch",
                    "field": field_name,
                    "expected_type": expected_type,
                    "actual_type": type(value).__name__,
                })

    return violations


def build_compliance_matrix(baselines, currents, contract):
    """Build a compliance matrix for all endpoints.
    BUG 6: Compliance percentages use inconsistent float formatting.
    """
    endpoints_spec = contract.get("endpoints", {})
    matrix = []

    for endpoint_path, spec in endpoints_spec.items():
        response_schema = spec.get("response_schema")

        baseline_data = baselines.get(endpoint_path)
        current_data = currents.get(endpoint_path)

        baseline_violations = []
        current_violations = []

        if baseline_data and response_schema:
            baseline_violations = check_schema_compliance(
                baseline_data, response_schema
            )
        if current_data and response_schema:
            current_violations = check_schema_compliance(
                current_data, response_schema
            )

        total_checks = len(spec.get("response_schema", {}).get("required", []))
        if total_checks == 0:
            total_checks = 1

        baseline_pass = max(0, total_checks - len(baseline_violations))
        current_pass = max(0, total_checks - len(current_violations))

        # BUG 6: Using plain division without formatting - gives
        # inconsistent float representation like 85.71428571428571
        baseline_pct = (baseline_pass / total_checks) * 100
        current_pct = (current_pass / total_checks) * 100

        entry = {
            "endpoint": endpoint_path,
            "method": spec.get("method", "GET"),
            "baseline_compliance": {
                "checks_passed": baseline_pass,
                "total_checks": total_checks,
                # BUG 6: Raw float - nondeterministic string representation
                "percentage": baseline_pct,
                "violations": baseline_violations,
            },
            "current_compliance": {
                "checks_passed": current_pass,
                "total_checks": total_checks,
                # BUG 6: Raw float
                "percentage": current_pct,
                "violations": current_violations,
            },
            "regression_detected": len(current_violations) > len(baseline_violations),
        }
        matrix.append(entry)

    return matrix


def compute_overall_compliance(matrix):
    """Compute overall compliance statistics."""
    total_endpoints = len(matrix)
    if total_endpoints == 0:
        return {"overall_percentage": 0.0, "endpoints_compliant": 0, "total_endpoints": 0}

    compliant = sum(
        1 for entry in matrix
        if entry["current_compliance"]["percentage"] == 100.0
    )

    # BUG 6: Again, raw float division
    overall_pct = (compliant / total_endpoints) * 100

    return {
        "overall_percentage": overall_pct,
        "endpoints_compliant": compliant,
        "total_endpoints": total_endpoints,
    }
