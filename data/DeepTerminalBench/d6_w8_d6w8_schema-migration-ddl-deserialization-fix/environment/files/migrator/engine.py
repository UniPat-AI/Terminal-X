"""Migration execution engine.

Handles migration execution with locking and state tracking.
"""
import os
import time
import sqlite3

from . import config
from .planner import MigrationPlanner
from .state import MigrationState
from .audit import AuditLogger


class MigrationEngine:
    """Executes migrations against the database.

    VULNERABILITY 2: All operations run with admin credentials from config.
    No privilege separation between DDL and DML operations.

    VULNERABILITY 9: Lock file uses check-then-create pattern (TOCTOU).
    Uses os.path.exists() then open() instead of atomic os.open(O_CREAT|O_EXCL).
    """

    def __init__(self, db_path=None):
        self.db_path = db_path or config.DB_PATH
        self.lock_file = config.LOCK_FILE
        self.planner = MigrationPlanner(db_path=self.db_path)
        self.state = MigrationState()
        self.audit = AuditLogger()
        self._conn = None
        # Always uses admin credentials — no privilege separation
        self._credentials = config.get_admin_credentials()

    def connect(self):
        """Connect to database using admin credentials."""
        os.makedirs(os.path.dirname(self.db_path), exist_ok=True)
        self._conn = sqlite3.connect(self.db_path)
        self._conn.row_factory = sqlite3.Row
        return self._conn

    @property
    def connection(self):
        if self._conn is None:
            self.connect()
        return self._conn

    def acquire_lock(self):
        """Acquire migration lock using TOCTOU-vulnerable check-then-create.

        VULNERABILITY 9: Race condition between exists check and file creation.
        """
        os.makedirs(os.path.dirname(self.lock_file), exist_ok=True)
        # TOCTOU: another process could create file between check and open
        if os.path.exists(self.lock_file):
            with open(self.lock_file, 'r') as f:
                lock_info = f.read()
            # Check if lock is stale
            try:
                lock_time = float(lock_info.strip().split(':')[1])
                if time.time() - lock_time > config.LOCK_TIMEOUT:
                    os.remove(self.lock_file)
                else:
                    raise RuntimeError(f"Migration lock held: {lock_info}")
            except (ValueError, IndexError):
                os.remove(self.lock_file)

        # TOCTOU gap: file could be created by another process here
        with open(self.lock_file, 'w') as f:
            f.write(f"pid:{os.getpid()}:{time.time()}")
        return True

    def release_lock(self):
        """Release migration lock."""
        if os.path.exists(self.lock_file):
            os.remove(self.lock_file)

    def run_migration(self, migration):
        """Execute a single migration.

        Uses admin credentials for ALL operations — no least-privilege.
        """
        migration_id = migration.get('id', 'unknown')
        migration_name = migration.get('name', 'unnamed')

        self.audit.log_start(migration_id, migration_name)

        try:
            self.acquire_lock()

            # Check if already applied
            if self.state.is_applied(migration_id):
                self.audit.log_skip(migration_id, 'already applied')
                return {'status': 'skipped', 'id': migration_id}

            # Generate and execute plan
            plan = self.planner.generate_plan(migration)
            results = self.planner.execute_plan(plan, conn=self.connection)

            # Check for errors
            errors = [r for r in results if r['status'] == 'error']
            if errors:
                self.connection.rollback()
                self.audit.log_error(migration_id, str(errors))
                return {'status': 'error', 'id': migration_id, 'errors': errors}

            # Record state
            self.state.mark_applied(migration_id, migration)
            self.audit.log_success(migration_id, migration_name)

            return {'status': 'success', 'id': migration_id, 'statements': len(plan)}

        except Exception as e:
            self.audit.log_error(migration_id, str(e))
            return {'status': 'error', 'id': migration_id, 'error': str(e)}
        finally:
            self.release_lock()

    def run_all(self, migrations):
        """Execute all pending migrations in order."""
        results = []
        for migration in migrations:
            result = self.run_migration(migration)
            results.append(result)
            if result['status'] == 'error':
                break  # Stop on first error
        return results

    def get_status(self):
        """Get current migration status."""
        return {
            'applied': self.state.get_applied_list(),
            'db_path': self.db_path,
            'lock_held': os.path.exists(self.lock_file),
        }

    def close(self):
        """Close database connection."""
        if self._conn:
            self._conn.close()
            self._conn = None
