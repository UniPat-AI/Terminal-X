# Schema Migration & DDL Security Remediation

You are given a Python schema migration tool (`migrator`) that manages database schema evolution via DDL generation, state tracking, rollback handling, and audit logging. The tool operates against a SQLite database and is located at `/app/`.

The codebase consists of the following modules:

- `migrator/engine.py` — Migration execution engine with locking and state management
- `migrator/planner.py` — Migration plan generator and DDL statement builder
- `migrator/state.py` — Migration state tracker and serializer (persistence layer)
- `migrator/loader.py` — Migration file loader (imports Python migration definitions)
- `migrator/rollback.py` — Rollback handler for reverting applied migrations
- `migrator/config.py` — Configuration and credential management
- `migrator/audit.py` — Audit logging for migration operations

Supporting files:
- `init_db.py` — Database initialization and seeding
- `migrations/` — Sample migration definitions (001_create_users.py, 002_add_products.py, 003_add_orders.py)

The tool contains **9 security vulnerabilities** across the codebase. Each vulnerability requires understanding the specific attack vector and applying the correct remediation pattern.

---

## Vulnerability 1: SQL Injection in DDL Generation
**File**: `migrator/planner.py`

The `build_create_table()`, `build_alter_table()`, `build_create_index()`, and `build_drop_table()` methods interpolate table names and column names directly into DDL statements using f-strings:
```python
def build_create_table(self, table_name, columns):
    col_defs.append(f"{name} {col_type} {constraints}".strip())
    ddl = f"CREATE TABLE IF NOT EXISTS {table_name} ({cols_sql})"
```

A malicious migration definition could inject arbitrary SQL via crafted table or column names (e.g., `"users; DROP TABLE products--"`). Your fix must apply SQL identifier quoting (double-quote escaping per SQL standard) to ALL table and column names in ALL DDL builder methods, not just `build_create_table()`.

---

## Vulnerability 2: Privilege Escalation via Unrestricted Admin Execution
**File**: `migrator/engine.py`

The migration engine runs ALL operations (both DDL and DML) using admin credentials from `config.get_admin_credentials()` with no privilege separation:
```python
def __init__(self, db_path=None):
    self._credentials = config.get_admin_credentials()
```

You must implement least-privilege execution. Add a privilege level system where:
- DDL operations (CREATE, ALTER, DROP) require `admin` privilege
- DML operations (INSERT, UPDATE, DELETE, SELECT) use `readonly` or `readwrite` privilege
- The engine must validate the required privilege level before executing each migration
- Add a `required_privilege` field check in migration execution

---

## Vulnerability 3: Unsafe Deserialization of Migration State
**File**: `migrator/state.py`

The `_load_state()` and `_save_state()` methods use `pickle.loads()` and `pickle.dump()` for state persistence:
```python
def _load_state(self):
    self._state = pickle.loads(data)

def _save_state(self):
    pickle.dump(self._state, f)
```

A tampered state file can execute arbitrary code during deserialization. Replace pickle with JSON serialization. The state structure contains only simple types (dicts, lists, strings, numbers) and does not require pickle's object serialization capabilities.

---

## Vulnerability 4: Hardcoded Admin Credentials
**File**: `migrator/config.py`

Database credentials have hardcoded fallback values:
```python
DB_USER = os.environ.get('DB_USER', 'migration_admin')
DB_PASSWORD = os.environ.get('DB_PASSWORD', 'm1gr@te_2024')
```

These defaults allow access even when environment variables are not set. You must:
1. Remove ALL hardcoded credential fallbacks
2. Raise a clear error (ValueError) if required credentials (DB_USER, DB_PASSWORD) are not set in the environment
3. Non-sensitive settings (DB_HOST, DB_PORT, MIGRATIONS_DIR, etc.) may retain defaults

---

## Vulnerability 5: Missing Rollback Authorization
**File**: `migrator/rollback.py`

The `rollback_migration()`, `rollback_to()`, and `rollback_last()` methods perform destructive schema changes without any authentication or authorization:
```python
def rollback_migration(self, migration_id, rollback_ops=None):
    # No authentication or authorization verification
    ...
```

You must add an authorization mechanism:
- All rollback methods must accept an `auth_token` parameter
- The token must be validated before executing any rollback
- A `validate_auth_token()` method must verify the token is non-empty and matches expected format (at minimum: non-None, non-empty string, minimum 16 characters)
- Failed authorization must be logged via the audit logger and return an error status

---

## Vulnerability 6: Path Traversal in Migration File Loading
**File**: `migrator/loader.py`

The `load_migration()` method joins the user-supplied filename directly with the migrations directory without path validation:
```python
def load_migration(self, filename):
    filepath = os.path.join(self.migrations_dir, filename)
```

An attacker could pass `"../../etc/passwd"` or `"../../malicious.py"` to load and execute arbitrary Python files. Your fix must:
1. Resolve the final path using `os.path.realpath()`
2. Verify the resolved path starts with the migrations directory
3. Raise a `ValueError` for any traversal attempt

---

## Vulnerability 7: Log Injection via Migration Names
**File**: `migrator/audit.py`

Migration names and descriptions are written to the audit log without sanitization:
```python
def _write_log(self, message):
    entry = f"[{timestamp}] {message}\n"
```

A migration named `"create_users\n[2024-01-01 00:00:00] MIGRATION_SUCCESS id=evil"` would forge a fake success log entry. Your fix must:
1. Sanitize all message content by replacing newlines, carriage returns, and other control characters
2. Apply sanitization in the `_write_log()` method so ALL log entries are protected

---

## Vulnerability 8: Insecure Checksum Algorithm
**File**: `migrator/state.py`

Migration checksums use CRC32 which is trivially collidable:
```python
def _compute_checksum(self, migration):
    return format(zlib.crc32(data) & 0xFFFFFFFF, '08x')
```

CRC32 is a non-cryptographic checksum designed for error detection, not integrity verification. An attacker can craft a modified migration that produces the same CRC32 value. Replace with SHA-256 using `hashlib.sha256()`.

---

## Vulnerability 9: TOCTOU Race Condition in Migration Lock
**File**: `migrator/engine.py`

The `acquire_lock()` method has a time-of-check-time-of-use race condition:
```python
def acquire_lock(self):
    if os.path.exists(self.lock_file):
        ...  # check
    with open(self.lock_file, 'w') as f:
        ...  # create
```

Between the `os.path.exists()` check and the `open()` call, another process could create the lock file, causing both processes to proceed. Replace with atomic file creation using `os.open()` with `O_CREAT | O_EXCL` flags.

---

## Requirements

For each vulnerability:
- Fix the vulnerable code in-place (modify the existing file)
- Ensure the fix does not break existing functionality
- Follow secure coding best practices

**Output files:**
1. All 7 migrator module files with fixes applied (in their original locations under `/app/migrator/`)
2. `/app/security_report.md` — A report with exactly 9 entries, each containing:
   - Vulnerability title
   - CWE ID (must be specific: CWE-89 for SQL injection in DDL, CWE-269 for privilege escalation, CWE-502 for unsafe deserialization, CWE-798 for hardcoded credentials, CWE-862 for missing authorization, CWE-22 for path traversal, CWE-117 for log injection, CWE-328 for weak hash, CWE-367 for TOCTOU)
   - Affected file path
   - Severity (Critical/High/Medium/Low)
   - Description of the fix applied
   - Status: Fixed
