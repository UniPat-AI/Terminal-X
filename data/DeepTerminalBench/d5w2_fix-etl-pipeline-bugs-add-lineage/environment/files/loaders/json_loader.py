#!/usr/bin/env python3
"""JSON output loader for the ETL pipeline."""

import json
import os


def write_json(rows, headers, output_file):
    """Write rows as JSON records to output file.

    BUG: no custom serializer for datetime objects.
    json.dumps will crash with TypeError if any field is a datetime object.
    """
    records = []
    for row in rows:
        record = {}
        for i, header in enumerate(headers):
            if i < len(row):
                record[header] = row[i]
        records.append(record)

    os.makedirs(os.path.dirname(output_file), exist_ok=True)

    with open(output_file, 'w', encoding='utf-8') as f:
        json.dump(records, f, indent=2, ensure_ascii=False)

    return len(records)
