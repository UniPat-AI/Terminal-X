"""Data transformation pipeline module."""

import copy
import math
import logging

logger = logging.getLogger(__name__)


class TransformError(Exception):
    """Raised when a transformation fails."""
    pass


class DataTransformer:
    """Apply transformations to data records."""

    def __init__(self):
        self._transforms = []

    def add_transform(self, name, func):
        """Register a named transformation function."""
        self._transforms.append((name, func))
        return self

    def apply(self, data):
        """Apply all registered transforms in order."""
        result = copy.deepcopy(data)
        for name, func in self._transforms:
            try:
                result = [func(row) for row in result]
                logger.info(f"Applied transform '{name}' to {len(result)} records")
            except Exception as e:
                raise TransformError(f"Transform '{name}' failed: {e}")
        return result

    def reset(self):
        """Clear all registered transforms."""
        self._transforms.clear()


def normalize_field(data, field, method='minmax'):
    """Normalize a numeric field across all records.

    Methods: 'minmax' (0-1 range), 'zscore' (mean=0, std=1)
    """
    values = [row[field] for row in data if field in row and row[field] is not None]
    if not values:
        return data

    result = copy.deepcopy(data)

    if method == 'minmax':
        min_val = min(values)
        max_val = max(values)
        range_val = max_val - min_val
        if range_val == 0:
            for row in result:
                if field in row and row[field] is not None:
                    row[field] = 0.0
        else:
            for row in result:
                if field in row and row[field] is not None:
                    row[field] = (row[field] - min_val) / range_val

    elif method == 'zscore':
        mean = sum(values) / len(values)
        variance = sum((v - mean) ** 2 for v in values) / len(values)
        std = math.sqrt(variance)
        if std == 0:
            for row in result:
                if field in row and row[field] is not None:
                    row[field] = 0.0
        else:
            for row in result:
                if field in row and row[field] is not None:
                    row[field] = (row[field] - mean) / std
    else:
        raise ValueError(f"Unknown normalization method: {method}")

    return result


def rename_fields(data, mapping):
    """Rename fields according to a mapping dict."""
    result = []
    for row in data:
        new_row = {}
        for key, value in row.items():
            new_key = mapping.get(key, key)
            new_row[new_key] = value
        result.append(new_row)
    return result


def filter_records(data, predicate):
    """Filter records using a predicate function."""
    return [row for row in data if predicate(row)]


def add_computed_field(data, field_name, compute_func):
    """Add a computed field to each record."""
    result = copy.deepcopy(data)
    for row in result:
        row[field_name] = compute_func(row)
    return result
