"""Time-series storage: stores metric data points, supports range queries and downsampling."""

from typing import Dict, List, Tuple, Optional
from collections import defaultdict


class TimeSeriesStore:
    """In-memory time-series database indexed by (metric_name, label_key)."""

    def __init__(self):
        # key: (metric_name, label_key) -> sorted list of (timestamp, value)
        self._data: Dict[Tuple[str, str], List[Tuple[float, float]]] = defaultdict(list)

    def insert(self, name: str, label_key: str, timestamp: float, value: float):
        """Insert a data point, maintaining time order."""
        series = self._data[(name, label_key)]
        series.append((timestamp, value))
        series.sort(key=lambda x: x[0])

    def insert_batch(self, points: list):
        """Insert a batch of MetricPoint objects."""
        for p in points:
            self.insert(p.name, p.label_key(), p.timestamp, p.value)

    def get_series(self, name: str, label_key: str = "") -> List[Tuple[float, float]]:
        """Return the full time series for a given metric and label key."""
        return list(self._data.get((name, label_key), []))

    def range_query(self, name: str, label_key: str,
                    start: float, end: float) -> List[Tuple[float, float]]:
        """Return data points within [start, end) time range.

        BUG 3: End bound is exclusive, so querying the exact last
        timestamp excludes it. Should be inclusive on both bounds.
        """
        series = self._data.get((name, label_key), [])
        # BUG 3: Uses < for end bound (exclusive), should be <=
        return [(ts, val) for ts, val in series if start <= ts < end]

    def downsample(self, name: str, label_key: str,
                   window_size: float) -> List[Tuple[float, float]]:
        """Downsample a series by averaging values within time windows.

        Args:
            name: Metric name
            label_key: Label key
            window_size: Window size in seconds

        Returns:
            List of (window_start, average_value) tuples
        """
        series = self._data.get((name, label_key), [])
        if not series:
            return []

        windows: Dict[float, List[float]] = defaultdict(list)
        for ts, val in series:
            window_start = ts - (ts % window_size)
            windows[window_start].append(val)

        result = []
        for window_start in sorted(windows.keys()):
            values = windows[window_start]
            # BUG 4: Divides by window_size (seconds) instead of len(values)
            avg = sum(values) / window_size
            result.append((window_start, avg))
        return result

    def list_metrics(self) -> List[Tuple[str, str]]:
        """Return all (metric_name, label_key) pairs in the store."""
        return list(self._data.keys())

    def latest(self, name: str, label_key: str = "") -> Optional[Tuple[float, float]]:
        """Return the latest data point for a metric."""
        series = self._data.get((name, label_key), [])
        if not series:
            return None
        return series[-1]

    def count(self, name: str, label_key: str = "") -> int:
        """Return the number of data points for a metric."""
        return len(self._data.get((name, label_key), []))
