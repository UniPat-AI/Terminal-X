"""Tests for the data transformer module.

Uses: setUpClass/tearDownClass, unittest.mock.patch (decorator), assertAlmostEqual
Total tests: 9
"""

import unittest
from unittest.mock import patch, MagicMock
import copy


class TestNormalization(unittest.TestCase):
    """Test data normalization functions."""

    @classmethod
    def setUpClass(cls):
        """Load test dataset once for all tests (expensive operation)."""
        cls.test_data = [
            {"id": 1, "value": 10.0, "category": "A"},
            {"id": 2, "value": 20.0, "category": "B"},
            {"id": 3, "value": 30.0, "category": "A"},
            {"id": 4, "value": 40.0, "category": "B"},
            {"id": 5, "value": 50.0, "category": "A"},
        ]
        cls.original_data = copy.deepcopy(cls.test_data)

    @classmethod
    def tearDownClass(cls):
        """Verify test data was not modified."""
        assert cls.test_data == cls.original_data, "Test data was mutated!"

    def test_minmax_normalization(self):
        """Test min-max normalization produces 0-1 range."""
        from dataproc.transformer import normalize_field
        result = normalize_field(self.test_data, 'value', method='minmax')
        self.assertAlmostEqual(result[0]['value'], 0.0, places=6)
        self.assertAlmostEqual(result[4]['value'], 1.0, places=6)

    def test_minmax_middle_values(self):
        """Test min-max normalization of middle values."""
        from dataproc.transformer import normalize_field
        result = normalize_field(self.test_data, 'value', method='minmax')
        self.assertAlmostEqual(result[1]['value'], 0.25, places=6)
        self.assertAlmostEqual(result[2]['value'], 0.5, places=6)

    def test_zscore_normalization(self):
        """Test z-score normalization (mean=0)."""
        from dataproc.transformer import normalize_field
        result = normalize_field(self.test_data, 'value', method='zscore')
        values = [r['value'] for r in result]
        mean = sum(values) / len(values)
        self.assertAlmostEqual(mean, 0.0, places=10)

    def test_zscore_unit_variance(self):
        """Test z-score normalization produces unit variance."""
        from dataproc.transformer import normalize_field
        import math
        result = normalize_field(self.test_data, 'value', method='zscore')
        values = [r['value'] for r in result]
        mean = sum(values) / len(values)
        variance = sum((v - mean) ** 2 for v in values) / len(values)
        self.assertAlmostEqual(math.sqrt(variance), 1.0, places=6)

    def test_invalid_method(self):
        """Test error on unknown normalization method."""
        from dataproc.transformer import normalize_field
        with self.assertRaises(ValueError):
            normalize_field(self.test_data, 'value', method='invalid')

    @patch('dataproc.transformer.logger')
    def test_transform_logging(self, mock_logger):
        """Test that transformations log progress."""
        from dataproc.transformer import DataTransformer
        t = DataTransformer()
        t.add_transform('double', lambda row: {**row, 'value': row['value'] * 2})
        t.apply(self.test_data)
        mock_logger.info.assert_called()

    @patch('dataproc.transformer.copy.deepcopy')
    def test_transform_uses_deepcopy(self, mock_deepcopy):
        """Test that apply uses deepcopy to avoid mutation."""
        from dataproc.transformer import DataTransformer
        # Use list of shallow copies as return value (avoid calling patched deepcopy)
        mock_deepcopy.return_value = [dict(row) for row in self.test_data]
        t = DataTransformer()
        t.add_transform('identity', lambda row: row)
        t.apply(self.test_data)
        mock_deepcopy.assert_called_once()

    @patch('dataproc.transformer.logger')
    def test_transform_error_handling(self, mock_logger):
        """Test TransformError on failing transform."""
        from dataproc.transformer import DataTransformer, TransformError
        t = DataTransformer()
        t.add_transform('bad', lambda row: row['nonexistent'])
        with self.assertRaises(TransformError):
            t.apply(self.test_data)


class TestFieldOperations(unittest.TestCase):
    """Test field manipulation functions."""

    def test_rename_fields(self):
        """Test field renaming."""
        from dataproc.transformer import rename_fields
        data = [{"old_name": "Alice", "age": 30}]
        result = rename_fields(data, {"old_name": "name"})
        self.assertIn("name", result[0])
        self.assertNotIn("old_name", result[0])

    def test_filter_records(self):
        """Test record filtering."""
        from dataproc.transformer import filter_records
        data = [{"x": 1}, {"x": 2}, {"x": 3}]
        result = filter_records(data, lambda r: r['x'] > 1)
        self.assertEqual(len(result), 2)

    def test_add_computed_field(self):
        """Test adding computed field."""
        from dataproc.transformer import add_computed_field
        data = [{"a": 1, "b": 2}, {"a": 3, "b": 4}]
        result = add_computed_field(data, "sum", lambda r: r['a'] + r['b'])
        self.assertEqual(result[0]['sum'], 3)
        self.assertEqual(result[1]['sum'], 7)
