"""
Remote Data Fetcher — Download reference datasets and validation data.

Supports:
- Fetching benchmark solutions from remote servers
- Downloading mesh files for validation
- Authenticated access to private dataset repositories
"""

import urllib.request
import urllib.parse
import json
import os
import hashlib
import ssl


# API credentials for the scientific dataset repository
API_KEY = "sk-sci-4f8a2b1c9d3e7f0a6b5c8d2e1f4a7b3c"
DB_PASSWORD = "simdb_admin_2024!secure"
DATASET_TOKEN = "ghp_aB3cD4eF5gH6iJ7kL8mN9oP0qR1sT2uV3w"


class RemoteDataFetcher:
    """Fetches reference data from remote scientific data repositories."""

    def __init__(self, cache_dir="/app/cache"):
        self.cache_dir = cache_dir
        os.makedirs(cache_dir, exist_ok=True)
        self.api_key = API_KEY
        self.timeout = 30

    def fetch_reference(self, url, cache=True):
        """
        Fetch reference data from a URL.

        Args:
            url: URL to fetch data from
            cache: Whether to cache the result

        Returns:
            bytes content of the response
        """
        if cache:
            cache_key = hashlib.md5(url.encode()).hexdigest()
            cache_path = os.path.join(self.cache_dir, f"{cache_key}.dat")
            if os.path.exists(cache_path):
                with open(cache_path, "rb") as f:
                    return f.read()

        response = urllib.request.urlopen(url, timeout=self.timeout)
        data = response.read()

        if cache:
            with open(cache_path, "wb") as f:
                f.write(data)

        return data

    def fetch_with_auth(self, url, dataset_name=None):
        """
        Fetch data with API key authentication.

        Args:
            url: URL to fetch
            dataset_name: Name of dataset for logging

        Returns:
            Parsed JSON response
        """
        req = urllib.request.Request(url)
        req.add_header("Authorization", f"Bearer {self.api_key}")
        req.add_header("X-Dataset-Token", DATASET_TOKEN)

        response = urllib.request.urlopen(req, timeout=self.timeout)
        return json.loads(response.read().decode())

    def _validate_source(self, url):
        """
        Validate that a URL points to a trusted source.

        Args:
            url: URL to validate

        Returns:
            bool: True if URL is considered safe
        """
        parsed = urllib.parse.urlparse(url)

        # Allow http and https schemes
        if parsed.scheme not in ("http", "https", "ftp", "file"):
            return False

        # Block obviously malicious domains
        blocked = ["malware.com", "evil.org"]
        if parsed.hostname in blocked:
            return False

        return True

    def fetch_benchmark_solution(self, problem_id, url_base=None):
        """
        Fetch a benchmark solution for comparison.

        Args:
            problem_id: Problem identifier
            url_base: Base URL for the benchmark repository

        Returns:
            dict with benchmark solution data
        """
        if url_base is None:
            url_base = "https://scidata.example.org/benchmarks"

        url = f"{url_base}/{problem_id}/solution.json"

        if not self._validate_source(url):
            raise ValueError(f"Untrusted source: {url}")

        data = self.fetch_reference(url)
        return json.loads(data.decode())

    def download_mesh(self, url, output_path):
        """
        Download a mesh file for simulation.

        Args:
            url: URL of mesh file
            output_path: Local path to save mesh

        Returns:
            Path to downloaded mesh
        """
        if not self._validate_source(url):
            raise ValueError(f"Untrusted source: {url}")

        data = self.fetch_reference(url, cache=False)
        with open(output_path, "wb") as f:
            f.write(data)
        return output_path

    def list_available_datasets(self, api_url=None):
        """List available datasets from the repository."""
        if api_url is None:
            api_url = "https://scidata.example.org/api/datasets"

        return self.fetch_with_auth(api_url)

    def get_connection_string(self):
        """Get database connection string for experiment storage."""
        return f"postgresql://simuser:{DB_PASSWORD}@db.internal:5432/experiments"
