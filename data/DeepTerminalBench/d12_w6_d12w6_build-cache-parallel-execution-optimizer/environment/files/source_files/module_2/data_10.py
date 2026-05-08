"""Data module 10 - data access and serialization layer."""

import json
import csv
import io


class DataAdapter10:
    """Adapter for data source type 10."""

    SUPPORTED_FORMATS = ("json", "csv", "tsv", "binary")

    def __init__(self, source_path=None, format_type="json"):
        self.source_path = source_path
        self.format_type = format_type
        self._records = []
        self._index = {}
        self._dirty = False

    def load(self, raw_data=None):
        """Load data from source or raw input."""
        if raw_data is not None:
            self._records = self._parse(raw_data)
        elif self.source_path:
            with open(self.source_path) as f:
                self._records = self._parse(f.read())
        self._rebuild_index()
        return len(self._records)

    def _parse(self, text):
        """Parse text into records based on format type."""
        if self.format_type == "json":
            data = json.loads(text)
            return data if isinstance(data, list) else [data]
        elif self.format_type == "csv":
            reader = csv.DictReader(io.StringIO(text))
            return list(reader)
        return []

    def _rebuild_index(self):
        """Build lookup index from records."""
        self._index.clear()
        for idx, record in enumerate(self._records):
            if isinstance(record, dict):
                key = record.get("id", str(idx))
                self._index[str(key)] = idx

    def query(self, filters=None, limit=None):
        """Query records with optional filters."""
        results = self._records[:]
        if filters:
            for key, value in filters.items():
                results = [r for r in results
                           if isinstance(r, dict) and r.get(key) == value]
        if limit:
            results = results[:limit]
        return results

    def get_by_id(self, record_id):
        """Retrieve a single record by ID."""
        idx = self._index.get(str(record_id))
        if idx is not None and idx < len(self._records):
            return self._records[idx]
        return None

    def count(self):
        """Return total record count."""
        return len(self._records)

    def export(self, format_type=None):
        """Export records in specified format."""
        fmt = format_type or self.format_type
        if fmt == "json":
            return json.dumps(self._records, indent=2)
        elif fmt == "csv":
            if not self._records:
                return ""
            output = io.StringIO()
            writer = csv.DictWriter(output, fieldnames=self._records[0].keys())
            writer.writeheader()
            writer.writerows(self._records)
            return output.getvalue()
        return str(self._records)
