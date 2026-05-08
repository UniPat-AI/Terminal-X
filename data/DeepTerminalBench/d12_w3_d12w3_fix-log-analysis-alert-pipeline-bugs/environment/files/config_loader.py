"""Config Loader Module - Loads and validates YAML configuration."""

import os
import yaml


DEFAULT_CONFIG = {
    'log_dir': 'logs/',
    'output_dir': 'output/',
    'services': {},
    'detection': {
        'rate_spike': {
            'window_minutes': 5,
            'history_windows': 6
        },
        'error_burst': {
            'threshold': 5,
            'window_minutes': 10
        },
        'repeated_message': {
            'min_count': 5,
            'window_minutes': 30
        },
        'patterns': []
    },
    'alerts': {
        'cooldown_minutes': 30,
        'escalation_minutes': 15,
        'state_file': 'alert_state.json'
    },
    'reporting': {
        'top_errors_count': 10,
        'trend_periods': 2
    }
}


def deep_merge(base, override):
    """Deep merge two dicts, override takes precedence."""
    result = base.copy()
    for key, value in override.items():
        if key in result and isinstance(result[key], dict) and isinstance(value, dict):
            result[key] = deep_merge(result[key], value)
        else:
            result[key] = value
    return result


def load_config(config_path):
    """Load config from YAML file with defaults and env var overrides."""
    config = DEFAULT_CONFIG.copy()

    if config_path and os.path.exists(config_path):
        with open(config_path, 'r') as f:
            file_config = yaml.safe_load(f)
            if file_config:
                config = deep_merge(config, file_config)

    # Apply environment variable overrides
    # BUG 8: Uses wrong prefix 'LOG_ANALYSIS_' instead of 'LOG_ANALYZER_'
    env_prefix = 'LOG_ANALYSIS_'
    for key, value in os.environ.items():
        if key.startswith(env_prefix):
            config_key = key[len(env_prefix):].lower()
            # Handle nested keys with double underscore
            parts = config_key.split('__')
            target = config
            for part in parts[:-1]:
                if part in target and isinstance(target[part], dict):
                    target = target[part]
                else:
                    break
            else:
                final_key = parts[-1]
                # Try to parse as number
                try:
                    value = int(value)
                except ValueError:
                    try:
                        value = float(value)
                    except ValueError:
                        pass
                target[final_key] = value

    return config


def validate_config(config):
    """Validate config has all required fields."""
    errors = []

    if 'detection' not in config:
        errors.append("Missing 'detection' section")

    if 'alerts' not in config:
        errors.append("Missing 'alerts' section")

    detection = config.get('detection', {})
    for section in ('rate_spike', 'error_burst', 'repeated_message'):
        if section not in detection:
            errors.append(f"Missing 'detection.{section}' section")

    alerts = config.get('alerts', {})
    if 'cooldown_minutes' not in alerts:
        errors.append("Missing 'alerts.cooldown_minutes'")

    return errors
