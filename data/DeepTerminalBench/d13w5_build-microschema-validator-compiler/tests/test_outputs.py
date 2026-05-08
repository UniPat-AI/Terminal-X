#!/usr/bin/env python3
"""
Tests for MicroSchema Validator Compiler.
Verifies compilation, validation, and error handling.
"""
import json
import subprocess
from pathlib import Path


def _load_json(path):
    return json.loads(Path(path).read_text())


def test_schemaval_binary_exists():
    """The schemaval binary must exist."""
    assert Path("/app/schemaval").exists(), "schemaval binary not found"


def test_compile_command_runs():
    """Compile command should exit with code 0 for valid schema."""
    result = subprocess.run(
        ["/app/schemaval", "compile", "/app/schema/examples/user.mschema",
         "-o", "/app/output/user.compiled.json"],
        capture_output=True, text=True, timeout=30
    )
    assert result.returncode == 0, f"compile failed: {result.stderr}"


def test_compiled_schema_exists():
    """Compiled schema JSON file must exist."""
    assert Path("/app/output/user.compiled.json").exists(), "user.compiled.json not found"


def test_compiled_schema_has_name():
    """Compiled schema must have a 'name' field."""
    data = _load_json("/app/output/user.compiled.json")
    assert "name" in data, "compiled schema missing 'name' field"
    assert data["name"] == "User", f"Expected name 'User', got '{data['name']}'"


def test_compiled_schema_has_fields():
    """Compiled schema must have a 'fields' array."""
    data = _load_json("/app/output/user.compiled.json")
    assert "fields" in data, "compiled schema missing 'fields' field"
    assert isinstance(data["fields"], list), "'fields' must be an array"
    assert len(data["fields"]) >= 5, f"Expected at least 5 fields, got {len(data['fields'])}"


def test_compiled_field_structure():
    """Each field must have name, type, required, and constraints."""
    data = _load_json("/app/output/user.compiled.json")
    for field in data["fields"]:
        assert "name" in field, f"field missing 'name': {field}"
        assert "type" in field, f"field missing 'type': {field}"
        assert "required" in field, f"field missing 'required': {field}"
        assert "constraints" in field, f"field missing 'constraints': {field}"


def test_compiled_field_types():
    """Verify field types are correctly parsed."""
    data = _load_json("/app/output/user.compiled.json")
    field_types = {f["name"]: f["type"] for f in data["fields"]}
    assert field_types.get("name") == "string", f"name type should be string"
    assert field_types.get("age") == "int", f"age type should be int"
    assert field_types.get("email") == "string", f"email type should be string"
    assert field_types.get("active") == "bool", f"active type should be bool"
    assert field_types.get("address") == "Address", f"address type should be Address"


def test_compiled_required_flags():
    """Verify required flags are correctly parsed."""
    data = _load_json("/app/output/user.compiled.json")
    field_req = {f["name"]: f["required"] for f in data["fields"]}
    assert field_req.get("name") == True, "name should be required"
    assert field_req.get("age") == True, "age should be required"
    assert field_req.get("email") == True, "email should be required"
    assert field_req.get("active") == False, "active should not be required"
    assert field_req.get("address") == True, "address should be required"


def test_compiled_constraints():
    """Verify constraints are correctly parsed."""
    data = _load_json("/app/output/user.compiled.json")
    name_field = next(f for f in data["fields"] if f["name"] == "name")
    constraints = name_field["constraints"]
    assert "minlen" in constraints, "name field should have minlen constraint"
    assert "maxlen" in constraints, "name field should have maxlen constraint"


def test_user_check_exists():
    """user_check.json must exist after check command."""
    assert Path("/app/output/user_check.json").exists(), "user_check.json not found"


def test_user_check_report_format():
    """Validation report must have valid/errors/records_checked/records_valid/records_invalid."""
    data = _load_json("/app/output/user_check.json")
    assert "valid" in data, "report missing 'valid'"
    assert "errors" in data, "report missing 'errors'"
    assert "records_checked" in data, "report missing 'records_checked'"
    assert "records_valid" in data, "report missing 'records_valid'"
    assert "records_invalid" in data, "report missing 'records_invalid'"


def test_user_check_record_counts():
    """5 users checked, some valid and some invalid."""
    data = _load_json("/app/output/user_check.json")
    assert data["records_checked"] == 5, f"Expected 5 records checked, got {data['records_checked']}"
    assert data["records_valid"] + data["records_invalid"] == 5, "valid + invalid should equal checked"


def test_user_check_has_errors():
    """Users data has validation errors (user 3 has empty name, negative age, etc.)."""
    data = _load_json("/app/output/user_check.json")
    assert data["valid"] == False, "Expected valid=false (there are invalid records)"
    assert len(data["errors"]) > 0, "Expected validation errors"


def test_user_check_required_field_error():
    """User 4 (index 3) is missing 'name' field - should have required error."""
    data = _load_json("/app/output/user_check.json")
    required_errors = [e for e in data["errors"] if e["rule"] == "required"]
    name_errors = [e for e in required_errors if "name" in e["path"]]
    assert len(name_errors) > 0, "Expected required error for missing 'name' field"


def test_user_check_min_constraint_error():
    """User 3 (index 2) has age=-5, should violate min=0 constraint."""
    data = _load_json("/app/output/user_check.json")
    min_errors = [e for e in data["errors"] if e["rule"] == "min" and "age" in e["path"]]
    assert len(min_errors) > 0, "Expected min constraint error for negative age"


def test_user_check_pattern_error():
    """User 3 has email 'invalid-email' that doesn't match pattern."""
    data = _load_json("/app/output/user_check.json")
    pattern_errors = [e for e in data["errors"] if e["rule"] == "pattern" and "email" in e["path"]]
    assert len(pattern_errors) > 0, "Expected pattern error for invalid email"


def test_user_check_minlen_error():
    """User 3 has empty name, should violate minlen=1."""
    data = _load_json("/app/output/user_check.json")
    minlen_errors = [e for e in data["errors"] if e["rule"] == "minlen" and "name" in e["path"]]
    assert len(minlen_errors) > 0, "Expected minlen error for empty name"


def test_user_check_jsonpath_format():
    """Error paths should use JSONPath-style notation with array indices."""
    data = _load_json("/app/output/user_check.json")
    errors = data["errors"]
    assert len(errors) > 0, "Need errors to check path format"
    # At least one error should have indexed path like $[2].name
    indexed = [e for e in errors if "$[" in e["path"]]
    assert len(indexed) > 0, f"Expected JSONPath with array index, got paths: {[e['path'] for e in errors[:5]]}"


def test_product_check_exists():
    """product_check.json must exist."""
    assert Path("/app/output/product_check.json").exists(), "product_check.json not found"


def test_product_check_record_counts():
    """4 products checked."""
    data = _load_json("/app/output/product_check.json")
    assert data["records_checked"] == 4, f"Expected 4 records, got {data['records_checked']}"


def test_product_check_type_error():
    """Product 3 (index 2) has in_stock='yes' (string instead of bool)."""
    data = _load_json("/app/output/product_check.json")
    type_errors = [e for e in data["errors"] if e["rule"] == "type" and "in_stock" in e["path"]]
    assert len(type_errors) > 0, "Expected type error for string 'yes' in bool field"


def test_product_check_required_error():
    """Product 4 (index 3) is missing required 'id' field."""
    data = _load_json("/app/output/product_check.json")
    req_errors = [e for e in data["errors"] if e["rule"] == "required" and "id" in e["path"]]
    assert len(req_errors) > 0, "Expected required error for missing 'id'"


def test_circular_reference_error():
    """Compiling circular.mschema should fail with exit code 1."""
    result = subprocess.run(
        ["/app/schemaval", "compile", "/app/schema/examples/circular.mschema",
         "-o", "/app/output/circular.compiled.json"],
        capture_output=True, text=True, timeout=30
    )
    assert result.returncode == 1, f"Expected exit code 1, got {result.returncode}"
    assert "circular" in result.stderr.lower(), f"Expected circular reference error, got: {result.stderr}"


def test_syntax_error():
    """Compiling syntax_error.mschema should fail with exit code 1."""
    result = subprocess.run(
        ["/app/schemaval", "compile", "/app/schema/examples/syntax_error.mschema",
         "-o", "/app/output/syntax_error.compiled.json"],
        capture_output=True, text=True, timeout=30
    )
    assert result.returncode == 1, f"Expected exit code 1, got {result.returncode}"
    assert result.stderr.strip(), "Expected error message on stderr"


def test_valid_records_are_valid():
    """Records 1 and 2 (indices 0,1) should not generate errors."""
    data = _load_json("/app/output/user_check.json")
    # Check no errors for index 0 and 1
    idx01_errors = [e for e in data["errors"] if "$[0]" in e["path"] or "$[1]" in e["path"]]
    assert len(idx01_errors) == 0, f"Records 0,1 should be valid but got errors: {idx01_errors}"


def test_user_validation_matches_check():
    """validate command output should have same structure as check command."""
    assert Path("/app/output/user_validation.json").exists(), "user_validation.json not found"
    val_data = _load_json("/app/output/user_validation.json")
    assert "valid" in val_data, "validation report missing 'valid'"
    assert "errors" in val_data, "validation report missing 'errors'"
    assert "records_checked" in val_data, "validation report missing 'records_checked'"
