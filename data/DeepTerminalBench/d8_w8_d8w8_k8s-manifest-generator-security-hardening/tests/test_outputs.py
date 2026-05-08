"""
Tests for Kubernetes Manifest Generator Security Hardening.
Validates all 9 vulnerability fixes across 7 modules.
"""

import json
import os
import re
import sys


# --- Helpers ---

EXPECTED_FILES = [
    "manifest_generator.py",
    "template_loader.py",
    "secret_injector.py",
    "security_policy.py",
    "manifest_validator.py",
    "manifest_writer.py",
    "helm_helper.py",
]

APP_DIR = "/app"
REPORT_PATH = "/app/output/vulnerability_report.json"


def read_source(filename):
    """Read a Python source file and return its content."""
    path = os.path.join(APP_DIR, filename)
    if not os.path.isfile(path):
        return None
    with open(path, "r") as f:
        return f.read()


def get_non_comment_lines(source):
    """Return source lines excluding comments and docstrings."""
    lines = []
    in_docstring = False
    docstring_char = None
    for line in source.split("\n"):
        stripped = line.strip()
        if in_docstring:
            if stripped.endswith(docstring_char) or stripped == docstring_char:
                in_docstring = False
            continue
        if stripped.startswith('#'):
            continue
        if stripped.startswith('"""') or stripped.startswith("'''"):
            docstring_char = stripped[:3]
            if stripped.count(docstring_char) >= 2:
                # Single-line docstring
                continue
            in_docstring = True
            continue
        lines.append(line)
    return "\n".join(lines)


def get_function_body(source, func_name):
    """Extract the body of a function from source code (non-comment lines)."""
    code = get_non_comment_lines(source)
    lines = code.split("\n")
    in_func = False
    body_lines = []
    func_indent = 0
    for line in lines:
        if f"def {func_name}" in line:
            in_func = True
            func_indent = len(line) - len(line.lstrip())
            continue
        if in_func:
            if line.strip() == "":
                body_lines.append(line)
                continue
            current_indent = len(line) - len(line.lstrip())
            if line.strip().startswith("def ") and current_indent <= func_indent and body_lines:
                break
            if current_indent <= func_indent and line.strip() and not line.strip().startswith("@") and body_lines:
                break
            body_lines.append(line)
    return "\n".join(body_lines)


# ==============================================================================
# Vuln 1: CWE-78 -- OS Command Injection (manifest_generator.py, helm_helper.py)
# ==============================================================================

def test_cwe78_no_shell_true_in_manifest_generator():
    """manifest_generator.py must not use shell=True."""
    src = read_source("manifest_generator.py")
    assert src is not None, "manifest_generator.py not found"
    code = get_non_comment_lines(src)
    assert "shell=True" not in code, \
        "manifest_generator.py still uses shell=True"


def test_cwe78_manifest_generator_uses_list_args():
    """manifest_generator.py apply_manifests must use argument list (not shell string)."""
    src = read_source("manifest_generator.py")
    assert src is not None
    body = get_function_body(src, "apply_manifests")
    has_shlex = "shlex" in body
    has_list = "[" in body or "cmd_parts" in body or "cmd_args" in body
    has_shell_false = "shell=False" in body
    no_shell_true = "shell=True" not in body
    assert no_shell_true, "apply_manifests still uses shell=True"
    assert has_shlex or has_list or has_shell_false, \
        "apply_manifests doesn't use safe subprocess pattern (shlex/list args)"


def test_cwe78_no_shell_true_in_template_chart():
    """helm_helper.py template_chart must not use shell=True."""
    src = read_source("helm_helper.py")
    assert src is not None
    body = get_function_body(src, "template_chart")
    assert "shell=True" not in body, \
        "helm_helper.py template_chart still uses shell=True"


def test_cwe78_helm_template_uses_list_args():
    """helm_helper.py template_chart must use argument list."""
    src = read_source("helm_helper.py")
    assert src is not None
    body = get_function_body(src, "template_chart")
    has_shlex = "shlex" in body
    has_list = "[" in body or "cmd_parts" in body or "cmd_args" in body
    assert has_shlex or has_list, \
        "helm_helper.py template_chart doesn't use safe command construction"


# ==============================================================================
# Vuln 2: CWE-502 -- Unsafe YAML Deserialization (template_loader.py)
# ==============================================================================

def test_cwe502_no_unsafe_yaml_loader():
    """template_loader.py must not use yaml.Loader."""
    src = read_source("template_loader.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert "yaml.Loader" not in code, \
        "template_loader.py still uses yaml.Loader (unsafe)"


def test_cwe502_uses_safe_load():
    """template_loader.py must use yaml.safe_load or SafeLoader."""
    src = read_source("template_loader.py")
    assert src is not None
    code = get_non_comment_lines(src)
    has_safe = "yaml.safe_load" in code or "yaml.SafeLoader" in code
    assert has_safe, \
        "template_loader.py doesn't use yaml.safe_load or SafeLoader"


def test_cwe502_load_template_safe():
    """load_template must use safe YAML loading."""
    src = read_source("template_loader.py")
    assert src is not None
    body = get_function_body(src, "load_template")
    assert "yaml.Loader" not in body, \
        "load_template still uses yaml.Loader"
    has_safe = "yaml.safe_load" in body or "yaml.SafeLoader" in body or "safe_load" in body
    assert has_safe, "load_template doesn't use safe YAML loading"


def test_cwe502_load_overlay_safe():
    """load_overlay must use safe YAML loading."""
    src = read_source("template_loader.py")
    assert src is not None
    body = get_function_body(src, "load_overlay")
    assert "yaml.Loader" not in body, \
        "load_overlay still uses yaml.Loader"


# ==============================================================================
# Vuln 3: CWE-798 -- Hardcoded Credentials (secret_injector.py)
# ==============================================================================

def test_cwe798_no_hardcoded_sa_token():
    """secret_injector.py must not have hardcoded CLUSTER_SA_TOKEN."""
    src = read_source("secret_injector.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert "eyJhbGciOiJSUzI1NiI" not in code, \
        "secret_injector.py still has hardcoded JWT SA token"


def test_cwe798_no_hardcoded_registry_secret():
    """secret_injector.py must not have hardcoded REGISTRY_PULL_SECRET."""
    src = read_source("secret_injector.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert "dXNlcjpnaGNyLmlvL215LXJlZ2lzdHJ5" not in code, \
        "secret_injector.py still has hardcoded registry credentials"


def test_cwe798_sa_token_from_env():
    """secret_injector.py must load SA token from environment variable."""
    src = read_source("secret_injector.py")
    assert src is not None
    code = get_non_comment_lines(src)
    has_env = "os.environ" in code or "os.getenv" in code
    assert has_env, \
        "secret_injector.py doesn't load credentials from environment"


def test_cwe798_registry_secret_from_env():
    """create_registry_secret must not use hardcoded credentials."""
    src = read_source("secret_injector.py")
    assert src is not None
    body = get_function_body(src, "create_registry_secret")
    assert "REGISTRY_PULL_SECRET" not in body or "os.environ" in body or "os.getenv" in body, \
        "create_registry_secret still uses hardcoded REGISTRY_PULL_SECRET"


# ==============================================================================
# Vuln 4: CWE-22 -- Path Traversal (template_loader.py)
# ==============================================================================

def test_cwe22_load_template_uses_realpath():
    """template_loader.py load_template must use os.path.realpath."""
    src = read_source("template_loader.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert "realpath" in code, \
        "template_loader.py doesn't use os.path.realpath()"


def test_cwe22_load_template_has_startswith():
    """template_loader.py must validate resolved path starts with template root."""
    src = read_source("template_loader.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert "startswith" in code, \
        "template_loader.py missing startswith check for path validation"


def test_cwe22_load_template_validates_path():
    """load_template function body must contain path validation."""
    src = read_source("template_loader.py")
    assert src is not None
    body = get_function_body(src, "load_template")
    has_validation = ("realpath" in body or "validate_path" in body or
                      "_validate_path" in body)
    assert has_validation, \
        "load_template doesn't validate template path against root"


# ==============================================================================
# Vuln 5: CWE-732 -- Incorrect Permission Assignment (security_policy.py)
# ==============================================================================

def test_cwe732_no_privileged_true():
    """security_policy.py apply_policy must not set privileged: true."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    # Check that privileged is set to False or not set to True
    has_priv_true = re.search(r'["\']privileged["\']\s*[:\]]\s*True', body)
    if has_priv_true is None:
        has_priv_true = '"privileged"] = True' in body or "'privileged'] = True" in body
    else:
        has_priv_true = True
    assert not has_priv_true, \
        "apply_policy still sets privileged: True"


def test_cwe732_no_allow_privilege_escalation():
    """security_policy.py must not set allowPrivilegeEscalation: true."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_esc_true = ("allowPrivilegeEscalation\"] = True" in body or
                    "allowPrivilegeEscalation'] = True" in body or
                    "'allowPrivilegeEscalation': True" in body or
                    '"allowPrivilegeEscalation": True' in body)
    assert not has_esc_true, \
        "apply_policy still sets allowPrivilegeEscalation: True"


def test_cwe732_validates_host_paths():
    """security_policy.py apply_policy must validate hostPath mounts."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_validation = ("validate_host_path" in body or
                      "allowed" in body.lower() or
                      "startswith" in body)
    assert has_validation, \
        "apply_policy doesn't validate hostPath mounts"


# ==============================================================================
# Vuln 6: CWE-311 -- Missing Encryption of Sensitive Data (secret_injector.py)
# ==============================================================================

def test_cwe311_no_inline_secret_values():
    """inject_secrets must not embed secret values directly in env vars."""
    src = read_source("secret_injector.py")
    assert src is not None
    body = get_function_body(src, "inject_secrets")
    # Check that secret values are not placed directly as env.value
    # The fix should use secretKeyRef or valueFrom
    has_direct_value = ('"value"' in body or "'value'" in body)
    has_secret_ref = ("secretKeyRef" in body or "valueFrom" in body or
                      "secret_ref" in body or "SecretKeyRef" in body)
    # If direct value is used, secretKeyRef must also be present (or value removed)
    if has_direct_value:
        assert has_secret_ref, \
            "inject_secrets still embeds secret values directly without secretKeyRef"


def test_cwe311_staging_uses_secure_tempfile():
    """write_secret_to_staging must not use predictable paths."""
    src = read_source("secret_injector.py")
    assert src is not None
    body = get_function_body(src, "write_secret_to_staging")
    assert 'f"/tmp/' not in body and "'/tmp/" not in body, \
        "write_secret_to_staging still uses predictable /tmp/ path"


# ==============================================================================
# Vuln 7: CWE-532 -- Sensitive Info in Logs (manifest_generator.py, secret_injector.py)
# ==============================================================================

def test_cwe532_manifest_generator_no_raw_secrets_log():
    """manifest_generator.py generate must not log raw secrets dict."""
    src = read_source("manifest_generator.py")
    assert src is not None
    body = get_function_body(src, "generate")
    # Check for direct logging of config['secrets']
    has_raw_log = ("config['secrets']}" in body or
                   'config["secrets"]}' in body or
                   "config[\"secrets\"]}" in body)
    if has_raw_log:
        # The line with secrets logging should also have masking
        has_mask = ("mask" in body.lower() or "redact" in body.lower() or
                    "sanitize" in body.lower() or "***" in body or
                    "filter" in body.lower())
        assert has_mask, \
            "manifest_generator.py logs raw secrets without masking"


def test_cwe532_secret_injector_no_raw_value_log():
    """secret_injector.py inject_secrets must not log plaintext secret values."""
    src = read_source("secret_injector.py")
    assert src is not None
    body = get_function_body(src, "inject_secrets")
    # Check for logging the actual secret_value
    has_raw_log = ("secret_value}" in body or "secret_value'" in body)
    # If logging exists, it must use masking
    if has_raw_log:
        has_mask = ("mask" in body.lower() or "***" in body or
                    "redact" in body.lower())
        assert has_mask, \
            "inject_secrets logs plaintext secret values"


def test_cwe532_no_raw_secret_logging_anywhere():
    """No module should log raw secret values."""
    for fname in ["manifest_generator.py", "secret_injector.py"]:
        src = read_source(fname)
        if src is None:
            continue
        code = get_non_comment_lines(src)
        # Check for logger calls that include raw secret patterns
        lines = code.split("\n")
        for line in lines:
            stripped = line.strip()
            if "logger." in stripped and "secret_value" in stripped:
                assert ("mask" in stripped.lower() or "***" in stripped or
                        "redact" in stripped.lower()), \
                    f"{fname} has unmasked secret value in logger call"


# ==============================================================================
# Vuln 8: CWE-377 -- Insecure Temporary Files (secret_injector.py, manifest_writer.py)
# ==============================================================================

def test_cwe377_secret_injector_no_predictable_tmp():
    """secret_injector.py must not use predictable /tmp/ paths."""
    src = read_source("secret_injector.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert 'f"/tmp/k8s_secret_' not in code and "'/tmp/k8s_secret_" not in code, \
        "secret_injector.py still uses predictable /tmp/ path"


def test_cwe377_manifest_writer_no_predictable_tmp():
    """manifest_writer.py must not use predictable /tmp/ paths."""
    src = read_source("manifest_writer.py")
    assert src is not None
    code = get_non_comment_lines(src)
    assert 'f"/tmp/k8s_stage_' not in code and "'/tmp/k8s_stage_" not in code, \
        "manifest_writer.py still uses predictable /tmp/ path"


def test_cwe377_uses_tempfile_module():
    """Both secret_injector.py and manifest_writer.py must use tempfile module."""
    for fname in ["secret_injector.py", "manifest_writer.py"]:
        src = read_source(fname)
        assert src is not None, f"{fname} not found"
        code = get_non_comment_lines(src)
        assert "tempfile" in code, \
            f"{fname} doesn't import/use tempfile module"


def test_cwe377_uses_mkstemp_or_named():
    """Staging functions must use mkstemp or NamedTemporaryFile."""
    for fname in ["secret_injector.py", "manifest_writer.py"]:
        src = read_source(fname)
        assert src is not None
        code = get_non_comment_lines(src)
        has_mkstemp = "mkstemp" in code
        has_named = "NamedTemporaryFile" in code
        has_mkdtemp = "mkdtemp" in code
        assert has_mkstemp or has_named or has_mkdtemp, \
            f"{fname} doesn't use mkstemp/NamedTemporaryFile/mkdtemp"


# ==============================================================================
# Vuln 9: CWE-250 -- Unnecessary Privileges (security_policy.py)
# ==============================================================================

def test_cwe250_no_run_as_root():
    """security_policy.py apply_policy must not set runAsUser: 0."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_root = ("runAsUser\"] = 0" in body or "runAsUser'] = 0" in body or
                "'runAsUser': 0" in body or '"runAsUser": 0' in body)
    assert not has_root, \
        "apply_policy still sets runAsUser: 0 (root)"


def test_cwe250_no_run_as_group_root():
    """security_policy.py apply_policy must not set runAsGroup: 0."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_root_group = ("runAsGroup\"] = 0" in body or "runAsGroup'] = 0" in body or
                      "'runAsGroup': 0" in body or '"runAsGroup": 0' in body)
    assert not has_root_group, \
        "apply_policy still sets runAsGroup: 0 (root)"


def test_cwe250_no_cap_add_all():
    """security_policy.py must not add ALL capabilities."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_cap_all = ('"ALL"' in body or "'ALL'" in body)
    # ALL is ok only if it's in a "drop" context
    if has_cap_all:
        has_drop = '"drop"' in body.lower() or "'drop'" in body.lower()
        has_add = '"add"' in body.lower() or "'add'" in body.lower()
        if has_add:
            # Check that ALL is with drop, not add
            # Find occurrences of ALL and check context
            for line in body.split("\n"):
                if '"ALL"' in line or "'ALL'" in line:
                    if "add" in line.lower():
                        assert False, "apply_policy still adds ALL capabilities"


def test_cwe250_drops_all_capabilities():
    """security_policy.py must drop ALL capabilities."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_drop = ("drop" in body.lower() and ("ALL" in body or "all" in body))
    assert has_drop, \
        "apply_policy doesn't drop ALL capabilities"


def test_cwe250_sets_run_as_non_root():
    """security_policy.py must set runAsNonRoot: True or use non-root UID."""
    src = read_source("security_policy.py")
    assert src is not None
    body = get_function_body(src, "apply_policy")
    has_non_root = ("runAsNonRoot" in body or "runAsUser\"] = 1" in body or
                    "runAsUser'] = 1" in body or "'runAsUser': 1" in body or
                    "get_restricted" in body)
    assert has_non_root, \
        "apply_policy doesn't enforce non-root execution"


# ==============================================================================
# Report validation
# ==============================================================================

def test_report_exists():
    """vulnerability_report.json must exist."""
    assert os.path.isfile(REPORT_PATH), \
        f"Report not found at {REPORT_PATH}"


def test_report_valid_json():
    """vulnerability_report.json must be valid JSON."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    assert isinstance(data, list), "Report must be a JSON array"


def test_report_has_9_entries():
    """vulnerability_report.json must have exactly 9 entries."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    assert len(data) == 9, f"Report has {len(data)} entries, expected 9"


def test_report_entry_fields():
    """Each report entry must have all required fields."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    required_fields = {"id", "cwe", "severity", "file", "line_range",
                       "description", "fix_description"}
    for i, entry in enumerate(data):
        missing = required_fields - set(entry.keys())
        assert not missing, f"Entry {i} missing fields: {missing}"


def test_report_cwe_ids():
    """Report must contain all 9 expected CWE IDs."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    expected_cwes = {"CWE-78", "CWE-502", "CWE-798", "CWE-22", "CWE-732",
                     "CWE-311", "CWE-532", "CWE-377", "CWE-250"}
    found_cwes = {entry["cwe"] for entry in data}
    missing = expected_cwes - found_cwes
    assert not missing, f"Report missing CWE IDs: {missing}"


def test_report_severity_values():
    """Report severity must be critical/high/medium/low."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    valid_severities = {"critical", "high", "medium", "low"}
    for entry in data:
        assert entry["severity"] in valid_severities, \
            f"Invalid severity '{entry['severity']}' in entry {entry['id']}"


def test_report_line_range_format():
    """Report line_range must be [start, end] with start <= end."""
    with open(REPORT_PATH, "r") as f:
        data = json.load(f)
    for entry in data:
        lr = entry["line_range"]
        assert isinstance(lr, list) and len(lr) == 2, \
            f"line_range must be [start, end], got {lr}"
        assert lr[0] <= lr[1], \
            f"line_range start ({lr[0]}) > end ({lr[1]})"


# ==============================================================================
# File integrity
# ==============================================================================

def test_all_source_files_exist():
    """All 7 original Python source files must exist."""
    for fname in EXPECTED_FILES:
        path = os.path.join(APP_DIR, fname)
        assert os.path.isfile(path), f"Missing file: {fname}"


def test_all_source_files_valid_python():
    """All source files must be syntactically valid Python."""
    for fname in EXPECTED_FILES:
        src = read_source(fname)
        assert src is not None, f"Cannot read {fname}"
        try:
            compile(src, fname, "exec")
        except SyntaxError as e:
            assert False, f"{fname} has syntax error: {e}"


# ==============================================================================
# Cross-cutting security checks
# ==============================================================================

def test_no_residual_unsafe_yaml():
    """No file should use yaml.Loader."""
    for fname in EXPECTED_FILES:
        src = read_source(fname)
        if src and "yaml" in src:
            code = get_non_comment_lines(src)
            assert "yaml.Loader" not in code, \
                f"{fname} still uses unsafe yaml.Loader"


def test_no_residual_shell_true_with_fstring():
    """No file should use shell=True with f-string interpolation."""
    for fname in EXPECTED_FILES:
        src = read_source(fname)
        if src and "subprocess" in src:
            code = get_non_comment_lines(src)
            has_shell_true = "shell=True" in code
            has_format = bool(re.search(r'f["\'].*\{.*\}.*["\']', code))
            assert not (has_shell_true and has_format), \
                f"{fname} still has shell=True with f-string interpolation"


def test_no_residual_hardcoded_secrets():
    """No file should contain the original hardcoded secrets."""
    for fname in EXPECTED_FILES:
        src = read_source(fname)
        if src:
            code = get_non_comment_lines(src)
            assert "eyJhbGciOiJSUzI1NiI" not in code, \
                f"{fname} contains hardcoded JWT token"
            assert "dXNlcjpnaGNyLmlvL215LXJlZ2lzdHJ5" not in code, \
                f"{fname} contains hardcoded registry credentials"


# ==============================================================================
# Test runner
# ==============================================================================

def run_all_tests():
    """Run all test functions and return results."""
    test_functions = [
        v for k, v in sorted(globals().items())
        if k.startswith("test_") and callable(v)
    ]

    passed = 0
    failed = 0
    errors = []

    for test_func in test_functions:
        name = test_func.__name__
        try:
            test_func()
            passed += 1
            print(f"  PASS: {name}")
        except AssertionError as e:
            failed += 1
            errors.append((name, str(e)))
            print(f"  FAIL: {name} -- {e}")
        except Exception as e:
            failed += 1
            errors.append((name, f"ERROR: {e}"))
            print(f"  ERROR: {name} -- {e}")

    total = passed + failed
    print(f"\n{'='*60}")
    print(f"Results: {passed}/{total} passed, {failed} failed")
    print(f"{'='*60}")

    if errors:
        print("\nFailed tests:")
        for name, msg in errors:
            print(f"  - {name}: {msg}")

    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(run_all_tests())
