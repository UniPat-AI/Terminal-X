"""Data export module supporting multiple output formats."""

import csv
import json
import os
import logging

from dataproc.utils import ensure_dir

logger = logging.getLogger(__name__)


class ExportError(Exception):
    """Raised when export fails."""
    pass


class DataExporter:
    """Export data to various formats."""

    SUPPORTED_FORMATS = ['csv', 'json', 'jsonl', 'tsv']

    def __init__(self, output_dir='.'):
        self.output_dir = output_dir
        ensure_dir(output_dir)

    def export(self, data, filename, format=None):
        """Export data to file in specified format."""
        if not data:
            raise ExportError("Cannot export empty data")

        if format is None:
            format = self._detect_format(filename)

        if format not in self.SUPPORTED_FORMATS:
            raise ExportError(f"Unsupported export format: {format}")

        path = os.path.join(self.output_dir, filename)
        exporter = getattr(self, f'_export_{format}')
        exporter(data, path)
        logger.info(f"Exported {len(data)} records to {path}")
        return path

    def _detect_format(self, filename):
        """Detect format from filename extension."""
        ext = os.path.splitext(filename)[1].lower()
        format_map = {'.csv': 'csv', '.json': 'json', '.jsonl': 'jsonl', '.tsv': 'tsv'}
        if ext not in format_map:
            raise ExportError(f"Cannot detect format for: {filename}")
        return format_map[ext]

    def _export_csv(self, data, path):
        """Export data as CSV."""
        fieldnames = list(data[0].keys())
        with open(path, 'w', newline='') as f:
            writer = csv.DictWriter(f, fieldnames=fieldnames)
            writer.writeheader()
            writer.writerows(data)

    def _export_json(self, data, path):
        """Export data as JSON array."""
        with open(path, 'w') as f:
            json.dump(data, f, indent=2, default=str)

    def _export_jsonl(self, data, path):
        """Export data as JSON Lines."""
        with open(path, 'w') as f:
            for record in data:
                f.write(json.dumps(record, default=str) + '\n')

    def _export_tsv(self, data, path):
        """Export data as TSV (tab-separated values)."""
        fieldnames = list(data[0].keys())
        with open(path, 'w', newline='') as f:
            writer = csv.DictWriter(f, fieldnames=fieldnames, delimiter='\t')
            writer.writeheader()
            writer.writerows(data)

    def export_summary(self, data, filename):
        """Export a summary report of the data."""
        summary = {
            'record_count': len(data),
            'fields': list(data[0].keys()) if data else [],
            'field_types': {},
            'null_counts': {}
        }
        if data:
            for field in data[0].keys():
                values = [row.get(field) for row in data]
                non_null = [v for v in values if v is not None]
                summary['null_counts'][field] = len(values) - len(non_null)
                if non_null:
                    summary['field_types'][field] = type(non_null[0]).__name__

        path = os.path.join(self.output_dir, filename)
        with open(path, 'w') as f:
            json.dump(summary, f, indent=2)
        return path
