#!/usr/bin/env python3
"""Log Analysis & Alert Engine - Main Entry Point.

Processes log files from /app/data/, runs analysis pipeline,
and writes results to /app/output/.
"""

import json
import os
import glob

from logengine.parser import LogParser
from logengine.normalizer import LogNormalizer
from logengine.correlator import RequestCorrelator
from logengine.detector import AnomalyDetector
from logengine.alerter import AlertEngine
from logengine.reporter import IncidentReporter


def load_config(path):
    """Load a JSON config file."""
    try:
        with open(path, 'r') as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def main():
    data_dir = "/app/data"
    output_dir = "/app/output"
    os.makedirs(output_dir, exist_ok=True)

    # Load configs
    alerts_config = load_config("/app/config/alerts.json")
    services_config = load_config("/app/config/services.json")

    # Phase 1: Parse all log files
    parser = LogParser()
    log_files = sorted(glob.glob(os.path.join(data_dir, "*")))
    for lf in log_files:
        if os.path.isfile(lf):
            parser.parse_file(lf)

    all_entries = parser.get_all_entries()
    print(f"Parsed {len(all_entries)} entries ({parser.get_malformed_count()} malformed)")

    # Phase 2: Normalize timestamps and deduplicate
    normalizer = LogNormalizer()
    normalized = normalizer.normalize(all_entries)
    # Sort by timestamp
    normalized.sort(key=lambda e: e.get("timestamp", ""))
    print(f"Normalized {len(normalized)} entries")

    # Phase 3: Correlate across services
    correlator = RequestCorrelator()
    correlations = correlator.correlate(normalized)
    print(f"Found {len(correlations)} correlation chains")

    # Phase 4: Detect anomalies
    detector = AnomalyDetector()
    anomalies = detector.detect(normalized)
    print(f"Detected {len(anomalies)} anomalies")

    # Phase 5: Evaluate alert rules
    alerter = AlertEngine(config=alerts_config)
    alerts = alerter.evaluate(anomalies, entries=normalized)
    print(f"Generated {len(alerts)} alerts")

    # Phase 6: Generate incident report
    reporter = IncidentReporter()
    report = reporter.generate(
        entries=normalized,
        correlations=correlations,
        anomalies=anomalies,
        alerts=alerts,
    )

    # Write outputs
    with open(os.path.join(output_dir, "normalized_logs.jsonl"), 'w') as f:
        for entry in normalized:
            f.write(json.dumps(entry) + "\n")

    with open(os.path.join(output_dir, "correlations.json"), 'w') as f:
        json.dump(correlations, f, indent=2)

    with open(os.path.join(output_dir, "anomalies.json"), 'w') as f:
        json.dump(anomalies, f, indent=2)

    with open(os.path.join(output_dir, "alerts.json"), 'w') as f:
        json.dump(alerts, f, indent=2)

    with open(os.path.join(output_dir, "incident_report.json"), 'w') as f:
        json.dump(report, f, indent=2)

    print("Pipeline complete. Outputs written to /app/output/")


if __name__ == "__main__":
    main()
