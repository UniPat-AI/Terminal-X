"""Exporter: writes metrics and dashboards to JSON and CSV formats."""

import json
import csv
import os
from datetime import datetime
from typing import List, Dict, Any, Optional


class MetricsExporter:
    """Exports metrics data and dashboard output to files."""

    def __init__(self, store, output_dir: str = "/app/output"):
        self.store = store
        self.output_dir = output_dir
        os.makedirs(output_dir, exist_ok=True)

    def export_json(self, filename: str = "metrics_export.json") -> str:
        """Export all metrics to a JSON file.

        Returns:
            Path to the written file
        """
        filepath = os.path.join(self.output_dir, filename)
        data = {}

        for name, label_key in self.store.list_metrics():
            series = self.store.get_series(name, label_key)
            key = f"{name}|{label_key}" if label_key else name
            data[key] = [
                {
                    "timestamp": datetime.fromtimestamp(ts).isoformat(),
                    "value": val
                }
                for ts, val in series
            ]

        with open(filepath, 'w') as f:
            json.dump(data, f, indent=2)
        return filepath

    def export_csv(self, filename: str = "metrics_export.csv") -> str:
        """Export all metrics to a CSV file.

        Returns:
            Path to the written file
        """
        filepath = os.path.join(self.output_dir, filename)

        with open(filepath, 'w', newline='') as f:
            writer = csv.writer(f)
            writer.writerow(["timestamp", "metric", "labels", "value"])

            for name, label_key in self.store.list_metrics():
                series = self.store.get_series(name, label_key)
                for ts, val in series:
                    ts_str = datetime.fromtimestamp(ts).isoformat()
                    # BUG 9: Column order in writerow doesn't match header.
                    # Header says timestamp,metric,labels,value but data
                    # writes value,metric,labels,timestamp.
                    writer.writerow([val, name, label_key, ts_str])

        return filepath

    def export_dashboard(self, dashboard_text: str,
                         filename: str = "dashboard.txt") -> str:
        """Export dashboard text to a file.

        Returns:
            Path to the written file
        """
        filepath = os.path.join(self.output_dir, filename)
        with open(filepath, 'w') as f:
            f.write(dashboard_text)
        return filepath

    def export_alerts(self, alerts: list,
                      filename: str = "alerts.json") -> str:
        """Export triggered alerts to a JSON file.

        Returns:
            Path to the written file
        """
        filepath = os.path.join(self.output_dir, filename)
        data = [a.to_dict() for a in alerts]
        with open(filepath, 'w') as f:
            json.dump(data, f, indent=2)
        return filepath

    def export_summary(self, aggregated: Dict[str, Dict],
                       filename: str = "summary.json") -> str:
        """Export aggregated metric summary to a JSON file.

        Returns:
            Path to the written file
        """
        filepath = os.path.join(self.output_dir, filename)
        with open(filepath, 'w') as f:
            json.dump(aggregated, f, indent=2)
        return filepath
