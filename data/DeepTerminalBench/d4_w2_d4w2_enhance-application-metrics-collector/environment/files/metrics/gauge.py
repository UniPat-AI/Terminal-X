"""Gauge metric — set, increment, decrement.

Missing features:
- Min/max tracking per time window
- Timestamp of last update
"""

import time


class GaugeMetric:
    """A gauge metric that can go up and down.

    Currently supports set/inc/dec but lacks per-window min/max tracking
    and last-update timestamps.
    """

    def __init__(self, name, help_text=""):
        self.name = name
        self.help_text = help_text
        self._values = {}  # labels_key -> current_value

    def _labels_key(self, labels):
        """Create a hashable key from labels dict."""
        if not labels:
            return ()
        return tuple(sorted(labels.items()))

    def set(self, value, labels=None):
        """Set the gauge to a specific value."""
        if labels is None:
            labels = {}
        key = self._labels_key(labels)
        self._values[key] = value

    def inc(self, amount=1, labels=None):
        """Increment the gauge."""
        if labels is None:
            labels = {}
        key = self._labels_key(labels)
        self._values[key] = self._values.get(key, 0) + amount

    def dec(self, amount=1, labels=None):
        """Decrement the gauge."""
        if labels is None:
            labels = {}
        key = self._labels_key(labels)
        self._values[key] = self._values.get(key, 0) - amount

    def get(self, labels=None):
        """Get the current value."""
        if labels is None:
            labels = {}
        key = self._labels_key(labels)
        return self._values.get(key, 0)

    def get_all(self):
        """Return all label_key -> value pairs."""
        return dict(self._values)
