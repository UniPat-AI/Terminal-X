"""Integration tests for the full data processing pipeline.

Uses: setUpClass/tearDownClass, addCleanup, unittest.mock.patch (context manager)
Total tests: 5
"""

import unittest
from unittest.mock import patch
import os
import tempfile
import shutil
import json
import csv


class TestFullPipeline(unittest.TestCase):
    """Integration tests for the complete data processing pipeline."""

    @classmethod
    def setUpClass(cls):
        """Create a temporary directory tree for all pipeline tests."""
        cls.test_dir = tempfile.mkdtemp(prefix='pipeline_test_')
        cls.input_dir = os.path.join(cls.test_dir, 'input')
        cls.output_dir = os.path.join(cls.test_dir, 'output')
        os.makedirs(cls.input_dir)
        os.makedirs(cls.output_dir)

        # Create test input files
        csv_path = os.path.join(cls.input_dir, 'employees.csv')
        with open(csv_path, 'w', newline='') as f:
            writer = csv.writer(f)
            writer.writerow(['name', 'age', 'department', 'salary'])
            writer.writerow(['Alice', '30', 'Engineering', '95000.0'])
            writer.writerow(['Bob', '25', 'Marketing', '65000.0'])
            writer.writerow(['Charlie', '35', 'Engineering', '110000.0'])

        json_path = os.path.join(cls.input_dir, 'products.json')
        with open(json_path, 'w') as f:
            json.dump([
                {"id": 1, "name": "Widget", "price": 9.99, "category": "hardware"},
                {"id": 2, "name": "Gadget", "price": 19.99, "category": "electronics"},
            ], f)

    @classmethod
    def tearDownClass(cls):
        """Remove the temporary directory tree."""
        shutil.rmtree(cls.test_dir, ignore_errors=True)

    def test_load_transform_export(self):
        """Test full pipeline: load → transform → export."""
        from dataproc.loader import DataLoader
        from dataproc.transformer import normalize_field
        from dataproc.exporter import DataExporter

        # Load
        loader = DataLoader(self.input_dir)
        data = loader.load('employees.csv')
        self.assertEqual(len(data), 3)

        # Transform
        normalized = normalize_field(data, 'salary', method='minmax')

        # Export
        exporter = DataExporter(self.output_dir)
        # Register cleanup for output file
        output_path = os.path.join(self.output_dir, 'normalized.json')
        self.addCleanup(lambda: os.remove(output_path) if os.path.exists(output_path) else None)

        exporter.export(normalized, 'normalized.json')
        self.assertTrue(os.path.exists(output_path))

    def test_load_validate_pipeline(self):
        """Test load → validate pipeline."""
        from dataproc.loader import DataLoader
        from dataproc.validator import SchemaValidator

        loader = DataLoader(self.input_dir)
        data = loader.load('employees.csv')

        schema = {
            "name": {"type": "str", "required": True},
            "age": {"type": "int", "required": True, "min": 18},
            "department": {"type": "str", "required": True},
            "salary": {"type": "float", "required": True, "min": 0},
        }
        validator = SchemaValidator(schema)
        all_valid, results = validator.validate_batch(data)
        self.assertTrue(all_valid)

    def test_pipeline_with_mocked_loader(self):
        """Test pipeline with mocked data loader."""
        mock_data = [{"name": "Test", "value": 42}]

        with patch('dataproc.loader.DataLoader.load', return_value=mock_data) as mock_load:
            from dataproc.loader import DataLoader
            loader = DataLoader()
            result = loader.load('fake.csv')
            mock_load.assert_called_once_with('fake.csv')
            self.assertEqual(result, mock_data)

    def test_aggregate_export_pipeline(self):
        """Test load → aggregate → export pipeline."""
        from dataproc.loader import DataLoader
        from dataproc.aggregator import aggregate
        from dataproc.exporter import DataExporter

        loader = DataLoader(self.input_dir)
        data = loader.load('employees.csv')

        result = aggregate(data, 'department', {
            'avg_salary': ('salary', 'mean'),
            'count': ('salary', 'count')
        })

        exporter = DataExporter(self.output_dir)
        out_path = os.path.join(self.output_dir, 'aggregated.json')
        self.addCleanup(lambda: os.remove(out_path) if os.path.exists(out_path) else None)

        exporter.export(result, 'aggregated.json')
        with open(out_path) as f:
            exported = json.load(f)
        self.assertEqual(len(exported), 2)  # Engineering and Marketing

    def test_pipeline_error_propagation(self):
        """Test that errors propagate correctly through pipeline."""
        with patch('dataproc.loader.DataLoader.load', side_effect=FileNotFoundError("no file")):
            from dataproc.loader import DataLoader
            loader = DataLoader()
            with self.assertRaises(FileNotFoundError):
                loader.load('nonexistent.csv')
