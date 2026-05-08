"""Shared test data and custom assertion mixins for the test suite."""

import unittest


# Shared test data used across test modules
SAMPLE_RECORDS = [
    {"name": "Alice", "age": 30, "department": "Engineering", "salary": 95000.0},
    {"name": "Bob", "age": 25, "department": "Marketing", "salary": 65000.0},
    {"name": "Charlie", "age": 35, "department": "Engineering", "salary": 110000.0},
    {"name": "Diana", "age": 28, "department": "Sales", "salary": 70000.0},
    {"name": "Eve", "age": 32, "department": "Engineering", "salary": 105000.0},
    {"name": "Frank", "age": 45, "department": "Marketing", "salary": 85000.0},
    {"name": "Grace", "age": 29, "department": "Sales", "salary": 72000.0},
    {"name": "Hank", "age": 38, "department": "Engineering", "salary": 120000.0},
]

EMPLOYEE_SCHEMA = {
    "name": {"type": "str", "required": True, "min_length": 1, "max_length": 100},
    "age": {"type": "int", "required": True, "min": 18, "max": 100},
    "department": {"type": "str", "required": True, "choices": ["Engineering", "Marketing", "Sales", "HR"]},
    "salary": {"type": "float", "required": True, "min": 0},
}

EDGE_CASE_DATA = [
    {"id": 1, "value": 0, "label": "zero"},
    {"id": 2, "value": -1, "label": "negative"},
    {"id": 3, "value": None, "label": "null_value"},
    {"id": 4, "value": 999999999, "label": "large"},
    {"id": 5, "value": 0.0001, "label": "small_float"},
    {"id": 6, "value": "", "label": "empty_string_val"},
]


class DataTestMixin:
    """Mixin providing custom assertion methods for data testing.

    Must be used with unittest.TestCase via multiple inheritance:
        class MyTest(DataTestMixin, unittest.TestCase):
            ...
    """

    def assertDataFrameEqual(self, rows, expected, msg=None):
        """Assert that two lists of dicts are equal (order-sensitive).

        Compares field by field with type-aware comparison.
        Floats are compared with 6 decimal places precision.
        """
        self.assertEqual(len(rows), len(expected),
                        msg or f"Row count mismatch: {len(rows)} vs {len(expected)}")
        for i, (actual_row, expected_row) in enumerate(zip(rows, expected)):
            self.assertEqual(set(actual_row.keys()), set(expected_row.keys()),
                           msg or f"Row {i}: field mismatch")
            for key in expected_row:
                actual_val = actual_row[key]
                expected_val = expected_row[key]
                if isinstance(expected_val, float) and isinstance(actual_val, float):
                    self.assertAlmostEqual(actual_val, expected_val, places=6,
                                         msg=msg or f"Row {i}, field '{key}'")
                else:
                    self.assertEqual(actual_val, expected_val,
                                   msg=msg or f"Row {i}, field '{key}'")

    def assertSchemaValid(self, data, schema):
        """Assert that all records in data pass schema validation.

        Uses dataproc.validator.SchemaValidator internally.
        """
        from dataproc.validator import SchemaValidator
        validator = SchemaValidator(schema)
        for i, record in enumerate(data):
            is_valid, errors = validator.validate(record)
            self.assertTrue(is_valid,
                          f"Record {i} failed validation: {errors}")
