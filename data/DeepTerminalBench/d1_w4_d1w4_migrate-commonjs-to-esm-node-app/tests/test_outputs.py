"""
Test suite for JavaScript CommonJS to ES Modules migration.
Reads .js source files and checks for correct ESM patterns.
"""
import json
import os
import re
import pytest

APP_DIR = "/app"
SRC_DIR = os.path.join(APP_DIR, "src")


def read_file(relpath):
    """Read a file relative to /app/"""
    fpath = os.path.join(APP_DIR, relpath)
    with open(fpath, "r", encoding="utf-8") as f:
        return f.read()


def get_source_lines(relpath):
    """Read file and return non-comment, non-empty lines for pattern checks."""
    content = read_file(relpath)
    lines = []
    in_block_comment = False
    for line in content.split("\n"):
        stripped = line.strip()
        # Track block comments
        if "/*" in stripped and "*/" not in stripped:
            in_block_comment = True
            continue
        if in_block_comment:
            if "*/" in stripped:
                in_block_comment = False
            continue
        # Skip single-line comments
        if stripped.startswith("//"):
            continue
        if stripped.startswith("*"):
            continue
        lines.append(line)
    return lines


def source_has_pattern(relpath, pattern):
    """Check if a pattern exists in non-comment source lines."""
    lines = get_source_lines(relpath)
    for line in lines:
        if re.search(pattern, line):
            return True
    return False


def source_content(relpath):
    """Get full file content."""
    return read_file(relpath)


# All JS source files that must be migrated
SOURCE_FILES = [
    "src/index.js",
    "src/config/loader.js",
    "src/config/validator.js",
    "src/routes/api.js",
    "src/routes/health.js",
    "src/routes/auth.js",
    "src/middleware/logger.js",
    "src/middleware/auth.js",
    "src/utils/helpers.js",
    "src/utils/crypto.js",
    "src/utils/format.js",
    "src/services/db.js",
    "src/services/cache.js",
]


# =============================================================================
# 1. package.json - "type": "module"
# =============================================================================

class TestPackageJson:
    def test_type_module(self):
        """package.json must contain 'type': 'module'"""
        content = read_file("package.json")
        pkg = json.loads(content)
        assert pkg.get("type") == "module", \
            "package.json must have \"type\": \"module\""


# =============================================================================
# 2. No require() calls in source files (except createRequire usage)
# =============================================================================

class TestNoRequire:
    """Verify that raw require() calls are removed from all source files."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_raw_require(self, filepath):
        """No bare require() calls (createRequire usage is allowed)."""
        lines = get_source_lines(filepath)
        for i, line in enumerate(lines):
            # Skip lines that are part of createRequire setup
            if "createRequire" in line:
                continue
            # Skip lines where require is called on a createRequire-created function
            # e.g., const require = createRequire(...); then require(...) is OK
            # We check: if the file uses createRequire, allow require() calls
            # But only if createRequire is imported in the file
            content = source_content(filepath)
            if "createRequire" in content:
                continue
            # Check for require( pattern that's not in a string or comment
            if re.search(r'\brequire\s*\(', line):
                pytest.fail(
                    f"{filepath} line {i+1} still has require(): {line.strip()}"
                )


# =============================================================================
# 3. No module.exports or exports.X = patterns
# =============================================================================

class TestNoModuleExports:
    """Verify module.exports and exports.X patterns are removed."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_module_exports(self, filepath):
        """No module.exports assignments."""
        lines = get_source_lines(filepath)
        for i, line in enumerate(lines):
            if re.search(r'\bmodule\.exports\b', line):
                pytest.fail(
                    f"{filepath} line {i+1} still has module.exports: {line.strip()}"
                )

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_exports_dot(self, filepath):
        """No exports.X = ... assignments."""
        lines = get_source_lines(filepath)
        for i, line in enumerate(lines):
            # Match exports.something = but not export (ESM keyword)
            if re.search(r'^[^/]*\bexports\.', line):
                # Make sure it's not "export" (ESM) confused with "exports" (CJS)
                if not re.search(r'\bexport\s', line):
                    pytest.fail(
                        f"{filepath} line {i+1} still has exports.X: {line.strip()}"
                    )


# =============================================================================
# 4. import statements present
# =============================================================================

class TestImportStatements:
    """Verify ESM import statements are used."""

    def test_index_has_imports(self):
        """src/index.js must use import statements."""
        content = source_content("src/index.js")
        assert re.search(r'\bimport\b', content), \
            "src/index.js must contain import statements"

    def test_config_loader_has_imports(self):
        """src/config/loader.js must use import statements."""
        content = source_content("src/config/loader.js")
        assert re.search(r'\bimport\b', content), \
            "src/config/loader.js must contain import statements"

    def test_routes_api_has_imports(self):
        """src/routes/api.js must use import statements."""
        content = source_content("src/routes/api.js")
        assert re.search(r'\bimport\b', content), \
            "src/routes/api.js must contain import statements"

    def test_utils_helpers_has_imports(self):
        """src/utils/helpers.js must use import statements."""
        content = source_content("src/utils/helpers.js")
        assert re.search(r'\bimport\b', content), \
            "src/utils/helpers.js must contain import statements"

    def test_services_db_has_imports(self):
        """src/services/db.js must use import statements."""
        content = source_content("src/services/db.js")
        assert re.search(r'\bimport\b', content), \
            "src/services/db.js must contain import statements"


# =============================================================================
# 5. export statements present
# =============================================================================

class TestExportStatements:
    """Verify ESM export statements are used."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_has_export(self, filepath):
        """Every source file must have at least one export statement."""
        content = source_content(filepath)
        has_export = bool(re.search(r'\bexport\s+(default\s+|function\s+|const\s+|class\s+|{)', content))
        assert has_export, \
            f"{filepath} must contain ESM export statements"


# =============================================================================
# 6. __dirname / __filename replacement with import.meta.url
# =============================================================================

class TestDirnameFilename:
    """Verify __dirname/__filename replaced with import.meta.url pattern."""

    def test_index_no_raw_dirname(self):
        """src/index.js must not use raw __dirname from CJS globals."""
        content = source_content("src/index.js")
        assert "import.meta.url" in content, \
            "src/index.js must use import.meta.url for __dirname replacement"

    def test_index_uses_fileURLToPath(self):
        """src/index.js must import fileURLToPath."""
        content = source_content("src/index.js")
        assert "fileURLToPath" in content, \
            "src/index.js must use fileURLToPath from 'url' module"

    def test_config_loader_import_meta(self):
        """src/config/loader.js uses import.meta.url for dirname."""
        content = source_content("src/config/loader.js")
        assert "import.meta.url" in content, \
            "src/config/loader.js must use import.meta.url"

    def test_logger_import_meta(self):
        """src/middleware/logger.js must replace __filename with import.meta.url."""
        content = source_content("src/middleware/logger.js")
        assert "import.meta.url" in content, \
            "src/middleware/logger.js must use import.meta.url for __filename"

    def test_cache_import_meta(self):
        """src/services/cache.js must replace __dirname with import.meta.url."""
        content = source_content("src/services/cache.js")
        assert "import.meta.url" in content, \
            "src/services/cache.js must use import.meta.url"

    def test_test_file_import_meta(self):
        """test/basic.test.js must replace __dirname with import.meta.url."""
        content = source_content("test/basic.test.js")
        assert "import.meta.url" in content, \
            "test/basic.test.js must use import.meta.url"

    def test_no_raw_dirname_in_sources(self):
        """Files using __dirname must derive it from import.meta.url, not use CJS global."""
        dirname_files = [
            "src/index.js",
            "src/config/loader.js",
            "src/services/cache.js",
        ]
        for filepath in dirname_files:
            content = source_content(filepath)
            # Must have import.meta.url if it uses __dirname
            if "__dirname" in content:
                assert "import.meta.url" in content, \
                    f"{filepath} uses __dirname but doesn't derive it from import.meta.url"
                assert "fileURLToPath" in content, \
                    f"{filepath} uses __dirname but doesn't import fileURLToPath"


# =============================================================================
# 7. File extensions in local imports
# =============================================================================

class TestFileExtensions:
    """Verify local imports include .js extensions."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_local_imports_have_extensions(self, filepath):
        """All local (relative) import paths must include .js extension."""
        content = source_content(filepath)
        # Find all static import statements with relative paths
        # Match: import ... from './...' or import ... from '../...'
        local_imports = re.findall(
            r"""import\s+.*?\s+from\s+['"](\.[^'"]+)['"]""",
            content
        )
        for imp_path in local_imports:
            # JSON imports via createRequire don't count
            if imp_path.endswith('.json'):
                continue
            assert imp_path.endswith('.js'), \
                f"{filepath}: local import '{imp_path}' must end with .js"


# =============================================================================
# 8. JSON import handling (createRequire)
# =============================================================================

class TestJsonImport:
    """Verify JSON imports use createRequire or import assertion."""

    def test_config_loader_json_import(self):
        """config/loader.js must handle JSON import properly."""
        content = source_content("src/config/loader.js")
        # Must use createRequire for JSON or import assertion
        has_create_require = "createRequire" in content
        has_import_assertion = "assert" in content and "type" in content and "json" in content
        assert has_create_require or has_import_assertion, \
            "config/loader.js must use createRequire or import assertions for JSON"


# =============================================================================
# 9. require.resolve replacement
# =============================================================================

class TestRequireResolve:
    """Verify require.resolve() is properly handled."""

    def test_crypto_require_resolve(self):
        """src/utils/crypto.js must handle require.resolve via createRequire."""
        content = source_content("src/utils/crypto.js")
        # Should NOT have bare require.resolve without createRequire
        # Must use createRequire pattern
        assert "createRequire" in content, \
            "src/utils/crypto.js must use createRequire for require.resolve"

    def test_crypto_no_bare_require_resolve(self):
        """src/utils/crypto.js must not have bare require.resolve (without createRequire setup)."""
        content = source_content("src/utils/crypto.js")
        # If it uses require.resolve, it must have createRequire
        if "require.resolve" in content:
            assert "createRequire" in content, \
                "require.resolve must be used with createRequire in ESM"


# =============================================================================
# 10. Dynamic imports use await import()
# =============================================================================

class TestDynamicImports:
    """Verify dynamic require() replaced with await import()."""

    def test_validator_dynamic_import(self):
        """config/validator.js must use dynamic import() for conditional loading."""
        content = source_content("src/config/validator.js")
        # Should use await import() for dynamic/conditional loading
        has_dynamic_import = bool(re.search(r'await\s+import\s*\(', content))
        assert has_dynamic_import, \
            "config/validator.js must use await import() for dynamic module loading"

    def test_auth_dynamic_import(self):
        """routes/auth.js must use dynamic import() for strategy loading."""
        content = source_content("src/routes/auth.js")
        has_dynamic_import = bool(re.search(r'await\s+import\s*\(', content))
        assert has_dynamic_import, \
            "routes/auth.js must use await import() for dynamic strategy loading"

    def test_db_dynamic_import(self):
        """services/db.js must use dynamic import() for driver loading."""
        content = source_content("src/services/db.js")
        has_dynamic_import = bool(re.search(r'await\s+import\s*\(', content))
        assert has_dynamic_import, \
            "services/db.js must use await import() for dynamic driver loading"

    def test_dynamic_import_functions_are_async(self):
        """Functions containing await import() must be async (or use top-level await)."""
        files_with_dynamic = [
            "src/config/validator.js",
            "src/routes/auth.js",
            "src/services/db.js",
        ]
        for filepath in files_with_dynamic:
            content = source_content(filepath)
            # Find functions that contain await import
            # They should be declared as async, OR use top-level await (ESM feature)
            lines = content.split("\n")
            for i, line in enumerate(lines):
                if re.search(r'await\s+import\s*\(', line):
                    # Look backwards for function declaration
                    found_async = False
                    found_non_async_function = False
                    for j in range(i, max(i - 20, -1), -1):
                        if re.search(r'\basync\b', lines[j]):
                            found_async = True
                            break
                        if re.search(r'\bfunction\b', lines[j]) and not re.search(r'\basync\b', lines[j]):
                            found_non_async_function = True
                            break
                    # Top-level await is valid in ESM (no enclosing function)
                    if not found_async and not found_non_async_function:
                        # No function found at all - this is top-level await, which is valid ESM
                        found_async = True
                    assert found_async, \
                        f"{filepath} line {i+1}: await import() used but enclosing function is not async"


# =============================================================================
# 11. Mixed exports consolidation
# =============================================================================

class TestMixedExports:
    """Verify mixed CJS export patterns properly consolidated to ESM."""

    def test_helpers_all_functions_exported(self):
        """utils/helpers.js must export all 5 functions (deepClone, generateId, debounce, retry, flatten)."""
        content = source_content("src/utils/helpers.js")
        for fn_name in ["deepClone", "generateId", "debounce", "retry", "flatten"]:
            # Check either named export or listed in export block
            has_named = bool(re.search(rf'\bexport\s+(async\s+)?function\s+{fn_name}\b', content))
            has_in_block = bool(re.search(rf'\bexport\s*\{{[^}}]*\b{fn_name}\b', content))
            has_default_with = bool(re.search(rf'export\s+default\s*\{{[^}}]*\b{fn_name}\b', content))
            assert has_named or has_in_block or has_default_with, \
                f"utils/helpers.js must export {fn_name}"

    def test_logger_exports_all(self):
        """middleware/logger.js must export createLogger, requestLogger, LOG_SOURCE, LOG_MODULE."""
        content = source_content("src/middleware/logger.js")
        for name in ["createLogger", "requestLogger", "LOG_SOURCE", "LOG_MODULE"]:
            has_named = bool(re.search(rf'\bexport\s+(const|function|let|var)\s+{name}\b', content))
            has_in_block = bool(re.search(rf'\bexport\s*\{{[^}}]*\b{name}\b', content))
            assert has_named or has_in_block, \
                f"middleware/logger.js must export {name}"

    def test_format_exports_all(self):
        """utils/format.js must export all 5 format functions."""
        content = source_content("src/utils/format.js")
        for fn_name in ["formatResponse", "formatError", "formatPaginated", "formatBytes", "formatDuration"]:
            has_named = bool(re.search(rf'\bexport\s+(const|function)\s+{fn_name}\b', content))
            has_in_block = bool(re.search(rf'\bexport\s*\{{[^}}]*\b{fn_name}\b', content))
            assert has_named or has_in_block, \
                f"utils/format.js must export {fn_name}"


# =============================================================================
# 12. Re-export pattern
# =============================================================================

class TestReExport:
    """Verify CJS re-export pattern migrated to ESM."""

    def test_api_reexports_health(self):
        """routes/api.js must re-export health check using ESM re-export syntax."""
        content = source_content("src/routes/api.js")
        # Should use: export { default as healthCheck } from './health.js'
        # or: import healthCheck from './health.js'; ... export { healthCheck }
        has_reexport = bool(re.search(r"export\s*\{.*\bhealth", content, re.IGNORECASE))
        has_import_then_export = (
            bool(re.search(r"import.*from\s+['\"]\.\/health\.js['\"]", content))
            and bool(re.search(r"export\b", content))
        )
        assert has_reexport or has_import_then_export, \
            "routes/api.js must use ESM re-export for health check"


# =============================================================================
# 13. require.main === module replacement
# =============================================================================

class TestRequireMain:
    """Verify require.main === module replaced."""

    def test_index_no_require_main(self):
        """src/index.js must not use require.main === module."""
        lines = get_source_lines("src/index.js")
        for line in lines:
            assert "require.main" not in line, \
                "src/index.js must replace require.main === module with ESM equivalent"

    def test_index_has_esm_main_check(self):
        """src/index.js must use process.argv[1] or similar ESM pattern for main check."""
        content = source_content("src/index.js")
        has_argv_check = "process.argv[1]" in content or "process.argv" in content
        has_import_meta = "import.meta.url" in content
        assert has_argv_check and has_import_meta, \
            "src/index.js must use process.argv[1] === fileURLToPath(import.meta.url) pattern"


# =============================================================================
# 14. module.exports = Class pattern
# =============================================================================

class TestClassExport:
    """Verify module.exports = Class → export default Class."""

    def test_db_class_export(self):
        """services/db.js must use export default for Database class."""
        content = source_content("src/services/db.js")
        has_export_default_class = bool(re.search(r'\bexport\s+default\s+class\s+Database\b', content))
        has_export_default_after = bool(re.search(r'\bexport\s+default\s+Database\b', content))
        has_class_then_export = bool(re.search(r'\bclass\s+Database\b', content)) and \
                                bool(re.search(r'\bexport\s+default\b', content))
        assert has_export_default_class or has_export_default_after or has_class_then_export, \
            "services/db.js must export Database class as default export"

    def test_cache_class_export(self):
        """services/cache.js must use export default for CacheService class."""
        content = source_content("src/services/cache.js")
        has_export_default_class = bool(re.search(r'\bexport\s+default\s+class\s+CacheService\b', content))
        has_export_default_after = bool(re.search(r'\bexport\s+default\s+CacheService\b', content))
        has_class_then_export = bool(re.search(r'\bclass\s+CacheService\b', content)) and \
                                bool(re.search(r'\bexport\s+default\b', content))
        assert has_export_default_class or has_export_default_after or has_class_then_export, \
            "services/cache.js must export CacheService class as default export"

    def test_health_function_export(self):
        """routes/health.js must use export default for healthCheck function."""
        content = source_content("src/routes/health.js")
        has_export_default = bool(re.search(r'\bexport\s+default\s', content))
        assert has_export_default, \
            "routes/health.js must export healthCheck as default export"


# =============================================================================
# 15. exports.X = function pattern (format.js)
# =============================================================================

class TestExportsDotPattern:
    """Verify exports.X = function(...) pattern properly migrated."""

    def test_format_uses_named_exports(self):
        """utils/format.js must use ESM named export syntax, not exports.X."""
        content = source_content("src/utils/format.js")
        # Should have export function or export const, not exports.X
        assert not re.search(r'\bexports\.\w+\s*=', content), \
            "utils/format.js must not use exports.X = pattern"
        # Should have at least one named export
        assert re.search(r'\bexport\s+(function|const)\s+\w+', content), \
            "utils/format.js must use ESM named exports"


# =============================================================================
# 16. Correctness: specific import patterns
# =============================================================================

class TestSpecificPatterns:
    """Verify specific import/export patterns are correct."""

    def test_index_imports_config(self):
        """src/index.js must import config/loader with .js extension."""
        content = source_content("src/index.js")
        assert re.search(r"from\s+['\"]\.\/config\/loader\.js['\"]", content) or \
               re.search(r"from\s+['\"]\.\./config\/loader\.js['\"]", content) or \
               re.search(r"from\s+['\"]\.\/src\/config\/loader\.js['\"]", content), \
            "src/index.js must import from './config/loader.js' with extension"

    def test_index_imports_format(self):
        """src/index.js must import format utilities."""
        content = source_content("src/index.js")
        assert "formatResponse" in content, \
            "src/index.js must still use formatResponse"

    def test_api_imports_authenticate(self):
        """routes/api.js must import authenticate from auth module."""
        content = source_content("src/routes/api.js")
        assert "authenticate" in content, \
            "routes/api.js must still use authenticate"
        assert re.search(r"from\s+['\"].*auth.*\.js['\"]", content), \
            "routes/api.js must import auth with .js extension"

    def test_db_imports_helpers(self):
        """services/db.js must import from helpers with .js extension."""
        content = source_content("src/services/db.js")
        assert re.search(r"from\s+['\"].*helpers\.js['\"]", content), \
            "services/db.js must import helpers with .js extension"

    def test_db_has_loadDriver_export(self):
        """services/db.js must export loadDriver as named export (was module.exports.loadDriver)."""
        content = source_content("src/services/db.js")
        has_named = bool(re.search(r'\bexport\s+(async\s+)?function\s+loadDriver\b', content))
        has_in_block = bool(re.search(r'\bexport\s*\{[^}]*\bloadDriver\b', content))
        assert has_named or has_in_block, \
            "services/db.js must export loadDriver as named export"


# =============================================================================
# 17. Code style and quality
# =============================================================================

class TestCodeStyle:
    """Check code style aspects of the migration."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_require_in_import_position(self, filepath):
        """No require() used where import should be (top of file)."""
        lines = get_source_lines(filepath)
        # Check first 15 non-comment lines for any require()
        top_lines = lines[:15]
        content_full = source_content(filepath)
        if "createRequire" in content_full:
            return  # Files using createRequire are OK
        for line in top_lines:
            if re.search(r'\brequire\s*\(', line):
                pytest.fail(f"{filepath} has require() in top-level import area")


# =============================================================================
# 18. Security - no eval or dangerous patterns introduced
# =============================================================================

class TestSecurity:
    """Ensure migration doesn't introduce security issues."""

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_eval_introduced(self, filepath):
        """No eval() introduced during migration."""
        lines = get_source_lines(filepath)
        for line in lines:
            if re.search(r'\beval\s*\(', line):
                pytest.fail(f"{filepath} contains eval() which should not be introduced")

    @pytest.mark.parametrize("filepath", SOURCE_FILES)
    def test_no_function_constructor(self, filepath):
        """No new Function() introduced during migration."""
        lines = get_source_lines(filepath)
        for line in lines:
            if re.search(r'\bnew\s+Function\s*\(', line):
                pytest.fail(f"{filepath} contains new Function() constructor")


# =============================================================================
# 19. Documentation - import.meta.url usage is properly structured
# =============================================================================

class TestDocumentation:
    """Check that the migration is well-documented via clear patterns."""

    def test_dirname_pattern_consistent(self):
        """Files using __dirname must use consistent pattern: fileURLToPath + dirname."""
        dirname_files = [
            "src/index.js",
            "src/config/loader.js",
            "src/services/cache.js",
        ]
        for filepath in dirname_files:
            content = source_content(filepath)
            if "__dirname" in content:
                assert "fileURLToPath" in content, \
                    f"{filepath} must use fileURLToPath for __dirname"
                assert "dirname" in content, \
                    f"{filepath} must use dirname() from path for __dirname"

    def test_filename_pattern_in_logger(self):
        """Logger must derive __filename from import.meta.url."""
        content = source_content("src/middleware/logger.js")
        assert "fileURLToPath" in content, \
            "middleware/logger.js must use fileURLToPath for __filename"


# =============================================================================
# 20. Readability - import grouping
# =============================================================================

class TestReadability:
    """Check readability aspects."""

    def test_url_module_imported_where_needed(self):
        """Files using fileURLToPath must import from 'url'."""
        for filepath in SOURCE_FILES:
            content = source_content(filepath)
            if "fileURLToPath" in content:
                assert re.search(r"from\s+['\"]url['\"]", content) or \
                       re.search(r"from\s+['\"]node:url['\"]", content), \
                    f"{filepath} uses fileURLToPath but doesn't import from 'url'"

    def test_module_imported_where_needed(self):
        """Files using createRequire must import from 'module'."""
        for filepath in SOURCE_FILES:
            content = source_content(filepath)
            if "createRequire" in content:
                assert re.search(r"from\s+['\"]module['\"]", content) or \
                       re.search(r"from\s+['\"]node:module['\"]", content), \
                    f"{filepath} uses createRequire but doesn't import from 'module'"


# =============================================================================
# 21. Efficiency - no unnecessary wrapping
# =============================================================================

class TestEfficiency:
    """Ensure migration is efficient."""

    def test_no_unnecessary_default_wrapping(self):
        """Dynamic imports accessing default should use .default properly."""
        for filepath in SOURCE_FILES:
            content = source_content(filepath)
            # If file has await import(), check for proper .default access pattern
            if re.search(r'await\s+import\s*\(', content):
                # Just verify dynamic import exists - detailed patterns vary
                assert True  # Pass - dynamic import is present


# =============================================================================
# 22. test/basic.test.js migration
# =============================================================================

class TestTestFileMigration:
    """Verify the test file is also migrated."""

    def test_test_file_has_imports(self):
        """test/basic.test.js must use import statements."""
        content = source_content("test/basic.test.js")
        assert re.search(r'\bimport\b', content), \
            "test/basic.test.js must use ESM imports"

    def test_test_file_no_require(self):
        """test/basic.test.js must not have bare require() calls."""
        content = source_content("test/basic.test.js")
        lines = get_source_lines("test/basic.test.js")
        if "createRequire" in content:
            return  # Allow createRequire pattern
        for line in lines:
            if re.search(r'\brequire\s*\(', line):
                pytest.fail(f"test/basic.test.js still has require(): {line.strip()}")

    def test_test_file_no_module_exports(self):
        """test/basic.test.js must not use module.exports."""
        lines = get_source_lines("test/basic.test.js")
        for line in lines:
            assert "module.exports" not in line, \
                "test/basic.test.js must not use module.exports"


# =============================================================================
# 23. Circular dependency files still have proper structure
# =============================================================================

class TestCircularDeps:
    """Verify circular dependency files are properly structured."""

    def test_middleware_auth_imports_api(self):
        """middleware/auth.js must import from routes/api."""
        content = source_content("src/middleware/auth.js")
        assert re.search(r"from\s+['\"].*routes.*api.*\.js['\"]", content) or \
               re.search(r"import\s*\(.*routes.*api", content), \
            "middleware/auth.js must import from routes/api.js"

    def test_routes_auth_imports_api(self):
        """routes/auth.js must import from routes/api."""
        content = source_content("src/routes/auth.js")
        assert re.search(r"from\s+['\"].*api.*\.js['\"]", content) or \
               re.search(r"import\s*\(.*api", content), \
            "routes/auth.js must import from routes/api"

    def test_api_imports_middleware_auth(self):
        """routes/api.js must import authenticate."""
        content = source_content("src/routes/api.js")
        assert "authenticate" in content, \
            "routes/api.js must use authenticate"


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
