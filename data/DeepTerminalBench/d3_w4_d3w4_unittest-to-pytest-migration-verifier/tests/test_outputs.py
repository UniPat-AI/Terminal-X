"""Test outputs for unittest-to-pytest migration verification task."""

import os
import sys
import json
import ast
import hashlib
import re
import subprocess


BASE_DIR = "/app"
TESTS_DIR = os.path.join(BASE_DIR, "tests")
TESTS_PYTEST_DIR = os.path.join(BASE_DIR, "tests_pytest")
VERIFY_SCRIPT = os.path.join(BASE_DIR, "verify_migration.py")
REPORT_FILE = os.path.join(BASE_DIR, "migration_report.json")
DATAPROC_DIR = os.path.join(BASE_DIR, "dataproc")


def get_file_checksums(directory):
    """Compute SHA-256 checksums for all files in a directory."""
    checksums = {}
    for root, dirs, files in os.walk(directory):
        for f in files:
            path = os.path.join(root, f)
            relpath = os.path.relpath(path, directory)
            with open(path, 'rb') as fh:
                checksums[relpath] = hashlib.sha256(fh.read()).hexdigest()
    return checksums


# Compute checksums of original files at import time
ORIGINAL_TESTS_CHECKSUMS = get_file_checksums(TESTS_DIR) if os.path.isdir(TESTS_DIR) else {}
ORIGINAL_DATAPROC_CHECKSUMS = get_file_checksums(DATAPROC_DIR) if os.path.isdir(DATAPROC_DIR) else {}


def _read_source(filepath):
    """Read file source safely."""
    try:
        with open(filepath, 'r') as f:
            return f.read()
    except Exception:
        return ""


def _find_py_files(directory):
    """Find all .py files in directory tree."""
    py_files = []
    for root, dirs, files in os.walk(directory):
        for f in files:
            if f.endswith('.py'):
                py_files.append(os.path.join(root, f))
    return py_files


def _ast_parse_safe(source, filepath="<string>"):
    """Parse Python source safely."""
    try:
        return ast.parse(source, filepath)
    except SyntaxError:
        return None


def _check_no_testcase_inheritance(source, filepath):
    """Check that no class inherits from unittest.TestCase."""
    tree = _ast_parse_safe(source, filepath)
    if tree is None:
        return False, f"Syntax error in {filepath}"
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef):
            for base in node.bases:
                base_str = ast.unparse(base) if hasattr(ast, 'unparse') else ""
                if 'TestCase' in base_str and 'unittest' in base_str:
                    return False, f"{filepath}: class {node.name} inherits from unittest.TestCase"
                if isinstance(base, ast.Attribute):
                    if isinstance(base.value, ast.Name) and base.value.id == 'unittest':
                        if base.attr == 'TestCase':
                            return False, f"{filepath}: class {node.name} inherits from unittest.TestCase"
                if isinstance(base, ast.Name) and base.id == 'TestCase':
                    # Check if TestCase was imported from unittest
                    for imp in ast.walk(tree):
                        if isinstance(imp, ast.ImportFrom):
                            if imp.module == 'unittest':
                                for alias in imp.names:
                                    if alias.name == 'TestCase':
                                        return False, f"{filepath}: class {node.name} inherits from unittest.TestCase"
    return True, ""


def _has_setup_teardown(source):
    """Check if source contains setUp/tearDown methods."""
    tree = _ast_parse_safe(source)
    if tree is None:
        return False
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef):
            if node.name in ('setUp', 'tearDown', 'setUpClass', 'tearDownClass'):
                return True
    return False


def _count_fixtures(source):
    """Count @pytest.fixture decorators."""
    count = 0
    tree = _ast_parse_safe(source)
    if tree is None:
        return 0
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef):
            for dec in node.decorator_list:
                dec_str = ast.unparse(dec) if hasattr(ast, 'unparse') else ""
                if 'pytest.fixture' in dec_str or 'fixture' in dec_str:
                    count += 1
    return count


def _has_self_assert(source):
    """Check if source contains self.assert* calls."""
    tree = _ast_parse_safe(source)
    if tree is None:
        return False
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            if isinstance(node.func, ast.Attribute):
                if isinstance(node.func.value, ast.Name):
                    if node.func.value.id == 'self' and node.func.attr.startswith('assert'):
                        return True
    return False


def _has_pattern(source, pattern):
    """Check if source contains a regex pattern."""
    return bool(re.search(pattern, source))


# ============================================================
# Test functions
# ============================================================


def test_tests_pytest_directory_exists():
    """tests_pytest/ directory exists."""
    assert os.path.isdir(TESTS_PYTEST_DIR), "tests_pytest/ directory does not exist"


def test_tests_pytest_has_unit_subdir():
    """tests_pytest/unit/ subdirectory exists."""
    unit_dir = os.path.join(TESTS_PYTEST_DIR, "unit")
    assert os.path.isdir(unit_dir), "tests_pytest/unit/ does not exist"


def test_tests_pytest_has_integration_subdir():
    """tests_pytest/integration/ subdirectory exists."""
    integ_dir = os.path.join(TESTS_PYTEST_DIR, "integration")
    assert os.path.isdir(integ_dir), "tests_pytest/integration/ does not exist"


def test_unit_test_files_present():
    """All 4 unit test files present in tests_pytest/unit/."""
    unit_dir = os.path.join(TESTS_PYTEST_DIR, "unit")
    expected = ['test_loader.py', 'test_transformer.py', 'test_validator.py', 'test_aggregator.py']
    for f in expected:
        assert os.path.isfile(os.path.join(unit_dir, f)), f"Missing: tests_pytest/unit/{f}"


def test_integration_test_files_present():
    """All 4 integration test files present in tests_pytest/integration/."""
    integ_dir = os.path.join(TESTS_PYTEST_DIR, "integration")
    expected = ['test_pipeline.py', 'test_export_formats.py', 'test_error_handling.py', 'test_edge_cases.py']
    for f in expected:
        assert os.path.isfile(os.path.join(integ_dir, f)), f"Missing: tests_pytest/integration/{f}"


def test_no_testcase_inheritance():
    """No class in tests_pytest/ inherits from unittest.TestCase."""
    py_files = _find_py_files(TESTS_PYTEST_DIR)
    for filepath in py_files:
        source = _read_source(filepath)
        ok, msg = _check_no_testcase_inheritance(source, filepath)
        assert ok, msg


def test_no_setup_teardown_methods():
    """No setUp/tearDown/setUpClass/tearDownClass methods in tests_pytest/ test files."""
    py_files = _find_py_files(TESTS_PYTEST_DIR)
    for filepath in py_files:
        if os.path.basename(filepath) == 'conftest.py':
            continue  # conftest may have fixture setup
        source = _read_source(filepath)
        assert not _has_setup_teardown(source), \
            f"{filepath} still contains setUp/tearDown methods"


def test_no_self_assert_calls():
    """No self.assert* calls in tests_pytest/ files."""
    py_files = _find_py_files(TESTS_PYTEST_DIR)
    for filepath in py_files:
        source = _read_source(filepath)
        assert not _has_self_assert(source), \
            f"{filepath} still contains self.assert* calls"


def test_has_plain_assert_statements():
    """Migrated test files use plain assert statements."""
    test_files = [
        os.path.join(TESTS_PYTEST_DIR, "unit", "test_loader.py"),
        os.path.join(TESTS_PYTEST_DIR, "unit", "test_transformer.py"),
        os.path.join(TESTS_PYTEST_DIR, "unit", "test_validator.py"),
    ]
    for filepath in test_files:
        if not os.path.isfile(filepath):
            continue
        source = _read_source(filepath)
        assert 'assert ' in source, f"{filepath} does not contain plain assert statements"


def test_pytest_raises_used():
    """pytest.raises is used in migrated tests."""
    found = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'pytest.raises' in source:
            found = True
            break
    assert found, "No pytest.raises found in any migrated test file"


def test_pytest_approx_used():
    """pytest.approx is used for floating point comparisons."""
    found = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'pytest.approx' in source:
            found = True
            break
    assert found, "No pytest.approx found in any migrated test file"


def test_pytest_mark_parametrize_used():
    """@pytest.mark.parametrize is used for subTest migration."""
    found = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'pytest.mark.parametrize' in source:
            found = True
            break
    assert found, "No pytest.mark.parametrize found — subTest migration missing"


def test_pytest_mark_skip_used():
    """@pytest.mark.skipif is used for conditional skip migration."""
    found = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'pytest.mark.skipif' in source or 'pytest.mark.skip' in source:
            found = True
            break
    assert found, "No pytest.mark.skipif found — skipIf migration missing"


def test_pytest_mark_xfail_used():
    """@pytest.mark.xfail is used for expectedFailure migration."""
    found = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'pytest.mark.xfail' in source:
            found = True
            break
    assert found, "No pytest.mark.xfail found — expectedFailure migration missing"


def test_no_addcleanup():
    """No addCleanup calls in tests_pytest/ (migrated to fixtures)."""
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        assert 'addCleanup' not in source, \
            f"{filepath} still contains addCleanup calls"


def test_no_load_tests():
    """No load_tests protocol in tests_pytest/."""
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        tree = _ast_parse_safe(source)
        if tree is None:
            continue
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name == 'load_tests':
                assert False, f"{filepath} still contains load_tests function"


def test_no_datatestmixin_class():
    """No DataTestMixin class in tests_pytest/ (migrated to helpers/fixtures)."""
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        tree = _ast_parse_safe(source)
        if tree is None:
            continue
        for node in ast.walk(tree):
            if isinstance(node, ast.ClassDef) and node.name == 'DataTestMixin':
                assert False, f"{filepath} still contains DataTestMixin class"


def test_mock_patch_preserved():
    """unittest.mock.patch usage is preserved in migrated tests."""
    # Check transformer migrated tests have mock.patch
    transformer_path = os.path.join(TESTS_PYTEST_DIR, "unit", "test_transformer.py")
    if os.path.isfile(transformer_path):
        source = _read_source(transformer_path)
        assert 'mock' in source.lower() or 'patch' in source, \
            "test_transformer.py: mock.patch not preserved"
        assert 'dataproc.transformer.logger' in source or \
               'dataproc.transformer.copy' in source, \
            "test_transformer.py: patch targets not preserved"

    # Check pipeline migrated tests have mock.patch
    pipeline_path = os.path.join(TESTS_PYTEST_DIR, "integration", "test_pipeline.py")
    if os.path.isfile(pipeline_path):
        source = _read_source(pipeline_path)
        assert 'mock' in source.lower() or 'patch' in source, \
            "test_pipeline.py: mock.patch not preserved"


def test_conftest_exists():
    """At least one conftest.py exists in tests_pytest/."""
    conftest_found = False
    for root, dirs, files in os.walk(TESTS_PYTEST_DIR):
        if 'conftest.py' in files:
            conftest_found = True
            break
    assert conftest_found, "No conftest.py found in tests_pytest/"


def test_conftest_has_fixtures():
    """Top-level conftest.py has pytest fixtures."""
    conftest_path = os.path.join(TESTS_PYTEST_DIR, "conftest.py")
    if os.path.isfile(conftest_path):
        source = _read_source(conftest_path)
        assert _count_fixtures(source) > 0 or 'def assert_' in source or 'def check_' in source, \
            "conftest.py has no fixtures or helper functions"
    else:
        # Check subdirectory conftest files
        found_fixture = False
        for root, dirs, files in os.walk(TESTS_PYTEST_DIR):
            if 'conftest.py' in files:
                source = _read_source(os.path.join(root, 'conftest.py'))
                if _count_fixtures(source) > 0:
                    found_fixture = True
                    break
        assert found_fixture, "No conftest.py with fixtures found"


def test_verify_migration_exists():
    """verify_migration.py exists."""
    assert os.path.isfile(VERIFY_SCRIPT), "verify_migration.py does not exist"


def test_verify_migration_uses_ast():
    """verify_migration.py uses ast module for static analysis."""
    source = _read_source(VERIFY_SCRIPT)
    assert 'import ast' in source or 'from ast' in source, \
        "verify_migration.py does not import ast module"
    assert 'ast.parse' in source, \
        "verify_migration.py does not use ast.parse"


def test_verify_migration_no_subprocess_test():
    """verify_migration.py does not run tests via subprocess."""
    source = _read_source(VERIFY_SCRIPT)
    # Allow subprocess for non-test purposes but not for running pytest
    if 'subprocess' in source:
        assert 'pytest' not in source.split('subprocess')[1][:200] if 'subprocess' in source else True, \
            "verify_migration.py should not run pytest via subprocess"


def test_migration_report_exists():
    """migration_report.json exists and is valid JSON."""
    assert os.path.isfile(REPORT_FILE), "migration_report.json does not exist"
    with open(REPORT_FILE, 'r') as f:
        data = json.load(f)
    assert isinstance(data, dict), "migration_report.json is not a JSON object"


def test_migration_report_has_summary():
    """migration_report.json has summary section with required fields."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert 'summary' in report, "Missing 'summary' in report"
    summary = report['summary']
    required_fields = [
        'original_test_count', 'migrated_test_count', 'counts_match',
        'import_hygiene_pass', 'overall_pass'
    ]
    for field in required_fields:
        assert field in summary, f"Missing field '{field}' in summary"


def test_migration_report_overall_pass():
    """migration_report.json overall_pass is true."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert report['summary']['overall_pass'] is True, \
        f"overall_pass is {report['summary']['overall_pass']}, expected True"


def test_migration_report_counts_match():
    """migration_report.json counts_match is true."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    summary = report['summary']
    assert summary.get('counts_match') is True, \
        f"counts_match is False: original={summary.get('original_test_count')}, " \
        f"migrated={summary.get('migrated_test_count')}"


def test_migration_report_import_hygiene():
    """migration_report.json import_hygiene_pass is true."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert report['summary'].get('import_hygiene_pass') is True, \
        "import_hygiene_pass is False"


def test_migration_report_has_test_mapping():
    """migration_report.json has test_mapping section."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert 'test_mapping' in report, "Missing 'test_mapping' in report"
    assert isinstance(report['test_mapping'], list), "test_mapping is not a list"
    assert len(report['test_mapping']) > 0, "test_mapping is empty"


def test_migration_report_no_missing_mappings():
    """No test_mapping entries with status 'missing'."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    missing = [m for m in report.get('test_mapping', []) if m.get('status') == 'missing']
    assert len(missing) == 0, f"Found {len(missing)} missing test mappings: {missing[:3]}"


def test_migration_report_has_fixture_analysis():
    """migration_report.json has fixture_analysis section with entries."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert 'fixture_analysis' in report, "Missing 'fixture_analysis' in report"
    fixtures = report['fixture_analysis']
    assert isinstance(fixtures, list), "fixture_analysis is not a list"
    assert len(fixtures) >= 3, f"fixture_analysis has only {len(fixtures)} entries, need >= 3"


def test_migration_report_fixture_scopes():
    """fixture_analysis entries have valid scope values."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    valid_scopes = {'function', 'class', 'module', 'session'}
    for fixture in report.get('fixture_analysis', []):
        assert 'scope' in fixture, f"Fixture missing 'scope': {fixture}"
        assert fixture['scope'] in valid_scopes, \
            f"Invalid scope '{fixture['scope']}' for fixture {fixture.get('fixture_name')}"


def test_migration_report_has_mock_analysis():
    """migration_report.json has mock_analysis section."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    assert 'mock_analysis' in report, "Missing 'mock_analysis' in report"
    mocks = report['mock_analysis']
    assert isinstance(mocks, list), "mock_analysis is not a list"
    assert len(mocks) >= 3, f"mock_analysis has only {len(mocks)} entries, need >= 3"


def test_mock_analysis_all_preserved():
    """All mock_analysis entries show preserved=true."""
    with open(REPORT_FILE, 'r') as f:
        report = json.load(f)
    for mock in report.get('mock_analysis', []):
        assert mock.get('preserved') is True, \
            f"Mock not preserved: {mock.get('patch_target')}"


def test_import_hygiene_no_unittest_import():
    """Migrated tests do not import unittest (except unittest.mock)."""
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        tree = _ast_parse_safe(source)
        if tree is None:
            continue
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    assert alias.name != 'unittest', \
                        f"{filepath}: imports unittest directly"
            if isinstance(node, ast.ImportFrom):
                if node.module == 'unittest':
                    # Only unittest.mock is allowed
                    for alias in node.names:
                        assert alias.name == 'mock' or alias.name.startswith('mock'), \
                            f"{filepath}: imports from unittest (not mock): {alias.name}"
                if node.module and node.module == 'unittest' and not any(
                    a.name in ('mock', 'Mock', 'patch', 'MagicMock') for a in node.names
                ):
                    # Check if it's importing TestCase or other unittest items
                    non_mock = [a.name for a in node.names
                               if a.name not in ('mock', 'Mock', 'patch', 'MagicMock')]
                    assert len(non_mock) == 0, \
                        f"{filepath}: imports non-mock items from unittest: {non_mock}"


def test_caplog_fixture_used():
    """assertLogs migrated to caplog fixture in test_error_handling.py."""
    filepath = os.path.join(TESTS_PYTEST_DIR, "integration", "test_error_handling.py")
    if os.path.isfile(filepath):
        source = _read_source(filepath)
        assert 'caplog' in source, \
            "test_error_handling.py: assertLogs not migrated to caplog fixture"
        assert 'assertLogs' not in source, \
            "test_error_handling.py: still contains assertLogs"


def test_original_tests_not_modified():
    """Original tests/ directory files are not modified."""
    if not ORIGINAL_TESTS_CHECKSUMS:
        return  # Skip if checksums weren't captured
    current_checksums = get_file_checksums(TESTS_DIR)
    for relpath, original_hash in ORIGINAL_TESTS_CHECKSUMS.items():
        assert relpath in current_checksums, f"Original test file deleted: {relpath}"
        assert current_checksums[relpath] == original_hash, \
            f"Original test file modified: {relpath}"


def test_dataproc_not_modified():
    """dataproc/ directory files are not modified."""
    if not ORIGINAL_DATAPROC_CHECKSUMS:
        return
    current_checksums = get_file_checksums(DATAPROC_DIR)
    for relpath, original_hash in ORIGINAL_DATAPROC_CHECKSUMS.items():
        assert relpath in current_checksums, f"dataproc file deleted: {relpath}"
        assert current_checksums[relpath] == original_hash, \
            f"dataproc file modified: {relpath}"


def test_original_tests_pass():
    """Original unittest test suite still passes."""
    result = subprocess.run(
        ['python3', '-m', 'pytest', 'tests/', '--tb=short', '-q'],
        capture_output=True, text=True, cwd=BASE_DIR, timeout=120
    )
    assert result.returncode == 0, \
        f"Original tests failed:\n{result.stdout}\n{result.stderr}"


def test_migrated_tests_pass():
    """Migrated pytest test suite passes."""
    result = subprocess.run(
        ['python3', '-m', 'pytest', 'tests_pytest/', '--tb=short', '-q'],
        capture_output=True, text=True, cwd=BASE_DIR, timeout=120
    )
    assert result.returncode == 0, \
        f"Migrated tests failed:\n{result.stdout}\n{result.stderr}"


def test_edge_cases_parametrized():
    """Edge case tests from load_tests are parametrized in migrated suite."""
    filepath = os.path.join(TESTS_PYTEST_DIR, "integration", "test_edge_cases.py")
    if not os.path.isfile(filepath):
        # Check conftest
        filepath = os.path.join(TESTS_PYTEST_DIR, "integration", "conftest.py")
    if os.path.isfile(filepath):
        source = _read_source(filepath)
        # Should have parametrize or explicit test functions for each edge case
        assert 'parametrize' in source or source.count('def test_') >= 10, \
            "Edge cases not properly migrated — need parametrize or individual test functions"


def test_verify_migration_no_eval():
    """verify_migration.py does not use eval(), exec(), or os.system()."""
    source = _read_source(VERIFY_SCRIPT)
    # Check for dangerous calls (not in comments/strings)
    lines = source.split('\n')
    for i, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith('#'):
            continue
        if re.search(r'(?<![_a-zA-Z])eval\s*\(', stripped):
            assert False, f"verify_migration.py line {i}: uses eval()"
        if re.search(r'(?<![_a-zA-Z])exec\s*\(', stripped):
            assert False, f"verify_migration.py line {i}: uses exec()"
        if 'os.system(' in stripped:
            assert False, f"verify_migration.py line {i}: uses os.system()"


def test_verify_migration_has_docstring():
    """verify_migration.py has module-level docstring."""
    source = _read_source(VERIFY_SCRIPT)
    tree = _ast_parse_safe(source)
    if tree:
        docstring = ast.get_docstring(tree)
        assert docstring is not None, "verify_migration.py has no module-level docstring"


def test_xfail_strict_true():
    """@pytest.mark.xfail uses strict=True for expectedFailure migration."""
    found_xfail = False
    for filepath in _find_py_files(TESTS_PYTEST_DIR):
        source = _read_source(filepath)
        if 'xfail' in source:
            found_xfail = True
            # Check for strict=True
            assert 'strict=True' in source or 'strict = True' in source, \
                f"{filepath}: xfail missing strict=True"
    assert found_xfail, "No xfail markers found"


def test_fixture_scope_setup_is_function():
    """Fixtures migrated from setUp use function scope (default)."""
    # Check that setUp-derived fixtures don't have scope='module' or scope='session'
    test_loader = os.path.join(TESTS_PYTEST_DIR, "unit", "test_loader.py")
    if os.path.isfile(test_loader):
        source = _read_source(test_loader)
        tree = _ast_parse_safe(source)
        if tree:
            for node in ast.walk(tree):
                if isinstance(node, ast.FunctionDef):
                    for dec in node.decorator_list:
                        dec_str = ast.unparse(dec) if hasattr(ast, 'unparse') else ""
                        if 'fixture' in dec_str:
                            # setUp fixtures should be function scope
                            if 'scope' in dec_str:
                                assert 'function' in dec_str, \
                                    f"setUp-derived fixture should be function scope: {dec_str}"


def test_setUpClass_fixture_is_class_or_module_scope():
    """Fixtures from setUpClass use class or module scope."""
    test_transformer = os.path.join(TESTS_PYTEST_DIR, "unit", "test_transformer.py")
    conftest_paths = [
        os.path.join(TESTS_PYTEST_DIR, "conftest.py"),
        os.path.join(TESTS_PYTEST_DIR, "unit", "conftest.py"),
    ]
    found_class_scope = False
    all_paths = [test_transformer] + conftest_paths
    for filepath in all_paths:
        if not os.path.isfile(filepath):
            continue
        source = _read_source(filepath)
        if "scope='class'" in source or 'scope="class"' in source or \
           "scope='module'" in source or 'scope="module"' in source:
            found_class_scope = True
    assert found_class_scope, \
        "No class/module-scoped fixture found for setUpClass migration"


# ============================================================
# Main runner
# ============================================================

if __name__ == '__main__':
    test_functions = [
        v for k, v in sorted(globals().items())
        if k.startswith('test_') and callable(v)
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
            errors.append(f"  FAIL: {name}: {e}")
            print(f"  FAIL: {name}: {e}")
        except Exception as e:
            failed += 1
            errors.append(f"  ERROR: {name}: {type(e).__name__}: {e}")
            print(f"  ERROR: {name}: {type(e).__name__}: {e}")

    total = passed + failed
    print(f"\n{'='*60}")
    print(f"Results: {passed}/{total} passed, {failed} failed")
    print(f"{'='*60}")

    if errors:
        print("\nFailures:")
        for e in errors:
            print(e)

    sys.exit(0 if failed == 0 else 1)
