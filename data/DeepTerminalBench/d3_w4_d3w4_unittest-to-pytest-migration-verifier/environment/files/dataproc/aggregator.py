"""Statistical aggregation module for data records."""

import math
from collections import defaultdict


class AggregationError(Exception):
    """Raised when aggregation fails."""
    pass


def aggregate(data, group_by, metrics):
    """Aggregate data by grouping field and computing metrics.

    Args:
        data: list of dicts
        group_by: field name to group by
        metrics: dict of {output_name: (field, agg_func)}
            agg_func can be: 'sum', 'mean', 'min', 'max', 'count', 'median', 'std'

    Returns:
        list of dicts with group_by field and computed metrics
    """
    groups = defaultdict(list)
    for row in data:
        if group_by not in row:
            raise AggregationError(f"Group field '{group_by}' not found in record")
        key = row[group_by]
        groups[key].append(row)

    results = []
    for key, rows in sorted(groups.items()):
        result = {group_by: key}
        for metric_name, (field, func) in metrics.items():
            values = []
            for row in rows:
                if field in row and row[field] is not None:
                    try:
                        values.append(float(row[field]))
                    except (ValueError, TypeError):
                        pass
            result[metric_name] = _compute_agg(values, func)
        results.append(result)
    return results


def _compute_agg(values, func):
    """Compute aggregation function on a list of values."""
    if not values and func != 'count':
        return None

    if func == 'sum':
        return sum(values)
    elif func == 'mean':
        return sum(values) / len(values) if values else None
    elif func == 'min':
        return min(values)
    elif func == 'max':
        return max(values)
    elif func == 'count':
        return len(values)
    elif func == 'median':
        return _median(values)
    elif func == 'std':
        return _std(values)
    else:
        raise AggregationError(f"Unknown aggregation function: {func}")


def _median(values):
    """Compute median of a list of values."""
    if not values:
        return None
    sorted_vals = sorted(values)
    n = len(sorted_vals)
    mid = n // 2
    if n % 2 == 0:
        return (sorted_vals[mid - 1] + sorted_vals[mid]) / 2
    return sorted_vals[mid]


def _std(values):
    """Compute sample standard deviation."""
    if len(values) < 2:
        return 0.0
    mean = sum(values) / len(values)
    variance = sum((v - mean) ** 2 for v in values) / (len(values) - 1)
    return math.sqrt(variance)


def pivot_table(data, index_field, column_field, value_field, agg_func='sum'):
    """Create a pivot table from data.

    Args:
        data: list of dicts
        index_field: field for row index
        column_field: field for column headers
        value_field: field containing values
        agg_func: aggregation function

    Returns:
        dict with 'index', 'columns', 'values' keys
    """
    pivot = defaultdict(lambda: defaultdict(list))
    all_columns = set()

    for row in data:
        idx = row.get(index_field)
        col = row.get(column_field)
        val = row.get(value_field)
        if idx is not None and col is not None and val is not None:
            try:
                pivot[idx][col].append(float(val))
                all_columns.add(col)
            except (ValueError, TypeError):
                pass

    columns = sorted(all_columns)
    result_rows = []
    for idx in sorted(pivot.keys()):
        row_data = {index_field: idx}
        for col in columns:
            vals = pivot[idx].get(col, [])
            row_data[col] = _compute_agg(vals, agg_func) if vals else 0.0
        result_rows.append(row_data)

    return {
        'index': index_field,
        'columns': columns,
        'data': result_rows
    }
