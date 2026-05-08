#!/usr/bin/env python3
"""Duplicate detection for the ETL pipeline."""

import hashlib


def find_duplicates(rows, headers):
    """Find duplicate rows based on hash comparison.

    BUG: uses only first 8 characters of MD5 hash, causing false positive
    collisions. Should use full 32-character hex digest.

    Returns list of indices of duplicate rows (keeps first occurrence).
    """
    seen = {}
    duplicates = []

    for i, row in enumerate(rows):
        row_str = '|'.join(str(field) for field in row)
        hash_val = hashlib.md5(row_str.encode()).hexdigest()

        short_hash = hash_val[:8]

        if short_hash in seen:
            duplicates.append(i)
        else:
            seen[short_hash] = i

    return duplicates
