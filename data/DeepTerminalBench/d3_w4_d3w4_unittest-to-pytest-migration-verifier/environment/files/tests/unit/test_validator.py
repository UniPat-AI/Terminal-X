"""Tests for the schema validator module.

Uses: DataTestMixin (multiple inheritance), assertRaises, skipIf
Total tests: 8 (2 skipped on Python < 3.11)
"""

import unittest
import sys

from tests.conftest_data import DataTestMixin, SAMPLE_RECORDS, EMPLOYEE_SCHEMA


class TestSchemaValidation(DataTestMixin, unittest.TestCase):
    """Test schema validation using custom DataTestMixin assertions."""

    maxDiff = None

    def test_valid_records(self):
        """Test that sample records pass schema validation."""
        self.assertSchemaValid(SAMPLE_RECORDS, EMPLOYEE_SCHEMA)

    def test_invalid_type(self):
        """Test validation catches type errors."""
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(EMPLOYEE_SCHEMA)
        record = {"name": "Test", "age": "not_a_number", "department": "Engineering", "salary": 50000.0}
        is_valid, errors = validator.validate(record)
        self.assertFalse(is_valid)
        self.assertTrue(any("expected int" in e for e in errors))

    def test_missing_required_field(self):
        """Test validation catches missing required fields."""
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(EMPLOYEE_SCHEMA)
        record = {"name": "Test", "department": "Engineering", "salary": 50000.0}
        # Missing 'age' field
        is_valid, errors = validator.validate(record)
        self.assertFalse(is_valid)
        self.assertIn("Missing required field: age", errors)

    def test_value_out_of_range(self):
        """Test validation catches out-of-range values."""
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(EMPLOYEE_SCHEMA)
        record = {"name": "Test", "age": 150, "department": "Engineering", "salary": 50000.0}
        is_valid, errors = validator.validate(record)
        self.assertFalse(is_valid)

    def test_invalid_choice(self):
        """Test validation catches invalid choice values."""
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(EMPLOYEE_SCHEMA)
        record = {"name": "Test", "age": 30, "department": "Unknown", "salary": 50000.0}
        is_valid, errors = validator.validate(record)
        self.assertFalse(is_valid)
        self.assertTrue(any("not in allowed choices" in e for e in errors))

    def test_batch_validation(self):
        """Test batch validation of multiple records."""
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(EMPLOYEE_SCHEMA)
        all_valid, results = validator.validate_batch(SAMPLE_RECORDS)
        self.assertTrue(all_valid)
        self.assertEqual(len(results), len(SAMPLE_RECORDS))

    @unittest.skipIf(sys.version_info < (3, 11), "Requires Python 3.11+ for tomllib")
    def test_schema_from_toml_config(self):
        """Test loading schema from TOML configuration."""
        # This test uses tomllib which is available from Python 3.11
        import tomllib
        toml_str = b'''
[fields.name]
type = "str"
required = true

[fields.age]
type = "int"
required = true
'''
        config = tomllib.loads(toml_str.decode())
        from dataproc.validator import SchemaValidator
        schema = config['fields']
        validator = SchemaValidator(schema)
        is_valid, errors = validator.validate({"name": "Test", "age": 25})
        self.assertTrue(is_valid)

    @unittest.skipUnless(sys.version_info >= (3, 11), "Requires Python 3.11+")
    def test_schema_pattern_validation(self):
        """Test regex pattern validation for string fields."""
        from dataproc.validator import SchemaValidator
        schema = {
            "email": {"type": "str", "required": True, "pattern": r"^[\w.]+@[\w.]+\.\w+$"}
        }
        validator = SchemaValidator(schema)
        valid, _ = validator.validate({"email": "test@example.com"})
        self.assertTrue(valid)
        valid, _ = validator.validate({"email": "not-an-email"})
        self.assertFalse(valid)

    def test_dataframe_equal_assertion(self):
        """Test the custom assertDataFrameEqual method."""
        data = [{"x": 1.0, "y": 2.0}, {"x": 3.0, "y": 4.0}]
        expected = [{"x": 1.0, "y": 2.0}, {"x": 3.0, "y": 4.0}]
        self.assertDataFrameEqual(data, expected)

    def test_dataframe_unequal(self):
        """Test assertDataFrameEqual fails on mismatch."""
        data = [{"x": 1.0, "y": 2.0}]
        expected = [{"x": 1.0, "y": 999.0}]
        with self.assertRaises(AssertionError):
            self.assertDataFrameEqual(data, expected)
