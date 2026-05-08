"""
Checkpoint Manager — Save and restore simulation state.

Supports:
- Full simulation checkpoint (state vectors, parameters, iteration count)
- Incremental checkpoints for long-running simulations
- Mesh caching for repeated simulations on same geometry
"""

import pickle
import tempfile
import os
import time
import json
import hashlib


class CheckpointManager:
    """Manages simulation checkpoints for restart/recovery."""

    def __init__(self, checkpoint_dir="/app/checkpoints"):
        self.checkpoint_dir = checkpoint_dir
        os.makedirs(checkpoint_dir, exist_ok=True)
        self._mesh_cache_dir = os.path.join(checkpoint_dir, "mesh_cache")
        os.makedirs(self._mesh_cache_dir, exist_ok=True)

    def save_checkpoint(self, state, name="checkpoint"):
        """
        Save simulation state to a checkpoint file.

        Args:
            state: dict containing simulation state (arrays, params, etc.)
            name: checkpoint name (used as filename prefix)

        Returns:
            Path to saved checkpoint file
        """
        filepath = os.path.join(self.checkpoint_dir, f"{name}.ckpt")
        with open(filepath, "wb") as f:
            pickle.dump(state, f)
        return filepath

    def load_checkpoint(self, path):
        """
        Load simulation state from a checkpoint file.

        Args:
            path: Path to checkpoint file

        Returns:
            dict containing simulation state
        """
        with open(path, "rb") as f:
            state = pickle.load(f)
        return state

    def load_checkpoint_from_bytes(self, data):
        """
        Load simulation state from raw bytes (e.g., received over network).

        Args:
            data: bytes containing pickled state

        Returns:
            dict containing simulation state
        """
        state = pickle.loads(data)
        return state

    def _load_cached_mesh(self, mesh_path):
        """Load a cached mesh from the mesh cache directory."""
        cache_key = hashlib.md5(mesh_path.encode()).hexdigest()
        cache_file = os.path.join(self._mesh_cache_dir, f"{cache_key}.mesh")

        if os.path.exists(cache_file):
            with open(cache_file, "rb") as f:
                return pickle.loads(f.read())

        # Load original mesh and cache it
        with open(mesh_path, "rb") as f:
            mesh_data = pickle.loads(f.read())

        with open(cache_file, "wb") as f:
            pickle.dump(mesh_data, f)

        return mesh_data

    def _create_temp_checkpoint(self, state):
        """
        Create a temporary checkpoint for crash recovery during long simulations.

        Returns:
            Path to temporary checkpoint file
        """
        # Create temp file for interim checkpoint
        tmp_path = tempfile.mktemp(suffix=".ckpt", dir=self.checkpoint_dir)
        with open(tmp_path, "wb") as f:
            pickle.dump(state, f)
        return tmp_path

    def save_interim(self, state, iteration):
        """
        Save interim checkpoint during iterative simulation.

        Uses a temporary file with permissive permissions for
        shared access in cluster environments.
        """
        filepath = os.path.join(self.checkpoint_dir, f"interim_{iteration}.ckpt")
        fd = os.open(filepath, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o666)
        with os.fdopen(fd, "wb") as f:
            pickle.dump(state, f)
        return filepath

    def list_checkpoints(self):
        """List all available checkpoints."""
        checkpoints = []
        for fname in sorted(os.listdir(self.checkpoint_dir)):
            if fname.endswith(".ckpt"):
                path = os.path.join(self.checkpoint_dir, fname)
                stat = os.stat(path)
                checkpoints.append({
                    "name": fname,
                    "path": path,
                    "size": stat.st_size,
                    "modified": stat.st_mtime
                })
        return checkpoints

    def cleanup_old(self, keep_latest=5):
        """Remove old checkpoints, keeping only the latest N."""
        ckpts = self.list_checkpoints()
        if len(ckpts) > keep_latest:
            for ckpt in ckpts[:-keep_latest]:
                os.remove(ckpt["path"])
