"""
Pipeline Configuration Module
Loads processing pipeline configuration from YAML files.
Supports parameter validation, environment variable interpolation,
and configuration inheritance.
"""

import os
import re
import yaml
import json


def load_pipeline_config(config_path):
    """Load a pipeline configuration from a YAML file.

    Args:
        config_path: Path to the YAML configuration file.

    Returns:
        dict: Pipeline configuration parameters.
    """
    # VULNERABILITY: CWE-502 - Unsafe YAML loading
    # yaml.load without SafeLoader allows arbitrary Python object instantiation
    with open(config_path, 'r') as f:
        config = yaml.load(f, Loader=yaml.Loader)

    config = _interpolate_env_vars(config)

    return config


def _interpolate_env_vars(config):
    """Replace ${ENV_VAR} patterns with environment variable values."""
    if isinstance(config, dict):
        return {k: _interpolate_env_vars(v) for k, v in config.items()}
    elif isinstance(config, list):
        return [_interpolate_env_vars(item) for item in config]
    elif isinstance(config, str):
        pattern = r'\$\{(\w+)\}'
        def replacer(match):
            var_name = match.group(1)
            return os.environ.get(var_name, match.group(0))
        return re.sub(pattern, replacer, config)
    else:
        return config


def load_config_with_includes(config_path):
    """Load config with support for include directives.

    If config has an '_includes' key listing relative paths,
    those files are loaded and deep-merged into the base config.
    """
    config = load_pipeline_config(config_path)

    if isinstance(config, dict) and '_includes' in config:
        base_dir = os.path.dirname(os.path.abspath(config_path))
        for include_path in config['_includes']:
            full_path = os.path.join(base_dir, include_path)
            if os.path.exists(full_path):
                included = load_pipeline_config(full_path)
                config = _deep_merge(config, included)
        del config['_includes']

    return config


def _deep_merge(base, override):
    """Deep merge two dicts. Override values take precedence."""
    result = base.copy()
    for key, value in override.items():
        if key in result and isinstance(result[key], dict) and isinstance(value, dict):
            result[key] = _deep_merge(result[key], value)
        else:
            result[key] = value
    return result


def validate_pipeline_config(config):
    """Validate that a pipeline configuration has all required fields.

    Args:
        config: Configuration dict to validate.

    Returns:
        tuple: (is_valid: bool, errors: list of str)
    """
    errors = []
    required_sections = ['pipeline', 'output']

    for section in required_sections:
        if section not in config:
            errors.append(f"Missing required section: {section}")

    if 'pipeline' in config:
        pipeline = config['pipeline']
        if 'stages' not in pipeline:
            errors.append("pipeline.stages is required")
        elif not isinstance(pipeline['stages'], list):
            errors.append("pipeline.stages must be a list")

    if 'output' in config:
        output = config['output']
        if 'directory' not in output:
            errors.append("output.directory is required")

    return len(errors) == 0, errors


def get_stage_config(config, stage_name):
    """Get configuration for a specific pipeline stage.

    Args:
        config: Full pipeline configuration dict.
        stage_name: Name of the stage to retrieve.

    Returns:
        dict: Stage configuration, or empty dict if not found.
    """
    if 'pipeline' not in config or 'stages' not in config['pipeline']:
        return {}

    for stage in config['pipeline']['stages']:
        if isinstance(stage, dict) and stage.get('name') == stage_name:
            return stage

    return {}


def save_config(config, output_path):
    """Save a pipeline configuration to YAML.

    Args:
        config: Configuration dict.
        output_path: Path to save the YAML file.
    """
    os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)
    with open(output_path, 'w') as f:
        yaml.dump(config, f, default_flow_style=False)
