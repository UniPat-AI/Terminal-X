#!/usr/bin/env python3
"""Tests for CSV extractor - HAS BUGS."""

import csv

TEST_CSV_PATH = '/tmp/test_data.csv'


def test_extract_basic():
    """Test basic CSV extraction."""
    from extractors.csv_extractor import CSVExtractor
    config = {'pipeline': {'batch_size': 100}}
    extractor = CSVExtractor(config)

    # Write test file
    with open(TEST_CSV_PATH, 'w', newline='') as f:
        writer = csv.writer(f)
        writer.writerow(['id', 'name', 'value'])
        writer.writerow(['1', 'Alice', '100'])
        writer.writerow(['2', 'Bob', '200'])
        writer.writerow(['3', 'Charlie', '300'])

    result = extractor.extract(TEST_CSV_PATH)
    assert result['headers'] == ['id', 'name', 'value']
    assert len(result['rows']) == 3
    assert result['total_rows'] == 3  # should be 3 data rows


def test_encoding_detection():
    """Test encoding detection."""
    from extractors.csv_extractor import detect_encoding
    # This just tests the buggy version that always returns utf-8
    enc = detect_encoding(TEST_CSV_PATH)
    assert enc == 'utf-8'
