# unittest to pytest Migration Verification Tool

There's a Python project at `/app/` with a test suite built on `unittest`. It covers a data processing library (`dataproc/`) spread across 8 test modules in `tests/unit/` and `tests/integration/`. The test suite makes heavy use of various unittest features and patterns.

## Your Task

Two things need to happen here:

### Objective 1: Migrate All Tests to pytest

Convert every test module from unittest style to idiomatic pytest style. The migrated tests must be placed in `tests_pytest/` (mirroring the original `tests/` directory structure). The original `tests/` directory must remain untouched.

Migration rules:
- `unittest.TestCase` subclasses → plain test functions or classes (no TestCase inheritance)
- `setUp` / `tearDown` → pytest fixtures with appropriate scope (`function` by default)
- `setUpClass` / `tearDownClass` → class-scoped or module-scoped fixtures
- `setUpModule` / `tearDownModule` → session-scoped or module-scoped fixtures in conftest.py
- `self.assertEqual(a, b)` → `assert a == b`
- `self.assertRaises(E)` context → `pytest.raises(E)`
- `self.assertAlmostEqual(a, b, places=N)` → `assert a == pytest.approx(b, abs=10**-N)`
- `self.assertIn(a, b)` → `assert a in b` (and similar for assertNotIn, assertTrue, assertFalse, assertIs, assertIsNone, assertIsNotNone, assertGreater, assertLess, assertGreaterEqual, assertLessEqual, assertRegex, assertNotRegex)
- `self.assertCountEqual(a, b)` → `assert sorted(a) == sorted(b)` or `assert Counter(a) == Counter(b)`
- `self.assertDictEqual(a, b)` → `assert a == b`
- `self.assertMultiLineEqual(a, b)` → `assert a == b`
- `@unittest.skip` / `@unittest.skipIf` / `@unittest.skipUnless` → `@pytest.mark.skip` / `@pytest.mark.skipif`
- `@unittest.expectedFailure` → `@pytest.mark.xfail(strict=True)`
- `self.subTest(...)` loops → `@pytest.mark.parametrize`
- `addCleanup(fn)` → `yield` fixtures or `request.addfinalizer`
- `unittest.mock.patch` decorators → can remain as-is (compatible with pytest) but must not use `self` parameter binding for the mock argument; use function parameter instead
- `load_tests` protocol → conftest.py with `pytest_collect_modifyitems` or parametrize
- Custom `TestCase` mixin methods → conftest.py shared fixtures or helper functions in a `helpers.py`
- `TestCase.maxDiff = None` → not needed in pytest (pytest shows full diffs by default)
- `self.assertLogs(logger, level)` → use pytest's `caplog` fixture

### Objective 2: Build a Migration Verification Report

Create a verification tool at `/app/verify_migration.py` that compares the original unittest suite against the migrated pytest suite and produces a JSON report at `/app/migration_report.json`.

The verification tool must perform static analysis using Python's `ast` module (NOT by running the tests) and check:

1. **Test Count Equivalence**: The number of individual test cases in the original suite must equal the number in the migrated suite. For `subTest` loops, count each subTest iteration as a separate test case and match against the parametrize argument count. For `load_tests` dynamic tests, count the dynamically generated tests.

2. **Test Name Mapping**: Every original test (formatted as `Module::TestClassName::test_method_name`) must have a corresponding pytest test. Produce a complete mapping in the report.

3. **Skip/Xfail Preservation**: Tests marked with `@unittest.skip*` must have corresponding `@pytest.mark.skip*` markers. Tests marked `@expectedFailure` must have `@pytest.mark.xfail`.

4. **Fixture Scope Analysis**: For each `setUp`/`tearDown` pair migrated to a fixture, report the fixture name, scope, and which test files use it. Verify scope correctness (setUp→function, setUpClass→class/module, setUpModule→module/session).

5. **Mock Preservation**: Any `unittest.mock.patch` usage must be preserved in the migrated tests. Match by patch target string.

6. **Assertion Pattern Migration**: Count assertion check-points by type in both suites. The total should match within 10% tolerance.

7. **Import Hygiene**: Migrated tests must not import `unittest` or `unittest.TestCase` (except for `unittest.mock` which is allowed).

8. **conftest.py Verification**: If fixtures are shared across test modules within the same directory, they must be in the corresponding `conftest.py`.

The migration report JSON must have this structure:
```json
{
  "summary": {
    "original_test_count": <int>,
    "migrated_test_count": <int>,
    "counts_match": <bool>,
    "skip_markers_preserved": <bool>,
    "xfail_markers_preserved": <bool>,
    "assertion_count_original": <int>,
    "assertion_count_migrated": <int>,
    "assertion_counts_match": <bool>,
    "import_hygiene_pass": <bool>,
    "conftest_present": <bool>,
    "overall_pass": <bool>
  },
  "test_mapping": [
    {
      "original": "Module::TestClassName::test_method",
      "migrated": "module::test_function",
      "status": "mapped" | "missing" | "extra"
    }
  ],
  "fixture_analysis": [
    {
      "fixture_name": "...",
      "scope": "function" | "class" | "module" | "session",
      "source_setup": "setUp" | "setUpClass" | "setUpModule",
      "used_by": ["test_file1", "test_file2"]
    }
  ],
  "mock_analysis": [
    {
      "original_test": "TestClass::test_method",
      "patch_target": "module.path.to.mock",
      "preserved": <bool>
    }
  ],
  "issues": ["<list of any problems found>"]
}
```

## Project Structure

The initial project structure is:
```
/app/
├── dataproc/
│   ├── __init__.py
│   ├── loader.py         # CSV/JSON data loading
│   ├── transformer.py    # Data transformation pipeline
│   ├── validator.py      # Schema validation
│   ├── aggregator.py     # Statistical aggregation
│   ├── exporter.py       # Export to various formats
│   └── utils.py          # Shared utilities
├── tests/
│   ├── __init__.py
│   ├── conftest_data.py  # Shared test data and DataTestMixin (not a conftest.py)
│   ├── unit/
│   │   ├── __init__.py
│   │   ├── test_loader.py
│   │   ├── test_transformer.py
│   │   ├── test_validator.py
│   │   └── test_aggregator.py
│   └── integration/
│       ├── __init__.py
│       ├── test_pipeline.py
│       ├── test_export_formats.py
│       ├── test_error_handling.py
│       └── test_edge_cases.py
└── config.ini
```

## Unittest Patterns Used (you must handle ALL of these)

1. **setUp/tearDown**: `test_loader.py` — TestCSVLoader.setUp creates temp files, tearDown cleans them
2. **setUpClass/tearDownClass**: `test_transformer.py` — loads test dataset once. `test_pipeline.py` — creates temp directory tree
3. **setUpModule/tearDownModule**: `test_export_formats.py` — creates shared output directory
4. **subTest**: `test_loader.py` loops over 3 CSV dialects. `test_aggregator.py` loops over 6 param combos. `test_export_formats.py` loops over 4 formats
5. **skipIf/skipUnless**: `test_validator.py` — 2 tests conditional on Python version
6. **expectedFailure**: `test_aggregator.py` and `test_error_handling.py` — 2 tests for known bugs
7. **assertRaises**: `test_loader.py` (context), `test_error_handling.py` (context with assertRegex)
8. **assertAlmostEqual**: `test_transformer.py` — floating point comparisons
9. **Custom assertion methods**: `DataTestMixin` in `conftest_data.py` with `assertDataFrameEqual` and `assertSchemaValid`
10. **addCleanup**: `test_pipeline.py` — registers temp file cleanup functions
11. **unittest.mock.patch**: `test_transformer.py` (decorator form, 3 targets), `test_pipeline.py` (context manager form, 2 targets)
12. **load_tests protocol**: `test_edge_cases.py` — generates 6 tests from EDGE_CASES data
13. **Multiple inheritance**: `test_validator.py` — inherits from both DataTestMixin and unittest.TestCase
14. **assertCountEqual**: `test_aggregator.py` — unordered list comparison
15. **assertRegex**: `test_error_handling.py` — error message pattern matching
16. **assertLogs**: `test_error_handling.py` — captures log output (migrate to caplog fixture)

## Expected Output Files

After your solution runs:
1. `/app/tests_pytest/` directory with migrated tests (mirroring `tests/` structure)
2. `/app/tests_pytest/conftest.py` with shared fixtures (including migrated DataTestMixin helpers)
3. `/app/verify_migration.py` — the verification tool
4. `/app/migration_report.json` — the verification report (generated by running verify_migration.py)
5. All original tests in `/app/tests/` must still pass with `python3 -m pytest tests/ --tb=short`
6. All migrated tests in `/app/tests_pytest/` must pass with `python3 -m pytest tests_pytest/ --tb=short`

## Constraints

- Python 3.12, no external packages beyond standard library + pytest
- verify_migration.py must work by static analysis (AST parsing), not by running tests
- The migration_report.json `overall_pass` must be `true` for a correct solution
- Do not modify any files in `dataproc/` or `tests/`
- subTest → parametrize conversion must preserve the parameter names and values
- assertLogs → must use pytest's `caplog` fixture
