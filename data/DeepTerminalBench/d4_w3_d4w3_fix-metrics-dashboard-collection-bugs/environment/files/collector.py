"""Metrics collector: reads metric data from JSON service endpoints."""

import json
import os
from typing import Dict, List, Any, Optional


class MetricPoint:
    """A single metric data point."""

    def __init__(self, name: str, value: float, timestamp: float,
                 metric_type: str, labels: Optional[Dict[str, str]] = None):
        self.name = name
        self.value = value
        self.timestamp = timestamp
        self.metric_type = metric_type  # "counter", "gauge", "histogram"
        self.labels = labels or {}

    def label_key(self) -> str:
        """Return a canonical string key for the labels."""
        if not self.labels:
            return ""
        parts = sorted(self.labels.items())
        return ",".join(f"{k}={v}" for k, v in parts)

    def __repr__(self):
        return f"MetricPoint({self.name}, {self.value}, ts={self.timestamp})"


class MetricsCollector:
    """Collects metrics from JSON files representing service endpoints."""

    def __init__(self):
        self._previous_counters: Dict[str, float] = {}
        self._histogram_boundaries = [0, 10, 25, 50, 100, 250, 500, 1000, float('inf')]

    def collect_from_file(self, filepath: str) -> List[MetricPoint]:
        """Read metrics from a JSON file and return parsed MetricPoints."""
        with open(filepath, 'r') as f:
            data = json.load(f)

        points = []
        service = data.get("service", "unknown")
        for entry in data.get("metrics", []):
            name = entry["name"]
            metric_type = entry.get("type", "gauge")
            labels = entry.get("labels", {})
            labels["service"] = service

            if metric_type == "counter":
                pts = self._process_counter(name, entry, labels)
            elif metric_type == "histogram":
                pts = self._process_histogram(name, entry, labels)
            else:
                pts = self._process_gauge(name, entry, labels)

            points.extend(pts)
        return points

    def _process_counter(self, name: str, entry: dict,
                         labels: dict) -> List[MetricPoint]:
        """Process counter metrics, computing deltas between samples."""
        points = []
        key = f"{name}|{json.dumps(labels, sort_keys=True)}"
        for sample in entry.get("samples", []):
            ts = sample["timestamp"]
            raw_value = sample["value"]
            prev = self._previous_counters.get(key)
            if prev is not None:
                # BUG 1: Does not handle counter resets.
                # When raw_value < prev, counter was reset; delta should be raw_value.
                delta = raw_value - prev
            else:
                delta = raw_value
            self._previous_counters[key] = raw_value
            points.append(MetricPoint(name, delta, ts, "counter", dict(labels)))
        return points

    def _process_histogram(self, name: str, entry: dict,
                           labels: dict) -> List[MetricPoint]:
        """Bucket observed values into histogram boundaries."""
        points = []
        boundaries = self._histogram_boundaries
        for sample in entry.get("samples", []):
            ts = sample["timestamp"]
            value = sample["value"]
            # BUG 2: Iterates boundaries in REVERSE, so value matches
            # the first (largest) boundary. A value of 15 hits boundary
            # 1000 first and lands in [500,1000] instead of [10,25].
            assigned_bucket = None
            for i in range(len(boundaries) - 1, 0, -1):
                if value <= boundaries[i]:
                    assigned_bucket = f"{boundaries[i-1]}-{boundaries[i]}"
            if assigned_bucket is None:
                assigned_bucket = f"0-{boundaries[1]}"
            bucket_labels = dict(labels)
            bucket_labels["bucket"] = assigned_bucket
            points.append(MetricPoint(
                f"{name}_bucket", 1.0, ts, "histogram", bucket_labels
            ))
        return points

    def _process_gauge(self, name: str, entry: dict,
                       labels: dict) -> List[MetricPoint]:
        """Process gauge metrics (simple instantaneous values)."""
        points = []
        for sample in entry.get("samples", []):
            ts = sample["timestamp"]
            value = sample["value"]
            points.append(MetricPoint(name, value, ts, "gauge", dict(labels)))
        return points

    def collect_directory(self, dirpath: str) -> List[MetricPoint]:
        """Collect metrics from all JSON files in a directory."""
        all_points = []
        if not os.path.isdir(dirpath):
            return all_points
        for fname in sorted(os.listdir(dirpath)):
            if fname.endswith('.json'):
                fpath = os.path.join(dirpath, fname)
                all_points.extend(self.collect_from_file(fpath))
        return all_points
