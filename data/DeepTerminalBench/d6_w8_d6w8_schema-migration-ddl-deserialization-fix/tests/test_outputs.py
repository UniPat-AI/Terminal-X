"""Test suite for Schema Migration & DDL Security Remediation task."""
import ast
import os
import re
import sys


def get_non_comment_lines(filepath):
    """Read file and return lines that are not comments or inside docstrings."""
    with open(filepath, 'r') as f:
        source = f.read()
    lines = []
    in_docstring = False
    docstring_char = None
    for line in source.split('\n'):
        stripped = line.strip()
        if in_docstring:
            if docstring_char in stripped:
                in_docstring = False
            continue
        if stripped.startswith('#'):
            continue
        if stripped.startswith('"""') or stripped.startswith("'''"):
            dc = stripped[:3]
            if stripped.count(dc) == 1:
                in_docstring = True
                docstring_char = dc
            continue
        lines.append(line)
    return '\n'.join(lines)


def read_source(filepath):
    """Read a source file."""
    with open(filepath, 'r') as f:
        return f.read()


# ============================================================
# Vulnerability 1: SQL Injection in DDL Generation (R01, R02)
# ============================================================

def test_planner_uses_identifier_quoting():
    """R01: planner.py must use SQL identifier quoting for table/column names."""
    src = get_non_comment_lines('/app/migrator/planner.py')
    has_quoting = any(p in src for p in [
        'quote_identifier', 'quote_ident', '_quote_id',
        '.replace(\'"\'', "replace('\"'", '""',
        'escape_identifier', 'sanitize_identifier',
    ])
    has_allowlist = any(p in src for p in [
        'VALID_IDENTIFIERS', 'ALLOWED_IDENTIFIERS', 'valid_name',
    ])
    assert has_quoting or has_allowlist, \
        "planner.py has no identifier quoting or validation mechanism"


def test_planner_no_raw_fstring_table():
    """R01: planner.py build_create_table must not use raw f-string for table name."""
    src = get_non_comment_lines('/app/migrator/planner.py')
    # Check that raw unquoted table interpolation is gone
    raw_patterns = [
        'f"CREATE TABLE IF NOT EXISTS {table_name}',
        'f"ALTER TABLE {table_name}',
        'f"DROP TABLE IF EXISTS {table_name}',
        'f"CREATE INDEX IF NOT EXISTS {index_name}',
    ]
    for pattern in raw_patterns:
        assert pattern not in src, \
            f"planner.py still uses raw f-string: {pattern}"


def test_planner_no_raw_fstring_column():
    """R02: planner.py must not assign column name directly from col dict and use in f-string."""
    src = get_non_comment_lines('/app/migrator/planner.py')
    # The vulnerable pattern assigns raw name then uses it in f-string:
    #   name = col['name']
    #   f"{name} {col_type}"
    # Fixed code should quote the name before use
    import re
    # Check that col['name'] is not used directly without quoting
    lines = src.split('\n')
    for i, line in enumerate(lines):
        stripped = line.strip()
        # Vulnerable: name = col['name'] without quoting
        if re.match(r"name\s*=\s*col\[.name.\]", stripped):
            assert False, "planner.py assigns column name directly without quoting: " + stripped


def test_planner_quotes_in_all_ddl_methods():
    """R02: All DDL builder methods must use quoting."""
    src = get_non_comment_lines('/app/migrator/planner.py')
    # Count how many DDL methods reference the quoting mechanism
    ddl_methods = ['build_create_table', 'build_alter_table', 'build_create_index', 'build_drop_table']
    methods_with_quoting = 0
    for method in ddl_methods:
        # Find the method body
        idx = src.find(f'def {method}')
        if idx == -1:
            continue
        # Find next method or end
        next_def = src.find('\n    def ', idx + 1)
        if next_def == -1:
            method_body = src[idx:]
        else:
            method_body = src[idx:next_def]
        if any(p in method_body for p in ['quote_identifier', 'quote_ident', '_quote',
                                           'sanitize', 'validate_identifier', 'escape']):
            methods_with_quoting += 1
    assert methods_with_quoting >= 3, \
        f"Only {methods_with_quoting}/4 DDL methods use identifier quoting (need >= 3)"


# ============================================================
# Vulnerability 2: Privilege Escalation (R03, R04)
# ============================================================

def test_engine_has_privilege_system():
    """R03: engine.py must implement privilege-level checking."""
    src = get_non_comment_lines('/app/migrator/engine.py')
    has_privilege = any(p in src for p in [
        'privilege', 'PRIVILEGE', 'permission', 'PERMISSION',
        'required_privilege', 'access_level', 'role',
    ])
    assert has_privilege, "engine.py has no privilege separation mechanism"


def test_engine_no_universal_admin():
    """R04: engine.py must not use admin credentials for all operations."""
    src = get_non_comment_lines('/app/migrator/engine.py')
    # The original pattern stores admin creds and uses them for everything
    has_separation = any(p in src for p in [
        'admin', 'readonly', 'readwrite', 'ddl', 'dml',
        'privilege_level', 'required_privilege',
    ])
    assert has_separation, "engine.py has no privilege separation"


# ============================================================
# Vulnerability 3: Unsafe Deserialization (R05, R06)
# ============================================================

def test_state_no_pickle():
    """R05: state.py must NOT use pickle for deserialization."""
    src = get_non_comment_lines('/app/migrator/state.py')
    assert 'pickle.loads' not in src, "state.py still uses pickle.loads()"
    assert 'pickle.load(' not in src, "state.py still uses pickle.load()"
    assert 'pickle.dump' not in src, "state.py still uses pickle.dump()"


def test_state_uses_json():
    """R05: state.py must use JSON for serialization."""
    src = get_non_comment_lines('/app/migrator/state.py')
    has_json = 'json.loads' in src or 'json.load(' in src or 'json.dump' in src
    assert has_json, "state.py does not use JSON serialization"


def test_state_no_pickle_import():
    """R06: state.py should not import pickle at all."""
    src = get_non_comment_lines('/app/migrator/state.py')
    assert 'import pickle' not in src, "state.py still imports pickle module"


# ============================================================
# Vulnerability 4: Hardcoded Credentials (R07, R08)
# ============================================================

def test_config_no_hardcoded_password():
    """R07: config.py must not contain hardcoded password."""
    src = get_non_comment_lines('/app/migrator/config.py')
    assert 'm1gr@te_2024' not in src, "config.py still contains hardcoded password 'm1gr@te_2024'"


def test_config_no_hardcoded_username():
    """R07: config.py must not contain hardcoded admin username as default."""
    src = get_non_comment_lines('/app/migrator/config.py')
    # Check that 'migration_admin' is not used as a fallback default
    has_hardcoded_default = re.search(r"os\.environ\.get\([^)]*['\"]migration_admin['\"]", src)
    assert not has_hardcoded_default, \
        "config.py still uses 'migration_admin' as fallback default"


def test_config_raises_on_missing_creds():
    """R08: config.py must raise error when DB_USER or DB_PASSWORD env vars are missing."""
    src = get_non_comment_lines('/app/migrator/config.py')
    has_error_raising = any(p in src for p in [
        'raise ValueError', 'raise RuntimeError', 'raise ConfigError',
        'raise EnvironmentError', 'raise KeyError', 'raise Exception',
    ])
    assert has_error_raising, "config.py does not raise error for missing credentials"


# ============================================================
# Vulnerability 5: Missing Rollback Authorization (R09, R10)
# ============================================================

def test_rollback_requires_auth_token():
    """R09: rollback.py methods must accept and validate auth_token parameter."""
    src = get_non_comment_lines('/app/migrator/rollback.py')
    # All three rollback methods must have auth_token parameter
    assert 'auth_token' in src, "rollback.py has no auth_token parameter"
    # Check that validation exists
    has_validation = any(p in src for p in [
        'validate_auth', 'verify_auth', 'check_auth',
        'validate_token', 'verify_token', 'check_token',
        'len(auth_token)', 'not auth_token',
    ])
    assert has_validation, "rollback.py has no auth token validation"


def test_rollback_logs_auth_failure():
    """R10: rollback.py must log failed authorization attempts."""
    src = get_non_comment_lines('/app/migrator/rollback.py')
    has_auth_logging = any(p in src for p in [
        'log_auth', 'AUTH_FAIL', 'auth_fail', 'unauthorized',
        'UNAUTHORIZED', 'authorization_failed', 'log_error',
    ])
    assert has_auth_logging, "rollback.py does not log authorization failures"


def test_rollback_all_methods_check_auth():
    """R09: ALL rollback methods must check authorization."""
    src = get_non_comment_lines('/app/migrator/rollback.py')
    methods = ['rollback_migration', 'rollback_to', 'rollback_last']
    methods_with_auth = 0
    for method in methods:
        idx = src.find(f'def {method}')
        if idx == -1:
            continue
        next_def = src.find('\n    def ', idx + 1)
        if next_def == -1:
            body = src[idx:]
        else:
            body = src[idx:next_def]
        if 'auth_token' in body:
            methods_with_auth += 1
    assert methods_with_auth >= 3, \
        f"Only {methods_with_auth}/3 rollback methods check authorization (need all 3)"


# ============================================================
# Vulnerability 6: Path Traversal (R11, R12)
# ============================================================

def test_loader_validates_path():
    """R11: loader.py must validate resolved path is within migrations directory."""
    src = get_non_comment_lines('/app/migrator/loader.py')
    has_path_validation = any(p in src for p in [
        'realpath', 'abspath', 'resolve',
    ])
    assert has_path_validation, "loader.py does not resolve/validate file paths"


def test_loader_blocks_traversal():
    """R12: loader.py must block path traversal attempts."""
    src = get_non_comment_lines('/app/migrator/loader.py')
    has_traversal_check = any(p in src for p in [
        'startswith', 'is_relative_to',
        'ValueError', 'SecurityError',
        'traversal', 'outside',
    ])
    assert has_traversal_check, "loader.py has no path traversal prevention"


def test_loader_rejects_dotdot():
    """R12: loader.py must reject filenames containing '..'."""
    src = get_non_comment_lines('/app/migrator/loader.py')
    has_dotdot_check = any(p in src for p in [
        "'..'", '".."', 'os.pardir',
    ]) or ('startswith' in src and 'realpath' in src)
    assert has_dotdot_check, "loader.py has no explicit '..' rejection"


# ============================================================
# Vulnerability 7: Log Injection (R13, R14)
# ============================================================

def test_audit_sanitizes_messages():
    """R13: audit.py must sanitize log messages to prevent injection."""
    src = get_non_comment_lines('/app/migrator/audit.py')
    has_sanitization = any(p in src for p in [
        'replace', 'sanitize', 'strip', 'escape',
        'encode', 'translate', 're.sub',
    ])
    # Must be in _write_log or a sanitize function
    assert has_sanitization, "audit.py has no message sanitization"


def test_audit_removes_newlines():
    """R14: audit.py sanitization must handle newline characters."""
    src = get_non_comment_lines('/app/migrator/audit.py')
    handles_newlines = any(p in src for p in [
        "'\\n'", '"\\n"', "'\\r'", '"\\r"',
        'newline', 'control',
    ])
    assert handles_newlines, "audit.py does not handle newline characters"


# ============================================================
# Vulnerability 8: Insecure Checksum (R15, R16)
# ============================================================

def test_state_no_crc32():
    """R15: state.py must NOT use CRC32 for checksums."""
    src = get_non_comment_lines('/app/migrator/state.py')
    assert 'crc32' not in src.lower(), "state.py still uses CRC32"
    assert 'zlib.crc32' not in src, "state.py still uses zlib.crc32"


def test_state_uses_sha256():
    """R15: state.py must use SHA-256 for migration checksums."""
    src = get_non_comment_lines('/app/migrator/state.py')
    has_sha256 = any(p in src for p in [
        'hashlib.sha256', "hashlib.new('sha256')", 'sha256(',
    ])
    assert has_sha256, "state.py does not use SHA-256 for checksums"


def test_state_no_zlib_import():
    """R16: state.py should not import zlib for checksum purposes."""
    src = get_non_comment_lines('/app/migrator/state.py')
    assert 'import zlib' not in src, "state.py still imports zlib"


# ============================================================
# Vulnerability 9: TOCTOU Race Condition (R17, R18)
# ============================================================

def test_engine_atomic_lock():
    """R17: engine.py must use atomic lock file creation."""
    src = get_non_comment_lines('/app/migrator/engine.py')
    has_atomic = any(p in src for p in [
        'O_CREAT', 'O_EXCL', 'os.open(',
        'fcntl.flock', 'fcntl.lockf',
        'FileLock', 'filelock',
    ])
    assert has_atomic, "engine.py does not use atomic lock creation"


def test_engine_no_exists_then_open():
    """R18: engine.py acquire_lock must not use os.path.exists() then open() pattern."""
    src = get_non_comment_lines('/app/migrator/engine.py')
    # Find acquire_lock method
    idx = src.find('def acquire_lock')
    if idx == -1:
        assert False, "acquire_lock method not found"
    next_def = src.find('\n    def ', idx + 1)
    if next_def == -1:
        lock_body = src[idx:]
    else:
        lock_body = src[idx:next_def]
    # The TOCTOU pattern: exists check followed by open
    has_toctou = 'os.path.exists(self.lock_file)' in lock_body and \
                 "open(self.lock_file, 'w')" in lock_body
    assert not has_toctou, "acquire_lock still uses TOCTOU exists-then-open pattern"


# ============================================================
# Report Validation (R19, R20)
# ============================================================

def test_security_report_exists():
    """R19: security_report.md must exist."""
    assert os.path.exists('/app/security_report.md'), "security_report.md does not exist"


def test_security_report_has_9_entries():
    """R19: security_report.md must have exactly 9 vulnerability entries."""
    with open('/app/security_report.md', 'r') as f:
        content = f.read()
    vuln_count = len(re.findall(r'##\s+Vuln(?:erability)?\s+\d', content))
    assert vuln_count == 9, f"Report has {vuln_count} entries, expected 9"


def test_security_report_has_cwe_ids():
    """R20: Report must contain required CWE IDs."""
    with open('/app/security_report.md', 'r') as f:
        content = f.read()
    required_cwes = ['CWE-89', 'CWE-269', 'CWE-502', 'CWE-798', 'CWE-862', 'CWE-22', 'CWE-117', 'CWE-328', 'CWE-367']
    for cwe in required_cwes:
        assert cwe in content, f"Report missing {cwe}"


def test_security_report_has_severity():
    """R19: Each entry must have severity rating."""
    with open('/app/security_report.md', 'r') as f:
        content = f.read()
    severity_count = len(re.findall(r'Severity.*:.*(?:Critical|High|Medium|Low)', content, re.IGNORECASE))
    assert severity_count >= 9, f"Only {severity_count}/9 entries have severity ratings"


def test_security_report_all_fixed():
    """R19: All entries must have Fixed status."""
    with open('/app/security_report.md', 'r') as f:
        content = f.read()
    fixed_count = content.lower().count('fixed')
    assert fixed_count >= 9, f"Only {fixed_count} entries marked as Fixed"


# ============================================================
# Code Validity (R21)
# ============================================================

def test_all_files_syntactically_valid():
    """R21: All Python source files must be syntactically valid."""
    files = [
        '/app/migrator/__init__.py',
        '/app/migrator/engine.py',
        '/app/migrator/planner.py',
        '/app/migrator/state.py',
        '/app/migrator/loader.py',
        '/app/migrator/rollback.py',
        '/app/migrator/config.py',
        '/app/migrator/audit.py',
    ]
    for filepath in files:
        assert os.path.exists(filepath), f"{filepath} does not exist"
        with open(filepath, 'r') as f:
            source = f.read()
        try:
            ast.parse(source)
        except SyntaxError as e:
            assert False, f"SyntaxError in {filepath}: {e}"


# ============================================================
# Functional Tests (R22)
# ============================================================

def test_migration_engine_functional():
    """R22: Migration engine must remain functional after fixes."""
    sys.path.insert(0, '/app')
    os.environ.setdefault('DB_USER', 'test_admin')
    os.environ.setdefault('DB_PASSWORD', 'test_password_secure_123')

    try:
        from migrator.engine import MigrationEngine

        engine = MigrationEngine(db_path='/app/data/test_functional.db')
        engine.connect()

        # Test running a simple migration
        migration = {
            'id': 'test_001',
            'name': 'test_migration',
            'operations': [
                {
                    'type': 'create_table',
                    'table': 'test_table',
                    'columns': [
                        {'name': 'id', 'type': 'INTEGER', 'constraints': 'PRIMARY KEY'},
                        {'name': 'value', 'type': 'TEXT'},
                    ],
                }
            ],
        }

        result = engine.run_migration(migration)
        assert result['status'] in ('success', 'skipped'), \
            f"Migration failed: {result}"

        engine.close()
    except Exception as e:
        assert False, f"Migration engine functional test failed: {e}"


def test_state_persistence_functional():
    """R22: State persistence must work after pickle->JSON change."""
    sys.path.insert(0, '/app')
    os.environ.setdefault('DB_USER', 'test_admin')
    os.environ.setdefault('DB_PASSWORD', 'test_password_secure_123')

    try:
        from migrator.state import MigrationState
        import tempfile

        with tempfile.NamedTemporaryFile(suffix='.json', delete=False) as tmp:
            tmp_path = tmp.name

        state = MigrationState(state_file=tmp_path)
        state.mark_applied('func_test_001', {'id': 'func_test_001', 'name': 'test'})

        assert state.is_applied('func_test_001'), "State persistence: mark_applied/is_applied failed"

        # Reload from file
        state2 = MigrationState(state_file=tmp_path)
        state2._state = None  # Force reload
        assert state2.is_applied('func_test_001'), "State persistence: reload from file failed"

        os.unlink(tmp_path)
    except Exception as e:
        assert False, f"State persistence functional test failed: {e}"


def test_loader_functional():
    """R22: Migration loader must still load valid migrations."""
    sys.path.insert(0, '/app')
    os.environ.setdefault('DB_USER', 'test_admin')
    os.environ.setdefault('DB_PASSWORD', 'test_password_secure_123')

    try:
        from migrator.loader import MigrationLoader

        loader = MigrationLoader(migrations_dir='/app/migrations')
        migrations = loader.load_all()
        assert len(migrations) >= 3, f"Expected >= 3 migrations, got {len(migrations)}"
        assert migrations[0]['id'] == '001', f"First migration ID should be '001', got '{migrations[0]['id']}'"
    except Exception as e:
        assert False, f"Loader functional test failed: {e}"


def test_no_original_vulnerable_patterns():
    """Check that key vulnerable patterns are removed."""
    patterns_to_check = {
        '/app/migrator/state.py': ['pickle.loads', 'pickle.dump', 'zlib.crc32'],
        '/app/migrator/config.py': ["m1gr@te_2024"],
    }
    for filepath, patterns in patterns_to_check.items():
        src = get_non_comment_lines(filepath)
        for pattern in patterns:
            assert pattern not in src, \
                f"Vulnerable pattern '{pattern}' still present in {filepath}"


# ============================================================
# Main runner
# ============================================================

if __name__ == '__main__':
    test_functions = [v for k, v in sorted(globals().items()) if k.startswith('test_')]
    passed = 0
    failed = 0
    errors = []
    for test_fn in test_functions:
        try:
            test_fn()
            passed += 1
            print(f"  PASS: {test_fn.__name__}")
        except AssertionError as e:
            failed += 1
            errors.append(f"  FAIL: {test_fn.__name__}: {e}")
            print(f"  FAIL: {test_fn.__name__}: {e}")
        except Exception as e:
            failed += 1
            errors.append(f"  ERROR: {test_fn.__name__}: {e}")
            print(f"  ERROR: {test_fn.__name__}: {e}")

    print(f"\nResults: {passed} passed, {failed} failed out of {passed + failed}")
    if errors:
        print("\nFailures:")
        for err in errors:
            print(err)

    sys.exit(0 if failed == 0 else 1)
