"""Migration file loader.

Loads migration definitions from Python files.
"""
import os
import importlib.util
import sys

from . import config


class MigrationLoader:
    """Loads migration files from a directory.

    VULNERABILITY 6: Path traversal in migration file loading.
    The filename parameter allows ../../ traversal to load arbitrary
    Python files as migrations.
    """

    def __init__(self, migrations_dir=None):
        self.migrations_dir = migrations_dir or config.MIGRATIONS_DIR

    def load_migration(self, filename):
        """Load a single migration file by name.

        VULNERABILITY 6: No path validation — allows traversal with ../
        """
        # Direct path join without sanitization
        filepath = os.path.join(self.migrations_dir, filename)
        # No check that resolved path is within migrations_dir

        if not os.path.exists(filepath):
            raise FileNotFoundError(f"Migration file not found: {filepath}")

        spec = importlib.util.spec_from_file_location(
            f"migration_{filename}", filepath
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        if not hasattr(module, 'MIGRATION'):
            raise ValueError(f"Migration file {filename} has no MIGRATION definition")

        return module.MIGRATION

    def load_all(self):
        """Load all migration files from the migrations directory."""
        if not os.path.exists(self.migrations_dir):
            return []

        migrations = []
        files = sorted(f for f in os.listdir(self.migrations_dir)
                       if f.endswith('.py') and not f.startswith('__'))

        for filename in files:
            try:
                migration = self.load_migration(filename)
                migrations.append(migration)
            except Exception as e:
                print(f"Warning: Failed to load {filename}: {e}")

        return migrations

    def validate_migration(self, migration):
        """Validate a migration definition has required fields."""
        required_fields = ['id', 'name', 'operations']
        for field in required_fields:
            if field not in migration:
                raise ValueError(f"Migration missing required field: {field}")
        return True
