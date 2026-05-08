"""Alert engine - currently fires alert on every error."""


class AlertEngine:
    """Evaluates alert rules against detected anomalies.

    Currently fires an alert for every error entry.
    TODO: Load and evaluate rules from config.
    TODO: Implement cooldown periods.
    TODO: Implement severity escalation.
    TODO: Implement maintenance window suppression.
    TODO: Implement alert grouping.
    """

    def __init__(self, config=None):
        self.config = config or {}
        self.alerts = []

    def evaluate(self, anomalies, entries=None):
        """Evaluate alert rules against anomalies.

        Currently fires an alert for every anomaly.
        """
        for anomaly in anomalies:
            self.alerts.append({
                "rule_id": "default",
                "service": anomaly.get("details", {}).get("service", "unknown"),
                "severity": "critical",
                "timestamp": anomaly.get("timestamp"),
                "message": "Error detected: " + str(anomaly.get("details", {}).get("message", "")),
                "suppressed": False,
            })
        return self.alerts

    def get_alerts(self):
        """Return all alerts."""
        return self.alerts
