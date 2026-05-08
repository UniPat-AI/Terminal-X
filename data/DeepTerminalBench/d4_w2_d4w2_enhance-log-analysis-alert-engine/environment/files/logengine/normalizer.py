"""Log normalizer - currently handles only basic timestamp format."""

from datetime import datetime


class LogNormalizer:
    """Normalizes log entries to a common format.

    Currently only converts syslog timestamps.
    TODO: Support Unix epoch, ISO 8601 with timezone, Apache format, relative timestamps.
    TODO: Implement deduplication.
    """

    def __init__(self, reference_time=None):
        self.reference_time = reference_time or datetime.utcnow()
        self._seen = set()

    def normalize(self, entries):
        """Normalize a list of LogEntry objects."""
        normalized = []
        for entry in entries:
            d = entry.to_dict()
            ts = self._normalize_timestamp(d["timestamp"])
            if ts:
                d["timestamp"] = ts
            normalized.append(d)
        return normalized

    def _normalize_timestamp(self, ts_str):
        """Convert timestamp string to UTC ISO 8601.

        Currently only handles syslog format: 'MMM DD HH:MM:SS'
        """
        try:
            now = datetime.utcnow()
            dt = datetime.strptime(ts_str, "%b %d %H:%M:%S")
            dt = dt.replace(year=now.year)
            return dt.strftime("%Y-%m-%dT%H:%M:%SZ")
        except (ValueError, TypeError):
            return ts_str
