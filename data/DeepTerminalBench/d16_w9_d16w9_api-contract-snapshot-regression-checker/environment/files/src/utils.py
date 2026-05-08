"""Utilities - Common utility functions.
No bugs in this file - it's a clean utility module.
"""
import hashlib
import json


def sha256_hex(data):
    """Compute SHA-256 hex digest of a string or bytes."""
    if isinstance(data, str):
        data = data.encode('utf-8')
    return hashlib.sha256(data).hexdigest()


def format_percentage(value, decimals=2):
    """Format a percentage value to fixed decimal places."""
    return round(value, decimals)


def json_serialize(data):
    """Serialize data to canonical JSON string."""
    return json.dumps(data, sort_keys=True, indent=2, ensure_ascii=False)


def load_json(filepath):
    """Load a JSON file."""
    with open(filepath, 'r', encoding='utf-8') as f:
        return json.load(f)


def save_json(filepath, data):
    """Save data as JSON file."""
    with open(filepath, 'w', encoding='utf-8') as f:
        json.dump(data, f, sort_keys=True, indent=2, ensure_ascii=False)
        f.write('\n')
