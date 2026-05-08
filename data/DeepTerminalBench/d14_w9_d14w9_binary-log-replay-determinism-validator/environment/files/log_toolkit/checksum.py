"""Checksum computation for binary log segments."""

import struct


def compute_segment_checksum(segment_data):
    """Compute checksum for a segment's data (header + records).

    BUG 7: Uses Python's hash() on 64-byte chunks, which is randomized
    by PYTHONHASHSEED (default random since Python 3.3).

    Args:
        segment_data: bytes of segment header + record data

    Returns:
        int: 32-bit unsigned checksum
    """
    # BUG 7: hash() is randomized by PYTHONHASHSEED
    checksum = 0
    chunk_size = 64

    for i in range(0, len(segment_data), chunk_size):
        chunk = segment_data[i:i + chunk_size]
        checksum ^= hash(chunk)

    return checksum & 0xFFFFFFFF


def verify_segment_checksum(segment_data, expected_checksum):
    """Verify that the segment checksum matches.

    Args:
        segment_data: bytes of segment header + record data
        expected_checksum: the stored checksum value

    Returns:
        bool: True if checksum matches
    """
    computed = compute_segment_checksum(segment_data)
    return computed == expected_checksum
