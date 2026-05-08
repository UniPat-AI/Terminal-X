#!/bin/bash
# Round 1 Oracle Solution
# Fixes all 7 reliability issues in forgekit and completes the test suite.

set -euo pipefail

# ======================================================================
# Fix 1: Dependency graph cycle detection (lib/depgraph.sh)
# Replace _topo_visit with proper 3-state DFS (unvisited/visiting/done)
# ======================================================================
cat > /app/lib/depgraph.sh << 'DEPGRAPH_EOF'
#!/bin/bash
# Dependency graph resolution for ForgeKit

build_dep_map() {
    declare -gA DEP_MAP
    for k in "${!DEP_MAP[@]}"; do unset "DEP_MAP[$k]"; done

    local pkg_name deps_str
    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        deps_str="${MANIFEST_deps:-}"
        DEP_MAP[$pkg_name]="$deps_str"
    done
}

# Topological sort via DFS with cycle detection.
# Uses three states: unvisited (default), "visiting" (on current DFS
# path), and "done" (fully processed).  Encountering a "visiting" node
# means there is a back-edge, i.e. a cycle.
resolve_build_order() {
    build_dep_map

    declare -A _state   # "", "visiting", "done"
    local _order=""
    local _cycle_path="" # non-empty when a cycle is detected

    _topo_visit() {
        local node="$1"
        local path="$2"  # current DFS path for error reporting

        [[ -n "$_cycle_path" ]] && return 1

        case "${_state[$node]:-}" in
            done) return 0 ;;
            visiting)
                _cycle_path="${path} -> ${node}"
                return 1
                ;;
        esac

        _state[$node]="visiting"

        local deps="${DEP_MAP[$node]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                # Validate that the dependency package exists
                if [[ -z "${DEP_MAP[$dep]+_}" ]]; then
                    log_error "Package '$node' depends on unknown package '$dep'"
                    return 1
                fi
                _topo_visit "$dep" "${path} -> ${dep}" || return 1
            done
        fi

        _state[$node]="done"
        _order="$_order $node"
        return 0
    }

    for pkg in $(list_package_names); do
        if ! _topo_visit "$pkg" "$pkg"; then
            if [[ -n "$_cycle_path" ]]; then
                log_error "Circular dependency detected: ${_cycle_path}"
            fi
            return 1
        fi
    done

    echo "$_order"
}

resolve_deps_for() {
    local target="$1"
    build_dep_map

    declare -A _state
    local _order=""
    local _cycle_path=""

    _dep_visit() {
        local node="$1"
        local path="$2"

        [[ -n "$_cycle_path" ]] && return 1

        case "${_state[$node]:-}" in
            done) return 0 ;;
            visiting)
                _cycle_path="${path} -> ${node}"
                return 1
                ;;
        esac

        _state[$node]="visiting"

        local deps="${DEP_MAP[$node]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                if [[ -z "${DEP_MAP[$dep]+_}" ]]; then
                    log_error "Package '$node' depends on unknown package '$dep'"
                    return 1
                fi
                _dep_visit "$dep" "${path} -> ${dep}" || return 1
            done
        fi

        _state[$node]="done"
        _order="$_order $node"
        return 0
    }

    _dep_visit "$target" "$target"
    if [[ -n "$_cycle_path" ]]; then
        log_error "Circular dependency detected: ${_cycle_path}"
        return 1
    fi
    echo "$_order"
}

show_dep_tree() {
    local name="$1"
    local indent="${2:-0}"
    if [[ -z "${DEP_MAP[*]+_}" ]]; then
        build_dep_map
    fi

    local prefix=""
    for ((i = 0; i < indent; i++)); do prefix="$prefix  "; done
    echo "${prefix}${name}"

    local deps="${DEP_MAP[$name]:-}"
    if [[ -n "$deps" ]]; then
        local IFS=','
        for dep in $deps; do
            dep="${dep// /}"
            [[ -z "$dep" ]] && continue
            show_dep_tree "$dep" $((indent + 1))
        done
    fi
}

get_all_deps() {
    local name="$1"
    if [[ -z "${DEP_MAP[*]+_}" ]]; then
        build_dep_map
    fi

    declare -A _seen
    local _result=""

    _collect_deps() {
        local node="$1"
        local deps="${DEP_MAP[$node]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                if [[ -z "${_seen[$dep]:-}" ]]; then
                    _seen[$dep]=1
                    _result="$_result $dep"
                    _collect_deps "$dep"
                fi
            done
        fi
    }

    _collect_deps "$name"
    echo "$_result"
}
DEPGRAPH_EOF

# ======================================================================
# Fix 2: Cache transitive invalidation (lib/cache.sh)
# Add dependency rebuild timestamp checking to is_cache_valid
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

    if [[ -f "$pkg_dir/Makefile" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/Makefile" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    echo "$latest"
}

# Get the cached build timestamp for a package (0 if no cache)
get_cache_stamp() {
    local pkg_name="$1"
    local cache_file="$FORGE_CACHE_DIR/${pkg_name}.stamp"
    if [[ -f "$cache_file" ]]; then
        cat "$cache_file"
    else
        echo 0
    fi
}

is_cache_valid() {
    local pkg_name="$1"
    init_cache
    local cache_file="$FORGE_CACHE_DIR/${pkg_name}.stamp"

    if [[ ! -f "$cache_file" ]]; then
        return 1
    fi

    local cached_time
    cached_time=$(cat "$cache_file")

    # Check own source timestamps
    local src_mtime
    src_mtime=$(get_src_mtime "$pkg_name")
    if (( src_mtime > cached_time )); then
        return 1
    fi

    # Check transitive dependency rebuild timestamps
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_stamp
        dep_stamp=$(get_cache_stamp "$dep")
        if (( dep_stamp > cached_time )); then
            return 1
        fi
    done

    return 0
}

update_cache() {
    local pkg_name="$1"
    init_cache
    date +%s > "$FORGE_CACHE_DIR/${pkg_name}.stamp"
}

invalidate_cache() {
    local pkg_name="$1"
    rm -f "$FORGE_CACHE_DIR/${pkg_name}.stamp"
}

clean_cache() {
    rm -rf "$FORGE_CACHE_DIR"
}
CACHE_EOF

# ======================================================================
# Fix 3: Builder transitive dependency paths (lib/builder.sh)
# Use get_all_deps to include transitive include/lib paths
# ======================================================================
cat > /app/lib/builder.sh << 'BUILDER_EOF'
#!/bin/bash
# Build executor for ForgeKit

setup_build_env() {
    local pkg_name="$1"
    parse_manifest "$pkg_name"

    local cflags=""
    local ldflags=""
    local libs=""

    # Collect ALL dependencies (transitive closure)
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")

    # Also include direct deps (get_all_deps already returns them, but
    # let's be explicit about adding the direct ones first)
    local deps="${MANIFEST_deps:-}"
    local all_dep_set="$deps"
    if [[ -n "$all_deps" ]]; then
        for d in $all_deps; do
            if [[ ",$all_dep_set," != *",$d,"* ]]; then
                all_dep_set="$all_dep_set,$d"
            fi
        done
    fi

    if [[ -n "$all_dep_set" ]]; then
        local IFS=','
        for dep in $all_dep_set; do
            dep="${dep// /}"
            [[ -z "$dep" ]] && continue
            local dep_dir
            dep_dir=$(get_package_dir "$dep")
            cflags="$cflags -I${dep_dir}/src"
            ldflags="$ldflags -L${dep_dir}/build"
            parse_manifest "$dep"
            if [[ "${MANIFEST_type:-}" == "library" ]]; then
                libs="$libs ${dep_dir}/build/${dep}.a"
            fi
        done
    fi

    export FORGE_CFLAGS="$cflags"
    export FORGE_LDFLAGS="$ldflags"
    export FORGE_LIBS="$libs"
}

build_package() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    if [[ ! -d "$pkg_dir" ]]; then
        log_error "Package directory not found: $pkg_dir"
        return 1
    fi

    if is_cache_valid "$pkg_name" 2>/dev/null; then
        log_info "[$pkg_name] Up to date (cached)"
        return 0
    fi

    log_info "[$pkg_name] Building..."

    parse_manifest "$pkg_name"
    local build_cmd="${MANIFEST_command:-make}"
    setup_build_env "$pkg_name"

    # Force fresh build artifacts when cache is invalid
    if [[ -d "$pkg_dir/build" ]]; then
        rm -rf "$pkg_dir/build"
    fi

    if ! (cd "$pkg_dir" && eval "$build_cmd" 2>&1); then
        log_error "[$pkg_name] Build failed"
        return 1
    fi

    update_cache "$pkg_name"
    log_info "[$pkg_name] Build successful"
    return 0
}

test_package() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    parse_manifest "$pkg_name"
    local test_cmd="${MANIFEST_test_command:-make test}"
    setup_build_env "$pkg_name"

    log_info "[$pkg_name] Running tests..."
    if ! (cd "$pkg_dir" && eval "$test_cmd" 2>&1); then
        log_error "[$pkg_name] Tests failed"
        return 1
    fi

    log_info "[$pkg_name] Tests passed"
    return 0
}
BUILDER_EOF

# ======================================================================
# Fix 4: Artifact dependency metadata (lib/artifact.sh)
# Generate deps.manifest before creating tarball
# ======================================================================
cat > /app/lib/artifact.sh << 'ARTIFACT_EOF'
#!/bin/bash
# Artifact packaging for ForgeKit

pack_artifact() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    parse_manifest "$pkg_name"
    local version="${MANIFEST_version:-0.0.0}"
    local deps="${MANIFEST_deps:-}"

    local build_dir="$pkg_dir/build"
    if [[ ! -d "$build_dir" ]]; then
        log_error "Build directory not found for $pkg_name. Run 'forge build' first."
        return 1
    fi

    local artifact_dir="$FORGE_ROOT/artifacts"
    mkdir -p "$artifact_dir"

    # Generate deps.manifest with direct dependency versions
    local manifest_file="$build_dir/deps.manifest"
    > "$manifest_file"
    if [[ -n "$deps" ]]; then
        local IFS=','
        for dep in $deps; do
            dep="${dep// /}"
            [[ -z "$dep" ]] && continue
            parse_manifest "$dep"
            local dep_ver="${MANIFEST_version:-0.0.0}"
            echo "${dep}=${dep_ver}" >> "$manifest_file"
        done
    fi
    # Re-parse own manifest since we parsed deps above
    parse_manifest "$pkg_name"

    local artifact_name="${pkg_name}-${version}.tar.gz"

    tar -czf "$artifact_dir/$artifact_name" \
        -C "$pkg_dir" \
        build/ 2>/dev/null

    if [[ $? -ne 0 ]]; then
        log_error "Failed to create artifact for $pkg_name"
        return 1
    fi

    log_info "Packed artifact: $artifact_name -> $artifact_dir/$artifact_name" >&2
    echo "$artifact_dir/$artifact_name"
}
ARTIFACT_EOF

# ======================================================================
# Fix 5: Reporter name truncation (lib/reporter.sh)
# Use dynamic column width based on longest package name
# ======================================================================
cat > /app/lib/reporter.sh << 'REPORTER_EOF'
#!/bin/bash
# Build report generator for ForgeKit

generate_report() {
    echo "========================================="
    echo "  ForgeKit Build Report"
    echo "========================================="
    echo "  Date: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "========================================="
    echo ""

    # Compute max package name length for proper column alignment
    local max_len=7  # minimum: length of "PACKAGE"
    for pkg_name in $(list_package_names); do
        local len=${#pkg_name}
        if (( len > max_len )); then
            max_len=$len
        fi
    done
    local fmt="%-${max_len}s  %-10s  %-10s  %-8s  %s\n"

    printf "$fmt" "PACKAGE" "VERSION" "TYPE" "STATUS" "CACHED"
    printf "$fmt" "$(printf '%*s' "$max_len" '' | tr ' ' '-')" "-------" "----" "------" "------"

    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        local version="${MANIFEST_version:-?}"
        local type="${MANIFEST_type:-?}"
        local pkg_dir
        pkg_dir=$(get_package_dir "$pkg_name")

        local status="pending"
        if [[ -d "$pkg_dir/build" ]]; then
            status="built"
        fi

        local cached="no"
        if is_cache_valid "$pkg_name" 2>/dev/null; then
            cached="yes"
        fi

        printf "$fmt" "$pkg_name" "$version" "$type" "$status" "$cached"
    done

    echo ""
    echo "Total packages: $(list_package_names | wc -w)"
}
REPORTER_EOF

# ======================================================================
# Fix 6: Config generator nested variable substitution (lib/configgen.sh)
# Iterative resolution until no ${...} patterns remain or max depth
# ======================================================================
cat > /app/lib/configgen.sh << 'CONFIGGEN_EOF'
#!/bin/bash
# Deployment config generator for ForgeKit

generate_config() {
    local env="$1"
    local template_dir="$FORGE_ROOT/templates"

    if [[ ! -d "$template_dir" ]]; then
        log_error "Templates directory not found: $template_dir"
        return 1
    fi

    declare -A config_vars
    config_vars[ENV]="$env"
    config_vars[FORGE_ROOT]="$FORGE_ROOT"
    config_vars[TIMESTAMP]="$(date -u +%Y%m%dT%H%M%SZ)"

    local env_conf="$FORGE_ROOT/config/${env}.conf"
    if [[ -f "$env_conf" ]]; then
        local key value
        while IFS='=' read -r key value; do
            [[ "$key" =~ ^[[:space:]]*# ]] && continue
            [[ -z "$key" ]] && continue
            key=$(echo "$key" | tr -d '[:space:]')
            value=$(echo "$value" | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//')
            config_vars[$key]="$value"
        done < "$env_conf"
    fi

    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        local safe_name="${pkg_name//-/_}"
        config_vars["VERSION_${safe_name}"]="${MANIFEST_version:-0.0.0}"
    done

    mkdir -p "$FORGE_ROOT/generated"

    for tpl in "$template_dir"/*.tpl; do
        [[ -f "$tpl" ]] || continue
        local outname
        outname=$(basename "$tpl" .tpl)
        local outfile="$FORGE_ROOT/generated/${outname}"

        local content
        content=$(cat "$tpl")

        # Iterative nested variable resolution.
        # Each pass resolves one level of nesting.  Repeat until no
        # ${...} references remain or we hit the depth limit.
        local max_depth=10
        local depth=0
        while (( depth < max_depth )); do
            local prev="$content"
            # Resolve all known variables in one pass
            for var_name in "${!config_vars[@]}"; do
                content="${content//\$\{${var_name}\}/${config_vars[$var_name]}}"
            done
            # If nothing changed, we're done
            [[ "$content" == "$prev" ]] && break
            ((depth++))
        done

        echo "$content" > "$outfile"
        log_info "Generated config: $outfile"
    done
}
CONFIGGEN_EOF

# ======================================================================
# Fix 7: Manifest parser backslash continuation (lib/manifest.sh)
# Join lines ending with \ with the next line
# ======================================================================
cat > /app/lib/manifest.sh << 'MANIFEST_EOF'
#!/bin/bash
# Manifest parser for .forge package files

parse_manifest() {
    local pkg_name="$1"
    local manifest_file
    manifest_file=$(get_package_manifest "$pkg_name")

    if [[ ! -f "$manifest_file" ]]; then
        log_error "Manifest not found: $manifest_file"
        return 1
    fi

    local var
    for var in $(compgen -v MANIFEST_); do
        unset "$var"
    done

    local current_section=""
    local pending_key=""
    local pending_value=""

    _flush_pending() {
        if [[ -n "$pending_key" ]]; then
            # Trim trailing whitespace
            pending_value="${pending_value%"${pending_value##*[![:space:]]}"}"
            export "MANIFEST_${pending_key}=${pending_value}"
            pending_key=""
            pending_value=""
        fi
    }

    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip empty lines and comments
        [[ "$line" =~ ^[[:space:]]*$ ]] && { _flush_pending; continue; }
        [[ "$line" =~ ^[[:space:]]*# ]] && continue

        # Section header
        if [[ "$line" =~ ^\[([a-zA-Z_][a-zA-Z0-9_]*)\] ]]; then
            _flush_pending
            current_section="${BASH_REMATCH[1]}"
            continue
        fi

        # Continuation of a multi-line value
        if [[ -n "$pending_key" ]]; then
            # Strip leading whitespace from continuation
            local cont="${line#"${line%%[![:space:]]*}"}"
            # Check if this continuation also ends with backslash
            if [[ "$cont" == *'\' ]]; then
                cont="${cont%\\}"
                pending_value="${pending_value}${cont}"
            else
                pending_value="${pending_value}${cont}"
                _flush_pending
            fi
            continue
        fi

        # Key = value pair
        if [[ "$line" =~ ^[[:space:]]*([a-zA-Z_][a-zA-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*) ]]; then
            _flush_pending
            local key="${BASH_REMATCH[1]}"
            local value="${BASH_REMATCH[2]}"

            # Trim trailing whitespace
            value="${value%"${value##*[![:space:]]}"}"

            # Handle backslash continuation
            if [[ "$value" == *'\' ]]; then
                pending_key="$key"
                pending_value="${value%\\}"
            else
                export "MANIFEST_${key}=${value}"
            fi
        fi
    done < "$manifest_file"

    _flush_pending
}

get_manifest_value() {
    local pkg_name="$1"
    local key="$2"
    parse_manifest "$pkg_name"
    local var="MANIFEST_${key}"
    echo "${!var:-}"
}
MANIFEST_EOF

# ======================================================================
# Fix 8: Complete the test suite (tests/run_tests.sh)
# Fill in all TODO markers with comprehensive tests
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

# Multi-line continuation: libstore has multi-line description and tags
parse_manifest "libstore"
desc="${MANIFEST_description:-}"
assert_not_contains "libstore desc has no trailing backslash" "$desc" "\\"
assert_contains "libstore desc includes continuation" "$desc" "crash recovery"
tags="${MANIFEST_tags:-}"
assert_not_contains "libstore tags has no trailing backslash" "$tags" "\\"
assert_contains "libstore tags includes continuation" "$tags" "transactions"

# Error handling for missing manifest
parse_manifest "nonexistent_package" 2>/dev/null
assert_eq "missing manifest returns error" "1" "$?"

# Parsing package with empty deps section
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

# Verify ordering constraints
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

# Cycle detection: create temporary cyclic packages
mkdir -p "$FORGE_ROOT/packages/tmp_cycleA"
mkdir -p "$FORGE_ROOT/packages/tmp_cycleB"
cat > "$FORGE_ROOT/packages/tmp_cycleA/package.forge" << 'CYC'
[package]
name = tmp_cycleA
version = 0.0.1
type = library
[deps]
deps = tmp_cycleB
CYC
cat > "$FORGE_ROOT/packages/tmp_cycleB/package.forge" << 'CYC'
[package]
name = tmp_cycleB
version = 0.0.1
type = library
[deps]
deps = tmp_cycleA
CYC

cycle_exit=0
cycle_result=$(resolve_build_order 2>&1) || cycle_exit=$?
assert_eq "cycle detection returns non-zero" "1" "$cycle_exit"
assert_contains "cycle error mentions involved packages" "$cycle_result" "Circular dependency"

# Self-referential cycle
mkdir -p "$FORGE_ROOT/packages/tmp_self"
cat > "$FORGE_ROOT/packages/tmp_self/package.forge" << 'CYC'
[package]
name = tmp_self
version = 0.0.1
type = library
[deps]
deps = tmp_self
CYC
self_exit=0
self_result=$(resolve_build_order 2>&1) || self_exit=$?
assert_eq "self-cycle detection returns non-zero" "1" "$self_exit"

# Clean up temp packages
rm -rf "$FORGE_ROOT/packages/tmp_cycleA" "$FORGE_ROOT/packages/tmp_cycleB" "$FORGE_ROOT/packages/tmp_self"

# resolve_deps_for with no-dependency package
deps_for_base=$(resolve_deps_for "libbase")
assert_contains "deps for libbase includes itself" "$deps_for_base" "libbase"
base_word_count=$(echo "$deps_for_base" | wc -w)
assert_eq "deps for libbase is just itself" "1" "$base_word_count"

# resolve_deps_for with deep chain
deps_for_auth=$(resolve_deps_for "svc-auth")
assert_contains "svc-auth deps include libcrypto" "$deps_for_auth" "libcrypto"
assert_contains "svc-auth deps include libstore" "$deps_for_auth" "libstore"
assert_contains "svc-auth deps include libbase (transitive)" "$deps_for_auth" "libbase"
assert_contains "svc-auth deps include itself" "$deps_for_auth" "svc-auth"

# Diamond dependency pattern (svc-scheduler depends on libstore,libnet,libcrypto; all depend on libbase)
deps_sched=$(resolve_deps_for "svc-scheduler")
sched_libbase_count=$(echo "$deps_sched" | tr ' ' '\n' | grep -c "^libbase$" || true)
assert_eq "diamond dep: libbase appears exactly once" "1" "$sched_libbase_count"

# ==================================================================
echo ""
echo "=== Cache Tests ==="

clean_cache
assert_exit_nonzero "cache invalid for unbuilt pkg" is_cache_valid "libbase"

update_cache "libbase"
assert_exit_zero "cache valid after update" is_cache_valid "libbase"

# Transitive invalidation: update dep's cache, consumer should invalidate
clean_cache
update_cache "libbase"
sleep 1
update_cache "libcrypto"
sleep 1
# Now libcrypto was built after libbase, both valid
assert_exit_zero "libcrypto cache valid" is_cache_valid "libcrypto"
# Update libbase again (simulating a rebuild of dep)
sleep 1
update_cache "libbase"
# libcrypto's cache should now be invalid because its dep was rebuilt
assert_exit_nonzero "libcrypto invalidated after dep rebuild" is_cache_valid "libcrypto"

# Deep transitive: rebuild libbase -> libstore should also invalidate
clean_cache
update_cache "libbase"
sleep 1
update_cache "libcrypto"
sleep 1
update_cache "libstore"
sleep 1
assert_exit_zero "libstore initially valid" is_cache_valid "libstore"
sleep 1
update_cache "libbase"
assert_exit_nonzero "libstore invalidated after transitive dep rebuild" is_cache_valid "libstore"

# clean_cache removes everything
clean_cache
assert_exit_nonzero "cache cleared after clean" is_cache_valid "libbase"

# ==================================================================
echo ""
echo "=== Reporter Tests ==="

report_out=$(generate_report)
assert_contains "report has header" "$report_out" "ForgeKit Build Report"
assert_contains "report lists libbase" "$report_out" "libbase"

# Long name not truncated
assert_contains "report shows full svc-scheduler" "$report_out" "svc-scheduler"
assert_not_contains "report does not truncate to svc-schedule " "$report_out" "svc-schedule "

# ==================================================================
echo ""
echo "=== Config Generator Tests ==="

# Staging config with nested vars
generate_config "staging" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    deploy_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "deploy config has env" "$deploy_out" "staging"
    assert_contains "deploy config has host" "$deploy_out" "staging.internal"
    # Nested var: ${REGION_${ENV}} -> ${REGION_staging} -> us-west-2
    assert_contains "nested var REGION resolved" "$deploy_out" "us-west-2"
    # Nested var: ${DB_HOST_${ENV}} -> ${DB_HOST_staging} -> db-staging.internal
    assert_contains "nested var DB_HOST resolved" "$deploy_out" "db-staging.internal"
    assert_contains "nested var DB_NAME resolved" "$deploy_out" "forgekit_staging"
else
    echo "  FAIL: deploy.yaml not generated"
    ((TOTAL++)); ((FAILED++))
fi

# Production config
generate_config "production" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    prod_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "prod config region" "$prod_out" "us-east-1"
    assert_contains "prod config db host" "$prod_out" "db-prod.internal"
else
    echo "  FAIL: production deploy.yaml not generated"
    ((TOTAL++)); ((FAILED++))
fi

# Monitor config with nested vars
if [[ -f "$FORGE_ROOT/generated/monitor.json" ]]; then
    mon_out=$(cat "$FORGE_ROOT/generated/monitor.json")
    assert_contains "monitor has alert channel" "$mon_out" "ops-production"
else
    # Not a hard failure if not generated with staging
    true
fi

# Missing environment config (should still work with built-in vars)
rm -rf "$FORGE_ROOT/generated"
generate_config "nonexistent" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    ne_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "nonexistent env still has ENV var" "$ne_out" "nonexistent"
    ((TOTAL++)); ((PASSED++))  # just note it worked
else
    echo "  FAIL: config not generated for unknown env"
    ((TOTAL++)); ((FAILED++))
fi

# ==================================================================
echo ""
echo "=== Artifact Tests ==="

(cd "$FORGE_ROOT/packages/libbase" && make clean > /dev/null 2>&1; make > /dev/null 2>&1)
result=$(pack_artifact "libbase" 2>/dev/null)
assert_contains "artifact path returned" "$result" "libbase-1.0.0.tar.gz"

# Check deps.manifest is in the tarball
artifact_file="$FORGE_ROOT/artifacts/libbase-1.0.0.tar.gz"
if [[ -f "$artifact_file" ]]; then
    manifest_check=$(tar -tzf "$artifact_file" 2>/dev/null | grep "deps.manifest" || true)
    assert_contains "artifact contains deps.manifest" "$manifest_check" "deps.manifest"
else
    echo "  FAIL: artifact file not found"
    ((TOTAL++)); ((FAILED++))
fi

# Package with dependencies: check deps.manifest content
(cd "$FORGE_ROOT/packages/libcrypto" && make clean > /dev/null 2>&1; make > /dev/null 2>&1)
pack_artifact "libcrypto" > /dev/null 2>&1
crypto_artifact="$FORGE_ROOT/artifacts/libcrypto-1.2.0.tar.gz"
if [[ -f "$crypto_artifact" ]]; then
    tmpdir=$(mktemp -d)
    tar -xzf "$crypto_artifact" -C "$tmpdir" 2>/dev/null
    if [[ -f "$tmpdir/build/deps.manifest" ]]; then
        deps_content=$(cat "$tmpdir/build/deps.manifest")
        assert_contains "libcrypto deps.manifest has libbase" "$deps_content" "libbase=1.0.0"
    else
        echo "  FAIL: deps.manifest not in extracted artifact"
        ((TOTAL++)); ((FAILED++))
    fi
    rm -rf "$tmpdir"
else
    echo "  FAIL: libcrypto artifact not found"
    ((TOTAL++)); ((FAILED++))
fi

# Artifact for package with no build should fail
rm -rf "$FORGE_ROOT/packages/libnet/build"
pack_result=$(pack_artifact "libnet" 2>&1) || true
assert_contains "no-build artifact error" "$pack_result" "Build directory not found"

# Clean up
rm -rf "$FORGE_ROOT/artifacts" "$FORGE_ROOT/generated"
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    rm -rf "$FORGE_ROOT/packages/$pkg/build"
done
clean_cache

# ==================================================================
echo ""
echo "=== Summary ==="
echo "Total: $TOTAL | Passed: $PASSED | Failed: $FAILED"
if [[ $FAILED -gt 0 ]]; then
    exit 1
fi
exit 0
TESTS_EOF

echo "Round 1 solution applied successfully."
