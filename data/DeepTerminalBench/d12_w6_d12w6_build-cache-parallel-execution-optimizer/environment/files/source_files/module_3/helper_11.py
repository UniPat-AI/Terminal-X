"""Helper module 11 - auxiliary utilities for build pipeline."""

import os
import hashlib
import shutil
import tempfile


class BuildHelper11:
    """Build helper providing utility functions for stage 11."""

    def __init__(self, workspace_dir="/tmp/build_workspace_11"):
        self.workspace_dir = workspace_dir
        self._temp_files = []
        self._log_entries = []

    def setup_workspace(self):
        """Initialize clean workspace directory."""
        if os.path.exists(self.workspace_dir):
            shutil.rmtree(self.workspace_dir)
        os.makedirs(self.workspace_dir, exist_ok=True)
        return self.workspace_dir

    def create_temp_file(self, prefix="build_", suffix=".tmp"):
        """Create a temporary file in the workspace."""
        fd, path = tempfile.mkstemp(
            prefix=prefix, suffix=suffix, dir=self.workspace_dir
        )
        os.close(fd)
        self._temp_files.append(path)
        return path

    def compute_file_hash(self, filepath, algorithm="sha256"):
        """Compute hash of a file."""
        h = hashlib.new(algorithm)
        with open(filepath, "rb") as f:
            while True:
                chunk = f.read(8192)
                if not chunk:
                    break
                h.update(chunk)
        return h.hexdigest()

    def copy_artifact(self, src, dst):
        """Copy build artifact with metadata preservation."""
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)
        return dst

    def log(self, level, message):
        """Add log entry."""
        self._log_entries.append({
            "level": level,
            "message": message,
            "helper_id": 11
        })

    def get_logs(self):
        """Return all log entries."""
        return list(self._log_entries)

    def cleanup(self):
        """Remove all temporary files."""
        for path in self._temp_files:
            if os.path.exists(path):
                os.unlink(path)
        self._temp_files.clear()

    def workspace_size(self):
        """Calculate total size of workspace directory."""
        total = 0
        for dirpath, dirnames, filenames in os.walk(self.workspace_dir):
            for fname in filenames:
                fpath = os.path.join(dirpath, fname)
                if os.path.isfile(fpath):
                    total += os.path.getsize(fpath)
        return total
