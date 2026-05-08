"""Metric exporter — currently writes plain text.

Must be enhanced to export:
- Prometheus exposition format (with TYPE, HELP, labels, histogram suffixes)
- JSON format (structured dump with all metadata)
"""


class MetricExporter:
    """Exports metrics to various formats.

    Currently only writes a simple plain-text dump.
    Must support Prometheus exposition format and JSON.
    """

    def __init__(self, registry):
        self.registry = registry

    def export_text(self, filepath):
        """Export all metrics as plain text.

        Format:
            metric_name value
            metric_name{label="val"} value
        """
        lines = []
        for name, metric in self.registry.get_all().items():
            if hasattr(metric, 'get_all'):
                for labels_key, value in metric.get_all().items():
                    if labels_key:
                        label_str = ",".join(f'{k}="{v}"' for k, v in labels_key)
                        lines.append(f"{name}{{{label_str}}} {value}")
                    else:
                        lines.append(f"{name} {value}")
            elif hasattr(metric, 'get_observations'):
                lines.append(f"# {name}: {len(metric.get_observations())} observations")

        with open(filepath, 'w') as f:
            f.write("\n".join(lines) + "\n")
