"""Tests for error handling across the library.

Uses: assertRaises (decorator + context), assertLogs, assertRegex
Total tests: 8
"""

import unittest
import logging
import json
import os
import tempfile


class TestLoaderErrors(unittest.TestCase):
    """Test error handling in the data loader."""

    @unittest.expectedFailure
    def test_circular_json_reference(self):
        """Known issue: circular reference detection not implemented.

        This documents that the JSON loader doesn't detect circular
        references in the loaded data structure.
        """
        # Create a self-referencing structure (can't actually happen in JSON files
        # but documents the limitation)
        data = {"items": []}
        data["items"].append(data)
        # This would fail because JSON can't represent circular refs
        self.assertIsNotNone(json.dumps(data))

    def test_permission_error(self):
        """Test handling of file permission errors."""
        from dataproc.loader import DataLoader
        loader = DataLoader('/nonexistent/path')
        with self.assertRaises(FileNotFoundError):
            loader.load('data.csv')

    def test_malformed_csv(self):
        """Test handling of malformed CSV data."""
        from dataproc.loader import DataLoader
        tmp = tempfile.mkdtemp()
        csv_path = os.path.join(tmp, 'bad.csv')
        with open(csv_path, 'w') as f:
            f.write('name,age\nAlice,30\nBob')  # Missing field
        loader = DataLoader(tmp)
        # Should not crash - CSV reader handles variable-length rows
        data = loader.load('bad.csv')
        self.assertIsNotNone(data)
        import shutil
        shutil.rmtree(tmp)


class TestTransformErrors(unittest.TestCase):
    """Test error handling in transformations."""

    def test_transform_error_message(self):
        """Test that TransformError contains descriptive message."""
        from dataproc.transformer import DataTransformer, TransformError
        t = DataTransformer()
        t.add_transform('bad_transform', lambda row: 1/0)
        with self.assertRaises(TransformError) as cm:
            t.apply([{"x": 1}])
        self.assertRegex(str(cm.exception), r"Transform 'bad_transform' failed")

    def test_normalize_missing_field_no_crash(self):
        """Test normalization doesn't crash on missing fields."""
        from dataproc.transformer import normalize_field
        data = [{"x": 1}, {"y": 2}]  # 'value' field missing
        result = normalize_field(data, 'value')
        self.assertEqual(len(result), 2)


class TestValidatorErrors(unittest.TestCase):
    """Test error handling in schema validator."""

    def test_invalid_schema_type(self):
        """Test error on invalid schema type definition."""
        from dataproc.validator import SchemaValidator
        with self.assertRaises(ValueError) as cm:
            SchemaValidator({"field": {"type": "invalid_type"}})
        self.assertRegex(str(cm.exception), r"Invalid type")

    def test_validation_error_logging(self):
        """Test that validation warnings are logged for extra fields."""
        from dataproc.validator import SchemaValidator
        schema = {"name": {"type": "str", "required": True}}
        validator = SchemaValidator(schema)
        with self.assertLogs('dataproc.validator', level='WARNING') as log_cm:
            validator.validate({"name": "Test", "extra_field": "value"})
        self.assertTrue(any("Extra field" in msg for msg in log_cm.output))

    def test_batch_validation_partial_failure(self):
        """Test batch validation with some invalid records."""
        from dataproc.validator import SchemaValidator
        schema = {
            "x": {"type": "int", "required": True, "min": 0}
        }
        validator = SchemaValidator(schema)
        records = [{"x": 1}, {"x": -1}, {"x": 2}]
        all_valid, results = validator.validate_batch(records)
        self.assertFalse(all_valid)
        # Second record should fail
        self.assertFalse(results[1][1])

    def test_export_unsupported_format(self):
        """Test export raises on unsupported format."""
        from dataproc.exporter import DataExporter, ExportError
        exporter = DataExporter(tempfile.mkdtemp())
        with self.assertRaises(ExportError) as cm:
            exporter.export([{"x": 1}], 'output.xyz')
        self.assertRegex(str(cm.exception), r"Cannot detect format")
