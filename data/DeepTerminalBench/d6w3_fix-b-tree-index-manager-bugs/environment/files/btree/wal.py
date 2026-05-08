"""Write-Ahead Log for crash recovery.

Supports transaction begin/commit/abort with undo logging.

BUG-009: recover() replays ALL write records, including those from
aborted transactions. Should skip writes whose txn_id is in abort set.
"""

import json
import os
import time


class WriteAheadLog:
    """Simple WAL implementation with transaction support."""

    def __init__(self, path):
        self._path = path
        self._log_file = path
        self._active_txns = {}  # txn_id -> list of write records
        self._next_txn_id = 1
        self._entries = []

        if os.path.exists(path):
            self._load_entries()

    def _load_entries(self):
        """Load existing log entries."""
        self._entries = []
        try:
            with open(self._path, 'r') as f:
                for line in f:
                    line = line.strip()
                    if line:
                        entry = json.loads(line)
                        self._entries.append(entry)
                        # Track next txn_id
                        if 'txn_id' in entry:
                            self._next_txn_id = max(
                                self._next_txn_id, entry['txn_id'] + 1)
        except (json.JSONDecodeError, IOError):
            self._entries = []

    def begin_transaction(self):
        """Begin a new transaction, return txn_id."""
        txn_id = self._next_txn_id
        self._next_txn_id += 1
        self._active_txns[txn_id] = []
        self._append_entry({
            'type': 'BEGIN',
            'txn_id': txn_id,
            'timestamp': time.time()
        })
        return txn_id

    def append_write(self, txn_id, operation, key, old_value=None, new_value=None):
        """Append a write record to the log."""
        entry = {
            'type': 'WRITE',
            'txn_id': txn_id,
            'operation': operation,  # 'INSERT', 'UPDATE', 'DELETE'
            'key': key,
            'old_value': old_value,
            'new_value': new_value,
            'timestamp': time.time()
        }
        self._append_entry(entry)
        if txn_id in self._active_txns:
            self._active_txns[txn_id].append(entry)

    def commit(self, txn_id):
        """Commit a transaction."""
        self._append_entry({
            'type': 'COMMIT',
            'txn_id': txn_id,
            'timestamp': time.time()
        })
        if txn_id in self._active_txns:
            del self._active_txns[txn_id]

    def abort(self, txn_id):
        """Abort a transaction."""
        self._append_entry({
            'type': 'ABORT',
            'txn_id': txn_id,
            'timestamp': time.time()
        })
        if txn_id in self._active_txns:
            del self._active_txns[txn_id]

    def _append_entry(self, entry):
        """Append an entry to the log file."""
        self._entries.append(entry)
        with open(self._path, 'a') as f:
            f.write(json.dumps(entry) + '\n')

    def recover(self):
        """Recover state from WAL after a crash.

        BUG-009: Replays ALL WRITE records, including those from
        aborted transactions. Should build abort set first, then
        skip WRITE records whose txn_id is in abort set.

        Returns list of write operations to replay.
        """
        if not os.path.exists(self._path):
            return []

        self._load_entries()

        # BUG-009: Should build abort set first, but doesn't
        # committed_txns = set()
        # aborted_txns = set()
        # for entry in self._entries:
        #     if entry['type'] == 'COMMIT':
        #         committed_txns.add(entry['txn_id'])
        #     elif entry['type'] == 'ABORT':
        #         aborted_txns.add(entry['txn_id'])

        writes_to_replay = []
        for entry in self._entries:
            if entry['type'] == 'WRITE':
                # BUG-009: Should check if txn_id NOT in aborted_txns
                # but instead replays ALL writes unconditionally
                writes_to_replay.append(entry)

        return writes_to_replay

    def checkpoint(self):
        """Create a checkpoint — truncate the log."""
        # Clear the log file
        with open(self._path, 'w') as f:
            pass
        self._entries = []
        self._active_txns = {}

    def get_entries(self):
        """Return all log entries."""
        return list(self._entries)
