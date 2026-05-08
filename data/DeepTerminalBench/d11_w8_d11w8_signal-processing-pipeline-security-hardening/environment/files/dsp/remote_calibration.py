"""
Remote Calibration Module
Fetches calibration data from remote instrument servers.
Supports downloading calibration curves, frequency response data,
and instrument metadata for signal processing accuracy.
"""

import os
import json
import hashlib
import urllib.request
import urllib.parse


def fetch_calibration_data(url, save_path=None):
    """Fetch calibration data from a remote instrument server.

    Downloads calibration curves, frequency response tables, and
    instrument metadata from the specified URL.

    Args:
        url: URL to download calibration data from.
        save_path: Optional local path to save the downloaded data.

    Returns:
        bytes: Downloaded content.
    """
    # VULNERABILITY: CWE-918 - SSRF via unrestricted URL schemes
    # No validation on URL scheme or destination IP - allows
    # file:///etc/passwd, http://169.254.169.254/metadata, etc.
    response = urllib.request.urlopen(url, timeout=30)
    data = response.read()

    if save_path:
        os.makedirs(os.path.dirname(save_path) if os.path.dirname(save_path) else '.', exist_ok=True)
        with open(save_path, 'wb') as f:
            f.write(data)

    return data


def fetch_frequency_response(url, expected_hash=None):
    """Download frequency response calibration data and optionally verify integrity.

    Args:
        url: URL to the frequency response data.
        expected_hash: Expected SHA-256 hash of the data (optional).

    Returns:
        dict: Parsed frequency response data with 'frequencies' and 'gains' keys.
    """
    data = fetch_calibration_data(url)

    if expected_hash:
        actual_hash = hashlib.sha256(data).hexdigest()
        if actual_hash != expected_hash:
            raise ValueError(
                f"Integrity check failed: expected {expected_hash}, got {actual_hash}"
            )

    return json.loads(data.decode('utf-8'))


def fetch_instrument_metadata(base_url, instrument_id):
    """Fetch metadata for a specific instrument.

    Args:
        base_url: Base URL of the instrument server.
        instrument_id: Unique identifier for the instrument.

    Returns:
        dict: Instrument metadata.
    """
    url = f"{base_url.rstrip('/')}/instruments/{instrument_id}/metadata"
    data = fetch_calibration_data(url)
    return json.loads(data.decode('utf-8'))


def download_calibration_suite(base_url, calibration_ids):
    """Download a suite of calibration data files.

    Args:
        base_url: Base URL of the calibration server.
        calibration_ids: List of calibration dataset identifiers.

    Returns:
        dict: Mapping of calibration_id to data (bytes) or None on failure.
    """
    results = {}
    for cal_id in calibration_ids:
        url = f"{base_url.rstrip('/')}/calibrations/{cal_id}"
        try:
            data = fetch_calibration_data(url)
            results[cal_id] = data
        except Exception:
            results[cal_id] = None

    return results


def get_cache_path(url):
    """Generate a local cache path for a calibration URL."""
    url_hash = hashlib.md5(url.encode()).hexdigest()
    return os.path.join("/app/data/cache", f"cal_{url_hash}.dat")


def load_local_calibration(filepath):
    """Load calibration data from a local file.

    Args:
        filepath: Path to the local calibration file.

    Returns:
        dict: Parsed calibration data.
    """
    with open(filepath, 'r') as f:
        return json.load(f)
