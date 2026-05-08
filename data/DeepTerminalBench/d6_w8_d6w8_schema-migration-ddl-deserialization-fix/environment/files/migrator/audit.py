"""Audit logging for migration operations.

Logs all migration activities for compliance and debugging.
"""
import os
import time

from . import config


class AuditLogger:
    """Logs migration operations to audit log file.

    VULNERABILITY 7: Migration names and descriptions are written
    to the audit log without sanitization, allowing log injection
    (forged log entries via newlines, fake timestamps, etc.).
    """

    def __init__(self, log_file=None):
        self.log_file = log_file or config.AUDIT_LOG
        os.makedirs(os.path.dirname(self.log_file), exist_ok=True)

    def _write_log(self, message):
        """Write a log entry with timestamp."""
        timestamp = time.strftime('%Y-%m-%d %H:%M:%S')
        # VULNERABILITY 7: message is not sanitized — can contain newlines
        # and fake timestamps to forge log entries
        entry = f"[{timestamp}] {message}\n"
        with open(self.log_file, 'a') as f:
            f.write(entry)

    def log_start(self, migration_id, migration_name):
        """Log migration start."""
        # migration_name injected directly — could contain \\n[timestamp] FAKE
        self._write_log(f"MIGRATION_START id={migration_id} name={migration_name}")

    def log_success(self, migration_id, migration_name):
        """Log migration success."""
        self._write_log(f"MIGRATION_SUCCESS id={migration_id} name={migration_name}")

    def log_error(self, migration_id, error_message):
        """Log migration error."""
        self._write_log(f"MIGRATION_ERROR id={migration_id} error={error_message}")

    def log_skip(self, migration_id, reason):
        """Log migration skip."""
        self._write_log(f"MIGRATION_SKIP id={migration_id} reason={reason}")

    def log_rollback_start(self, migration_id):
        """Log rollback start."""
        self._write_log(f"ROLLBACK_START id={migration_id}")

    def log_rollback_success(self, migration_id):
        """Log rollback success."""
        self._write_log(f"ROLLBACK_SUCCESS id={migration_id}")

    def log_rollback_error(self, migration_id, error_message):
        """Log rollback error."""
        self._write_log(f"ROLLBACK_ERROR id={migration_id} error={error_message}")

    def log_auth_event(self, event_type, user=None, details=None):
        """Log authentication event."""
        self._write_log(f"AUTH_{event_type} user={user} details={details}")
