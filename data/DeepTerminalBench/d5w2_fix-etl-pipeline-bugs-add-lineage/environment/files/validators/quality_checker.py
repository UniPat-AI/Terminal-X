#!/usr/bin/env python3
"""Data quality validation for the ETL pipeline."""

# when validators is imported before extractors due to circular import
from extractors.schema import SchemaInferrer


class QualityChecker:
    def __init__(self, config):
        self.config = config
        self.validation_config = config.get('validation', {})

    def validate(self, rows, headers, schema):
        """Run all quality checks and return issues list."""
        issues = []

        # Check null ratios
        null_issues = self.check_null_ratio(rows, headers)
        issues.extend(null_issues)

        # Check unique constraints
        unique_issues = self.check_unique_constraint(rows, headers)
        issues.extend(unique_issues)

        return issues

    def check_null_ratio(self, rows, headers):
        """Check null ratio for each column.

        BUG: divides null count by total cells (rows * columns) instead of
        row count for that specific column.
        """
        issues = []
        threshold = self.validation_config.get('null_ratio_threshold', 0.1)
        total_cells = len(rows) * len(headers)  

        for col_idx, header in enumerate(headers):
            null_count = sum(1 for row in rows
                          if col_idx >= len(row) or
                          row[col_idx] is None or
                          row[col_idx] == '' or
                          (isinstance(row[col_idx], str) and row[col_idx].strip() == ''))

            null_ratio = null_count / total_cells if total_cells > 0 else 0

            if null_ratio > threshold:
                issues.append({
                    'type': 'high_null_ratio',
                    'column': header,
                    'null_ratio': null_ratio,
                    'null_count': null_count,
                    'threshold': threshold
                })

        return issues

    def check_unique_constraint(self, rows, headers):
        """Check uniqueness constraints.

        BUG: case-sensitive comparison. 'john@example.com' and
        'John@example.com' are treated as different values.
        """
        issues = []
        unique_fields = self.validation_config.get('unique_fields', [])

        for field in unique_fields:
            if field not in headers:
                continue

            col_idx = headers.index(field)
            values = [row[col_idx] for row in rows if col_idx < len(row)]

            seen = set()
            duplicates = 0
            for val in values:
                if val in seen:
                    duplicates += 1
                seen.add(val)

            if duplicates > 0:
                issues.append({
                    'type': 'unique_constraint_violation',
                    'column': field,
                    'duplicate_count': duplicates
                })

        return issues
