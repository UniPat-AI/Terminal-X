"""Anomaly detection module - currently only detects ERROR level."""


class AnomalyDetector:
    """Detects anomalies in log streams.

    Currently only flags entries with ERROR level.
    TODO: Implement rate spike detection (>3x baseline in 1-min windows).
    TODO: Implement new error pattern detection.
    TODO: Implement error storm detection (>10 errors in 30s per service).
    TODO: Implement service degradation detection.
    """

    def __init__(self):
        self.anomalies = []

    def detect(self, entries):
        """Detect anomalies in normalized log entries.

        Currently just returns entries with ERROR level.
        """
        for entry in entries:
            if entry.get("level") == "ERROR":
                self.anomalies.append({
                    "type": "error",
                    "timestamp": entry.get("timestamp"),
                    "details": {
                        "service": entry.get("service"),
                        "message": entry.get("message"),
                    }
                })
        return self.anomalies

    def get_anomalies(self):
        """Return detected anomalies."""
        return self.anomalies
