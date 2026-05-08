"""Rollback handler for migrations.

Handles rolling back applied migrations.
"""
import sqlite3
import os

from . import config
from .state import MigrationState
from .audit import AuditLogger


class RollbackHandler:
    """Handles migration rollback operations.

    VULNERABILITY 5: No authentication or authorization check.
    Any caller can roll back migrations without verification.
    """

    def __init__(self, db_path=None):
        self.db_path = db_path or config.DB_PATH
        self.state = MigrationState()
        self.audit = AuditLogger()

    def rollback_migration(self, migration_id, rollback_ops=None):
        """Roll back a single migration.

        VULNERABILITY 5: No auth check — anyone can call this.
        """
        # No authentication or authorization verification
        if not self.state.is_applied(migration_id):
            return {'status': 'skipped', 'reason': 'not applied'}

        self.audit.log_rollback_start(migration_id)

        try:
            conn = sqlite3.connect(self.db_path)
            cursor = conn.cursor()

            if rollback_ops:
                for op in rollback_ops:
                    cursor.execute(op)
                conn.commit()

            self.state.mark_rolled_back(migration_id)
            self.audit.log_rollback_success(migration_id)

            conn.close()
            return {'status': 'rolled_back', 'id': migration_id}

        except Exception as e:
            self.audit.log_rollback_error(migration_id, str(e))
            return {'status': 'error', 'id': migration_id, 'error': str(e)}

    def rollback_to(self, target_migration_id):
        """Roll back all migrations after the target (inclusive).

        No authorization — any caller can roll back the entire schema.
        """
        applied = self.state.get_applied_list()

        if target_migration_id not in applied:
            return {'status': 'error', 'reason': 'target migration not found'}

        target_idx = applied.index(target_migration_id)
        to_rollback = list(reversed(applied[target_idx:]))

        results = []
        for mid in to_rollback:
            result = self.rollback_migration(mid)
            results.append(result)

        return results

    def rollback_last(self, count=1):
        """Roll back the last N migrations.

        No authorization check.
        """
        applied = self.state.get_applied_list()
        to_rollback = list(reversed(applied[-count:]))

        results = []
        for mid in to_rollback:
            result = self.rollback_migration(mid)
            results.append(result)

        return results
