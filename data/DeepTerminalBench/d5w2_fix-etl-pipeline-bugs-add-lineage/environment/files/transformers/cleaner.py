#!/usr/bin/env python3
"""Data cleaning functions for the ETL pipeline."""

from datetime import datetime


def strip_whitespace(rows, headers):
    """Strip whitespace from all fields.

    BUG: strips ALL fields indiscriminately, including fields where leading
    zeros are significant (ZIP codes, phone numbers). Should only strip fields
    listed in config's strip_whitespace_fields.
    """
    cleaned = []
    for row in rows:
        cleaned_row = [field.strip() for field in row]
        cleaned.append(cleaned_row)
    return cleaned


def normalize_dates(rows, headers, schema):
    """Normalize date fields to YYYY-MM-DD format.

    BUG: only handles MM/DD/YYYY and YYYY-MM-DD, crashes on DD-Mon-YYYY
    format (e.g., "15-Jan-2024").
    """
    date_columns = [i for i, h in enumerate(headers)
                    if schema.get(h) in ('datetime', 'date')]

    normalized = []
    for row in rows:
        new_row = list(row)
        for col_idx in date_columns:
            if col_idx < len(new_row) and new_row[col_idx]:
                val = new_row[col_idx]
                new_row[col_idx] = _parse_date(val)
        normalized.append(new_row)
    return normalized


def _parse_date(val):
    """Parse a date string to YYYY-MM-DD format.

    BUG: missing DD-Mon-YYYY format support, will raise ValueError
    """
    # Try YYYY-MM-DD
    try:
        dt = datetime.strptime(val, '%Y-%m-%d')
        return dt.strftime('%Y-%m-%d')
    except ValueError:
        pass

    # Try MM/DD/YYYY
    try:
        dt = datetime.strptime(val, '%m/%d/%Y')
        return dt.strftime('%Y-%m-%d')
    except ValueError:
        pass

    # This will raise ValueError for that format
    raise ValueError(f"Cannot parse date: {val}")
