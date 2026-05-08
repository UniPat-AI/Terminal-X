"""Metric registry — stores named metrics.

Missing features:
- Cardinality limiting (max unique label combinations per metric)
- Metric family grouping
- Metadata (help/type strings)
"""


class MetricRegistry:
    """Central registry for all metrics.

    Currently stores metrics by name without cardinality limits,
    family grouping, or metadata management.
    """

    def __init__(self):
        self._metrics = {}  # name -> metric object

    def register(self, name, metric):
        """Register a metric by name."""
        self._metrics[name] = metric

    def get(self, name):
        """Get a metric by name."""
        return self._metrics.get(name)

    def get_all(self):
        """Return all registered metrics."""
        return dict(self._metrics)

    def names(self):
        """Return all metric names."""
        return list(self._metrics.keys())

    def unregister(self, name):
        """Remove a metric by name."""
        self._metrics.pop(name, None)
