"""Tests for edge cases using dynamic test generation.

Uses: load_tests protocol for dynamic test generation
Total tests: 4 static + 6 dynamic (from edge_cases) = 10
"""

import unittest
import json
import os


# Edge case definitions for dynamic test generation
EDGE_CASES = [
    {
        "name": "empty_string_field",
        "input": {"name": "", "value": 0},
        "operation": "validate",
        "schema": {"name": {"type": "str", "required": True, "min_length": 1}},
        "expected_valid": False,
        "description": "Empty string should fail min_length validation"
    },
    {
        "name": "negative_number",
        "input": {"count": -5},
        "operation": "validate",
        "schema": {"count": {"type": "int", "required": True, "min": 0}},
        "expected_valid": False,
        "description": "Negative number should fail min validation"
    },
    {
        "name": "boundary_max",
        "input": {"score": 100},
        "operation": "validate",
        "schema": {"score": {"type": "int", "required": True, "max": 100}},
        "expected_valid": True,
        "description": "Value at max boundary should pass"
    },
    {
        "name": "unicode_string",
        "input": {"name": "\u00e9\u00e0\u00fc\u00f1"},
        "operation": "validate",
        "schema": {"name": {"type": "str", "required": True}},
        "expected_valid": True,
        "description": "Unicode strings should be valid"
    },
    {
        "name": "boolean_type",
        "input": {"active": True},
        "operation": "validate",
        "schema": {"active": {"type": "bool", "required": True}},
        "expected_valid": True,
        "description": "Boolean values should validate correctly"
    },
    {
        "name": "float_precision",
        "input": {"value": 0.1 + 0.2},
        "operation": "validate",
        "schema": {"value": {"type": "float", "required": True, "max": 0.4}},
        "expected_valid": True,
        "description": "Float precision edge case (0.1+0.2 = 0.30000...4)"
    },
]


class TestEdgeCasesStatic(unittest.TestCase):
    """Static edge case tests."""

    def test_none_value_handling(self):
        """Test handling of None values in records."""
        from dataproc.validator import SchemaValidator
        schema = {"x": {"type": "int", "required": False}}
        validator = SchemaValidator(schema)
        is_valid, errors = validator.validate({"x": None})
        # None is not an int, but field is not required
        # If present but None, type check should fail
        self.assertFalse(is_valid)

    def test_empty_data_aggregation(self):
        """Test aggregation with empty data."""
        from dataproc.aggregator import aggregate
        result = aggregate([], 'group', {'sum': ('val', 'sum')})
        self.assertEqual(result, [])

    def test_single_record_std(self):
        """Test standard deviation with single record."""
        from dataproc.aggregator import aggregate
        data = [{"g": "A", "v": 10}]
        result = aggregate(data, 'g', {'std': ('v', 'std')})
        self.assertEqual(result[0]['std'], 0.0)

    def test_nested_dict_flattening(self):
        """Test utility function for nested dict flattening."""
        from dataproc.utils import flatten_dict
        nested = {"a": {"b": {"c": 1}}, "d": 2}
        flat = flatten_dict(nested)
        self.assertEqual(flat["a.b.c"], 1)
        self.assertEqual(flat["d"], 2)


def load_tests(loader, tests, pattern):
    """Dynamically generate tests from EDGE_CASES data.

    This is the load_tests protocol - unittest calls this to discover tests.
    """
    suite = tests  # Start with existing tests

    for case in EDGE_CASES:
        test_name = f"test_edge_{case['name']}"

        def make_test(case_data):
            def test_method(self):
                from dataproc.validator import SchemaValidator
                validator = SchemaValidator(case_data['schema'])
                is_valid, errors = validator.validate(case_data['input'])
                self.assertEqual(is_valid, case_data['expected_valid'],
                               f"{case_data['description']}: "
                               f"expected valid={case_data['expected_valid']}, "
                               f"got valid={is_valid}, errors={errors}")
            return test_method

        # Create a new test class for each edge case
        test_class = type(
            f'TestEdgeCase_{case["name"]}',
            (unittest.TestCase,),
            {test_name: make_test(case)}
        )
        suite.addTests(loader.loadTestsFromTestCase(test_class))

    return suite
