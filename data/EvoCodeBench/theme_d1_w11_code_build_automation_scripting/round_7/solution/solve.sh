#!/bin/bash
# Round 7 Oracle Solution
# Fixes 3 bugs in cache and journal subsystems:
#   1. Content hash ignores build flags (profile not in hash)
#   2. Journal events missing in parallel builds (wrong lockfile path)
#   3. Cache status wrong after --changed build (stale dep hashes in stamps)
#
# Strategy:
#   - Rewrite lib/cache.sh (cumulative from R5 + Bug 1 + Bug 3 fix)
#   - Rewrite lib/journal.sh (cumulative from R6 + Bug 2 fix)
#   - Rewrite lib/parallel.sh (cumulative from R2 + Bug 3 post-build re-stamp)
#   - Rewrite forge CLI (cumulative R2-R6 + R7: no change needed in CLI itself)
#   - Rewrite internal test suite (cumulative + R7 tests)

set -euo pipefail

# ======================================================================
# 1. Rewrite lib/cache.sh -- Bug 1 fix (profile in hash) + Bug 3 fix
# ======================================================================
cat > /app/lib/cache.sh << 'CACHE_EOF'
#!/bin/bash
# Build cache management for ForgeKit
# Uses SHA256 content-addressable caching: each package records the hash
# of its source files at build time. A rebuild is triggered only when
# actual file content changes, not timestamps.
# R7: Hash now incorporates the build profile string so different
#     profiles produce different hashes.

FORGE_CACHE_DIR="${FORGE_ROOT}/.forge_cache"

init_cache() {
    mkdir -p "$FORGE_CACHE_DIR"
}

# Compute a SHA256 content hash for all source files of a package,
# incorporating the build profile into the hash.
# Args: pkg_name [profile]
# Returns a single hex SHA256 string.
get_src_hash() {
    local pkg_name="$1"
    local profile="${2:-release}"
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

    # R7 Bug 1 fix: Include profile string in hash computation
    file_hashes="${file_hashes}$(echo -n "$profile" | sha256sum | awk '{print $1}')"$'\n'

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

    # Compute current source hash (includes profile)
    local current_hash
    current_hash=$(get_src_hash "$pkg_name" "$profile")

    # Check own source hash
    if [[ "$current_hash" != "$stored_own_hash" ]]; then
        return 1
    fi

    # Check transitive dependency hashes
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_current_hash
        dep_current_hash=$(get_src_hash "$dep" "$profile")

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

    # Write own hash (includes profile)
    local own_hash
    own_hash=$(get_src_hash "$pkg_name" "$profile")
    echo "$own_hash" > "$hash_file"

    # Write dependency hashes (each dep hash also includes profile)
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_hash
        dep_hash=$(get_src_hash "$dep" "$profile")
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
    current_hash=$(get_src_hash "$pkg_name" "$profile")

    if [[ "$current_hash" != "$stored_own_hash" ]]; then
        echo "stale src"
        return
    fi

    # Check deps
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_current_hash
        dep_current_hash=$(get_src_hash "$dep" "$profile")

        local dep_stored_hash
        dep_stored_hash=$(awk -F: -v d="$dep" '$1 == d {print $2; exit}' "$hash_file")

        if [[ -z "$dep_stored_hash" ]] || [[ "$dep_current_hash" != "$dep_stored_hash" ]]; then
            echo "stale dep $dep"
            return
        fi
    done

    echo "cached ${current_hash:0:8}"
}

# R7 Bug 3 fix: Re-stamp all packages that were rebuilt in a --changed run.
# This ensures that dep hashes in each stamp reflect the post-rebuild state
# rather than the pre-rebuild state.
# Args: space-separated list of package names, profile
refresh_cache_stamps() {
    local pkg_list="$1"
    local profile="${2:-release}"
    for pkg in $pkg_list; do
        update_cache "$pkg" "$profile"
    done
}
CACHE_EOF

# ======================================================================
# 2. Rewrite lib/journal.sh -- Bug 2 fix (lockfile path)
# ======================================================================
cat > /app/lib/journal.sh << 'JOURNAL_EOF'
#!/bin/bash
# Build event journal for ForgeKit
# Records structured JSON events for every build action.

FORGE_JOURNAL_DIR="${FORGE_ROOT}/.forge_journal"
FORGE_JOURNAL_FILE="${FORGE_JOURNAL_DIR}/events.jsonl"

journal_init() {
    mkdir -p "$FORGE_JOURNAL_DIR"
}

# Write a JSON event line to the journal with flock for concurrency safety.
# R7 Bug 2 fix: use directory-level lockfile for proper serialization
# Args: event_json (a valid JSON string)
journal_write_event() {
    local event_json="$1"
    journal_init
    (
        flock -x 200
        echo "$event_json" >> "$FORGE_JOURNAL_FILE"
    ) 200>"${FORGE_JOURNAL_DIR}/.lock"
}

# Get current ISO 8601 timestamp
_journal_timestamp() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

# Get current time in nanoseconds (or seconds * 1000000000 as fallback)
_journal_now_ns() {
    local ns
    ns=$(date +%s%N 2>/dev/null)
    # date +%s%N may return literal 'N' on some systems
    if [[ "$ns" == *N* ]]; then
        ns=$(( $(date +%s) * 1000000000 ))
    fi
    echo "$ns"
}

# Determine trigger reason for a build.
# Args: pkg_name profile
# Returns: no_cache | source_changed | dep_changed | manual
_journal_detect_trigger() {
    local pkg_name="$1"
    local profile="$2"

    local hash_file="$FORGE_CACHE_DIR/${pkg_name}-${profile}.hash"
    if [[ ! -f "$hash_file" ]]; then
        echo "no_cache"
        return
    fi

    # Check own source (R7: include profile in hash)
    local stored_own_hash
    stored_own_hash=$(head -1 "$hash_file")
    local current_hash
    current_hash=$(get_src_hash "$pkg_name" "$profile")
    if [[ "$current_hash" != "$stored_own_hash" ]]; then
        echo "source_changed"
        return
    fi

    # Check deps
    local all_deps
    all_deps=$(get_all_deps "$pkg_name")
    for dep in $all_deps; do
        local dep_current_hash
        dep_current_hash=$(get_src_hash "$dep" "$profile")
        local dep_stored_hash
        dep_stored_hash=$(awk -F: -v d="$dep" '$1 == d {print $2; exit}' "$hash_file")
        if [[ -z "$dep_stored_hash" ]] || [[ "$dep_current_hash" != "$dep_stored_hash" ]]; then
            echo "dep_changed"
            return
        fi
    done

    echo "manual"
}

# Emit a build_start event.
# Args: pkg_name profile trigger
journal_emit_start() {
    local pkg_name="$1"
    local profile="$2"
    local trigger="${3:-manual}"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        --arg trig "$trigger" \
        '{timestamp: $ts, event: "build_start", package: $pkg, profile: $prof, duration_ms: 0, cache_hit: false, trigger: $trig}')
    journal_write_event "$event_json"
}

# Emit a build_complete event.
# Args: pkg_name profile duration_ms trigger
journal_emit_complete() {
    local pkg_name="$1"
    local profile="$2"
    local duration_ms="$3"
    local trigger="${4:-manual}"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        --argjson dur "$duration_ms" \
        --arg trig "$trigger" \
        '{timestamp: $ts, event: "build_complete", package: $pkg, profile: $prof, duration_ms: $dur, cache_hit: false, trigger: $trig}')
    journal_write_event "$event_json"
}

# Emit a build_skip event (cache hit).
# Args: pkg_name profile
journal_emit_skip() {
    local pkg_name="$1"
    local profile="$2"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        '{timestamp: $ts, event: "build_skip", package: $pkg, profile: $prof, duration_ms: 0, cache_hit: true, trigger: "manual"}')
    journal_write_event "$event_json"
}

# Emit a build_fail event.
# Args: pkg_name profile duration_ms trigger
journal_emit_fail() {
    local pkg_name="$1"
    local profile="$2"
    local duration_ms="$3"
    local trigger="${4:-manual}"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        --argjson dur "$duration_ms" \
        --arg trig "$trigger" \
        '{timestamp: $ts, event: "build_fail", package: $pkg, profile: $prof, duration_ms: $dur, cache_hit: false, trigger: $trig}')
    journal_write_event "$event_json"
}

# Query journal events with optional filters.
# Args: last_n pkg_filter profile_filter builds_only
journal_query() {
    local last_n="${1:-50}"
    local pkg_filter="${2:-}"
    local profile_filter="${3:-}"
    local builds_only="${4:-0}"

    if [[ ! -f "$FORGE_JOURNAL_FILE" ]]; then
        echo "No build events recorded."
        return 0
    fi

    local jq_filter="."

    if [[ -n "$pkg_filter" ]]; then
        jq_filter="$jq_filter | select(.package == \"$pkg_filter\")"
    fi

    if [[ -n "$profile_filter" ]]; then
        jq_filter="$jq_filter | select(.profile == \"$profile_filter\")"
    fi

    if [[ "$builds_only" == "1" ]]; then
        jq_filter="$jq_filter | select(.event == \"build_complete\" or .event == \"build_fail\")"
    fi

    local events
    events=$(jq -c "$jq_filter" "$FORGE_JOURNAL_FILE" 2>/dev/null | tail -n "$last_n")

    if [[ -z "$events" ]]; then
        echo "No build events recorded."
        return 0
    fi

    echo "$events" | while IFS= read -r line; do
        local ts evt pkg prof dur cache_hit
        ts=$(echo "$line" | jq -r '.timestamp')
        evt=$(echo "$line" | jq -r '.event')
        pkg=$(echo "$line" | jq -r '.package')
        prof=$(echo "$line" | jq -r '.profile')
        dur=$(echo "$line" | jq -r '.duration_ms')
        cache_hit=$(echo "$line" | jq -r '.cache_hit')

        local detail=""
        if [[ "$evt" == "build_skip" ]]; then
            detail="(cached)"
        elif [[ "$evt" == "build_complete" || "$evt" == "build_fail" ]]; then
            detail="${dur}ms"
        fi

        printf "%-24s %-16s %-16s %-10s %s\n" "$ts" "$evt" "$pkg" "$prof" "$detail"
    done
}

# Clear the journal.
journal_clear() {
    if [[ -f "$FORGE_JOURNAL_FILE" ]]; then
        : > "$FORGE_JOURNAL_FILE"
    fi
}

# Get the last build duration for a package (for report).
# Args: pkg_name
# Returns: duration string or "-"
journal_last_build_duration() {
    local pkg_name="$1"
    if [[ ! -f "$FORGE_JOURNAL_FILE" ]]; then
        echo "-"
        return
    fi
    local dur
    dur=$(jq -r "select(.package == \"$pkg_name\" and .event == \"build_complete\") | .duration_ms" "$FORGE_JOURNAL_FILE" 2>/dev/null | tail -1)
    if [[ -n "$dur" && "$dur" != "null" ]]; then
        echo "${dur}ms"
    else
        echo "-"
    fi
}
JOURNAL_EOF

# ======================================================================
# 3. Rewrite lib/parallel.sh -- Bug 3 fix (post-build cache refresh)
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
    local all_built_pkgs=""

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
                else
                    all_built_pkgs="$all_built_pkgs $pkg"
                fi
            done

            offset=$end
        done

        if [[ -n "$level_failed" ]]; then
            had_failure=1
            all_failed="$all_failed$level_failed"
        fi
    done

    # R7 Bug 3 fix: After all levels are built, refresh cache stamps for
    # all successfully-built packages so dep hashes reflect post-rebuild state.
    if [[ -n "$all_built_pkgs" ]]; then
        refresh_cache_stamps "$all_built_pkgs" "$profile"
    fi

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
    local all_built_pkgs=""
    for (( l = 0; l < ${#BUILD_LEVELS[@]}; l++ )); do
        local level_pkgs="${BUILD_LEVELS[$l]}"
        [[ -z "$level_pkgs" ]] && continue
        for pkg in $level_pkgs; do
            build_package_with_profile "$pkg" "$profile"
            if [[ $? -ne 0 ]]; then
                log_error "Build failed for: $pkg"
                return 1
            fi
            all_built_pkgs="$all_built_pkgs $pkg"
        done
    done

    # R7 Bug 3 fix: After all levels are built, refresh cache stamps for
    # all successfully-built packages so dep hashes reflect post-rebuild state.
    if [[ -n "$all_built_pkgs" ]]; then
        refresh_cache_stamps "$all_built_pkgs" "$profile"
    fi

    return 0
}
PARALLEL_EOF

# ======================================================================
# 4. Rewrite builder.sh -- cumulative from R6 (journal-aware build)
#    Updated to pass profile to get_src_hash via _journal_detect_trigger
# ======================================================================
cat > /tmp/new_builder_func.txt << 'BFUNC_EOF'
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
        journal_emit_skip "$pkg_name" "$profile"
        return 0
    fi

    # Detect trigger reason before building
    local trigger
    trigger=$(_journal_detect_trigger "$pkg_name" "$profile")

    # Record start time
    local start_ns
    start_ns=$(_journal_now_ns)

    journal_emit_start "$pkg_name" "$profile" "$trigger"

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
        local end_ns
        end_ns=$(_journal_now_ns)
        local duration_ms=$(( (end_ns - start_ns) / 1000000 ))
        journal_emit_fail "$pkg_name" "$profile" "$duration_ms" "$trigger"
        log_error "[$pkg_name:$profile] Build failed"
        return 1
    fi

    local end_ns
    end_ns=$(_journal_now_ns)
    local duration_ms=$(( (end_ns - start_ns) / 1000000 ))

    update_cache "$pkg_name" "$profile"
    journal_emit_complete "$pkg_name" "$profile" "$duration_ms" "$trigger"
    log_info "[$pkg_name:$profile] Build successful"
    return 0
}
BFUNC_EOF

# Replace build_package_with_profile in builder.sh
FUNC_START=$(grep -n '^build_package_with_profile() {' /app/lib/builder.sh | head -1 | cut -d: -f1)

if [[ -n "$FUNC_START" ]]; then
    FUNC_END=$(awk -v start="$FUNC_START" 'NR > start && /^}$/ { print NR; exit }' /app/lib/builder.sh)
    if [[ -n "$FUNC_END" ]]; then
        sed -i "${FUNC_START},${FUNC_END}d" /app/lib/builder.sh
        sed -i "$((FUNC_START - 1))r /tmp/new_builder_func.txt" /app/lib/builder.sh
    fi
fi

rm -f /tmp/new_builder_func.txt

# ======================================================================
# 5. Rewrite forge CLI (cumulative R2-R6 + R7 unchanged)
#    The CLI itself doesn't need changes for R7; the bug fixes are in
#    cache.sh, journal.sh, and parallel.sh. But we rewrite to ensure
#    cumulative correctness.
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
source "$FORGE_ROOT/lib/journal.sh"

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
  journal [--last N] [--package NAME] [--profile PROF] [--builds-only]
  journal clear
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

    # Initialize the journal directory at build start
    journal_init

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

cmd_journal() {
    if [[ $# -ge 1 && "$1" == "clear" ]]; then
        journal_clear
        echo "Journal cleared."
        return 0
    fi

    local last_n=50
    local pkg_filter=""
    local profile_filter=""
    local builds_only=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --last)
                shift
                last_n="${1:-50}"
                ;;
            --package)
                shift
                pkg_filter="${1:-}"
                ;;
            --profile)
                shift
                profile_filter="${1:-}"
                ;;
            --builds-only)
                builds_only=1
                ;;
            *)
                ;;
        esac
        shift
    done

    journal_query "$last_n" "$pkg_filter" "$profile_filter" "$builds_only"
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
    journal)  cmd_journal "$@" ;;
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
# 6. Rewrite internal test suite (cumulative R1-R6 + R7 tests)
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
source "$FORGE_ROOT/lib/journal.sh"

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
./forge journal clear > /dev/null 2>&1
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

# Save original hash (R7: get_src_hash now takes profile)
hash1=$(get_src_hash "libbase" "release")
assert_eq "hash is 64 hex chars" "64" "${#hash1}"

hash2=$(get_src_hash "libbase" "release")
assert_eq "hash is deterministic" "$hash1" "$hash2"

# touch should NOT change the hash (key R5 behavior)
touch "$FORGE_ROOT/packages/libbase/src/base.c"
hash_after_touch=$(get_src_hash "libbase" "release")
assert_eq "touch does not change hash" "$hash1" "$hash_after_touch"

# actual content change SHOULD change the hash
echo "/* test comment */" >> "$FORGE_ROOT/packages/libbase/src/base.c"
hash_after_modify=$(get_src_hash "libbase" "release")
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
hash_restored=$(get_src_hash "libbase" "release")
assert_eq "hash restores after content restore" "$hash1" "$hash_restored"

# R7 Bug 1: different profiles produce different hashes
hash_release=$(get_src_hash "libbase" "release")
hash_debug=$(get_src_hash "libbase" "debug")
((TOTAL++))
if [[ "$hash_release" != "$hash_debug" ]]; then
    echo "  PASS: different profiles produce different hashes"
    ((PASSED++))
else
    echo "  FAIL: different profiles should produce different hashes"
    ((FAILED++))
fi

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
./forge journal clear > /dev/null 2>&1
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
echo "=== Journal Tests ==="

# Clean state
./forge clean --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1

# No events yet
journal_none=$(./forge journal 2>&1)
assert_contains "empty journal shows no events" "$journal_none" "No build events recorded"

# Build all packages -> should create journal events
./forge build --all > /dev/null 2>&1

# Journal should have events now
journal_out=$(./forge journal 2>&1)
assert_not_contains "journal has events after build" "$journal_out" "No build events recorded"
assert_contains "journal has build_start" "$journal_out" "build_start"
assert_contains "journal has build_complete" "$journal_out" "build_complete"

# Build again (cached) -> should create build_skip events
./forge build --all > /dev/null 2>&1
journal_out2=$(./forge journal 2>&1)
assert_contains "journal has build_skip after cached build" "$journal_out2" "build_skip"

# Test --package filter
journal_pkg=$(./forge journal --package libbase 2>&1)
assert_contains "journal --package libbase shows libbase" "$journal_pkg" "libbase"
assert_not_contains "journal --package libbase excludes libcrypto" "$journal_pkg" "libcrypto"

# Test --builds-only filter
journal_builds=$(./forge journal --builds-only 2>&1)
assert_not_contains "journal --builds-only excludes build_skip" "$journal_builds" "build_skip"
assert_not_contains "journal --builds-only excludes build_start" "$journal_builds" "build_start"

# Test --last N
journal_last=$(./forge journal --last 2 2>&1)
line_count=$(echo "$journal_last" | wc -l)
((TOTAL++))
if (( line_count <= 2 )); then
    echo "  PASS: journal --last 2 returns at most 2 lines"
    ((PASSED++))
else
    echo "  FAIL: journal --last 2 should return at most 2 lines (got $line_count)"
    ((FAILED++))
fi

# Test journal clear
./forge journal clear > /dev/null 2>&1
journal_cleared=$(./forge journal 2>&1)
assert_contains "journal cleared" "$journal_cleared" "No build events recorded"

# ==================================================================
echo ""
echo "=== Journal Event Format Tests ==="

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1

# Check that the events.jsonl file has proper JSON
JOURNAL_FILE="$FORGE_ROOT/.forge_journal/events.jsonl"
((TOTAL++))
if [[ -f "$JOURNAL_FILE" ]]; then
    echo "  PASS: journal file exists after build"
    ((PASSED++))
else
    echo "  FAIL: journal file should exist after build"
    ((FAILED++))
fi

# Validate JSON format of each line
if [[ -f "$JOURNAL_FILE" ]]; then
    all_valid=1
    while IFS= read -r line; do
        if ! echo "$line" | jq . > /dev/null 2>&1; then
            all_valid=0
            break
        fi
    done < "$JOURNAL_FILE"
    ((TOTAL++))
    if [[ "$all_valid" == "1" ]]; then
        echo "  PASS: all journal lines are valid JSON"
        ((PASSED++))
    else
        echo "  FAIL: some journal lines are not valid JSON"
        ((FAILED++))
    fi

    # Check required fields in first event
    first_event=$(head -1 "$JOURNAL_FILE")
    has_timestamp=$(echo "$first_event" | jq -r '.timestamp // empty')
    has_event=$(echo "$first_event" | jq -r '.event // empty')
    has_package=$(echo "$first_event" | jq -r '.package // empty')
    has_profile=$(echo "$first_event" | jq -r '.profile // empty')

    ((TOTAL++))
    if [[ -n "$has_timestamp" ]]; then
        echo "  PASS: event has timestamp"
        ((PASSED++))
    else
        echo "  FAIL: event missing timestamp"
        ((FAILED++))
    fi

    ((TOTAL++))
    if [[ -n "$has_event" ]]; then
        echo "  PASS: event has event field"
        ((PASSED++))
    else
        echo "  FAIL: event missing event field"
        ((FAILED++))
    fi
    assert_eq "event package is libbase" "libbase" "$has_package"
    assert_eq "event profile is release" "release" "$has_profile"

    # Check that build_start has cache_hit=false
    start_event=$(jq -c 'select(.event == "build_start")' "$JOURNAL_FILE" | head -1)
    if [[ -n "$start_event" ]]; then
        cache_hit=$(echo "$start_event" | jq -r '.cache_hit')
        assert_eq "build_start has cache_hit=false" "false" "$cache_hit"
    fi

    # Check that build_complete has duration_ms >= 0
    complete_event=$(jq -c 'select(.event == "build_complete")' "$JOURNAL_FILE" | head -1)
    if [[ -n "$complete_event" ]]; then
        dur=$(echo "$complete_event" | jq -r '.duration_ms')
        ((TOTAL++))
        if [[ "$dur" =~ ^[0-9]+$ ]]; then
            echo "  PASS: build_complete has numeric duration_ms ($dur)"
            ((PASSED++))
        else
            echo "  FAIL: build_complete should have numeric duration_ms (got: $dur)"
            ((FAILED++))
        fi
    fi
fi

# ==================================================================
echo ""
echo "=== Journal Skip Event Tests ==="

# Build libbase again (should be cached now)
./forge journal clear > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1

if [[ -f "$JOURNAL_FILE" ]]; then
    skip_event=$(jq -c 'select(.event == "build_skip")' "$JOURNAL_FILE" | head -1)
    if [[ -n "$skip_event" ]]; then
        skip_cache_hit=$(echo "$skip_event" | jq -r '.cache_hit')
        skip_dur=$(echo "$skip_event" | jq -r '.duration_ms')
        assert_eq "build_skip has cache_hit=true" "true" "$skip_cache_hit"
        assert_eq "build_skip has duration_ms=0" "0" "$skip_dur"
    else
        ((TOTAL++))
        echo "  FAIL: expected build_skip event for cached package"
        ((FAILED++))
    fi
fi

# ==================================================================
echo ""
echo "=== Clean Does Not Clear Journal ==="

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Now clean --all should NOT remove journal
./forge clean --all > /dev/null 2>&1
journal_after_clean=$(./forge journal 2>&1)
assert_not_contains "clean --all preserves journal" "$journal_after_clean" "No build events recorded"

# ==================================================================
echo ""
echo "=== Report With Last Build Column ==="

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

report_out=$(./forge report 2>&1)
assert_contains "report has LAST BUILD header" "$report_out" "LAST BUILD"
# At least one package should show a duration (not all "-")
assert_contains "report shows ms duration" "$report_out" "ms"

# ==================================================================
echo ""
echo "=== R7 Bug 1: Profile-Aware Hash Tests ==="

./forge clean --all > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

# All should be cached for release
status_release=$(./forge cache status --profile release 2>&1)
assert_not_contains "release all cached" "$status_release" "stale"
assert_not_contains "release all cached 2" "$status_release" "no cache"

# Debug should NOT be cached
status_debug=$(./forge cache status --profile debug 2>&1)
assert_not_contains "debug not cached after release build" "$status_debug" "cached ("

# Build debug
./forge build --all --profile debug > /dev/null 2>&1

# Now both profiles should be cached
status_release2=$(./forge cache status --profile release 2>&1)
assert_contains "release still cached" "$status_release2" "cached"

status_debug2=$(./forge cache status --profile debug 2>&1)
assert_contains "debug now cached" "$status_debug2" "cached"

# ==================================================================
echo ""
echo "=== R7 Bug 3: --changed Dep Hash Freshness Test ==="

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Modify libbase content
echo "/* r7 changed */" >> "$FORGE_ROOT/packages/libbase/src/base.c"

# Rebuild with --changed
./forge build --changed > /dev/null 2>&1

# After --changed build, ALL packages should be cached
status_after=$(./forge cache status 2>&1)
assert_not_contains "no stale after --changed build" "$status_after" "stale"

# Specifically check that libcrypto is cached (it depends on libbase)
status_crypto_after=$(./forge cache status --package libcrypto 2>&1)
assert_contains "libcrypto cached after --changed rebuild" "$status_crypto_after" "cached"

# Restore
sed -i '/\/\* r7 changed \*\//d' "$FORGE_ROOT/packages/libbase/src/base.c"

# ==================================================================
echo ""
echo "=== Results: $PASSED/$TOTAL passed, $FAILED failed ==="

if [[ $FAILED -gt 0 ]]; then
    exit 1
fi
TESTS_EOF
chmod +x /app/tests/run_tests.sh

echo "Round 7 solution applied successfully."
