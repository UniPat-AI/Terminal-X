"""Utility module - common helper functions used across the build system."""

import os
import re
import time
import json
from pathlib import Path


def ensure_directory(path):
    """Create directory and all parents if they don't exist."""
    os.makedirs(path, exist_ok=True)
    return path


def read_json_file(filepath):
    """Read and parse a JSON file."""
    with open(filepath) as f:
        return json.load(f)


def write_json_file(filepath, data, indent=2):
    """Write data as formatted JSON."""
    ensure_directory(os.path.dirname(filepath))
    with open(filepath, "w") as f:
        json.dump(data, f, indent=indent)


def timestamp_now():
    """Return current UNIX timestamp."""
    return time.time()


def format_duration(seconds):
    """Format seconds into human-readable duration string."""
    if seconds < 1.0:
        return f"{seconds * 1000:.1f}ms"
    elif seconds < 60.0:
        return f"{seconds:.2f}s"
    else:
        minutes = int(seconds // 60)
        secs = seconds % 60
        return f"{minutes}m {secs:.1f}s"


def glob_files(directory, pattern="*.py"):
    """Recursively glob files matching pattern."""
    return sorted(str(p) for p in Path(directory).rglob(pattern))


def sanitize_name(name):
    """Sanitize a string into a valid identifier."""
    return re.sub(r"[^a-zA-Z0-9_]", "_", name).strip("_")


def merge_dicts(base, override):
    """Deep merge two dictionaries, override wins on conflict."""
    result = dict(base)
    for key, value in override.items():
        if key in result and isinstance(result[key], dict) and isinstance(value, dict):
            result[key] = merge_dicts(result[key], value)
        else:
            result[key] = value
    return result


class Timer:
    """Context manager for timing code blocks."""

    def __init__(self, label="operation"):
        self.label = label
        self.elapsed = 0.0

    def __enter__(self):
        self._start = time.monotonic()
        return self

    def __exit__(self, *args):
        self.elapsed = time.monotonic() - self._start

    def __str__(self):
        return f"{self.label}: {format_duration(self.elapsed)}"
