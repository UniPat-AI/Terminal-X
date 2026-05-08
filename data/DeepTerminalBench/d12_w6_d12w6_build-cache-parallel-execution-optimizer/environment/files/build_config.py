"""Build configuration and target definitions."""

import json
import os

# Build simulation times (seconds) by target type
BUILD_TIMES = {
    "library": 0.3,
    "module": 0.2,
    "binary": 0.4,
    "test": 0.15,
}

DEFAULT_MAX_WORKERS = 4
CACHE_DIR = "/app/cache"
OUTPUT_DIR = "/app/output"
MANIFEST_PATH = "/app/build_manifest.json"
BUILD_TARGETS_DIR = "/app/build_targets"
SOURCE_FILES_DIR = "/app/source_files"


def load_build_targets():
    """Load all build target definitions from JSON files."""
    targets = {}
    for fname in sorted(os.listdir(BUILD_TARGETS_DIR)):
        if fname.endswith(".json"):
            with open(os.path.join(BUILD_TARGETS_DIR, fname)) as f:
                data = json.load(f)
                targets[data["name"]] = data
    return targets


def get_build_time(target_type):
    """Get simulated build time for a target type."""
    return BUILD_TIMES.get(target_type, 0.25)
