#!/bin/bash
# Round 5 Oracle Solution
# Replaces timestamp-based cache with SHA256 content-addressable caching.
#   1. Rewrite lib/cache.sh with hash-based caching
#   2. Add `forge cache status` command
#   3. Rewrite forge CLI (full rewrite, cumulative from R2-R4 + R5 additions)
#   4. Update internal tests

set -euo pipefail

# ======================================================================
# 1. Rewrite lib/cache.sh -- SHA256 content-addressable caching
# ======================================================================
cat > /app/lib/cache.sh << 'CACHE_EOF'
#!/bin/bash
# Build cache management for ForgeKit
# Uses SHA256 content-addressable caching: each package records the hash
# of its source files at build time. A rebuild is triggered only when
# actual file content changes, not timestamps.

FORGE_CACHE_DIR="${FORGE_ROOT}/.forge_cache"

init_cache() {
    mkdir -p "$FORGE_CACHE_DIR"
}

# Compute a SHA256 content hash for all source files of a package.
# Hashes: all files under src/, Makefile, and package.forge.
# Returns a single hex SHA256 string.
get_src_hash() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    local file_hashes=""

    # Hash all files under src/
    while IFS= read -r -d '' file; do
        local h
        h=$(sha256sum "$file" 2>/dev/null | awk '{print $1}')
        file_hashes="${file_hashes}${h}"$'\n'
    done < <(find "$pkg_dir/src" -type f -print0 2>/dev/null | sort -z)

    # Hash Makefile
    if [[ -f "$pkg_dir/Makefile" ]]; then
        local h
        h=$(sha256sum "$pkg_dir/Makefile" 2>/dev/null | awk '{print $1}')
        file_hashes="${file_hashes}${h}"$'\n'
    fi

    # Hash package.forge
    if [[ -f "$pkg_dir/package.forge" ]]; then
        local h
        h=$(sha256sum "$pkg_dir/package.forge" 2>/dev/null | awk '{print $1}')
        file_hashes="${file_hashes}${h}"$'\n'
    fi

    # Sort hashes and compute composite hash
    local sorted_hashes
    sorted_hashes=$(echo -n "$file_hashes" | sort)
    echo -n "$sorted_hashes" | sha256sum | awk '{print $1}'
}

# Legacy compatibility: get_src_mtime still works for callers that rely on it.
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

    if [[ -f "$pkg_dir/Makefile" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/Makefile" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    if [[ -f "$pkg_dir/package.forge" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/package.forge" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    echo "$latest"
}

# Check whether the cached build is still valid.
# Uses content hashes: compares current source hash (own + deps) against stored hashes.
# Old .stamp files are ignored (treated as cache miss).
is_cache_valid() {
    local pkg_name="$1"
    local profile="${2:-release}"
    init_cache

    local hash_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.hash"

    # Only .hash files are valid; old .stamp files are ignored
    if [[ ! -f "$hash_file" ]]; then
        return 1
    fi

    # Read stored own hash (first line)
    local stored_own_hash
    stored_own_hash=$(head -1 "$hash_file")

    # Compute current source hash
    local current_hash
    current_hash=$(get_src_hash "$pkg_name")

    # Check own source hash
    if [[ "$current_hash" != "$stored_own_hash" ]]; then
        return 1
    fi

    # Check transitive dependency hashes
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_current_hash
        dep_current_hash=$(get_src_hash "$dep")

        # Look up the stored hash for this dependency
        local dep_stored_hash
        dep_stored_hash=$(awk -F: -v d="$dep" '$1 == d {print $2; exit}' "$hash_file")

        if [[ -z "$dep_stored_hash" ]] || [[ "$dep_current_hash" != "$dep_stored_hash" ]]; then
            return 1
        fi
    done

    return 0
}

# Record the current content hashes for a package and its dependencies.
# Format:
#   <own_source_hash>
#   <dep1_name>:<dep1_hash>
#   <dep2_name>:<dep2_hash>
#   ...
update_cache() {
    local pkg_name="$1"
    local profile="${2:-release}"
    init_cache

    local hash_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.hash"

    # Remove old .stamp file if it exists (migration)
    rm -f "$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"

    # Write own hash
    local own_hash
    own_hash=$(get_src_hash "$pkg_name")
    echo "$own_hash" > "$hash_file"

    # Write dependency hashes
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_hash
        dep_hash=$(get_src_hash "$dep")
        echo "${dep}:${dep_hash}" >> "$hash_file"
    done
}

# Remove cache entry for a package
invalidate_cache() {
    local pkg_name="$1"
    local profile="${2:-}"
    if [[ -n "$profile" ]]; then
        rm -f "$FORGE_CACHE_DIR/${pkg_name}-${profile}.hash"
        rm -f "$FORGE_CACHE_DIR/${pkg_name}-${profile}.stamp"
    else
        rm -f "$FORGE_CACHE_DIR/${pkg_name}"-*.hash
        rm -f "$FORGE_CACHE_DIR/${pkg_name}"-*.stamp
    fi
}

# Wipe the entire cache directory, or just stamps for a specific profile
clean_cache() {
    local profile="${1:-}"
    if [[ -n "$profile" ]]; then
        rm -f "$FORGE_CACHE_DIR"/*-"${profile}".hash
        rm -f "$FORGE_CACHE_DIR"/*-"${profile}".stamp
    else
        rm -rf "$FORGE_CACHE_DIR"
    fi
}

# Compute which packages have changed (cache miss) for a given profile
compute_changed_packages() {
    local profile="${1:-release}"
    local changed=""
    for pkg in $(list_package_names); do
        if ! is_cache_valid "$pkg" "$profile"; then
            changed="$changed $pkg"
        fi
    done
    echo "$changed"
}

# Get cache status for a single package.
# Returns one of:
#   cached <first8chars>
#   stale src
#   stale dep <depname>
#   no_cache
get_cache_status() {
    local pkg_name="$1"
    local profile="${2:-release}"
    init_cache

    local hash_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.hash"

    if [[ ! -f "$hash_file" ]]; then
        echo "no_cache"
        return
    fi

    local stored_own_hash
    stored_own_hash=$(head -1 "$hash_file")

    local current_hash
    current_hash=$(get_src_hash "$pkg_name")

    if [[ "$current_hash" != "$stored_own_hash" ]]; then
        echo "stale src"
        return
    fi

    # Check deps
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_current_hash
        dep_current_hash=$(get_src_hash "$dep")

        local dep_stored_hash
        dep_stored_hash=$(awk -F: -v d="$dep" '$1 == d {print $2; exit}' "$hash_file")

        if [[ -z "$dep_stored_hash" ]] || [[ "$dep_current_hash" != "$dep_stored_hash" ]]; then
            echo "stale dep $dep"
            return
        fi
    done

    echo "cached ${current_hash:0:8}"
}
CACHE_EOF

# ======================================================================
# 2. Rewrite forge CLI (full rewrite -- cumulative R2+R3+R4+R5)
# ======================================================================
cat > /app/forge << 'FORGE_EOF'
#!/bin/bash
# ForgeKit - Legacy Build Automation System
# Main CLI entry point

FORGE_ROOT="$(cd "$(dirname "$0")" && pwd)"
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

if [[ -f "$FORGE_ROOT/config/forge.conf" ]]; then
    source "$FORGE_ROOT/config/forge.conf"
fi

usage() {
    cat <<'EOF'
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME|--changed] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  cache status [--package NAME] [--profile debug|release]
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
EOF
    exit 1
}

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

    if [[ "$target" == "--changed" ]]; then
        build_dep_map
        build_reverse_dep_map

        local changed
        changed=$(compute_changed_packages "$PROFILE")

        if [[ -z "${changed// /}" ]]; then
            echo "Everything up to date."
            return 0
        fi

        # Compute affected set: changed + their reverse deps
        declare -A _affected
        for pkg in $changed; do
            _affected[$pkg]=1
            local rdeps
            rdeps=$(get_all_reverse_deps "$pkg")
            for rdep in $rdeps; do
                _affected[$rdep]=1
            done
        done

        # Build levels for all packages, then filter
        compute_build_levels

        declare -ga FILTERED_LEVELS=()
        for (( l = 0; l < ${#BUILD_LEVELS[@]}; l++ )); do
            local filtered=""
            for pkg in ${BUILD_LEVELS[$l]}; do
                if [[ -n "${_affected[$pkg]:-}" ]]; then
                    filtered="$filtered $pkg"
                fi
            done
            filtered="${filtered# }"
            if [[ -n "$filtered" ]]; then
                FILTERED_LEVELS+=("$filtered")
            fi
        done
        BUILD_LEVELS=("${FILTERED_LEVELS[@]}")

        if (( JOBS > 1 )); then
            parallel_build "$JOBS" "$PROFILE"
        else
            sequential_build "$PROFILE"
        fi
        return $?

    elif [[ "$target" == "--all" ]]; then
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
        return $?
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
    if [[ "$1" == "--why" ]]; then
        if [[ $# -lt 3 ]]; then usage; fi
        find_dep_path "$2" "$3"
    else
        show_dep_tree "$1" 0
    fi
}

cmd_impact() {
    if [[ $# -lt 1 ]]; then usage; fi
    compute_impact "$1"
}

cmd_cache() {
    if [[ $# -lt 1 ]]; then usage; fi
    local subcmd="$1"
    shift

    if [[ "$subcmd" == "status" ]]; then
        parse_flags "$@"
        set -- "${POSITIONAL[@]}"

        local filter_pkg=""
        if [[ $# -ge 2 && "$1" == "--package" ]]; then
            filter_pkg="$2"
        fi

        build_dep_map

        printf "%-20s %-10s %s\n" "PACKAGE" "PROFILE" "STATUS"

        local order
        order=$(resolve_build_order)

        for pkg in $order; do
            if [[ -n "$filter_pkg" && "$pkg" != "$filter_pkg" ]]; then
                continue
            fi

            local status_line
            status_line=$(get_cache_status "$pkg" "$PROFILE")
            local status_word
            status_word=$(echo "$status_line" | awk '{print $1}')

            local display=""
            case "$status_word" in
                cached)
                    local hash_prefix
                    hash_prefix=$(echo "$status_line" | awk '{print $2}')
                    display="cached (${hash_prefix}...)"
                    ;;
                stale)
                    local reason
                    reason=$(echo "$status_line" | awk '{print $2}')
                    if [[ "$reason" == "src" ]]; then
                        display="stale  (src changed)"
                    elif [[ "$reason" == "dep" ]]; then
                        local dep_name
                        dep_name=$(echo "$status_line" | awk '{print $3}')
                        display="stale  (dep $dep_name changed)"
                    fi
                    ;;
                no_cache)
                    display="no cache"
                    ;;
            esac

            printf "%-20s %-10s %s\n" "$pkg" "$PROFILE" "$display"
        done
    else
        usage
    fi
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
            for pkg_name in $(list_package_names); do
                clean_package "$pkg_name" "$PROFILE"
            done
            clean_cache "$PROFILE"
            log_info "All packages cleaned ($PROFILE)"
        else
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
            clean_package "$name" "$PROFILE"
            invalidate_cache "$name" "$PROFILE"
        else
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
    impact)   cmd_impact "$@" ;;
    cache)    cmd_cache "$@" ;;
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
# 3. Rewrite internal test suite (full rewrite, cumulative + R5 tests)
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

# Content change triggers rebuild (R3 behavior preserved via hash)
echo "/* R5 manifest test */" >> "$FORGE_ROOT/packages/libbase/package.forge"
build_out=$(./forge build --package libbase 2>&1)
assert_contains "manifest content change triggers rebuild" "$build_out" "Building"
# Restore
sed -i '/\/\* R5 manifest test \*\//d' "$FORGE_ROOT/packages/libbase/package.forge"

# Clean --package invalidates cache (R3 behavior preserved)
./forge build --all > /dev/null 2>&1
./forge clean --package libbase
build_out=$(./forge build --package libbase 2>&1)
assert_contains "clean --package invalidates cache" "$build_out" "Building"

# Profile-scoped clean (R3 behavior preserved)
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
echo "=== SHA256 Content Hash Tests ==="

# Save original hash
hash1=$(get_src_hash "libbase")
assert_eq "hash is 64 hex chars" "64" "${#hash1}"

hash2=$(get_src_hash "libbase")
assert_eq "hash is deterministic" "$hash1" "$hash2"

# touch should NOT change the hash (key R5 behavior)
touch "$FORGE_ROOT/packages/libbase/src/base.c"
hash_after_touch=$(get_src_hash "libbase")
assert_eq "touch does not change hash" "$hash1" "$hash_after_touch"

# actual content change SHOULD change the hash
echo "/* test comment */" >> "$FORGE_ROOT/packages/libbase/src/base.c"
hash_after_modify=$(get_src_hash "libbase")
((TOTAL++))
if [[ "$hash_after_modify" != "$hash1" ]]; then
    echo "  PASS: content change changes hash"
    ((PASSED++))
else
    echo "  FAIL: content change should change hash"
    ((FAILED++))
fi

# Restore the file
sed -i '/\/\* test comment \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"
hash_restored=$(get_src_hash "libbase")
assert_eq "hash restores after content restore" "$hash1" "$hash_restored"

# ==================================================================
echo ""
echo "=== Hash Cache Validity Tests ==="

clean_cache
assert_exit_nonzero "cache invalid for unbuilt pkg" is_cache_valid "libbase" "release"

update_cache "libbase" "release"
assert_exit_zero "cache valid after update" is_cache_valid "libbase" "release"

# Profile isolation
assert_exit_nonzero "debug cache invalid when release set" is_cache_valid "libbase" "debug"
update_cache "libbase" "debug"
assert_exit_zero "debug cache valid after update" is_cache_valid "libbase" "debug"

# touch should NOT invalidate (key R5 behavior)
update_cache "libbase" "release"
touch "$FORGE_ROOT/packages/libbase/src/base.c"
assert_exit_zero "touch does not invalidate hash cache" is_cache_valid "libbase" "release"

# Content change SHOULD invalidate
echo "/* trigger rebuild */" >> "$FORGE_ROOT/packages/libbase/src/base.c"
assert_exit_nonzero "content change invalidates cache" is_cache_valid "libbase" "release"

# Restore
sed -i '/\/\* trigger rebuild \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"

# ==================================================================
echo ""
echo "=== Transitive Hash Invalidation Tests ==="

clean_cache
# Build all to populate cache
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Modify libbase source content -> libcrypto and libstore should become stale
echo "/* dep change */" >> "$FORGE_ROOT/packages/libbase/src/base.c"

# libbase own hash changed
assert_exit_nonzero "libbase stale after content change" is_cache_valid "libbase" "release"

# libcrypto depends on libbase, so its dep hash record is now stale
assert_exit_nonzero "libcrypto stale when dep libbase changed" is_cache_valid "libcrypto" "release"

# libstore depends on libcrypto which depends on libbase (transitive)
assert_exit_nonzero "libstore stale when transitive dep changed" is_cache_valid "libstore" "release"

# Restore
sed -i '/\/\* dep change \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"

# ==================================================================
echo ""
echo "=== Old Stamp File Migration Tests ==="

clean_cache
init_cache

# Create an old-style .stamp file
echo "12345" > "$FORGE_CACHE_DIR/libbase-release.stamp"

# Should be treated as cache miss (no .hash file)
assert_exit_nonzero "old stamp file treated as cache miss" is_cache_valid "libbase" "release"

# After build, .hash file should be created
./forge build --package libbase > /dev/null 2>&1
if [[ -f "$FORGE_CACHE_DIR/libbase-release.hash" ]]; then
    echo "  PASS: .hash file created after build"
    ((TOTAL++)); ((PASSED++))
else
    echo "  FAIL: .hash file should be created after build"
    ((TOTAL++)); ((FAILED++))
fi

# Old .stamp file should be cleaned up
if [[ ! -f "$FORGE_CACHE_DIR/libbase-release.stamp" ]]; then
    echo "  PASS: old .stamp file removed after build"
    ((TOTAL++)); ((PASSED++))
else
    echo "  FAIL: old .stamp file should be removed after build"
    ((TOTAL++)); ((FAILED++))
fi

# ==================================================================
echo ""
echo "=== Cache Status Tests ==="

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# All should be cached
status_out=$(./forge cache status 2>&1)
assert_contains "cache status shows libbase" "$status_out" "libbase"
assert_contains "cache status shows cached" "$status_out" "cached"

# Modify libbase -> should show stale
echo "/* status test */" >> "$FORGE_ROOT/packages/libbase/src/base.c"
status_out2=$(./forge cache status 2>&1)
assert_contains "cache status shows stale for src change" "$status_out2" "src changed"

# libcrypto should show dep changed
status_crypto=$(./forge cache status --package libcrypto 2>&1)
assert_contains "libcrypto stale due to dep" "$status_crypto" "dep"

# Restore
sed -i '/\/\* status test \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"

# Single package status
status_pkg=$(./forge cache status --package libbase 2>&1)
assert_contains "cache status --package shows libbase" "$status_pkg" "libbase"
assert_contains "cache status --package shows cached" "$status_pkg" "cached"

# No cache status
./forge clean --all > /dev/null 2>&1
status_none=$(./forge cache status --package libbase 2>&1)
assert_contains "no cache status shown" "$status_none" "no cache"

# ==================================================================
echo ""
echo "=== Impact Analysis Tests ==="

impact_libbase=$(./forge impact libbase 2>&1)
assert_contains "impact libbase has libbase" "$impact_libbase" "libbase"
assert_contains "impact libbase has libcrypto" "$impact_libbase" "libcrypto"
assert_contains "impact libbase has svc-auth" "$impact_libbase" "svc-auth"

impact_svc=$(./forge impact svc-auth 2>&1)
assert_eq "impact svc-auth is only itself" "svc-auth" "$(echo "$impact_svc" | tr -d '[:space:]')"

# ==================================================================
echo ""
echo "=== Dependency Path Tests ==="

path_out=$(./forge deps --why svc-auth libbase 2>&1)
assert_contains "path svc-auth->libbase has svc-auth" "$path_out" "svc-auth"
assert_contains "path svc-auth->libbase has libbase" "$path_out" "libbase"
assert_contains "path svc-auth->libbase has arrow" "$path_out" "->"

nopath=$(./forge deps --why libbase svc-auth 2>&1)
assert_contains "no path libbase->svc-auth" "$nopath" "No dependency path"

# ==================================================================
echo ""
echo "=== Selective Rebuild Tests (Content-Based) ==="

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

changed_out=$(./forge build --changed 2>&1)
assert_contains "no changes = up to date" "$changed_out" "Everything up to date"

# touch does NOT trigger rebuild with hash-based cache
touch "$FORGE_ROOT/packages/libbase/src/base.c"
changed_touch=$(./forge build --changed 2>&1)
assert_contains "touch does not trigger --changed rebuild" "$changed_touch" "Everything up to date"

# content change DOES trigger rebuild
echo "/* changed */" >> "$FORGE_ROOT/packages/libbase/src/base.c"
changed_out2=$(./forge build --changed 2>&1)
assert_contains "content changed build rebuilds libbase" "$changed_out2" "libbase"

# Restore
sed -i '/\/\* changed \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"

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

echo "Round 5 solution applied successfully."
