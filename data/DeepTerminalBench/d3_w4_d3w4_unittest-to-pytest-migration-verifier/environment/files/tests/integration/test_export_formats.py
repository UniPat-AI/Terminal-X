"""Tests for export format handling.

Uses: setUpModule/tearDownModule, subTest (4 export formats)
Total tests: 6 regular + 4 subTests = 10 test points
"""

import unittest
import os
import tempfile
import shutil
import json


# Module-level setup/teardown
_module_output_dir = None


def setUpModule():
    """Create shared output directory for all export tests."""
    global _module_output_dir
    _module_output_dir = tempfile.mkdtemp(prefix='export_test_')


def tearDownModule():
    """Remove shared output directory."""
    global _module_output_dir
    if _module_output_dir and os.path.exists(_module_output_dir):
        shutil.rmtree(_module_output_dir, ignore_errors=True)


class TestExportFormats(unittest.TestCase):
    """Test exporting data in different formats."""

    def setUp(self):
        """Set up test data."""
        self.test_data = [
            {"name": "Alice", "value": 100, "active": True},
            {"name": "Bob", "value": 200, "active": False},
            {"name": "Charlie", "value": 300, "active": True},
        ]

    def test_export_all_formats(self):
        """Test exporting to all supported formats using subTest."""
        from dataproc.exporter import DataExporter

        formats = [
            ('csv', 'output.csv'),
            ('json', 'output.json'),
            ('jsonl', 'output.jsonl'),
            ('tsv', 'output.tsv'),
        ]

        exporter = DataExporter(_module_output_dir)
        for fmt, filename in formats:
            with self.subTest(format=fmt):
                path = exporter.export(self.test_data, filename, format=fmt)
                self.assertTrue(os.path.exists(path),
                              f"Export file not created for format: {fmt}")
                # Check file is non-empty
                self.assertGreater(os.path.getsize(path), 0)

    def test_csv_content(self):
        """Test CSV export content correctness."""
        from dataproc.exporter import DataExporter
        import csv

        exporter = DataExporter(_module_output_dir)
        path = exporter.export(self.test_data, 'verify.csv', format='csv')

        with open(path, 'r') as f:
            reader = csv.DictReader(f)
            rows = list(reader)
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0]['name'], 'Alice')

    def test_json_content(self):
        """Test JSON export content correctness."""
        from dataproc.exporter import DataExporter

        exporter = DataExporter(_module_output_dir)
        path = exporter.export(self.test_data, 'verify.json', format='json')

        with open(path) as f:
            data = json.load(f)
        self.assertEqual(len(data), 3)
        self.assertEqual(data[1]['name'], 'Bob')

    def test_jsonl_content(self):
        """Test JSON Lines export content correctness."""
        from dataproc.exporter import DataExporter

        exporter = DataExporter(_module_output_dir)
        path = exporter.export(self.test_data, 'verify.jsonl', format='jsonl')

        with open(path) as f:
            lines = [json.loads(line) for line in f if line.strip()]
        self.assertEqual(len(lines), 3)

    def test_export_empty_raises(self):
        """Test that exporting empty data raises error."""
        from dataproc.exporter import DataExporter, ExportError

        exporter = DataExporter(_module_output_dir)
        with self.assertRaises(ExportError):
            exporter.export([], 'empty.csv')

    def test_export_summary(self):
        """Test export summary report generation."""
        from dataproc.exporter import DataExporter

        exporter = DataExporter(_module_output_dir)
        path = exporter.export_summary(self.test_data, 'summary.json')
        self.assertTrue(os.path.exists(path))

        with open(path) as f:
            summary = json.load(f)
        self.assertEqual(summary['record_count'], 3)
        self.assertIn('name', summary['fields'])
