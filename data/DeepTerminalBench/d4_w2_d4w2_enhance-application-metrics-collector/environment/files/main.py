"""Main entry point for metrics collection and export pipeline.

Reads metric events from a JSONL stream, processes them through the
metrics collection system, and exports results in multiple formats.

Usage:
    python3 /app/main.py
"""

import json
import os
import sys

# Ensure /app is on the path
sys.path.insert(0, '/app')

from metrics.collector import MetricsCollector
from metrics.histogram import HistogramMetric
from metrics.gauge import GaugeMetric
from metrics.counter import CounterMetric
from metrics.registry import MetricRegistry
from metrics.exporter import MetricExporter


def load_config(path):
    """Load metrics configuration from JSON file."""
    with open(path, 'r') as f:
        return json.load(f)


def main():
    config = load_config('/app/config/metrics.json')

    # Create output directory
    os.makedirs('/app/output', exist_ok=True)

    # Initialize collector
    collector = MetricsCollector()

    # Load events
    data_path = '/app/data/metrics_stream.jsonl'
    if os.path.exists(data_path):
        collector.load_from_jsonl(data_path)

    # Initialize registry
    registry = MetricRegistry()

    # Create histogram metrics
    for metric_name, boundaries in config.get('histogram_boundaries', {}).items():
        hist = HistogramMetric(
            name=metric_name,
            help_text=f"Histogram for {metric_name}",
            boundaries=boundaries
        )
        registry.register(metric_name, hist)

    # Process raw events into typed metrics
    for name in collector.get_all_names():
        raw = collector.get_raw(name)
        metric = registry.get(name)

        if metric and isinstance(metric, HistogramMetric):
            # Feed observations into histogram
            for ts, labels, value in raw:
                metric.observe(value, labels)
        elif name.endswith('_total'):
            # Counter metric
            counter = CounterMetric(name=name, help_text=f"Counter for {name}")
            for ts, labels, value in raw:
                counter.inc(max(0, value), labels)
            registry.register(name, counter)
        else:
            # Gauge metric
            gauge = GaugeMetric(name=name, help_text=f"Gauge for {name}")
            for ts, labels, value in raw:
                gauge.set(value, labels)
            registry.register(name, gauge)

    # Export
    exporter = MetricExporter(registry)

    prom_path = config['export']['prometheus_file']
    exporter.export_text(prom_path)

    print(f"Exported metrics to {prom_path}")
    print(f"Total metric names: {len(registry.names())}")
    print(f"Total observations: {collector.count()}")


if __name__ == '__main__':
    main()
