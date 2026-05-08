"""MetricsCollector — central metric recording engine.

Currently stores raw values in a flat list per metric name.
Does not perform any aggregation, bucketing, or rate calculation.
"""

import time
import json


class MetricsCollector:
    """Collects raw metric values and stores them in memory."""

    def __init__(self):
        self._raw_values = {}  # name -> list of (timestamp, labels, value)

    def record(self, name, value, labels=None, timestamp=None):
        """Record a single metric observation.

        Args:
            name: Metric name string.
            value: Numeric value.
            labels: Optional dict of label key-value pairs.
            timestamp: Optional float epoch timestamp. Defaults to now.
        """
        if labels is None:
            labels = {}
        if timestamp is None:
            timestamp = time.time()
        if name not in self._raw_values:
            self._raw_values[name] = []
        self._raw_values[name].append((timestamp, dict(labels), value))

    def get_raw(self, name):
        """Return raw observations for a metric name."""
        return list(self._raw_values.get(name, []))

    def get_all_names(self):
        """Return all recorded metric names."""
        return list(self._raw_values.keys())

    def load_from_jsonl(self, filepath):
        """Load metric events from a JSONL file.

        Each line: {"name": "...", "labels": {...}, "value": 0.1, "timestamp": 1700000000.0}
        """
        with open(filepath, 'r') as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                event = json.loads(line)
                self.record(
                    name=event['name'],
                    value=event.get('value', 0),
                    labels=event.get('labels', {}),
                    timestamp=event.get('timestamp'),
                )

    def count(self, name=None):
        """Return total number of observations, optionally filtered by name."""
        if name:
            return len(self._raw_values.get(name, []))
        return sum(len(v) for v in self._raw_values.values())
