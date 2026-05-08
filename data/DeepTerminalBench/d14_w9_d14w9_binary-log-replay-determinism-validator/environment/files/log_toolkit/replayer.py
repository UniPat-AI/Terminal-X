"""Log replayer — reconstructs application state from binary log records."""

import json
import hashlib
from .log_format import LogRecord, RecordType


class LogReplayer:
    """Replays binary log records to reconstruct application state."""

    def __init__(self):
        self.state = {}
        self.checkpoints = []
        self.metadata = {}

    def replay(self, segments):
        """Replay all segments to reconstruct state.

        Args:
            segments: List of (segment_id, list of LogRecord) tuples

        Returns:
            dict: The reconstructed state
        """
        self.state = {}
        self.checkpoints = []
        self.metadata = {}

        for seg_id, records in segments:
            self._replay_segment(seg_id, records)

        return self.get_state()

    def _replay_segment(self, seg_id, records):
        """Replay records from a single segment."""
        # Group concurrent records (same timestamp) for batch processing
        timestamp_groups = {}
        for record in records:
            ts = record.timestamp
            if ts not in timestamp_groups:
                timestamp_groups[ts] = []
            timestamp_groups[ts].append(record)

        # Process each timestamp group
        for ts in sorted(timestamp_groups.keys()):
            group = timestamp_groups[ts]
            if len(group) > 1:
                self._merge_concurrent_updates(group)
            else:
                self._apply_record(group[0])

    def _merge_concurrent_updates(self, records):
        """Merge concurrent updates (records with same timestamp).

        BUG 4: Merges concurrent updates using dict.update() in
        nondeterministic order based on hash() of keys.
        """
        # BUG 4: Sort records by hash(key) — nondeterministic!
        sorted_records = sorted(records, key=lambda r: hash(r.key))
        updates = {}
        for record in sorted_records:
            updates[record.key] = record
        # Apply merged updates
        for key in updates:
            self._apply_record(updates[key])

    def _apply_record(self, record):
        """Apply a single record to the state."""
        if record.record_type == RecordType.INSERT:
            self.state[record.key] = record.value
        elif record.record_type == RecordType.UPDATE:
            self.state[record.key] = record.value
        elif record.record_type == RecordType.DELETE:
            self.state.pop(record.key, None)
        elif record.record_type == RecordType.SNAPSHOT:
            # Snapshot replaces entire state
            try:
                snapshot_data = json.loads(record.value.decode('utf-8'))
                self.state = {k: v.encode('utf-8') if isinstance(v, str) else v
                              for k, v in snapshot_data.items()}
            except (json.JSONDecodeError, UnicodeDecodeError):
                self.state[record.key] = record.value
        elif record.record_type == RecordType.CHECKPOINT:
            self._save_checkpoint(record)
        elif record.record_type == RecordType.METADATA:
            self.metadata[record.key] = record.value

    def _save_checkpoint(self, record):
        """Save a checkpoint for ordering.

        BUG 5: Uses id() of checkpoint objects for ordering,
        which varies per process run.
        """
        checkpoint_entry = {
            'key': record.key,
            'timestamp': record.timestamp,
            'value': record.value,
            'obj_ref': record,
        }
        self.checkpoints.append(checkpoint_entry)
        # BUG 5: Sort checkpoints by id() of checkpoint dict objects
        self.checkpoints.sort(key=lambda cp: id(cp['obj_ref']))

    def get_state(self):
        """Return the current reconstructed state."""
        return dict(self.state)

    def get_checkpoints(self):
        """Return ordered checkpoint list."""
        return list(self.checkpoints)

    def get_state_hash(self):
        """Compute a deterministic hash of the current state."""
        # Sort state by keys for deterministic hashing
        sorted_items = sorted(self.state.items())
        hasher = hashlib.sha256()
        for key, value in sorted_items:
            hasher.update(key.encode('utf-8'))
            if isinstance(value, bytes):
                hasher.update(value)
            else:
                hasher.update(str(value).encode('utf-8'))
        return hasher.hexdigest()
