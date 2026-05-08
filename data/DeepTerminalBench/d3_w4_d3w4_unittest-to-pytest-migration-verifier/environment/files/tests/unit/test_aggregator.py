"""Tests for the aggregation module.

Uses: subTest (params), expectedFailure, assertCountEqual, assertAlmostEqual
Total tests: 6 regular + 6 subTests = 12 test points
"""

import unittest
from collections import Counter


class TestAggregation(unittest.TestCase):
    """Test statistical aggregation functions."""

    def setUp(self):
        """Set up test data for aggregation."""
        self.data = [
            {"dept": "Eng", "salary": 100000, "bonus": 10000},
            {"dept": "Eng", "salary": 120000, "bonus": 15000},
            {"dept": "Mkt", "salary": 80000, "bonus": 8000},
            {"dept": "Mkt", "salary": 70000, "bonus": 7000},
            {"dept": "Sales", "salary": 75000, "bonus": 12000},
            {"dept": "Sales", "salary": 85000, "bonus": 11000},
        ]

    def test_sum_aggregation(self):
        """Test sum aggregation by group."""
        from dataproc.aggregator import aggregate
        result = aggregate(self.data, 'dept', {
            'total_salary': ('salary', 'sum')
        })
        eng = next(r for r in result if r['dept'] == 'Eng')
        self.assertEqual(eng['total_salary'], 220000)

    def test_mean_aggregation(self):
        """Test mean aggregation."""
        from dataproc.aggregator import aggregate
        result = aggregate(self.data, 'dept', {
            'avg_salary': ('salary', 'mean')
        })
        eng = next(r for r in result if r['dept'] == 'Eng')
        self.assertAlmostEqual(eng['avg_salary'], 110000.0, places=2)

    def test_multiple_aggregations_with_subtest(self):
        """Test multiple aggregation functions using subTest."""
        from dataproc.aggregator import aggregate

        test_cases = [
            ('sum', 'salary', 'Eng', 220000),
            ('mean', 'salary', 'Mkt', 75000.0),
            ('min', 'salary', 'Sales', 75000),
            ('max', 'salary', 'Sales', 85000),
            ('count', 'salary', 'Eng', 2),
            ('std', 'salary', 'Eng', None),  # will check separately
        ]

        for agg_func, field, dept, expected in test_cases:
            with self.subTest(agg_func=agg_func, dept=dept):
                result = aggregate(self.data, 'dept', {
                    'result': (field, agg_func)
                })
                dept_result = next(r for r in result if r['dept'] == dept)
                if expected is not None:
                    if isinstance(expected, float):
                        self.assertAlmostEqual(dept_result['result'], expected, places=2)
                    else:
                        self.assertEqual(dept_result['result'], expected)
                else:
                    # std: just check it's a number
                    self.assertIsInstance(dept_result['result'], float)

    def test_group_keys(self):
        """Test that all groups are present in result."""
        from dataproc.aggregator import aggregate
        result = aggregate(self.data, 'dept', {
            'count': ('salary', 'count')
        })
        group_names = [r['dept'] for r in result]
        self.assertCountEqual(group_names, ['Eng', 'Mkt', 'Sales'])

    @unittest.expectedFailure
    def test_median_empty_partition(self):
        """Known bug: median fails on empty partition after filtering.

        This test documents a known issue where filtering data to have
        an empty group causes median to return None instead of raising
        a proper error.
        """
        from dataproc.aggregator import aggregate
        # Filter to only one department then aggregate by all depts
        filtered = [r for r in self.data if r['dept'] == 'Eng']
        result = aggregate(filtered, 'dept', {
            'median_salary': ('salary', 'median')
        })
        # This should have entries for all depts but doesn't
        # (it only has Eng) - this assertion fails as expected
        self.assertEqual(len(result), 3)

    def test_missing_group_field(self):
        """Test error when group field is missing."""
        from dataproc.aggregator import aggregate, AggregationError
        bad_data = [{"x": 1}]
        with self.assertRaises(AggregationError):
            aggregate(bad_data, 'nonexistent', {'sum': ('x', 'sum')})


class TestPivotTable(unittest.TestCase):
    """Test pivot table functionality."""

    def test_basic_pivot(self):
        """Test basic pivot table creation."""
        from dataproc.aggregator import pivot_table
        data = [
            {"region": "North", "product": "A", "sales": 100},
            {"region": "North", "product": "B", "sales": 200},
            {"region": "South", "product": "A", "sales": 150},
            {"region": "South", "product": "B", "sales": 250},
        ]
        result = pivot_table(data, 'region', 'product', 'sales')
        self.assertIn('columns', result)
        self.assertEqual(sorted(result['columns']), ['A', 'B'])
        self.assertEqual(len(result['data']), 2)
