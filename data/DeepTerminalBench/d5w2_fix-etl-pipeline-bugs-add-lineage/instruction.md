You are given an existing Python ETL (Extract-Transform-Load) pipeline in `/app` that processes CSV data files, applies transformations, validates data quality, and outputs cleaned JSON records. The pipeline is used in a production data warehouse ingestion workflow. It has **multiple interrelated bugs** across the core modules, configuration handling, and test suite that must all be fixed. Additionally, two new features must be added.

## Project Structure

```
/app/
├── etl_pipeline.py          # Main pipeline orchestrator (has bugs)
├── extractors/
│   ├── __init__.py          # (has circular import bug)
│   ├── csv_extractor.py     # CSV file reader (has bugs)
│   └── schema.py            # Schema definition and type inference (has bugs)
├── transformers/
│   ├── __init__.py
│   ├── cleaner.py           # Data cleaning functions (has bugs)
│   ├── normalizer.py        # Field normalization (has bugs)
│   └── deduplicator.py      # Duplicate detection (has bugs)
├── loaders/
│   ├── __init__.py
│   └── json_loader.py       # JSON output writer (has bugs)
├── validators/
│   ├── __init__.py
│   └── quality_checker.py   # Data quality rules (has bugs)
├── config/
│   ├── pipeline_config.yaml # Pipeline configuration
│   └── field_mappings.json  # Field rename/type mappings
├── tests/
│   ├── test_extractor.py    # Extractor tests (has bugs)
│   ├── test_cleaner.py      # Cleaner tests (has bugs)
│   └── test_pipeline.py     # Integration tests (has bugs)
├── data/
│   ├── customers.csv        # Main dataset (10,000 rows, mixed encodings)
│   ├── transactions.csv     # Transaction records (50,000 rows)
│   └── malformed.csv        # Intentionally malformed data for edge cases
└── output/                  # Pipeline output directory
```

## Known Bugs

### 1. Circular Import & Module Loading (2 issues)

- **extractors/__init__.py — circular import**: The `__init__.py` does `from .csv_extractor import CSVExtractor` and `from .schema import SchemaInferrer`. But `csv_extractor.py` also imports `from extractors.schema import SchemaInferrer` (using absolute import instead of relative), which causes `ImportError` when the package is imported. Fix: change `csv_extractor.py` to use relative import `from .schema import SchemaInferrer`.

- **etl_pipeline.py — import ordering**: The orchestrator imports validators before extractors. Because `quality_checker.py` references `SchemaInferrer` at module level (to get type info for validation), and the extractors package hasn't been fully initialized yet due to the circular import, this causes an `AttributeError`. Fix: reorganize imports so extractors is imported first, and quality_checker uses lazy import (import inside function, not at module level).

### 2. CSV Extractor Bugs (3 issues)

- **csv_extractor.py — encoding detection broken**: The `detect_encoding()` function always returns `'utf-8'` regardless of actual file encoding. The file `customers.csv` contains Latin-1 encoded rows (rows with accented names like "José", "François"). The function must use the `chardet` library (already installed) to detect encoding, with a confidence threshold from config (`encoding_confidence_threshold: 0.7`), falling back to `'utf-8'` only when confidence is below that threshold.

- **csv_extractor.py — row count mismatch**: The `extract()` method returns a dict with `total_rows` field, but it counts the header row in the total. Downstream code expects `total_rows` to be data rows only (excluding header). This causes off-by-one errors in progress reporting and batch size calculations.

- **csv_extractor.py — streaming broken for large files**: The `extract()` method loads the entire CSV into memory using `list(reader)`. For `transactions.csv` (50,000 rows), this works but wastes memory. The method has a `batch_size` parameter from config that is completely ignored. Fix: implement batch processing — yield batches of `batch_size` rows using a generator, and ensure all downstream code (transformers, validators, loader) processes batches instead of the full dataset. The `extract()` method signature must change to return a generator of row-batches.

### 3. Schema & Type Inference Bugs (2 issues)

- **schema.py — type inference ignores empty strings**: The `infer_types()` function treats empty strings as valid string values. When a numeric column has some empty cells, the entire column is typed as `string` instead of `nullable_integer` or `nullable_float`. Must treat empty strings and whitespace-only strings as null values during type inference.

- **schema.py — datetime format conflict**: The `infer_types()` function checks if a value matches datetime format by trying `datetime.strptime(val, '%Y-%m-%d')`. But some columns contain dates in `DD-Mon-YYYY` format (e.g., "15-Jan-2024") which fail this check and get typed as `string`. Must try multiple formats: `%Y-%m-%d`, `%m/%d/%Y`, and `%d-%b-%Y`.

### 4. Transformer Bugs (4 issues)

- **cleaner.py — strip_whitespace corrupts data**: The `strip_whitespace()` function uses `str.strip()` on all fields, but it also strips leading zeros from numeric string fields like ZIP codes ("00123" → "123") and phone numbers ("001-555-1234" → "1-555-1234"). Must only strip whitespace characters, not content, and only for fields listed in `config/pipeline_config.yaml` under `strip_whitespace_fields`.

- **cleaner.py — date normalization incomplete**: The `normalize_dates()` function handles `MM/DD/YYYY` and `YYYY-MM-DD` formats but crashes on `DD-Mon-YYYY` format (e.g., "15-Jan-2024") which appears in `transactions.csv`. Must add support for this third format, all converting to `YYYY-MM-DD` output.

- **normalizer.py — case normalization destroys data**: The `normalize_case()` function lowercases ALL string fields, including fields that should preserve case like `product_code` ("ABC-123" → "abc-123") and `country_code` ("US" → "us"). Must only normalize fields listed in `config/field_mappings.json` under `case_normalize_fields`.

- **deduplicator.py — hash collision in dedup**: The `find_duplicates()` function uses only the first 8 characters of the MD5 hash for comparison, causing false positive duplicate detection. With 10,000+ rows, this creates a measurable collision rate. Must use the full 32-character hex digest for comparison.

### 5. Loader Bug (1 issue)

- **json_loader.py — datetime serialization fails**: The `write_json()` function uses `json.dumps()` without a custom serializer. When any field contains a `datetime` object (produced by `normalize_dates()`), the entire export crashes with `TypeError: Object of type datetime is not JSON serializable`. Must implement a custom JSON encoder that serializes datetime objects to ISO 8601 format strings.

### 6. Validator Bugs (2 issues)

- **quality_checker.py — null percentage calculation wrong**: The `check_null_ratio()` function divides null count by total cells (rows × columns) instead of row count for that specific column. In a 10,000-row dataset with 15 columns, a column with 500 nulls shows 0.33% (500/150000) instead of the correct 5% (500/10000). Must divide by row count per column.

- **quality_checker.py — unique constraint case-sensitive**: The `check_unique_constraint()` function checks uniqueness on raw values, so "john@example.com" and "John@example.com" are considered different entries. For fields listed in `case_insensitive_unique_fields` config, uniqueness check must be case-insensitive.

### 7. Test File Bugs (3 issues)

- **test_extractor.py**: Uses a hardcoded path `/tmp/test_data.csv` which doesn't exist in the container. Must create temporary files using Python's `tempfile` module within the test.

- **test_cleaner.py**: The test for `normalize_dates()` only tests `MM/DD/YYYY` format. Must add test cases for all three date formats (`MM/DD/YYYY`, `YYYY-MM-DD`, `DD-Mon-YYYY`) and verify each converts to `YYYY-MM-DD`.

- **test_pipeline.py**: The integration test mocks the file reader but hardcodes the mock to return 5 rows. The assertion checks `result.total_rows == 5` which accidentally passes with the off-by-one bug. Must fix the mock to properly distinguish header vs data rows.

### 8. New Feature 1: Column-Level Data Lineage Tracking

Add a new module `transformers/lineage_tracker.py` that tracks all transformations applied to each column:

- **Class**: `LineageTracker`
  - `__init__(self, columns: list[str])` — Initialize tracker with source column names
  - `record_transform(self, column: str, transform_type: str, rows_affected: int, details: dict)` — Record a transformation event with timestamp
  - `get_lineage(self, column: str) -> list[dict]` — Get ordered transformation history for a column
  - `get_summary(self) -> dict` — Get summary statistics across all columns
  - `export_lineage(self, filepath: str)` — Export full lineage as JSON

- **Transform types**: `strip_whitespace`, `normalize_date`, `normalize_case`, `deduplicate`, `type_cast`, `null_fill`, `encoding_fix`

- **Each lineage record must include**: `timestamp` (ISO 8601), `column`, `transform_type`, `rows_affected`, `details` dict

- **get_summary() returns**:
  ```json
  {
    "total_transforms": 42,
    "columns_affected": ["name", "email", "date"],
    "transform_counts": {"strip_whitespace": 15, "normalize_date": 8},
    "most_transformed_column": "email",
    "total_rows_affected": 8500
  }
  ```

- **Integration**: Pipeline orchestrator must create LineageTracker, pass to all transformers, and export to `output/lineage.json` after pipeline completes.

### 9. New Feature 2: Data Quality Report Generation

Extend `validators/quality_checker.py` to generate a structured quality report:

- **New method**: `generate_report(self, data, schema) -> dict` that returns:
  ```json
  {
    "report_timestamp": "2024-01-15T10:30:00Z",
    "total_rows": 10000,
    "total_columns": 15,
    "column_stats": {
      "customer_id": {
        "null_count": 0,
        "null_ratio": 0.0,
        "unique_count": 10000,
        "inferred_type": "integer",
        "issues": []
      }
    },
    "overall_quality_score": 0.87,
    "critical_issues": [],
    "warnings": []
  }
  ```

- **Quality score formula**: `1.0 - (critical_issue_count * 0.1 + warning_count * 0.02)`
- **Critical issues**: null ratio > 0.1, unique constraint violations
- **Warnings**: null ratio > 0.02, type inference ambiguity

- **Integration**: Pipeline orchestrator must call `generate_report()` after validation and save to `output/quality_report.json`.

## Execution Requirements

- `python3 etl_pipeline.py --input data/customers.csv --output output/` must succeed
- `python3 etl_pipeline.py --input data/transactions.csv --output output/` must succeed (tests batch processing)
- `output/` must contain: cleaned JSON data, `lineage.json`, `quality_report.json`
- `python3 -m pytest tests/ -v` must pass all tests
- Pipeline must process `transactions.csv` (50,000 rows) using batch processing (not loading all into memory at once)
- No hardcoded paths or magic numbers; all configuration from YAML/JSON config files
