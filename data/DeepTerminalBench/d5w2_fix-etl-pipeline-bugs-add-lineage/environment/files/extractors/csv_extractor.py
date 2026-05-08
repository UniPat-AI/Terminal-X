#!/usr/bin/env python3
"""CSV Extractor - reads CSV files with encoding detection."""

import csv
import os

from extractors.schema import SchemaInferrer


def detect_encoding(filepath):
    """Detect file encoding.

    BUG: Always returns utf-8 regardless of actual encoding.
    Should use chardet library with confidence threshold.
    """
    return 'utf-8'


class CSVExtractor:
    def __init__(self, config):
        self.config = config
        self.batch_size = config.get('pipeline', {}).get('batch_size', 1000)

    def extract(self, filepath):
        """Extract data from CSV file.

        BUG 1: total_rows counts header row
        BUG 2: batch_size parameter is completely ignored, loads all into memory
        """
        encoding = detect_encoding(filepath)

        with open(filepath, 'r', encoding=encoding) as f:
            reader = csv.reader(f)
            all_rows = list(reader)

        headers = all_rows[0]
        data_rows = all_rows[1:]

        return {
            'headers': headers,
            'rows': data_rows,
            'total_rows': len(all_rows),
            'encoding': encoding
        }
