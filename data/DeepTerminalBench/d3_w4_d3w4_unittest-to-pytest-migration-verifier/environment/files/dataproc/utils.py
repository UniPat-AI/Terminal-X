"""Shared utility functions for the dataproc library."""

import os
import json
import csv
import tempfile


def ensure_dir(path):
    """Create directory if it doesn't exist."""
    os.makedirs(path, exist_ok=True)
    return path


def read_json(path):
    """Read and parse a JSON file."""
    with open(path, 'r') as f:
        return json.load(f)


def write_json(path, data, indent=2):
    """Write data as JSON to a file."""
    ensure_dir(os.path.dirname(path) or '.')
    with open(path, 'w') as f:
        json.dump(data, f, indent=indent)


def read_csv(path, dialect='excel'):
    """Read CSV file and return list of dicts."""
    with open(path, 'r', newline='') as f:
        reader = csv.DictReader(f, dialect=dialect)
        return list(reader)


def write_csv(path, rows, fieldnames=None):
    """Write list of dicts as CSV."""
    if not rows:
        return
    if fieldnames is None:
        fieldnames = list(rows[0].keys())
    ensure_dir(os.path.dirname(path) or '.')
    with open(path, 'w', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def flatten_dict(d, parent_key='', sep='.'):
    """Flatten a nested dictionary."""
    items = []
    for k, v in d.items():
        new_key = f"{parent_key}{sep}{k}" if parent_key else k
        if isinstance(v, dict):
            items.extend(flatten_dict(v, new_key, sep=sep).items())
        else:
            items.append((new_key, v))
    return dict(items)


def chunk_list(lst, size):
    """Split list into chunks of given size."""
    for i in range(0, len(lst), size):
        yield lst[i:i + size]


def safe_float(value, default=0.0):
    """Convert value to float safely."""
    try:
        return float(value)
    except (ValueError, TypeError):
        return default


def safe_int(value, default=0):
    """Convert value to int safely."""
    try:
        return int(value)
    except (ValueError, TypeError):
        return default
