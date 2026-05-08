"""State Manager Module - Manages persistent state between runs."""

import os
import json
import shutil
from datetime import datetime
from typing import Dict, Optional


class StateManager:
    def __init__(self, state_dir='state/', max_states=5):
        self.state_dir = state_dir
        self.max_states = max_states
        self.state = {
            'file_positions': {},   # filepath -> byte_offset
            'last_run': None,
            'run_count': 0,
            'previous_counts': {}   # level -> count from last run
        }
        os.makedirs(state_dir, exist_ok=True)
        self._load_latest()

    def _get_state_files(self):
        """List all state files in the state directory."""
        if not os.path.exists(self.state_dir):
            return []
        return [
            os.path.join(self.state_dir, f)
            for f in os.listdir(self.state_dir)
            if f.startswith('state_') and f.endswith('.json')
        ]

    def _load_latest(self):
        """Load the most recent state file."""
        state_files = self._get_state_files()
        if not state_files:
            return

        # Sort by modification time, newest first
        state_files.sort(key=lambda f: os.path.getmtime(f), reverse=True)
        latest = state_files[0]

        try:
            with open(latest, 'r') as f:
                data = json.load(f)
                self.state.update(data)
        except (json.JSONDecodeError, IOError):
            pass

    def save_state(self):
        """Save current state to a new state file with rotation."""
        self.state['last_run'] = datetime.now().isoformat()
        self.state['run_count'] = self.state.get('run_count', 0) + 1

        # Create new state file
        run_count = self.state['run_count']
        filename = f"state_{run_count}.json"
        filepath = os.path.join(self.state_dir, filename)

        with open(filepath, 'w') as f:
            json.dump(self.state, f, indent=2, default=str)

        # Rotate old state files
        self._rotate_states()

    def _rotate_states(self):
        """Keep only the most recent N state files."""
        state_files = self._get_state_files()
        if len(state_files) <= self.max_states:
            return

        # BUG 9: Sorts alphabetically instead of by modification time
        # This causes state_10.json to be deleted before state_9.json
        # because "state_10" < "state_9" in alphabetical order
        state_files.sort()  
        files_to_remove = state_files[:len(state_files) - self.max_states]

        for f in files_to_remove:
            try:
                os.remove(f)
            except OSError:
                pass

    def get_file_position(self, filepath):
        """Get the last processed byte offset for a file."""
        return self.state['file_positions'].get(filepath, 0)

    def set_file_position(self, filepath, offset):
        """Set the byte offset for a file."""
        self.state['file_positions'][filepath] = offset

    def get_previous_counts(self):
        """Get level counts from the previous run."""
        return self.state.get('previous_counts', {})

    def set_current_counts(self, counts):
        """Store current level counts for trend comparison in next run."""
        self.state['previous_counts'] = dict(counts)

    def get_run_count(self):
        """Get total number of runs."""
        return self.state.get('run_count', 0)

    def reset(self):
        """Clear all state."""
        self.state = {
            'file_positions': {},
            'last_run': None,
            'run_count': 0,
            'previous_counts': {}
        }
        # Remove all state files
        for f in self._get_state_files():
            try:
                os.remove(f)
            except OSError:
                pass
