#!/bin/bash
# Round 4 Oracle Solution
# Adds selective rebuild (--changed), impact analysis, and dependency path query.
# Incremental on top of R3 state.

set -euo pipefail

# ======================================================================
# 1. Append new functions to lib/depgraph.sh
# ======================================================================
cat >> /app/lib/depgraph.sh << 'DEPGRAPH_APPEND'

# Build a reverse dependency map: for each package, which packages depend on it
build_reverse_dep_map() {
    if [[ -z "${DEP_MAP[*]+_}" ]]; then
        build_dep_map
    fi

    declare -gA REVERSE_DEP_MAP
    for k in "${!REVERSE_DEP_MAP[@]}"; do unset "REVERSE_DEP_MAP[$k]"; done

    for pkg in $(list_package_names); do
        REVERSE_DEP_MAP[$pkg]=""
    done

    for pkg in "${!DEP_MAP[@]}"; do
        local deps="${DEP_MAP[$pkg]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                if [[ -n "${REVERSE_DEP_MAP[$dep]:-}" ]]; then
                    REVERSE_DEP_MAP[$dep]="${REVERSE_DEP_MAP[$dep]},$pkg"
                else
                    REVERSE_DEP_MAP[$dep]="$pkg"
                fi
            done
        fi
    done
}

get_all_reverse_deps() {
    local name="$1"
    if [[ -z "${REVERSE_DEP_MAP[*]+_}" ]]; then
        build_reverse_dep_map
    fi

    declare -A _rseen
    local _rresult=""

    _collect_reverse_deps() {
        local node="$1"
        local rdeps="${REVERSE_DEP_MAP[$node]:-}"
        if [[ -n "$rdeps" ]]; then
            local IFS=','
            for rdep in $rdeps; do
                rdep="${rdep// /}"
                [[ -z "$rdep" ]] && continue
                if [[ -z "${_rseen[$rdep]:-}" ]]; then
                    _rseen[$rdep]=1
                    _rresult="$_rresult $rdep"
                    _collect_reverse_deps "$rdep"
                fi
            done
        fi
    }

    _collect_reverse_deps "$name"
    echo "$_rresult"
}

compute_impact() {
    local target="$1"
    build_dep_map
    build_reverse_dep_map

    local rdeps
    rdeps=$(get_all_reverse_deps "$target")

    declare -A _impact_set
    _impact_set[$target]=1
    for pkg in $rdeps; do
        _impact_set[$pkg]=1
    done

    local full_order
    full_order=$(resolve_build_order)

    for pkg in $full_order; do
        if [[ -n "${_impact_set[$pkg]:-}" ]]; then
            echo "$pkg"
        fi
    done
}

find_dep_path() {
    local src="$1"
    local dst="$2"

    if [[ -z "${DEP_MAP[*]+_}" ]]; then
        build_dep_map
    fi

    if [[ "$src" == "$dst" ]]; then
        echo "$src"
        return 0
    fi

    declare -A _parent
    local -a _queue
    _queue=("$src")
    _parent[$src]="__START__"

    local found=0
    while [[ ${#_queue[@]} -gt 0 ]]; do
        local current="${_queue[0]}"
        _queue=("${_queue[@]:1}")

        local deps="${DEP_MAP[$current]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                if [[ -z "${_parent[$dep]:-}" ]]; then
                    _parent[$dep]="$current"
                    if [[ "$dep" == "$dst" ]]; then
                        found=1
                        break
                    fi
                    _queue+=("$dep")
                fi
            done
        fi
        [[ $found -eq 1 ]] && break
    done

    if [[ $found -eq 0 ]]; then
        echo "No dependency path from $src to $dst."
        return 1
    fi

    local path="$dst"
    local cur="$dst"
    while [[ "${_parent[$cur]}" != "__START__" ]]; do
        cur="${_parent[$cur]}"
        path="$cur -> $path"
    done
    echo "$path"
    return 0
}
DEPGRAPH_APPEND

# ======================================================================
# 2. Append compute_changed_packages to lib/cache.sh
# ======================================================================
cat >> /app/lib/cache.sh << 'CACHE_APPEND'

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
CACHE_APPEND

# ======================================================================
# 3. Rewrite the forge CLI (full rewrite for reliability)
#    This is R3's forge + R4 additions (--changed, impact, deps --why)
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
# 4. Update internal test suite -- append R4 tests
# ======================================================================

# Remove the old Results/exit block from run_tests.sh
# Then append new tests and a new Results block
sed -i '/^echo ""$/,/^fi$/{
/^echo "=== Results:/,/^fi$/d
}' /app/tests/run_tests.sh

# Remove any trailing empty echo + Results block
sed -i '/^echo ""$/N;/^echo ""\necho "=== Results:/,/^fi$/d' /app/tests/run_tests.sh

# Append R4 tests and new Results block
cat >> /app/tests/run_tests.sh << 'TESTS_APPEND'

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
echo "=== Selective Rebuild Tests ==="

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

changed_out=$(./forge build --changed 2>&1)
assert_contains "no changes = up to date" "$changed_out" "Everything up to date"

sleep 1
touch "$FORGE_ROOT/packages/libbase/src/base.c"
changed_out2=$(./forge build --changed 2>&1)
assert_contains "changed build rebuilds libbase" "$changed_out2" "libbase"

# ==================================================================
echo ""
echo "=== Results: $PASSED/$TOTAL passed, $FAILED failed ==="

if [[ $FAILED -gt 0 ]]; then
    exit 1
fi
TESTS_APPEND

echo "Round 4 solution applied successfully."
