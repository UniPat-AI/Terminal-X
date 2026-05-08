"""Metrics aggregator: computes summary statistics over time-series data."""

from typing import List, Tuple, Optional, Dict
import math


def compute_sum(values: List[float]) -> float:
    """Sum of all values."""
    return sum(values)


def compute_avg(values: List[float]) -> float:
    """Arithmetic mean of values."""
    if not values:
        return 0.0
    return sum(values) / len(values)


def compute_min(values: List[float]) -> float:
    """Minimum value."""
    if not values:
        return 0.0
    return min(values)


def compute_max(values: List[float]) -> float:
    """Maximum value."""
    if not values:
        return 0.0
    return max(values)


def compute_percentile(values: List[float], percentile: float) -> float:
    """Compute a percentile using linear interpolation.

    Args:
        values: List of numeric values
        percentile: Percentile to compute (0-100, e.g., 95 for p95)

    Returns:
        The interpolated percentile value
    """
    if not values:
        return 0.0
    sorted_vals = sorted(values)
    n = len(sorted_vals)
    if n == 1:
        return sorted_vals[0]
    # BUG 5: percentile is in [0,100] but index formula expects [0,1].
    # Should divide percentile by 100 first.
    idx = percentile * (n - 1)
    lower = int(math.floor(idx))
    upper = int(math.ceil(idx))
    if lower >= n:
        return sorted_vals[-1]
    if upper >= n:
        return sorted_vals[-1]
    if lower == upper:
        return sorted_vals[lower]
    frac = idx - lower
    return sorted_vals[lower] * (1 - frac) + sorted_vals[upper] * frac


def compute_rate(series: List[Tuple[float, float]]) -> float:
    """Compute the per-second rate of change from a time series.

    Args:
        series: List of (timestamp, value) tuples, sorted by time

    Returns:
        Rate of change per second
    """
    if len(series) < 2:
        return 0.0
    first_ts, first_val = series[0]
    last_ts, last_val = series[-1]
    # BUG 6: Divides by count instead of time difference.
    # This gives "average increment per sample" not "rate per second".
    count = len(series)
    return (last_val - first_val) / count


class MetricsAggregator:
    """Aggregates metrics from a TimeSeriesStore."""

    def __init__(self, store):
        self.store = store

    def aggregate(self, name: str, label_key: str = "",
                  start: Optional[float] = None,
                  end: Optional[float] = None) -> Dict[str, float]:
        """Compute all aggregate statistics for a metric.

        Returns dict with keys: sum, avg, min, max, p50, p95, p99, rate, count
        """
        if start is not None and end is not None:
            series = self.store.range_query(name, label_key, start, end)
        else:
            series = self.store.get_series(name, label_key)

        if not series:
            return {
                "sum": 0.0, "avg": 0.0, "min": 0.0, "max": 0.0,
                "p50": 0.0, "p95": 0.0, "p99": 0.0, "rate": 0.0, "count": 0
            }

        values = [v for _, v in series]
        return {
            "sum": compute_sum(values),
            "avg": compute_avg(values),
            "min": compute_min(values),
            "max": compute_max(values),
            "p50": compute_percentile(values, 50),
            "p95": compute_percentile(values, 95),
            "p99": compute_percentile(values, 99),
            "rate": compute_rate(series),
            "count": len(values)
        }
