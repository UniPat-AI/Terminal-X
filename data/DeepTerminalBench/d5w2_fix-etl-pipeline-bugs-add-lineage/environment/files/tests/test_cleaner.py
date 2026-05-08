#!/usr/bin/env python3
"""Tests for data cleaner - HAS BUGS."""

from transformers.cleaner import normalize_dates, strip_whitespace


def test_normalize_dates_us_format():
    """Test US date format normalization.

    BUG: only tests MM/DD/YYYY, doesn't test DD-Mon-YYYY which is broken.
    """
    rows = [['01/15/2024']]
    headers = ['date']
    schema = {'date': 'datetime'}
    result = normalize_dates(rows, headers, schema)
    assert result[0][0] == '2024-01-15'


def test_strip_whitespace():
    """Test whitespace stripping."""
    rows = [['  Alice  ', '  00123  ', '  hello  ']]
    headers = ['name', 'zip_code', 'city']
    result = strip_whitespace(rows, headers)
    assert result[0][0] == 'Alice'
