"""Pipeline orchestration: CLI entry point for the metrics system."""

import json
import sys
import os

from collector import MetricsCollector
from time_series import TimeSeriesStore
from aggregator import MetricsAggregator
from alerter import AlertEvaluator
from dashboard import DashboardBuilder
from exporter import MetricsExporter


def load_config(config_path: str) -> dict:
    """Load pipeline configuration from JSON."""
    with open(config_path, 'r') as f:
        return json.load(f)


def run_pipeline(config_path: str = "/app/config.json",
                 metrics_dir: str = "/app/metrics_data",
                 output_dir: str = "/app/output"):
    """Run the complete metrics pipeline.

    Steps:
      1. Collect metrics from service JSON files
      2. Store in time-series DB
      3. Aggregate statistics
      4. Evaluate alert rules
      5. Build dashboard
      6. Export results
    """
    config = load_config(config_path)

    # Step 1: Collect
    collector = MetricsCollector()
    points = collector.collect_directory(metrics_dir)
    print(f"Collected {len(points)} metric points")

    # Step 2: Store
    store = TimeSeriesStore()
    store.insert_batch(points)
    print(f"Stored metrics for {len(store.list_metrics())} series")

    # Step 3: Aggregate
    aggregator = MetricsAggregator(store)
    aggregated = {}
    for name, label_key in store.list_metrics():
        key = f"{name}|{label_key}" if label_key else name
        aggregated[key] = aggregator.aggregate(name, label_key)
    print(f"Aggregated {len(aggregated)} metric series")

    # Step 4: Alerts
    alert_rules = config.get("alert_rules", [])
    evaluator = AlertEvaluator()
    # Use a fixed reference time for reproducibility
    ref_time = config.get("reference_time", 1700010000)
    alerts = evaluator.evaluate_rules(alert_rules, aggregated, ref_time)
    print(f"Evaluated {len(alert_rules)} rules, {len(alerts)} alerts triggered")

    # Step 5: Dashboard
    panels = config.get("dashboard_panels", [])
    dashboard = DashboardBuilder(store, aggregator)
    dashboard_text = dashboard.build(panels)

    # Step 6: Export
    exporter = MetricsExporter(store, output_dir)
    exporter.export_json()
    exporter.export_csv()
    exporter.export_dashboard(dashboard_text)
    exporter.export_alerts(alerts)
    exporter.export_summary(aggregated)

    print(f"Pipeline complete. Output written to {output_dir}")

    # Write bug report template
    report_path = os.path.join(output_dir, "bug_report.json")
    if not os.path.exists(report_path):
        template = [
            {
                "bug_id": i,
                "file": "",
                "function": "",
                "line_number": 0,
                "symptom": "",
                "root_cause": "",
                "fix_description": ""
            }
            for i in range(1, 10)
        ]
        with open(report_path, 'w') as f:
            json.dump(template, f, indent=2)
        print(f"Bug report template written to {report_path}")

    return {
        "points_collected": len(points),
        "series_stored": len(store.list_metrics()),
        "alerts_triggered": len(alerts),
        "output_dir": output_dir
    }


if __name__ == "__main__":
    config = "/app/config.json"
    metrics = "/app/metrics_data"
    output = "/app/output"

    if len(sys.argv) > 1:
        config = sys.argv[1]
    if len(sys.argv) > 2:
        metrics = sys.argv[2]
    if len(sys.argv) > 3:
        output = sys.argv[3]

    result = run_pipeline(config, metrics, output)
    print(json.dumps(result, indent=2))
