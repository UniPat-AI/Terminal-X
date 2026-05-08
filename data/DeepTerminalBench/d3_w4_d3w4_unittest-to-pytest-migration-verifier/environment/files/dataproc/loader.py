"""Data loading module for CSV and JSON formats."""

import csv
import json
import os
import logging

from dataproc.utils import safe_float, safe_int

logger = logging.getLogger(__name__)


class DataLoader:
    """Load data from various file formats."""

    SUPPORTED_FORMATS = ['csv', 'json', 'jsonl']

    def __init__(self, base_path='.'):
        self.base_path = base_path
        self._cache = {}

    def load(self, filename, format=None):
        """Load data from file, auto-detecting format if not specified."""
        if format is None:
            format = self._detect_format(filename)

        if format not in self.SUPPORTED_FORMATS:
            raise ValueError(f"Unsupported format: {format}")

        path = os.path.join(self.base_path, filename)
        if not os.path.exists(path):
            raise FileNotFoundError(f"Data file not found: {path}")

        cache_key = (path, format)
        if cache_key in self._cache:
            return self._cache[cache_key]

        loader = getattr(self, f'_load_{format}')
        data = loader(path)
        self._cache[cache_key] = data
        logger.info(f"Loaded {len(data)} records from {filename}")
        return data

    def _detect_format(self, filename):
        """Detect file format from extension."""
        ext = os.path.splitext(filename)[1].lower()
        format_map = {'.csv': 'csv', '.json': 'json', '.jsonl': 'jsonl'}
        if ext not in format_map:
            raise ValueError(f"Cannot detect format for: {filename}")
        return format_map[ext]

    def _load_csv(self, path, dialect='excel'):
        """Load CSV file with specified dialect."""
        rows = []
        with open(path, 'r', newline='') as f:
            reader = csv.DictReader(f, dialect=dialect)
            for row in reader:
                rows.append(self._convert_types(dict(row)))
        return rows

    def load_csv_with_dialect(self, filename, dialect):
        """Load CSV with a specific dialect (excel, unix, excel-tab)."""
        path = os.path.join(self.base_path, filename)
        if not os.path.exists(path):
            raise FileNotFoundError(f"Data file not found: {path}")
        return self._load_csv(path, dialect=dialect)

    def _load_json(self, path):
        """Load JSON file (expects array of objects)."""
        with open(path, 'r') as f:
            data = json.load(f)
        if not isinstance(data, list):
            raise ValueError("JSON data must be an array of objects")
        return [self._convert_types(row) for row in data]

    def _load_jsonl(self, path):
        """Load JSON Lines file."""
        rows = []
        with open(path, 'r') as f:
            for line_num, line in enumerate(f, 1):
                line = line.strip()
                if not line:
                    continue
                try:
                    rows.append(self._convert_types(json.loads(line)))
                except json.JSONDecodeError as e:
                    raise ValueError(f"Invalid JSON at line {line_num}: {e}")
        return rows

    def _convert_types(self, row):
        """Auto-convert string values to appropriate types."""
        converted = {}
        for key, value in row.items():
            if isinstance(value, str):
                if value.lower() in ('true', 'false'):
                    converted[key] = value.lower() == 'true'
                elif value.isdigit() or (value.startswith('-') and value[1:].isdigit()):
                    converted[key] = safe_int(value, value)
                else:
                    try:
                        float_val = float(value)
                        if '.' in value or 'e' in value.lower():
                            converted[key] = float_val
                        else:
                            converted[key] = value
                    except ValueError:
                        converted[key] = value
            else:
                converted[key] = value
        return converted

    def clear_cache(self):
        """Clear the data cache."""
        self._cache.clear()
