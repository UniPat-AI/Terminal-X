"""Counter metric — monotonically increasing.

Missing features:
- Rate calculation over sliding time windows (1m, 5m, 15m)
- Counter reset detection
"""


class CounterMetric:
    """A monotonically increasing counter.

    Currently only supports increment. Missing rate calculation
    over sliding windows and counter reset detection.
    """

    def __init__(self, name, help_text=""):
        self.name = name
        self.help_text = help_text
        self._values = {}  # labels_key -> current_total

    def _labels_key(self, labels):
        """Create a hashable key from labels dict."""
        if not labels:
            return ()
        return tuple(sorted(labels.items()))

    def inc(self, amount=1, labels=None):
        """Increment the counter."""
        if labels is None:
            labels = {}
        if amount < 0:
            raise ValueError("Counter can only be incremented (amount >= 0)")
        key = self._labels_key(labels)
        self._values[key] = self._values.get(key, 0) + amount

    def get(self, labels=None):
        """Get the current counter value."""
        if labels is None:
            labels = {}
        key = self._labels_key(labels)
        return self._values.get(key, 0)

    def get_all(self):
        """Return all label_key -> value pairs."""
        return dict(self._values)
