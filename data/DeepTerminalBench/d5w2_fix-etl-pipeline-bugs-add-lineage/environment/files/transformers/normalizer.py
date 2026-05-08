#!/usr/bin/env python3
"""Field normalization for the ETL pipeline."""


def normalize_case(rows, headers):
    """Normalize case for string fields.

    BUG: lowercases ALL string fields, including product_code, country_code,
    etc. Should only normalize fields listed in field_mappings.json
    case_normalize_fields.
    """
    normalized = []
    for row in rows:
        new_row = [field.lower() if isinstance(field, str) else field
                   for field in row]
        normalized.append(new_row)
    return normalized
