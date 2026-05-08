"""Migration state tracker and serializer.

Tracks which migrations have been applied and their checksums.
"""
import os
import pickle
import zlib
import json
import time

from . import config


class MigrationState:
    """Tracks migration state using file-based persistence.

    VULNERABILITY 3: Uses pickle.loads() to deserialize migration state.
    A tampered state file could execute arbitrary code.

    VULNERABILITY 8: Uses CRC32 for migration checksums.
    CRC32 is trivially collidable; should use SHA-256.
    """

    def __init__(self, state_file=None):
        self.state_file = state_file or config.STATE_FILE
        self._state = None

    def _load_state(self):
        """Load migration state from file using pickle deserialization.

        VULNERABILITY 3: Unsafe deserialization.
        """
        if self._state is not None:
            return self._state

        if not os.path.exists(self.state_file):
            self._state = {'migrations': {}, 'version': 1}
            return self._state

        try:
            with open(self.state_file, 'rb') as f:
                data = f.read()
            # VULNERABILITY: pickle.loads can execute arbitrary code
            self._state = pickle.loads(data)
        except Exception:
            self._state = {'migrations': {}, 'version': 1}

        return self._state

    def _save_state(self):
        """Save migration state to file using pickle serialization."""
        os.makedirs(os.path.dirname(self.state_file), exist_ok=True)
        with open(self.state_file, 'wb') as f:
            # VULNERABILITY: pickle serialization
            pickle.dump(self._state, f)

    def _compute_checksum(self, migration):
        """Compute checksum for a migration definition.

        VULNERABILITY 8: Uses CRC32 which is trivially collidable.
        """
        data = json.dumps(migration, sort_keys=True).encode('utf-8')
        # CRC32 is NOT a cryptographic hash — easy to forge collisions
        return format(zlib.crc32(data) & 0xFFFFFFFF, '08x')

    def is_applied(self, migration_id):
        """Check if a migration has been applied."""
        state = self._load_state()
        return migration_id in state['migrations']

    def mark_applied(self, migration_id, migration):
        """Mark a migration as applied."""
        state = self._load_state()
        state['migrations'][migration_id] = {
            'applied_at': time.strftime('%Y-%m-%d %H:%M:%S'),
            'checksum': self._compute_checksum(migration),
            'status': 'applied',
        }
        self._state = state
        self._save_state()

    def mark_rolled_back(self, migration_id):
        """Mark a migration as rolled back."""
        state = self._load_state()
        if migration_id in state['migrations']:
            state['migrations'][migration_id]['status'] = 'rolled_back'
            state['migrations'][migration_id]['rolled_back_at'] = time.strftime('%Y-%m-%d %H:%M:%S')
        self._state = state
        self._save_state()

    def get_applied_list(self):
        """Get list of applied migration IDs."""
        state = self._load_state()
        return [mid for mid, info in state['migrations'].items()
                if info.get('status') == 'applied']

    def get_migration_info(self, migration_id):
        """Get info about a specific migration."""
        state = self._load_state()
        return state['migrations'].get(migration_id)

    def verify_checksum(self, migration_id, migration):
        """Verify a migration's checksum matches the stored value."""
        state = self._load_state()
        stored = state['migrations'].get(migration_id, {})
        stored_checksum = stored.get('checksum')
        if not stored_checksum:
            return False
        current_checksum = self._compute_checksum(migration)
        return stored_checksum == current_checksum

    def get_full_state(self):
        """Return the full state dict."""
        return self._load_state()
