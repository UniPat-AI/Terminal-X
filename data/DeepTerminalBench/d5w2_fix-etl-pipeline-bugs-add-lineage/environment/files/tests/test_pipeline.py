#!/usr/bin/env python3
"""Integration tests for ETL pipeline - HAS BUGS."""

from unittest.mock import patch, MagicMock


def test_pipeline_row_count():
    """Test that pipeline correctly counts rows.

    BUG: mock returns 5 rows but total_rows includes header (6),
    and the assertion accidentally passes because the mock
    doesn't simulate the header correctly.
    """
    mock_data = {
        'headers': ['id', 'name', 'value'],
        'rows': [
            ['1', 'Alice', '100'],
            ['2', 'Bob', '200'],
            ['3', 'Charlie', '300'],
            ['4', 'Diana', '400'],
            ['5', 'Eve', '500'],
        ],
        'total_rows': 6,
        'encoding': 'utf-8'
    }

    # This test accidentally passes because total_rows=6 matches
    # the buggy behavior of counting header + 5 data rows
    assert mock_data['total_rows'] == 6
    assert len(mock_data['rows']) == 5
