"""Tests for the data loader module.

Uses: setUp/tearDown, assertRaises (context), subTest (3 CSV dialects)
Total tests: 7 regular + 3 subTests = 10 test points
"""

import unittest
import os
import tempfile
import json
import csv


class TestCSVLoader(unittest.TestCase):
    """Tests for CSV loading functionality."""

    def setUp(self):
        """Create temporary CSV files for testing."""
        self.temp_dir = tempfile.mkdtemp()
        # Create a standard CSV
        self.csv_path = os.path.join(self.temp_dir, 'test_data.csv')
        with open(self.csv_path, 'w', newline='') as f:
            writer = csv.writer(f)
            writer.writerow(['name', 'age', 'score'])
            writer.writerow(['Alice', '30', '95.5'])
            writer.writerow(['Bob', '25', '88.0'])
            writer.writerow(['Charlie', '35', '92.3'])

        # Create a tab-separated CSV
        self.tsv_path = os.path.join(self.temp_dir, 'test_data.tsv')
        with open(self.tsv_path, 'w', newline='') as f:
            writer = csv.writer(f, dialect='excel-tab')
            writer.writerow(['name', 'age', 'score'])
            writer.writerow(['Alice', '30', '95.5'])
            writer.writerow(['Bob', '25', '88.0'])

        # Create a unix-style CSV
        self.unix_csv_path = os.path.join(self.temp_dir, 'unix_data.csv')
        with open(self.unix_csv_path, 'w', newline='') as f:
            writer = csv.writer(f, dialect='unix')
            writer.writerow(['name', 'value'])
            writer.writerow(['x', '10'])
            writer.writerow(['y', '20'])

    def tearDown(self):
        """Clean up temporary files."""
        import shutil
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def test_load_csv_basic(self):
        """Test basic CSV loading."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        data = loader.load('test_data.csv')
        self.assertEqual(len(data), 3)
        self.assertEqual(data[0]['name'], 'Alice')

    def test_load_csv_type_conversion(self):
        """Test that numeric strings are converted."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        data = loader.load('test_data.csv')
        self.assertEqual(data[0]['age'], 30)
        self.assertIsInstance(data[0]['score'], float)

    def test_load_csv_with_dialects(self):
        """Test loading CSV with different dialects via subTest."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)

        dialects_files = [
            ('excel', 'test_data.csv', 3),
            ('excel-tab', 'test_data.tsv', 2),
            ('unix', 'unix_data.csv', 2),
        ]
        for dialect, filename, expected_count in dialects_files:
            with self.subTest(dialect=dialect, file=filename):
                data = loader.load_csv_with_dialect(filename, dialect)
                self.assertEqual(len(data), expected_count,
                               f"Expected {expected_count} rows for {dialect}")

    def test_load_nonexistent_file(self):
        """Test error handling for missing files."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        with self.assertRaises(FileNotFoundError):
            loader.load('nonexistent.csv')

    def test_load_unsupported_format(self):
        """Test error on unsupported format."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        with self.assertRaises(ValueError) as cm:
            loader.load('file.xyz')
        self.assertIn('Cannot detect format', str(cm.exception))

    def test_cache_behavior(self):
        """Test that loading the same file twice uses cache."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        data1 = loader.load('test_data.csv')
        data2 = loader.load('test_data.csv')
        self.assertIs(data1, data2)

    def test_clear_cache(self):
        """Test cache clearing."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        loader.load('test_data.csv')
        loader.clear_cache()
        self.assertEqual(len(loader._cache), 0)


class TestJSONLoader(unittest.TestCase):
    """Tests for JSON loading functionality."""

    def setUp(self):
        """Set up JSON test files."""
        self.temp_dir = tempfile.mkdtemp()

        self.json_path = os.path.join(self.temp_dir, 'test_data.json')
        with open(self.json_path, 'w') as f:
            json.dump([
                {"name": "Alice", "age": 30, "active": True},
                {"name": "Bob", "age": 25, "active": False}
            ], f)

        self.jsonl_path = os.path.join(self.temp_dir, 'test_data.jsonl')
        with open(self.jsonl_path, 'w') as f:
            f.write('{"name": "X", "val": 1}\n')
            f.write('{"name": "Y", "val": 2}\n')

    def tearDown(self):
        """Clean up temp dir."""
        import shutil
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def test_load_json(self):
        """Test JSON array loading."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        data = loader.load('test_data.json')
        self.assertEqual(len(data), 2)
        self.assertTrue(data[0]['active'])

    def test_load_jsonl(self):
        """Test JSON Lines loading."""
        from dataproc.loader import DataLoader
        loader = DataLoader(self.temp_dir)
        data = loader.load('test_data.jsonl')
        self.assertEqual(len(data), 2)
        self.assertEqual(data[0]['val'], 1)

    def test_load_invalid_json(self):
        """Test error on invalid JSON."""
        from dataproc.loader import DataLoader
        bad_path = os.path.join(self.temp_dir, 'bad.json')
        with open(bad_path, 'w') as f:
            f.write('not valid json')
        loader = DataLoader(self.temp_dir)
        with self.assertRaises((json.JSONDecodeError, ValueError)):
            loader.load('bad.json')
