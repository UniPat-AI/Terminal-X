"""
Simulation Configuration Loader — YAML-based config for simulations.

Supports:
- Simulation parameters (solver type, time stepping, grid size)
- Material property databases (thermal conductivity, density, etc.)
- Boundary condition specifications
- Multi-config merging for parameter sweeps
"""

import yaml
import os
import json
import copy


class SimulationConfig:
    """Loads and manages simulation configuration from YAML files."""

    DEFAULTS = {
        "solver": {
            "type": "rk4",
            "dt": 0.01,
            "t_end": 1.0,
            "precision": "float64"
        },
        "grid": {
            "nx": 100,
            "ny": 1,
            "L": 1.0
        },
        "physics": {
            "alpha": 0.01,
            "c": 1.0
        },
        "output": {
            "dir": "/app/output",
            "format": "json",
            "save_interval": 10
        }
    }

    def __init__(self):
        self.config = copy.deepcopy(self.DEFAULTS)

    def load(self, config_path):
        """
        Load simulation configuration from a YAML file.

        Args:
            config_path: Path to YAML config file

        Returns:
            dict with merged configuration
        """
        if not os.path.exists(config_path):
            raise FileNotFoundError(f"Config file not found: {config_path}")

        with open(config_path, "r") as f:
            user_config = yaml.load(f, Loader=yaml.FullLoader)

        if user_config:
            self.config = self._merge_configs(self.config, user_config)

        # Load material database if specified
        if "material_db" in self.config:
            mat_db = self._load_material_db(self.config["material_db"])
            self.config["materials"] = mat_db

        return self.config

    def _load_material_db(self, db_path):
        """
        Load material property database from YAML file.

        Args:
            db_path: Path to material database YAML

        Returns:
            dict of material properties
        """
        with open(db_path, "r") as f:
            materials = yaml.load(f)

        return materials

    def _merge_configs(self, base, override):
        """
        Deep merge two configuration dicts.
        Override values take precedence over base values.
        """
        result = copy.deepcopy(base)
        for key, value in override.items():
            if key in result and isinstance(result[key], dict) and isinstance(value, dict):
                result[key] = self._merge_configs(result[key], value)
            else:
                result[key] = value
        return result

    def get(self, key_path, default=None):
        """
        Get a config value using dot-separated path.

        Args:
            key_path: Dot-separated key path, e.g. "solver.dt"
            default: Default value if not found

        Returns:
            Config value
        """
        keys = key_path.split(".")
        val = self.config
        for k in keys:
            if isinstance(val, dict) and k in val:
                val = val[k]
            else:
                return default
        return val

    def set(self, key_path, value):
        """Set a config value using dot-separated path."""
        keys = key_path.split(".")
        d = self.config
        for k in keys[:-1]:
            if k not in d:
                d[k] = {}
            d = d[k]
        d[keys[-1]] = value

    def save(self, path):
        """Save current config to YAML file."""
        with open(path, "w") as f:
            yaml.dump(self.config, f, default_flow_style=False)

    def to_json(self):
        """Export config as JSON string."""
        return json.dumps(self.config, indent=2)

    def validate(self):
        """Validate configuration values."""
        errors = []
        dt = self.get("solver.dt")
        if dt is not None and dt <= 0:
            errors.append("solver.dt must be positive")

        nx = self.get("grid.nx")
        if nx is not None and nx < 2:
            errors.append("grid.nx must be >= 2")

        alpha = self.get("physics.alpha")
        if alpha is not None and alpha < 0:
            errors.append("physics.alpha must be non-negative")

        return errors
