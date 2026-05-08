#!/bin/bash
# ForgeKit Internal Test Suite
#
# Tests for the forge build automation system itself.
# Run with: bash tests/run_tests.sh

FORGE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export FORGE_ROOT

source "$FORGE_ROOT/lib/common.sh"
source "$FORGE_ROOT/lib/manifest.sh"
source "$FORGE_ROOT/lib/depgraph.sh"
source "$FORGE_ROOT/lib/builder.sh"
source "$FORGE_ROOT/lib/cache.sh"
source "$FORGE_ROOT/lib/artifact.sh"
source "$FORGE_ROOT/lib/reporter.sh"
source "$FORGE_ROOT/lib/configgen.sh"

TOTAL=0
PASSED=0
FAILED=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    ((TOTAL++))
    if [[ "$expected" == "$actual" ]]; then
        echo "  PASS: $desc"
        ((PASSED++))
    else
        echo "  FAIL: $desc"
        echo "    expected: '$expected'"
        echo "    actual:   '$actual'"
        ((FAILED++))
    fi
}

assert_contains() {
    local desc="$1" haystack="$2" needle="$3"
    ((TOTAL++))
    if [[ "$haystack" == *"$needle"* ]]; then
        echo "  PASS: $desc"
        ((PASSED++))
    else
        echo "  FAIL: $desc"
        echo "    expected to contain: '$needle'"
        echo "    in: '$haystack'"
        ((FAILED++))
    fi
}

assert_not_contains() {
    local desc="$1" haystack="$2" needle="$3"
    ((TOTAL++))
    if [[ "$haystack" != *"$needle"* ]]; then
        echo "  PASS: $desc"
        ((PASSED++))
    else
        echo "  FAIL: $desc"
        echo "    expected NOT to contain: '$needle'"
        echo "    in: '$haystack'"
        ((FAILED++))
    fi
}

assert_exit_zero() {
    local desc="$1"
    shift
    ((TOTAL++))
    if "$@" > /dev/null 2>&1; then
        echo "  PASS: $desc"
        ((PASSED++))
    else
        echo "  FAIL: $desc (exit code: $?)"
        ((FAILED++))
    fi
}

assert_exit_nonzero() {
    local desc="$1"
    shift
    ((TOTAL++))
    if "$@" > /dev/null 2>&1; then
        echo "  FAIL: $desc (expected failure but got success)"
        ((FAILED++))
    else
        echo "  PASS: $desc"
        ((PASSED++))
    fi
}

# ==================================================================
echo ""
echo "=== Manifest Parser Tests ==="

parse_manifest "libbase"
assert_eq "libbase name" "libbase" "${MANIFEST_name:-}"
assert_eq "libbase version" "1.0.0" "${MANIFEST_version:-}"
assert_eq "libbase type" "library" "${MANIFEST_type:-}"
assert_eq "libbase has no deps" "" "${MANIFEST_deps:-}"

parse_manifest "libcrypto"
assert_eq "libcrypto deps" "libbase" "${MANIFEST_deps:-}"

parse_manifest "svc-auth"
assert_eq "svc-auth type" "service" "${MANIFEST_type:-}"
assert_eq "svc-auth deps" "libcrypto,libstore" "${MANIFEST_deps:-}"

# TODO: Test manifest with multi-line continuation values (backslash)
# TODO: Test error handling for missing manifest file
# TODO: Test manifest with inline comments after values

# ==================================================================
echo ""
echo "=== Dependency Graph Tests ==="

order=$(resolve_build_order)
pkg_count=$(echo "$order" | wc -w)
assert_eq "build order has 8 packages" "8" "$pkg_count"

# libbase must come before everything that depends on it
assert_contains "order contains libbase" "$order" "libbase"
assert_contains "order contains svc-scheduler" "$order" "svc-scheduler"

# Verify libbase precedes libcrypto in the output
libbase_pos=0; libcrypto_pos=0; i=0
for pkg in $order; do
    ((i++))
    [[ "$pkg" == "libbase" ]] && libbase_pos=$i
    [[ "$pkg" == "libcrypto" ]] && libcrypto_pos=$i
done
assert_eq "libbase before libcrypto" "1" "$(( libbase_pos < libcrypto_pos ? 1 : 0 ))"

# resolve_deps_for
deps_for_auth=$(resolve_deps_for "svc-auth")
assert_contains "svc-auth deps include libcrypto" "$deps_for_auth" "libcrypto"
assert_contains "svc-auth deps include itself" "$deps_for_auth" "svc-auth"

# TODO: Test circular dependency detection
# TODO: Test resolve_deps_for with package that has no dependencies
# TODO: Test handling of unknown/missing dependency names in manifest

# ==================================================================
echo ""
echo "=== Cache Tests ==="

clean_cache
assert_exit_nonzero "cache invalid for unbuilt pkg" is_cache_valid "libbase"

update_cache "libbase"
assert_exit_zero "cache valid after update" is_cache_valid "libbase"

# TODO: Test transitive cache invalidation (dep rebuilt -> consumer invalidated)
# TODO: Test cache invalidation after source file modification
# TODO: Test clean_cache removes all stamps

# ==================================================================
echo ""
echo "=== Reporter Tests ==="

report_out=$(generate_report)
assert_contains "report has header" "$report_out" "ForgeKit Build Report"
assert_contains "report lists libbase" "$report_out" "libbase"

# TODO: Test that long package names are displayed without truncation
# TODO: Test report shows correct build status

# ==================================================================
echo ""
echo "=== Config Generator Tests ==="

# Simple substitution
generate_config "staging" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    deploy_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "deploy config has env" "$deploy_out" "staging"
    assert_contains "deploy config has host" "$deploy_out" "staging.internal"
else
    echo "  FAIL: deploy.yaml not generated"
    ((TOTAL++)); ((FAILED++))
fi

# TODO: Test nested variable substitution (e.g. ${REGION_${ENV}})
# TODO: Test generation for production environment
# TODO: Test with missing environment config file

# ==================================================================
echo ""
echo "=== Artifact Tests ==="

# Need to build first
(cd "$FORGE_ROOT/packages/libbase" && make clean > /dev/null 2>&1 && make > /dev/null 2>&1)
result=$(pack_artifact "libbase" 2>/dev/null)
assert_contains "artifact path returned" "$result" "libbase-1.0.0.tar.gz"

# TODO: Test artifact includes dependency metadata (deps.manifest)
# TODO: Test artifact for package with no build output
# TODO: Test artifact versioning matches manifest

# Clean up
rm -rf "$FORGE_ROOT/artifacts" "$FORGE_ROOT/generated"
rm -rf "$FORGE_ROOT/packages/libbase/build"
clean_cache

# ==================================================================
echo ""
echo "=== Summary ==="
echo "Total: $TOTAL | Passed: $PASSED | Failed: $FAILED"
if [[ $FAILED -gt 0 ]]; then
    exit 1
fi
exit 0
