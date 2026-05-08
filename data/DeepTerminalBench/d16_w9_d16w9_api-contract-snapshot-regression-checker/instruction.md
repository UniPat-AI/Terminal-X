# API Contract Snapshot Regression Checker

You are given a Python API contract regression checking framework at `/app/` that compares baseline API response snapshots against current responses for a REST API with 15 endpoints. The framework has 6 source files under `/app/src/` and a main runner script at `/app/run_checker.py`.

## Source Files

| File | Purpose |
|------|---------|
| `src/snapshot_loader.py` | Loads baseline/current JSON snapshots, endpoint registry |
| `src/comparator.py` | Deep comparison of JSON responses, hash computation |
| `src/regression_detector.py` | Classifies differences into 8 regression types |
| `src/compliance.py` | Schema compliance checking against API contract |
| `src/report_generator.py` | Generates regression reports, manifest, checksums |
| `src/utils.py` | Common utility functions (hashing, JSON serialization) |

## Data Files

- `/app/data/baselines/` — 15 baseline response JSON files (one per endpoint)
- `/app/data/current/` — 15 current response JSON files (with regressions introduced)
- `/app/data/contract.json` — API contract specifying expected schemas for each endpoint

## Endpoints (15 total)

| # | Endpoint Path | Baseline File |
|---|--------------|---------------|
| 1 | `/api/v2/products` | `products_list.json` |
| 2 | `/api/v2/products/1` | `product_detail.json` |
| 3 | `/api/v2/categories` | `categories.json` |
| 4 | `/api/v2/inventory/summary` | `inventory_summary.json` |
| 5 | `/api/v2/search?q=wireless` | `search_wireless.json` |
| 6 | `/api/v2/products/export` | `products_export.json` |
| 7 | `/api/v2/categories/Electronics/products` | `category_electronics.json` |
| 8 | `/api/v2/products/tags` | `product_tags.json` |
| 9 | `/api/v2/products/price-range?min=20&max=100` | `price_range.json` |
| 10 | `/api/v2/inventory/valuation` | `inventory_valuation.json` |
| 11 | `/api/v2/products/low-stock` | `low_stock.json` |
| 12 | `/api/v2/products/recently-updated` | `recently_updated.json` |
| 13 | `/api/v2/health` | `health_check.json` |
| 14 | `/api/v2/products/duplicates` | `product_duplicates.json` |
| 15 | `/api/v2/inventory/report` | `inventory_report.json` |

## Problem

The regression checker codebase contains **8 distinct nondeterminism bugs** spread across 6 source files. Each bug causes the checker's output to vary between invocations with identical inputs when `PYTHONHASHSEED` changes. The bugs are:

1. **JSON comparison without key sorting** (`comparator.py`) — `compute_response_hash()` calls `json.dumps()` without `sort_keys=True`, so hashes vary with dict iteration order
2. **Set-based regression type collection** (`regression_detector.py`) — `detect_regressions()` collects regression types in a `set()` and converts to list without sorting, giving hash-dependent ordering
3. **Timestamp in report header** (`report_generator.py`) — `generate_regression_report()` includes `datetime.now().isoformat()` in the report header
4. **Hash-dependent endpoint registry iteration** (`snapshot_loader.py`) — `EndpointRegistry.all_endpoints()` converts dict keys through a `set()`, losing insertion order
5. **Random sampling for quick check** (`regression_detector.py`) — `quick_check()` uses `random.sample()` without a fixed seed
6. **Unformatted compliance percentages** (`compliance.py`) — `build_compliance_matrix()` stores raw float division results (e.g., `85.71428571428571`) instead of fixed-precision values
7. **Dict merge ordering** (`report_generator.py`) — `generate_regression_report()` merges comparison and regression dicts with `{**comp, **reg}` where `reg` contains set-derived keys with nondeterministic order
8. **Thread-local counter in report IDs** (`report_generator.py`) — `_get_next_report_id()` uses a `threading.local()` counter that depends on execution history

## Requirements

### 1. Fix All 8 Nondeterminism Bugs

Fix each bug in-place in the source file where it occurs. The fixes must:
- Preserve the checker's functional behavior (same regression detection, same compliance checking)
- Produce byte-identical JSON output across multiple invocations with any `PYTHONHASHSEED`
- Use deterministic alternatives:
  - Add `sort_keys=True` to all `json.dumps()` calls used for hashing
  - Sort all set-to-list conversions
  - Remove or replace `datetime.now()` with a fixed string (use `"2024-01-01T00:00:00"` as the canonical timestamp)
  - Sort endpoint lists alphabetically
  - Use `random.seed(42)` or replace `random.sample` with deterministic selection (first N sorted)
  - Format compliance percentages with `round(value, 2)` to 2 decimal places
  - Sort dict keys before merging or ensure stable key ordering
  - Replace thread-local counter with deterministic hash-based report IDs (hash of report type + content key)

### 2. Regression Report (`/app/output/regression_report.json`)

After fixing the bugs, run the checker to produce a regression report with this structure:
```json
{
  "header": {
    "generated_at": "2024-01-01T00:00:00",
    "report_id": "<deterministic-id>",
    "report_type": "regression_analysis"
  },
  "statistics": {
    "total_endpoints_checked": 15,
    "endpoints_matching": <N>,
    "endpoints_regressed": <N>,
    "regression_rate": <float>
  },
  "endpoint_summaries": [...],
  "detailed_results": {...}
}
```

### 3. Compliance Matrix (`/app/output/compliance_matrix.json`)

Generate a compliance matrix report:
```json
{
  "report_type": "compliance_matrix",
  "report_id": "<deterministic-id>",
  "overall": {
    "overall_percentage": <float with 2 decimal places>,
    "endpoints_compliant": <N>,
    "total_endpoints": 15
  },
  "matrix": [...]
}
```

All compliance percentages must use exactly 2 decimal places.

### 4. Endpoint Checksums (`/app/output/endpoint_checksums.json`)

Generate SHA-256 checksums for all baseline and current responses:
```json
{
  "/api/v2/products": {
    "baseline_checksum": "sha256:<hex>",
    "current_checksum": "sha256:<hex>",
    "match": false
  },
  ...
}
```

### 5. Determinism Report (`/app/output/determinism_report.json`)

Generate a determinism verification report confirming all endpoint hashes are stable:
```json
{
  "all_consistent": true,
  "deterministic": true,
  "endpoint_hashes": {
    "/api/v2/categories": "sha256:<hex>",
    ...
  },
  "runs_compared": 2
}
```

### 6. Verification Results (`/app/output/verification_results.json`)

Run the checker pipeline twice within the same process and compare outputs:
```json
{
  "all_deterministic": true,
  "runs": 2,
  "endpoint_results": [
    {
      "endpoint": "/api/v2/categories",
      "deterministic": true,
      "hash_run1": "<sha256-hex>",
      "hash_run2": "<sha256-hex>"
    },
    ...
  ],
  "report_hash_run1": "<sha256-hex>",
  "report_hash_run2": "<sha256-hex>"
}
```

Both `all_deterministic` must be `true` and every endpoint must show `deterministic: true` with matching hashes.

### 7. Manifest (`/app/output/manifest.json`)

Generate a manifest listing all output files:
```json
{
  "schema_version": "1.0",
  "report_id": "<deterministic-id>",
  "manifest_checksum": "sha256:<hex>",
  "endpoint_count": 15,
  "files_generated": [
    "regression_report.json",
    "compliance_matrix.json",
    "endpoint_checksums.json",
    "determinism_report.json",
    "verification_results.json",
    "manifest.json"
  ]
}
```

The `manifest_checksum` must be the SHA-256 of the sorted concatenation (pipe-separated) of all baseline endpoint checksums.

## Constraints

- Python standard library only (no pip install)
- All fixes must be in-place modifications to the existing source files under `/app/src/`
- Do not change the API contract, baseline data, or current data files
- All JSON output must use `sort_keys=True, indent=2, ensure_ascii=False`
- All output files must be written to `/app/output/`
- The checker must produce identical output when run multiple times with different `PYTHONHASHSEED` values
- Endpoint paths in all output listings must be sorted alphabetically
- Compliance percentages: exactly 2 decimal places (e.g., `86.67`, not `86.66666666666667`)
- Report IDs must be deterministic (not depend on thread state or execution count)
- The `verification_results.json` must show `all_deterministic: true` with matching hashes across both runs
