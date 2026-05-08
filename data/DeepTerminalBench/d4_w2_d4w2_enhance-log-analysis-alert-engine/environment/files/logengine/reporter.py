"""Incident report generator - currently produces single-line summary."""


class IncidentReporter:
    """Generates incident reports from analysis results.

    Currently generates a minimal single-line summary.
    TODO: Generate structured JSON report with timeline, root cause, impact.
    """

    def __init__(self):
        self.report = None

    def generate(self, entries=None, correlations=None, anomalies=None, alerts=None):
        """Generate an incident report.

        Currently just counts errors.
        """
        error_count = 0
        if entries:
            error_count = sum(1 for e in entries if e.get("level") == "ERROR")
        self.report = {
            "summary": f"Found {error_count} errors.",
        }
        return self.report

    def get_report(self):
        """Return the generated report."""
        return self.report
