"""Snapshot Loader - Loads baseline and current API response snapshots.
BUG 4: Hash-dependent iteration of endpoint registry.
"""
import json
import os


# BUG 4: Using a regular dict populated from directory listing
# The iteration order depends on filesystem ordering and Python hash seed
# when we use dict comprehension with set operations
class EndpointRegistry:
    """Registry mapping endpoint paths to snapshot filenames."""

    def __init__(self):
        # This maps endpoint paths to their canonical filenames
        self._endpoints = {}
        self._reverse = {}

    def register(self, endpoint_path, filename):
        self._endpoints[endpoint_path] = filename
        self._reverse[filename] = endpoint_path

    def get_filename(self, endpoint_path):
        return self._endpoints.get(endpoint_path)

    def get_endpoint(self, filename):
        return self._reverse.get(filename)

    def all_endpoints(self):
        """Return all registered endpoints.
        BUG: Returns dict keys which have hash-dependent iteration order
        when PYTHONHASHSEED varies, because we convert through a set first.
        """
        # BUG 4: Converting to set loses insertion order, then back to list
        # gives hash-dependent ordering
        endpoint_set = set(self._endpoints.keys())
        return list(endpoint_set)

    def all_filenames(self):
        return list(self._reverse.keys())


# Default endpoint-to-filename mapping
ENDPOINT_MAP = {
    "/api/v2/products": "products_list",
    "/api/v2/products/1": "product_detail",
    "/api/v2/categories": "categories",
    "/api/v2/inventory/summary": "inventory_summary",
    "/api/v2/search?q=wireless": "search_wireless",
    "/api/v2/products/export": "products_export",
    "/api/v2/categories/Electronics/products": "category_electronics",
    "/api/v2/products/tags": "product_tags",
    "/api/v2/products/price-range?min=20&max=100": "price_range",
    "/api/v2/inventory/valuation": "inventory_valuation",
    "/api/v2/products/low-stock": "low_stock",
    "/api/v2/products/recently-updated": "recently_updated",
    "/api/v2/health": "health_check",
    "/api/v2/products/duplicates": "product_duplicates",
    "/api/v2/inventory/report": "inventory_report",
}


def create_registry():
    """Create and populate the endpoint registry."""
    registry = EndpointRegistry()
    for endpoint, filename in ENDPOINT_MAP.items():
        registry.register(endpoint, filename)
    return registry


def load_snapshot(directory, filename):
    """Load a single JSON snapshot file."""
    filepath = os.path.join(directory, f"{filename}.json")
    if not os.path.exists(filepath):
        return None
    with open(filepath, 'r', encoding='utf-8') as f:
        return json.load(f)


def load_all_snapshots(directory, registry):
    """Load all snapshots from a directory using the registry.
    Returns a dict mapping endpoint paths to their loaded data.
    """
    snapshots = {}
    for endpoint in registry.all_endpoints():
        filename = registry.get_filename(endpoint)
        data = load_snapshot(directory, filename)
        if data is not None:
            snapshots[endpoint] = data
    return snapshots


def load_contract(filepath):
    """Load the API contract specification."""
    with open(filepath, 'r', encoding='utf-8') as f:
        return json.load(f)
