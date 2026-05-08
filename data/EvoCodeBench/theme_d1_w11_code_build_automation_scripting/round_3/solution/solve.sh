#!/bin/bash
# Round 3 Oracle Solution
# Fixes three cache/clean correctness bugs:
#   1. get_src_mtime ignores package.forge
#   2. clean_package ignores profile, nukes all profiles
#   3. clean --package doesn't invalidate cache

set -euo pipefail

# ======================================================================
# Fix 1: Update lib/cache.sh -- include package.forge in mtime check
#         and fix profile-scoped clean_cache
# ======================================================================
cat > /app/lib/cache.sh << 'CACHE_EOF'
#!/bin/bash
# Build cache management for ForgeKit

FORGE_CACHE_DIR="${FORGE_ROOT}/.forge_cache"

init_cache() {
    mkdir -p "$FORGE_CACHE_DIR"
}

get_src_mtime() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    local latest=0
    local mtime
    while IFS= read -r -d '' file; do
        mtime=$(stat -c %Y "$file" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    done < <(find "$pkg_dir/src" -type f -print0 2>/dev/null)

    # Check Makefile
    if [[ -f "$pkg_dir/Makefile" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/Makefile" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    # Fix Bug 1: Also check package.forge manifest
    if [[ -f "$pkg_dir/package.forge" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/package.forge" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    echo "$latest"
}

get_cache_stamp() {
    local pkg_name="$1"
    local profile="${2:-release}"
    local cache_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"
    if [[ -f "$cache_file" ]]; then
        cat "$cache_file"
    else
        echo 0
    fi
}

is_cache_valid() {
    local pkg_name="$1"
    local profile="${2:-release}"
    init_cache
    local cache_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"

    if [[ ! -f "$cache_file" ]]; then
        return 1
    fi

    local cached_time
    cached_time=$(cat "$cache_file")

    local src_mtime
    src_mtime=$(get_src_mtime "$pkg_name")
    if (( src_mtime > cached_time )); then
        return 1
    fi

    # Check transitive dependency rebuild timestamps (same profile)
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_stamp
        dep_stamp=$(get_cache_stamp "$dep" "$profile")
        if (( dep_stamp > cached_time )); then
            return 1
        fi
    done

    return 0
}

update_cache() {
    local pkg_name="$1"
    local profile="${2:-release}"
    init_cache
    date +%s > "$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"
}

invalidate_cache() {
    local pkg_name="$1"
    local profile="${2:-}"
    if [[ -n "$profile" ]]; then
        rm -f "$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"
    else
        rm -f "$FORGE_CACHE_DIR/${pkg_name}"-*.stamp
    fi
}

# Fix Bug 2 (partial): Profile-scoped clean_cache
# When profile is given, only remove stamps for that profile.
# When no profile, remove all stamps (original behavior).
clean_cache() {
    local profile="${1:-}"
    if [[ -n "$profile" ]]; then
        rm -f "$FORGE_CACHE_DIR"/*-"${profile}".stamp
    else
        rm -rf "$FORGE_CACHE_DIR"
    fi
}
CACHE_EOF

# ======================================================================
# Fix 2: Update lib/common.sh -- clean_package accepts optional profile
# ======================================================================

# We need to read the current common.sh and update clean_package.
# The only function that changes is clean_package.
# We'll rewrite the whole file to be safe.

cat > /app/lib/common.sh << 'COMMON_EOF'
#!/bin/bash
# Common utilities for ForgeKit

log_info() {
    echo "[FORGE INFO] $*"
}

log_warn() {
    echo "[FORGE WARN] $*" >&2
}

log_error() {
    echo "[FORGE ERROR] $*" >&2
}

# Get the absolute path to a package directory
get_package_dir() {
    local name="$1"
    echo "$FORGE_ROOT/packages/$name"
}

# Get the absolute path to a package manifest
get_package_manifest() {
    local name="$1"
    echo "$FORGE_ROOT/packages/$name/package.forge"
}

# List all package names (directories under packages/ with a manifest)
list_package_names() {
    local pkg_dir
    for pkg_dir in "$FORGE_ROOT/packages"/*/; do
        if [[ -f "$pkg_dir/package.forge" ]]; then
            basename "$pkg_dir"
        fi
    done
}

# Display formatted package listing
list_packages() {
    local name version type deps
    printf "%-25s %-10s %-10s %s\n" "NAME" "VERSION" "TYPE" "DEPENDENCIES"
    printf "%-25s %-10s %-10s %s\n" "----" "-------" "----" "------------"
    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        name="${MANIFEST_name:-$pkg_name}"
        version="${MANIFEST_version:-unknown}"
        type="${MANIFEST_type:-unknown}"
        deps="${MANIFEST_deps:-none}"
        printf "%-25s %-10s %-10s %s\n" "$name" "$version" "$type" "$deps"
    done
}

# Fix Bug 2: clean_package now accepts an optional profile parameter.
# With profile: only remove build/<profile>/ directory.
# Without profile: remove entire build/ directory (original behavior).
clean_package() {
    local name="$1"
    local profile="${2:-}"
    local pkg_dir
    pkg_dir=$(get_package_dir "$name")

    if [[ -n "$profile" ]]; then
        # Profile-scoped clean: only remove the specific profile directory
        if [[ -d "$pkg_dir/build/$profile" ]]; then
            rm -rf "$pkg_dir/build/$profile"
            log_info "Cleaned $name ($profile)"
        fi
    else
        # Full clean: remove entire build directory
        if [[ -d "$pkg_dir/build" ]]; then
            rm -rf "$pkg_dir/build"
            log_info "Cleaned $name"
        fi
    fi

    # Clean object files from src (always, regardless of profile)
    find "$pkg_dir/src" -name "*.o" -delete 2>/dev/null || true
}
COMMON_EOF

# ======================================================================
# Fix 3: Update forge CLI -- cmd_clean invalidates cache for --package
#         and passes profile to clean_package and clean_cache
# ======================================================================

# Read current forge and patch cmd_clean.
# We rewrite the full forge CLI for reliability (it's idempotent from R2).
cat > /app/forge << 'FORGE_EOF'
#!/bin/bash
# ForgeKit - Legacy Build Automation System
# Main CLI entry point

FORGE_ROOT="$(cd "$(dirname "$0")" && pwd)"
export FORGE_ROOT

# Source library modules
source "$FORGE_ROOT/lib/common.sh"
source "$FORGE_ROOT/lib/manifest.sh"
source "$FORGE_ROOT/lib/depgraph.sh"
source "$FORGE_ROOT/lib/builder.sh"
source "$FORGE_ROOT/lib/cache.sh"
source "$FORGE_ROOT/lib/artifact.sh"
source "$FORGE_ROOT/lib/reporter.sh"
source "$FORGE_ROOT/lib/configgen.sh"
source "$FORGE_ROOT/lib/parallel.sh"
source "$FORGE_ROOT/lib/graph.sh"

# Load global config
if [[ -f "$FORGE_ROOT/config/forge.conf" ]]; then
    source "$FORGE_ROOT/config/forge.conf"
fi

usage() {
    cat <<'EOF'
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
EOF
    exit 1
}

# Parse common flags from args, setting globals
parse_flags() {
    JOBS=1
    PROFILE="release"
    HAS_PROFILE_FLAG=0
    POSITIONAL=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -j)
                shift
                JOBS="${1:-1}"
                ;;
            --profile)
                shift
                PROFILE="${1:-release}"
                HAS_PROFILE_FLAG=1
                ;;
            *)
                POSITIONAL+=("$1")
                ;;
        esac
        shift
    done
    export FORGE_PROFILE="$PROFILE"
}

cmd_build() {
    parse_flags "$@"
    set -- "${POSITIONAL[@]}"

    if [[ $# -lt 1 ]]; then usage; fi
    local target="$1"

    if [[ "$target" == "--all" ]]; then
        local order
        order=$(resolve_build_order)
        if [[ $? -ne 0 ]]; then
            log_error "Failed to resolve build order"
            return 1
        fi

        compute_build_levels

        if (( JOBS > 1 )); then
            parallel_build "$JOBS" "$PROFILE"
        else
            sequential_build "$PROFILE"
        fi
        local rc=$?
        if [[ $rc -eq 0 ]]; then
            log_info "All packages built successfully"
        fi
        return $rc

    elif [[ "$target" == "--package" ]]; then
        if [[ $# -lt 2 ]]; then usage; fi
        local name="$2"

        compute_package_levels "$name"

        if (( JOBS > 1 )); then
            parallel_build "$JOBS" "$PROFILE"
        else
            sequential_build "$PROFILE"
        fi
        local rc=$?
        return $rc
    else
        usage
    fi
}

cmd_test() {
    parse_flags "$@"
    set -- "${POSITIONAL[@]}"

    if [[ $# -lt 1 ]]; then usage; fi
    local target="$1"
    local failed=0
    if [[ "$target" == "--all" ]]; then
        local order
        order=$(resolve_build_order)
        for pkg in $order; do
            if ! test_package "$pkg" "$PROFILE"; then
                log_warn "Tests failed for $pkg"
                ((failed++))
            fi
        done
    elif [[ "$target" == "--package" ]]; then
        if [[ $# -lt 2 ]]; then usage; fi
        local name="$2"
        if ! test_package "$name" "$PROFILE"; then
            ((failed++))
        fi
    else
        usage
    fi
    if [[ $failed -gt 0 ]]; then
        log_error "$failed package(s) had test failures"
        return 1
    fi
    log_info "All tests passed"
}

cmd_list() {
    list_packages
}

cmd_deps() {
    if [[ $# -lt 1 ]]; then usage; fi
    show_dep_tree "$1" 0
}

cmd_report() {
    generate_report
}

cmd_config() {
    if [[ $# -lt 2 || "$1" != "generate" ]]; then usage; fi
    generate_config "$2"
}

cmd_artifact() {
    parse_flags "$@"
    set -- "${POSITIONAL[@]}"

    if [[ $# -lt 2 || "$1" != "pack" ]]; then usage; fi
    pack_artifact "$2" "$PROFILE"
}

cmd_clean() {
    parse_flags "$@"
    set -- "${POSITIONAL[@]}"

    if [[ $# -lt 1 ]]; then usage; fi
    local target="$1"
    if [[ "$target" == "--all" ]]; then
        if (( HAS_PROFILE_FLAG )); then
            # Fix Bug 2: Profile-scoped clean
            for pkg_name in $(list_package_names); do
                clean_package "$pkg_name" "$PROFILE"
            done
            clean_cache "$PROFILE"
            log_info "All packages cleaned ($PROFILE)"
        else
            # No profile flag: full clean (original behavior)
            for pkg_name in $(list_package_names); do
                clean_package "$pkg_name"
            done
            clean_cache
            log_info "All packages cleaned"
        fi
    elif [[ "$target" == "--package" ]]; then
        if [[ $# -lt 2 ]]; then usage; fi
        local name="$2"
        if (( HAS_PROFILE_FLAG )); then
            # Fix Bug 3: Profile-scoped single-package clean + cache invalidation
            clean_package "$name" "$PROFILE"
            invalidate_cache "$name" "$PROFILE"
        else
            # Fix Bug 3: Full single-package clean + cache invalidation
            clean_package "$name"
            invalidate_cache "$name"
        fi
    else
        usage
    fi
}

cmd_graph() {
    if [[ $# -eq 0 ]]; then
        graph_full
    elif [[ "$1" == "--reverse" ]]; then
        if [[ $# -lt 2 ]]; then usage; fi
        graph_reverse "$2"
    else
        usage
    fi
}

# Main dispatch
if [[ $# -lt 1 ]]; then
    usage
fi

command="$1"
shift

case "$command" in
    build)    cmd_build "$@" ;;
    test)     cmd_test "$@" ;;
    list)     cmd_list ;;
    deps)     cmd_deps "$@" ;;
    report)   cmd_report ;;
    config)   cmd_config "$@" ;;
    artifact) cmd_artifact "$@" ;;
    clean)    cmd_clean "$@" ;;
    graph)    cmd_graph "$@" ;;
    *)        usage ;;
esac
FORGE_EOF
chmod +x /app/forge

# ======================================================================
# Update internal test suite to cover the three fixes
# ======================================================================
cat > /app/tests/run_tests.sh << 'TESTS_EOF'
#!/bin/bash
# ForgeKit Internal Test Suite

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
source "$FORGE_ROOT/lib/parallel.sh"
source "$FORGE_ROOT/lib/graph.sh"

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

parse_manifest "libstore"
desc="${MANIFEST_description:-}"
assert_not_contains "libstore desc has no trailing backslash" "$desc" "\\"
assert_contains "libstore desc includes continuation" "$desc" "crash recovery"
tags="${MANIFEST_tags:-}"
assert_not_contains "libstore tags has no trailing backslash" "$tags" "\\"
assert_contains "libstore tags includes continuation" "$tags" "transactions"

parse_manifest "nonexistent_package" 2>/dev/null
assert_eq "missing manifest returns error" "1" "$?"

parse_manifest "libbase"
assert_eq "empty deps parsed as empty" "" "${MANIFEST_deps:-}"

# ==================================================================
echo ""
echo "=== Dependency Graph Tests ==="

order=$(resolve_build_order)
pkg_count=$(echo "$order" | wc -w)
assert_eq "build order has 8 packages" "8" "$pkg_count"

assert_contains "order contains libbase" "$order" "libbase"
assert_contains "order contains svc-scheduler" "$order" "svc-scheduler"

libbase_pos=0; libcrypto_pos=0; libstore_pos=0; svc_auth_pos=0; i=0
for pkg in $order; do
    ((i++))
    [[ "$pkg" == "libbase" ]] && libbase_pos=$i
    [[ "$pkg" == "libcrypto" ]] && libcrypto_pos=$i
    [[ "$pkg" == "libstore" ]] && libstore_pos=$i
    [[ "$pkg" == "svc-auth" ]] && svc_auth_pos=$i
done
assert_eq "libbase before libcrypto" "1" "$(( libbase_pos < libcrypto_pos ? 1 : 0 ))"
assert_eq "libcrypto before libstore" "1" "$(( libcrypto_pos < libstore_pos ? 1 : 0 ))"
assert_eq "libstore before svc-auth" "1" "$(( libstore_pos < svc_auth_pos ? 1 : 0 ))"

# ==================================================================
echo ""
echo "=== Build & Cache Tests ==="

./forge clean --all > /dev/null 2>&1
assert_exit_zero "forge build --all" ./forge build --all
assert_exit_zero "forge test --all" ./forge test --all

# Cache test: rebuild should be cached
build_out=$(./forge build --all 2>&1)
assert_contains "cached build shows Up to date" "$build_out" "Up to date"

# Bug 1 fix: manifest change triggers rebuild
touch -t 210001010000 "$FORGE_ROOT/.forge_cache/"*-release.stamp 2>/dev/null || true
sleep 1
touch "$FORGE_ROOT/packages/libbase/package.forge"
build_out=$(./forge build --package libbase 2>&1)
assert_contains "manifest touch triggers rebuild" "$build_out" "Building"

# Bug 3 fix: clean --package invalidates cache
./forge build --all > /dev/null 2>&1
./forge clean --package libbase
build_out=$(./forge build --package libbase 2>&1)
assert_contains "clean --package invalidates cache" "$build_out" "Building"

# Bug 2 fix: profile-scoped clean
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1
./forge clean --all --profile debug
if [[ -f "$FORGE_ROOT/packages/libbase/build/release/libbase.a" ]]; then
    echo "  PASS: profile clean preserves other profile"
    ((TOTAL++)); ((PASSED++))
else
    echo "  FAIL: profile clean should preserve other profile"
    ((TOTAL++)); ((FAILED++))
fi

# ==================================================================
echo ""
echo "=== Graph Tests ==="

graph_out=$(./forge graph 2>&1)
assert_contains "graph has digraph" "$graph_out" "digraph"
assert_contains "graph has libcrypto->libbase" "$graph_out" '"libcrypto" -> "libbase"'

# ==================================================================
echo ""
echo "=== Results: $PASSED/$TOTAL passed, $FAILED failed ==="

if [[ $FAILED -gt 0 ]]; then
    exit 1
fi
TESTS_EOF
chmod +x /app/tests/run_tests.sh

echo "Round 3 solution applied successfully."
