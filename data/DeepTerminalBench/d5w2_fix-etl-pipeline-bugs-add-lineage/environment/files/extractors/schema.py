#!/usr/bin/env python3
"""Schema inference for CSV data."""

from datetime import datetime


class SchemaInferrer:
    """Infers column types from CSV data."""

    def infer_types(self, rows, headers):
        """Infer column types from data.

        BUG 1: treats empty strings as valid string values instead of null
        BUG 2: only tries YYYY-MM-DD format for datetime detection
        """
        schema = {}
        for col_idx, header in enumerate(headers):
            col_values = [row[col_idx] for row in rows if col_idx < len(row)]
            schema[header] = self._infer_column_type(col_values)
        return schema

    def _infer_column_type(self, values):
        """Infer type for a single column."""
        has_null = False
        int_count = 0
        float_count = 0
        date_count = 0
        str_count = 0

        for val in values:
            if val == '':
                str_count += 1
                continue

            # Try integer
            try:
                int(val)
                int_count += 1
                continue
            except (ValueError, TypeError):
                pass

            # Try float
            try:
                float(val)
                float_count += 1
                continue
            except (ValueError, TypeError):
                pass

            # Try datetime - BUG: only tries one format
            try:
                datetime.strptime(val, '%Y-%m-%d')
                date_count += 1
                continue
            except (ValueError, TypeError):
                pass

            str_count += 1

        total = len(values)
        if total == 0:
            return 'string'

        # Determine dominant type
        if int_count == total:
            return 'integer'
        if int_count + float_count == total:
            return 'float'
        if date_count == total:
            return 'datetime'
        if int_count > 0 and str_count == 0:
            return 'nullable_integer'
        if (int_count + float_count) > 0 and str_count == 0:
            return 'nullable_float'
        return 'string'
