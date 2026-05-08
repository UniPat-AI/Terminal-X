#!/bin/bash
# Round 2 Oracle Solution
# Adds parallel build pipeline, build profiles, and graph export to ForgeKit.

set -euo pipefail

# ======================================================================
# 1. New module: lib/parallel.sh  -- Level-based parallel builder
# ======================================================================
cat > /app/lib/parallel.sh << 'PARALLEL_EOF'
#!/bin/bash
# Parallel build support for ForgeKit

# Compute build levels from the topological order.
# Each level contains packages whose deps are all in earlier levels.
compute_build_levels() {
    build_dep_map

    # Assign each package a depth = 1 + max depth of its deps (0 if no deps)
    declare -A _depth
    local _resolved=""

    _calc_depth() {
        local node="$1"
        [[ -n "${_depth[$node]+_}" ]] && return
        local deps="${DEP_MAP[$node]:-}"
        local max_d=0
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                local _cdep="$dep"
                _calc_depth "$_cdep"
                local dd="${_depth[$_cdep]}"
                (( dd >= max_d )) && max_d=$((dd + 1))
            done
        fi
        _depth[$node]=$max_d
    }

    for pkg in $(list_package_names); do
        _calc_depth "$pkg"
    done

    # Find max level
    local max_level=0
    for pkg in "${!_depth[@]}"; do
        (( _depth[$pkg] > max_level )) && max_level=${_depth[$pkg]}
    done

    # Output: one line per level, space-separated packages
    # BUILD_LEVELS[i] = "pkg1 pkg2 ..."
    declare -ga BUILD_LEVELS=()
    for (( l = 0; l <= max_level; l++ )); do
        local pkgs_at_level=""
        for pkg in $(list_package_names); do
            if (( _depth[$pkg] == l )); then
                pkgs_at_level="$pkgs_at_level $pkg"
            fi
        done
        BUILD_LEVELS[$l]="${pkgs_at_level# }"
    done
}

# Compute build levels for a specific package and its dependencies only.
compute_package_levels() {
    local target="$1"
    build_dep_map

    # First get all deps for target
    local all_deps
    all_deps=$(get_all_deps "$target")

    # Build the set of packages to include
    declare -A _in_set
    _in_set[$target]=1
    for d in $all_deps; do
        _in_set[$d]=1
    done

    declare -A _depth
    _calc_depth_for() {
        local node="$1"
        [[ -n "${_depth[$node]+_}" ]] && return
        local deps="${DEP_MAP[$node]:-}"
        local max_d=0
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                [[ -z "${_in_set[$dep]:-}" ]] && continue
                local _cdep="$dep"
                _calc_depth_for "$_cdep"
                local dd="${_depth[$_cdep]}"
                (( dd >= max_d )) && max_d=$((dd + 1))
            done
        fi
        _depth[$node]=$max_d
    }

    for pkg in "${!_in_set[@]}"; do
        _calc_depth_for "$pkg"
    done

    local max_level=0
    for pkg in "${!_depth[@]}"; do
        (( _depth[$pkg] > max_level )) && max_level=${_depth[$pkg]}
    done

    declare -ga BUILD_LEVELS=()
    for (( l = 0; l <= max_level; l++ )); do
        local pkgs_at_level=""
        for pkg in "${!_in_set[@]}"; do
            if (( ${_depth[$pkg]:-0} == l )); then
                pkgs_at_level="$pkgs_at_level $pkg"
            fi
        done
        BUILD_LEVELS[$l]="${pkgs_at_level# }"
    done
}

# Run builds in parallel with concurrency limit.
# Args: max_jobs profile
# Uses BUILD_LEVELS global array.
# Strategy: process each level in chunks of max_jobs size.
parallel_build() {
    local max_jobs="${1:-1}"
    local profile="${2:-release}"
    local all_failed=""
    local had_failure=0

    for (( l = 0; l < ${#BUILD_LEVELS[@]}; l++ )); do
        local level_pkgs="${BUILD_LEVELS[$l]}"
        [[ -z "$level_pkgs" ]] && continue

        if (( had_failure )); then
            break
        fi

        # Convert to array
        local pkgs_arr=($level_pkgs)
        local total=${#pkgs_arr[@]}
        local level_failed=""

        # Process in batches of max_jobs
        local offset=0
        while (( offset < total )); do
            local pids=()
            local batch_pkgs=()

            local end=$((offset + max_jobs))
            (( end > total )) && end=$total

            for (( i = offset; i < end; i++ )); do
                local pkg="${pkgs_arr[$i]}"
                batch_pkgs+=("$pkg")
                (
                    build_package_with_profile "$pkg" "$profile" > "/tmp/forge_build_${pkg}.out" 2>&1
                    echo $? > "/tmp/forge_build_${pkg}.exit"
                ) &
                pids+=($!)
            done

            # Wait for all in this batch
            for pid in "${pids[@]}"; do
                wait "$pid" 2>/dev/null || true
            done

            # Print output and check results
            for pkg in "${batch_pkgs[@]}"; do
                echo "=== [$pkg] ==="
                cat "/tmp/forge_build_${pkg}.out" 2>/dev/null || true
                rm -f "/tmp/forge_build_${pkg}.out"
                local fexit
                fexit=$(cat "/tmp/forge_build_${pkg}.exit" 2>/dev/null || echo 1)
                rm -f "/tmp/forge_build_${pkg}.exit"
                if [[ "$fexit" != "0" ]]; then
                    level_failed="$level_failed $pkg"
                fi
            done

            offset=$end
        done

        if [[ -n "$level_failed" ]]; then
            had_failure=1
            all_failed="$all_failed$level_failed"
        fi
    done

    if [[ -n "$all_failed" ]]; then
        local failed_list
        failed_list=$(echo "$all_failed" | xargs | tr ' ' ', ')
        log_error "Build failed for: $failed_list"
        return 1
    fi
    return 0
}

# Sequential build for -j 1 (or no -j flag).
sequential_build() {
    local profile="${1:-release}"
    for (( l = 0; l < ${#BUILD_LEVELS[@]}; l++ )); do
        local level_pkgs="${BUILD_LEVELS[$l]}"
        [[ -z "$level_pkgs" ]] && continue
        for pkg in $level_pkgs; do
            build_package_with_profile "$pkg" "$profile"
            if [[ $? -ne 0 ]]; then
                log_error "Build failed for: $pkg"
                return 1
            fi
        done
    done
    return 0
}
PARALLEL_EOF

# ======================================================================
# 2. New module: lib/graph.sh  -- DOT graph export
# ======================================================================
cat > /app/lib/graph.sh << 'GRAPH_EOF'
#!/bin/bash
# Dependency graph export for ForgeKit

# Output the full dependency graph in DOT format
graph_full() {
    build_dep_map
    echo "digraph forgekit {"
    echo "  rankdir=LR;"

    for pkg in $(list_package_names); do
        local deps="${DEP_MAP[$pkg]:-}"
        if [[ -z "$deps" ]]; then
            echo "  \"$pkg\";"
        else
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                echo "  \"$pkg\" -> \"$dep\";"
            done
        fi
    done

    echo "}"
}

# Output reverse dependency subgraph for a given package
graph_reverse() {
    local target="$1"
    build_dep_map

    # Find all packages that transitively depend on target
    declare -A _rdeps
    _rdeps[$target]=1

    # Iteratively find packages that depend on anything in _rdeps
    local changed=1
    while (( changed )); do
        changed=0
        for pkg in $(list_package_names); do
            [[ -n "${_rdeps[$pkg]:-}" ]] && continue
            local deps="${DEP_MAP[$pkg]:-}"
            if [[ -n "$deps" ]]; then
                local IFS=','
                for dep in $deps; do
                    dep="${dep// /}"
                    [[ -z "$dep" ]] && continue
                    if [[ -n "${_rdeps[$dep]:-}" ]]; then
                        _rdeps[$pkg]=1
                        changed=1
                        break
                    fi
                done
            fi
        done
    done

    echo "digraph forgekit {"
    echo "  rankdir=LR;"

    for pkg in "${!_rdeps[@]}"; do
        local deps="${DEP_MAP[$pkg]:-}"
        local has_edge=0
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                # Only include edges within the subgraph
                if [[ -n "${_rdeps[$dep]:-}" ]]; then
                    echo "  \"$pkg\" -> \"$dep\";"
                    has_edge=1
                fi
            done
        fi
        if (( ! has_edge )); then
            echo "  \"$pkg\";"
        fi
    done

    echo "}"
}
GRAPH_EOF

# ======================================================================
# 3. Update lib/builder.sh -- add profile support
# ======================================================================
cat > /app/lib/builder.sh << 'BUILDER_EOF'
#!/bin/bash
# Build executor for ForgeKit

# Global profile (default: release)
FORGE_PROFILE="${FORGE_PROFILE:-release}"

get_profile_cflags() {
    local profile="$1"
    case "$profile" in
        debug)   echo "-g -O0 -DDEBUG" ;;
        release) echo "-O2 -DNDEBUG -s" ;;
        *)       echo "-O2 -DNDEBUG -s" ;;
    esac
}

setup_build_env() {
    local pkg_name="$1"
    local profile="${2:-$FORGE_PROFILE}"
    parse_manifest "$pkg_name"

    local cflags=""
    local ldflags=""
    local libs=""

    # Add profile-specific flags
    local profile_flags
    profile_flags=$(get_profile_cflags "$profile")
    cflags="$profile_flags"

    # Collect ALL dependencies (transitive closure)
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")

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
            ldflags="$ldflags -L${dep_dir}/build/${profile}"
            parse_manifest "$dep"
            if [[ "${MANIFEST_type:-}" == "library" ]]; then
                libs="$libs ${dep_dir}/build/${profile}/${dep}.a"
            fi
        done
    fi

    export FORGE_CFLAGS="$cflags"
    export FORGE_LDFLAGS="$ldflags"
    export FORGE_LIBS="$libs"
}

build_package_with_profile() {
    local pkg_name="$1"
    local profile="${2:-$FORGE_PROFILE}"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    if [[ ! -d "$pkg_dir" ]]; then
        log_error "Package directory not found: $pkg_dir"
        return 1
    fi

    if is_cache_valid "$pkg_name" "$profile" 2>/dev/null; then
        log_info "[$pkg_name:$profile] Up to date (cached)"
        return 0
    fi

    log_info "[$pkg_name:$profile] Building..."

    parse_manifest "$pkg_name"
    local build_cmd="${MANIFEST_command:-make}"
    setup_build_env "$pkg_name" "$profile"

    local build_dir="$pkg_dir/build/$profile"
    # Force fresh build artifacts when cache is invalid
    if [[ -d "$build_dir" ]]; then
        rm -rf "$build_dir"
    fi
    mkdir -p "$build_dir"

    if ! (cd "$pkg_dir" && BUILD_DIR="build/$profile" eval "$build_cmd" 2>&1); then
        log_error "[$pkg_name:$profile] Build failed"
        return 1
    fi

    update_cache "$pkg_name" "$profile"
    log_info "[$pkg_name:$profile] Build successful"
    return 0
}

# Legacy wrapper (called by old code paths)
build_package() {
    build_package_with_profile "$1" "${FORGE_PROFILE:-release}"
}

test_package() {
    local pkg_name="$1"
    local profile="${2:-$FORGE_PROFILE}"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    parse_manifest "$pkg_name"
    local test_cmd="${MANIFEST_test_command:-make test}"
    setup_build_env "$pkg_name" "$profile"

    log_info "[$pkg_name:$profile] Running tests..."
    if ! (cd "$pkg_dir" && BUILD_DIR="build/$profile" eval "$test_cmd" 2>&1); then
        log_error "[$pkg_name:$profile] Tests failed"
        return 1
    fi

    log_info "[$pkg_name:$profile] Tests passed"
    return 0
}
BUILDER_EOF

# ======================================================================
# 4. Update lib/cache.sh -- profile-namespaced cache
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

clean_cache() {
    rm -rf "$FORGE_CACHE_DIR"
}
CACHE_EOF

# ======================================================================
# 5. Update lib/artifact.sh -- profile-aware artifacts
# ======================================================================
cat > /app/lib/artifact.sh << 'ARTIFACT_EOF'
#!/bin/bash
# Artifact packaging for ForgeKit

pack_artifact() {
    local pkg_name="$1"
    local profile="${2:-${FORGE_PROFILE:-release}}"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    parse_manifest "$pkg_name"
    local version="${MANIFEST_version:-0.0.0}"
    local deps="${MANIFEST_deps:-}"

    local build_dir="$pkg_dir/build/$profile"
    if [[ ! -d "$build_dir" ]]; then
        log_error "Build directory not found for $pkg_name ($profile). Run 'forge build --profile $profile' first."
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

    local artifact_name="${pkg_name}-${version}-${profile}.tar.gz"

    tar -czf "$artifact_dir/$artifact_name" \
        -C "$pkg_dir" \
        "build/$profile/" 2>/dev/null

    if [[ $? -ne 0 ]]; then
        log_error "Failed to create artifact for $pkg_name"
        return 1
    fi

    log_info "Packed artifact: $artifact_name -> $artifact_dir/$artifact_name" >&2
    echo "$artifact_dir/$artifact_name"
}
ARTIFACT_EOF

# ======================================================================
# 6. Update lib/reporter.sh -- show profile in report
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

    local max_len=7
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
        if is_cache_valid "$pkg_name" "${FORGE_PROFILE:-release}" 2>/dev/null; then
            cached="yes"
        fi

        printf "$fmt" "$pkg_name" "$version" "$type" "$status" "$cached"
    done

    echo ""
    echo "Total packages: $(list_package_names | wc -w)"
}
REPORTER_EOF

# ======================================================================
# 7. Update forge CLI to support new flags and commands
# ======================================================================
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
        for pkg_name in $(list_package_names); do
            local pkg_dir
            pkg_dir=$(get_package_dir "$pkg_name")
            rm -rf "$pkg_dir/build/$PROFILE"
            find "$pkg_dir/src" -name "*.o" -delete 2>/dev/null || true
            invalidate_cache "$pkg_name" "$PROFILE"
        done
        log_info "All packages cleaned for profile $PROFILE"
    elif [[ "$target" == "--package" ]]; then
        if [[ $# -lt 2 ]]; then usage; fi
        local pkg_dir
        pkg_dir=$(get_package_dir "$2")
        rm -rf "$pkg_dir/build/$PROFILE"
        find "$pkg_dir/src" -name "*.o" -delete 2>/dev/null || true
        invalidate_cache "$2" "$PROFILE"
        log_info "Cleaned $2 for profile $PROFILE"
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
# 8. Update Makefiles to use BUILD_DIR variable properly
#    (they already use BUILD_DIR = build, but we need to ensure
#     the variable override works with subdirectories)
# ======================================================================

# Update all library Makefiles to support BUILD_DIR override
for pkg in libbase libcrypto libnet libstore; do
    cat > "/app/packages/$pkg/Makefile" << MAKEFILE_EOF
CC      ?= gcc
CFLAGS  ?= -Wall -Wextra
CFLAGS  += \$(FORGE_CFLAGS)

SRC_DIR = src
BUILD_DIR ?= build

SOURCES = \$(wildcard \$(SRC_DIR)/*.c)
OBJECTS = \$(patsubst \$(SRC_DIR)/%.c,\$(BUILD_DIR)/%.o,\$(SOURCES))
TARGET  = \$(BUILD_DIR)/$pkg.a

all: \$(TARGET)

\$(TARGET): \$(OBJECTS)
	\$(AR) rcs \$@ \$^

\$(BUILD_DIR)/%.o: \$(SRC_DIR)/%.c
	@mkdir -p \$(BUILD_DIR)
	\$(CC) \$(CFLAGS) -c \$< -o \$@

test:
	@echo "Tests for $pkg: OK"

clean:
	rm -rf \$(BUILD_DIR)

.PHONY: all test clean
MAKEFILE_EOF
done

# Update all service Makefiles
for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    cat > "/app/packages/$pkg/Makefile" << MAKEFILE_EOF
CC      ?= gcc
CFLAGS  ?= -Wall -Wextra
CFLAGS  += \$(FORGE_CFLAGS)

SRC_DIR = src
BUILD_DIR ?= build

SOURCES = \$(wildcard \$(SRC_DIR)/*.c)
OBJECTS = \$(patsubst \$(SRC_DIR)/%.c,\$(BUILD_DIR)/%.o,\$(SOURCES))
TARGET  = \$(BUILD_DIR)/$pkg

all: \$(TARGET)

\$(TARGET): \$(OBJECTS) \$(FORGE_LIBS)
	@mkdir -p \$(BUILD_DIR)
	\$(CC) \$(CFLAGS) -o \$@ \$(OBJECTS) \$(FORGE_LIBS) \$(FORGE_LDFLAGS)

\$(BUILD_DIR)/%.o: \$(SRC_DIR)/%.c
	@mkdir -p \$(BUILD_DIR)
	\$(CC) \$(CFLAGS) -c \$< -o \$@

test:
	@echo "Tests for $pkg: OK"

clean:
	rm -rf \$(BUILD_DIR)

.PHONY: all test clean
MAKEFILE_EOF
done

# ======================================================================
# 10. Update internal test suite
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

# Cycle detection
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

rm -rf "$FORGE_ROOT/packages/tmp_cycleA" "$FORGE_ROOT/packages/tmp_cycleB" "$FORGE_ROOT/packages/tmp_self"

deps_for_base=$(resolve_deps_for "libbase")
assert_contains "deps for libbase includes itself" "$deps_for_base" "libbase"
base_word_count=$(echo "$deps_for_base" | wc -w)
assert_eq "deps for libbase is just itself" "1" "$base_word_count"

deps_for_auth=$(resolve_deps_for "svc-auth")
assert_contains "svc-auth deps include libcrypto" "$deps_for_auth" "libcrypto"
assert_contains "svc-auth deps include libstore" "$deps_for_auth" "libstore"
assert_contains "svc-auth deps include libbase (transitive)" "$deps_for_auth" "libbase"
assert_contains "svc-auth deps include itself" "$deps_for_auth" "svc-auth"

deps_sched=$(resolve_deps_for "svc-scheduler")
sched_libbase_count=$(echo "$deps_sched" | tr ' ' '\n' | grep -c "^libbase$" || true)
assert_eq "diamond dep: libbase appears exactly once" "1" "$sched_libbase_count"

# ==================================================================
echo ""
echo "=== Cache Tests ==="

clean_cache
assert_exit_nonzero "cache invalid for unbuilt pkg" is_cache_valid "libbase" "release"

update_cache "libbase" "release"
assert_exit_zero "cache valid after update" is_cache_valid "libbase" "release"

# Profile isolation
assert_exit_nonzero "debug cache invalid when release set" is_cache_valid "libbase" "debug"
update_cache "libbase" "debug"
assert_exit_zero "debug cache valid after update" is_cache_valid "libbase" "debug"

# Transitive invalidation
clean_cache
update_cache "libbase" "release"
sleep 1
update_cache "libcrypto" "release"
sleep 1
assert_exit_zero "libcrypto cache valid" is_cache_valid "libcrypto" "release"
sleep 1
update_cache "libbase" "release"
assert_exit_nonzero "libcrypto invalidated after dep rebuild" is_cache_valid "libcrypto" "release"

clean_cache
update_cache "libbase" "release"
sleep 1
update_cache "libcrypto" "release"
sleep 1
update_cache "libstore" "release"
sleep 1
assert_exit_zero "libstore initially valid" is_cache_valid "libstore" "release"
sleep 1
update_cache "libbase" "release"
assert_exit_nonzero "libstore invalidated after transitive dep rebuild" is_cache_valid "libstore" "release"

clean_cache
assert_exit_nonzero "cache cleared after clean" is_cache_valid "libbase" "release"

# ==================================================================
echo ""
echo "=== Build Level Tests ==="

compute_build_levels
assert_contains "level 0 has libbase" "${BUILD_LEVELS[0]}" "libbase"

# Level 1 should have libcrypto and libnet
assert_contains "level 1 has libcrypto" "${BUILD_LEVELS[1]}" "libcrypto"
assert_contains "level 1 has libnet" "${BUILD_LEVELS[1]}" "libnet"

# ==================================================================
echo ""
echo "=== Graph Tests ==="

graph_out=$(graph_full)
assert_contains "graph has digraph header" "$graph_out" "digraph forgekit"
assert_contains "graph has libcrypto -> libbase edge" "$graph_out" '"libcrypto" -> "libbase"'
assert_contains "graph has libbase standalone or edge" "$graph_out" '"libbase"'
assert_contains "graph has svc-auth -> libcrypto" "$graph_out" '"svc-auth" -> "libcrypto"'

reverse_out=$(graph_reverse "libnet")
assert_contains "reverse graph has libnet" "$reverse_out" '"libnet"'
assert_contains "reverse graph has svc-gateway" "$reverse_out" '"svc-gateway"'
assert_not_contains "reverse graph excludes libcrypto" "$reverse_out" '"libcrypto"'
assert_not_contains "reverse graph excludes libbase" "$reverse_out" '"libbase"'

# ==================================================================
echo ""
echo "=== Reporter Tests ==="

report_out=$(generate_report)
assert_contains "report has header" "$report_out" "ForgeKit Build Report"
assert_contains "report lists libbase" "$report_out" "libbase"
assert_contains "report shows full svc-scheduler" "$report_out" "svc-scheduler"
assert_not_contains "report does not truncate to svc-schedule " "$report_out" "svc-schedule "

# ==================================================================
echo ""
echo "=== Config Generator Tests ==="

generate_config "staging" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    deploy_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "deploy config has env" "$deploy_out" "staging"
    assert_contains "deploy config has host" "$deploy_out" "staging.internal"
    assert_contains "nested var REGION resolved" "$deploy_out" "us-west-2"
    assert_contains "nested var DB_HOST resolved" "$deploy_out" "db-staging.internal"
    assert_contains "nested var DB_NAME resolved" "$deploy_out" "forgekit_staging"
else
    echo "  FAIL: deploy.yaml not generated"
    ((TOTAL++)); ((FAILED++))
fi

generate_config "production" > /dev/null 2>&1
if [[ -f "$FORGE_ROOT/generated/deploy.yaml" ]]; then
    prod_out=$(cat "$FORGE_ROOT/generated/deploy.yaml")
    assert_contains "prod config region" "$prod_out" "us-east-1"
    assert_contains "prod config db host" "$prod_out" "db-prod.internal"
else
    echo "  FAIL: production deploy.yaml not generated"
    ((TOTAL++)); ((FAILED++))
fi

rm -rf "$FORGE_ROOT/generated"

# ==================================================================
echo ""
echo "=== Artifact Tests ==="

# Build libbase in release profile
build_package_with_profile "libbase" "release" > /dev/null 2>&1
result=$(pack_artifact "libbase" "release" 2>/dev/null)
assert_contains "artifact path returned with profile" "$result" "libbase-1.0.0-release.tar.gz"

# Build in debug profile
build_package_with_profile "libbase" "debug" > /dev/null 2>&1
debug_result=$(pack_artifact "libbase" "debug" 2>/dev/null)
assert_contains "debug artifact has profile name" "$debug_result" "libbase-1.0.0-debug.tar.gz"

# Check deps.manifest
build_package_with_profile "libcrypto" "release" > /dev/null 2>&1
pack_artifact "libcrypto" "release" > /dev/null 2>&1
crypto_artifact="$FORGE_ROOT/artifacts/libcrypto-1.2.0-release.tar.gz"
if [[ -f "$crypto_artifact" ]]; then
    tmpdir=$(mktemp -d)
    tar -xzf "$crypto_artifact" -C "$tmpdir" 2>/dev/null
    if [[ -f "$tmpdir/build/release/deps.manifest" ]]; then
        deps_content=$(cat "$tmpdir/build/release/deps.manifest")
        assert_contains "libcrypto deps.manifest has libbase" "$deps_content" "libbase=1.0.0"
    else
        echo "  FAIL: deps.manifest not in extracted artifact"
        ((TOTAL++)); ((FAILED++))
    fi
    rm -rf "$tmpdir"
fi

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

echo "Round 2 solution applied successfully."
