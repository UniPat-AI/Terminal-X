#!/bin/bash
# Round 8 Oracle Solution
# Adds custom build targets and lifecycle hooks to ForgeKit.
#   1. Extend lib/manifest.sh -- add section-based parsing for [targets] and [hooks]
#   2. Rewrite lib/builder.sh -- add hook support to build and test
#   3. Rewrite lib/journal.sh -- add hook_run and target_run emitters
#   4. Rewrite forge CLI (full rewrite, cumulative R2-R7 + R8: run, hooks, targets)
#   5. Add [hooks] and [targets] to select package.forge files + create scripts
#   6. Rewrite internal test suite (cumulative + R8 tests)

set -euo pipefail

# ======================================================================
# 1. Extend lib/manifest.sh -- add parse_section, parse_hooks, parse_targets
# ======================================================================
cat > /app/lib/manifest.sh << 'MANIFEST_EOF'
#!/bin/bash
# Manifest parser for .forge package files
#
# Format:
#   [section]
#   key = value
#   # comments
#   key = long value \
#         continued on next line
#
# All parsed values are exported as MANIFEST_<key>=<value>

parse_manifest() {
    local pkg_name="$1"
    local manifest_file
    manifest_file=$(get_package_manifest "$pkg_name")

    if [[ ! -f "$manifest_file" ]]; then
        log_error "Manifest not found: $manifest_file"
        return 1
    fi

    # Clear previous manifest data
    local var
    for var in $(compgen -v MANIFEST_); do
        unset "$var"
    done

    local current_section=""
    local line key value
    local continuation_key=""
    local continuation_value=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip empty lines and comments
        [[ "$line" =~ ^[[:space:]]*$ ]] && continue
        [[ "$line" =~ ^[[:space:]]*# ]] && continue

        # Handle continuation lines
        if [[ -n "$continuation_key" ]]; then
            # Trim leading whitespace
            local cont_part="${line#"${line%%[![:space:]]*}"}"
            # Check if this continuation also ends with backslash
            if [[ "$cont_part" == *'\' ]]; then
                cont_part="${cont_part%\\}"
                cont_part="${cont_part%"${cont_part##*[![:space:]]}"}"
                continuation_value="$continuation_value $cont_part"
                continue
            else
                cont_part="${cont_part%"${cont_part##*[![:space:]]}"}"
                continuation_value="$continuation_value $cont_part"
                export "MANIFEST_${continuation_key}=${continuation_value}"
                continuation_key=""
                continuation_value=""
                continue
            fi
        fi

        # Section header
        if [[ "$line" =~ ^\[([a-zA-Z_][a-zA-Z0-9_]*)\] ]]; then
            current_section="${BASH_REMATCH[1]}"
            continue
        fi

        # Key = value pair
        if [[ "$line" =~ ^[[:space:]]*([a-zA-Z_][a-zA-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*) ]]; then
            key="${BASH_REMATCH[1]}"
            value="${BASH_REMATCH[2]}"

            # Trim trailing whitespace from value
            value="${value%"${value##*[![:space:]]}"}"

            # Handle backslash continuation
            if [[ "$value" == *'\' ]]; then
                value="${value%\\}"
                value="${value%"${value##*[![:space:]]}"}"
                continuation_key="$key"
                continuation_value="$value"
                continue
            fi

            export "MANIFEST_${key}=${value}"
        fi
    done < "$manifest_file"

    # If there was a trailing continuation (shouldn't happen but be safe)
    if [[ -n "$continuation_key" ]]; then
        export "MANIFEST_${continuation_key}=${continuation_value}"
    fi
}

# Convenience: parse and return a single value
get_manifest_value() {
    local pkg_name="$1"
    local key="$2"
    parse_manifest "$pkg_name"
    local var="MANIFEST_${key}"
    echo "${!var:-}"
}

# Parse a specific section from a package.forge file.
# Outputs key=value lines for the given section.
# Args: pkg_name section_name
# Outputs lines of "key=value" to stdout
parse_section() {
    local pkg_name="$1"
    local section_name="$2"
    local manifest_file
    manifest_file=$(get_package_manifest "$pkg_name")

    if [[ ! -f "$manifest_file" ]]; then
        return 0
    fi

    local in_section=0
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip empty lines and comments
        [[ "$line" =~ ^[[:space:]]*$ ]] && continue
        [[ "$line" =~ ^[[:space:]]*# ]] && continue

        # Section header
        if [[ "$line" =~ ^\[([a-zA-Z_][a-zA-Z0-9_]*)\] ]]; then
            if [[ "${BASH_REMATCH[1]}" == "$section_name" ]]; then
                in_section=1
            else
                in_section=0
            fi
            continue
        fi

        if [[ "$in_section" -eq 1 ]]; then
            # Key = value pair
            if [[ "$line" =~ ^[[:space:]]*([a-zA-Z_][a-zA-Z0-9_-]*)[[:space:]]*=[[:space:]]*(.*) ]]; then
                local key="${BASH_REMATCH[1]}"
                local value="${BASH_REMATCH[2]}"
                # Trim trailing whitespace
                value="${value%"${value##*[![:space:]]}"}"
                echo "${key}=${value}"
            fi
        fi
    done < "$manifest_file"
}

# Parse [hooks] section into HOOKS_ prefixed variables
# Sets: HOOKS_pre_build, HOOKS_post_build, HOOKS_pre_test, HOOKS_post_test
parse_hooks() {
    local pkg_name="$1"

    # Clear previous hooks
    unset HOOKS_pre_build HOOKS_post_build HOOKS_pre_test HOOKS_post_test 2>/dev/null || true

    local line
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local key="${line%%=*}"
        local val="${line#*=}"
        case "$key" in
            pre_build)  HOOKS_pre_build="$val" ;;
            post_build) HOOKS_post_build="$val" ;;
            pre_test)   HOOKS_pre_test="$val" ;;
            post_test)  HOOKS_post_test="$val" ;;
        esac
    done < <(parse_section "$pkg_name" "hooks")
}

# Parse [targets] section into TARGETS_ prefixed variables and TARGETS_LIST array
parse_targets() {
    local pkg_name="$1"

    # Clear previous targets
    TARGETS_LIST=()
    local var
    for var in $(compgen -v TARGETS_ 2>/dev/null); do
        unset "$var" 2>/dev/null || true
    done

    local line
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local key="${line%%=*}"
        local val="${line#*=}"
        eval "TARGETS_${key}=\"\${val}\""
        TARGETS_LIST+=("$key")
    done < <(parse_section "$pkg_name" "targets")
}
MANIFEST_EOF

# ======================================================================
# 2. Rewrite lib/builder.sh -- add hook support to build and test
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
    export FORGE_PROFILE="$profile"
}

# Run a lifecycle hook for a package.
# Args: pkg_name hook_name profile
# Returns: 0 if hook ran ok or doesn't exist, non-zero if hook failed
run_hook() {
    local pkg_name="$1"
    local hook_name="$2"
    local profile="${3:-$FORGE_PROFILE}"

    parse_hooks "$pkg_name"

    local script=""
    case "$hook_name" in
        pre_build)  script="${HOOKS_pre_build:-}" ;;
        post_build) script="${HOOKS_post_build:-}" ;;
        pre_test)   script="${HOOKS_pre_test:-}" ;;
        post_test)  script="${HOOKS_post_test:-}" ;;
    esac

    # No hook configured -> silently skip
    if [[ -z "$script" ]]; then
        return 0
    fi

    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")
    local script_path="$pkg_dir/$script"

    # Script file doesn't exist -> silently skip
    if [[ ! -f "$script_path" ]]; then
        return 0
    fi

    setup_build_env "$pkg_name" "$profile"
    export FORGE_ROOT

    log_info "[$pkg_name:$profile] Running hook: $hook_name"

    # Emit journal event
    if type -t journal_emit_hook &>/dev/null; then
        journal_emit_hook "$pkg_name" "$profile" "$hook_name"
    fi

    local rc=0
    (cd "$pkg_dir" && bash "$script_path") || rc=$?
    return $rc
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
        if type -t journal_emit_skip &>/dev/null; then
            journal_emit_skip "$pkg_name" "$profile"
        fi
        return 0
    fi

    # Run pre_build hook
    if ! run_hook "$pkg_name" "pre_build" "$profile"; then
        log_error "[$pkg_name:$profile] pre_build hook failed"
        if type -t journal_emit_fail &>/dev/null; then
            journal_emit_fail "$pkg_name" "$profile" 0 "hook_failure"
        fi
        return 1
    fi

    # Detect trigger reason before building
    local trigger="manual"
    if type -t _journal_detect_trigger &>/dev/null; then
        trigger=$(_journal_detect_trigger "$pkg_name" "$profile")
    fi

    # Record start time
    local start_ns=0
    if type -t _journal_now_ns &>/dev/null; then
        start_ns=$(_journal_now_ns)
    fi

    if type -t journal_emit_start &>/dev/null; then
        journal_emit_start "$pkg_name" "$profile" "$trigger"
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
        local end_ns=0
        if type -t _journal_now_ns &>/dev/null; then
            end_ns=$(_journal_now_ns)
        fi
        local duration_ms=$(( (end_ns - start_ns) / 1000000 ))
        if type -t journal_emit_fail &>/dev/null; then
            journal_emit_fail "$pkg_name" "$profile" "$duration_ms" "$trigger"
        fi
        log_error "[$pkg_name:$profile] Build failed"
        return 1
    fi

    local end_ns=0
    if type -t _journal_now_ns &>/dev/null; then
        end_ns=$(_journal_now_ns)
    fi
    local duration_ms=$(( (end_ns - start_ns) / 1000000 ))

    update_cache "$pkg_name" "$profile"

    if type -t journal_emit_complete &>/dev/null; then
        journal_emit_complete "$pkg_name" "$profile" "$duration_ms" "$trigger"
    fi
    log_info "[$pkg_name:$profile] Build successful"

    # Run post_build hook (failure is a warning only)
    if ! run_hook "$pkg_name" "post_build" "$profile"; then
        log_warn "[$pkg_name:$profile] post_build hook failed (warning)"
    fi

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

    # Run pre_test hook
    if ! run_hook "$pkg_name" "pre_test" "$profile"; then
        log_error "[$pkg_name:$profile] pre_test hook failed"
        return 1
    fi

    parse_manifest "$pkg_name"
    local test_cmd="${MANIFEST_test_command:-make test}"
    setup_build_env "$pkg_name" "$profile"

    log_info "[$pkg_name:$profile] Running tests..."
    if ! (cd "$pkg_dir" && BUILD_DIR="build/$profile" eval "$test_cmd" 2>&1); then
        log_error "[$pkg_name:$profile] Tests failed"
        return 1
    fi

    log_info "[$pkg_name:$profile] Tests passed"

    # Run post_test hook (failure is a warning only)
    if ! run_hook "$pkg_name" "post_test" "$profile"; then
        log_warn "[$pkg_name:$profile] post_test hook failed (warning)"
    fi

    return 0
}

# Run a custom target for a package.
# Args: pkg_name target_name profile
# Returns: 0 on success, 1 on failure, 2 if target not configured (skip)
run_target() {
    local pkg_name="$1"
    local target_name="$2"
    local profile="${3:-$FORGE_PROFILE}"

    parse_targets "$pkg_name"

    local script_var="TARGETS_${target_name}"
    local script="${!script_var:-}"

    # No target configured -> silently skip, return special code 2
    if [[ -z "$script" ]]; then
        return 2
    fi

    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")
    local script_path="$pkg_dir/$script"

    if [[ ! -f "$script_path" ]]; then
        log_warn "[$pkg_name] Target script not found: $script"
        return 1
    fi

    setup_build_env "$pkg_name" "$profile"
    export FORGE_ROOT

    echo "=== [$pkg_name:$target_name] ==="

    # Emit journal event
    if type -t journal_emit_target &>/dev/null; then
        journal_emit_target "$pkg_name" "$profile" "$target_name"
    fi

    local rc=0
    (cd "$pkg_dir" && bash "$script_path") || rc=$?

    if [[ $rc -ne 0 ]]; then
        log_error "[$pkg_name:$target_name] Target failed (exit code: $rc)"
    fi

    return $rc
}
BUILDER_EOF

# ======================================================================
# 3. Rewrite lib/journal.sh -- add hook_run and target_run emitters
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

    # Check own source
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

# Emit a hook_run event.
journal_emit_hook() {
    local pkg_name="$1"
    local profile="$2"
    local hook_name="$3"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        --arg hook "$hook_name" \
        '{timestamp: $ts, event: "hook_run", package: $pkg, profile: $prof, hook: $hook}')
    journal_write_event "$event_json"
}

# Emit a target_run event.
journal_emit_target() {
    local pkg_name="$1"
    local profile="$2"
    local target_name="$3"
    local ts
    ts=$(_journal_timestamp)
    local event_json
    event_json=$(jq -n -c \
        --arg ts "$ts" \
        --arg pkg "$pkg_name" \
        --arg prof "$profile" \
        --arg target "$target_name" \
        '{timestamp: $ts, event: "target_run", package: $pkg, profile: $prof, target: $target}')
    journal_write_event "$event_json"
}

# Query journal events with optional filters.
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
        elif [[ "$evt" == "hook_run" ]]; then
            local hook
            hook=$(echo "$line" | jq -r '.hook')
            detail="hook:$hook"
        elif [[ "$evt" == "target_run" ]]; then
            local target
            target=$(echo "$line" | jq -r '.target')
            detail="target:$target"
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
# 4. Rewrite forge CLI (full rewrite -- cumulative R2-R7 + R8)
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
  run   TARGET [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  cache status [--package NAME] [--profile debug|release]
  journal [--last N] [--package NAME] [--profile PROF] [--builds-only]
  journal clear
  hooks [--package NAME]
  targets [--package NAME]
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

cmd_run() {
    parse_flags "$@"
    set -- "${POSITIONAL[@]}"

    if [[ $# -lt 2 ]]; then usage; fi
    local target_name="$1"
    local scope="$2"

    local failed=0
    local ran_any=0

    if [[ "$scope" == "--all" ]]; then
        local order
        order=$(resolve_build_order)
        for pkg in $order; do
            local rc=0
            run_target "$pkg" "$target_name" "$PROFILE" || rc=$?
            if [[ $rc -eq 2 ]]; then
                # Target not configured for this package, skip
                continue
            fi
            ran_any=1
            if [[ $rc -ne 0 ]]; then
                ((failed++))
            fi
        done
    elif [[ "$scope" == "--package" ]]; then
        if [[ $# -lt 3 ]]; then usage; fi
        local name="$3"
        # Run targets for dependencies first (in dep order)
        local order
        order=$(resolve_deps_for "$name")
        for pkg in $order; do
            local rc=0
            run_target "$pkg" "$target_name" "$PROFILE" || rc=$?
            if [[ $rc -eq 2 ]]; then
                continue
            fi
            ran_any=1
            if [[ $rc -ne 0 ]]; then
                ((failed++))
            fi
        done
    else
        usage
    fi

    if [[ $failed -gt 0 ]]; then
        return 1
    fi
    return 0
}

cmd_hooks() {
    local filter_pkg=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --package)
                shift
                filter_pkg="${1:-}"
                ;;
        esac
        shift
    done

    local found=0
    local order
    order=$(resolve_build_order)
    for pkg in $order; do
        if [[ -n "$filter_pkg" && "$pkg" != "$filter_pkg" ]]; then
            continue
        fi
        parse_hooks "$pkg"
        for hook_name in pre_build post_build pre_test post_test; do
            local var_name="HOOKS_${hook_name}"
            local script="${!var_name:-}"
            if [[ -n "$script" ]]; then
                printf "%-13s %-12s %s\n" "$pkg" "$hook_name" "$script"
                found=1
            fi
        done
    done

    if [[ $found -eq 0 ]]; then
        echo "No hooks configured."
    fi
}

cmd_targets() {
    local filter_pkg=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --package)
                shift
                filter_pkg="${1:-}"
                ;;
        esac
        shift
    done

    local found=0
    local order
    order=$(resolve_build_order)
    for pkg in $order; do
        if [[ -n "$filter_pkg" && "$pkg" != "$filter_pkg" ]]; then
            continue
        fi
        parse_targets "$pkg"
        for target_name in "${TARGETS_LIST[@]}"; do
            local var_name="TARGETS_${target_name}"
            local script="${!var_name:-}"
            if [[ -n "$script" ]]; then
                printf "%-13s %-12s %s\n" "$pkg" "$target_name" "$script"
                found=1
            fi
        done
    done

    if [[ $found -eq 0 ]]; then
        echo "No targets configured."
    fi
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
    run)      cmd_run "$@" ;;
    list)     cmd_list ;;
    deps)     cmd_deps "$@" ;;
    impact)   cmd_impact "$@" ;;
    cache)    cmd_cache "$@" ;;
    journal)  cmd_journal "$@" ;;
    hooks)    cmd_hooks "$@" ;;
    targets)  cmd_targets "$@" ;;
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
# 5. Add [hooks] and [targets] sections to select package.forge files
#    and create the corresponding scripts
# ======================================================================

# --- libbase: hooks (pre_build, post_build) and target (lint) ---
cat >> /app/packages/libbase/package.forge << 'PKG_EOF'

[hooks]
pre_build = scripts/pre_build.sh
post_build = scripts/post_build.sh

[targets]
lint = scripts/lint.sh
PKG_EOF

mkdir -p /app/packages/libbase/scripts

cat > /app/packages/libbase/scripts/pre_build.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[libbase] pre_build hook running"
echo "FORGE_ROOT=$FORGE_ROOT"
exit 0
SCRIPT_EOF
chmod +x /app/packages/libbase/scripts/pre_build.sh

cat > /app/packages/libbase/scripts/post_build.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[libbase] post_build hook running"
exit 0
SCRIPT_EOF
chmod +x /app/packages/libbase/scripts/post_build.sh

cat > /app/packages/libbase/scripts/lint.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[libbase] Running lint..."
echo "FORGE_PROFILE=$FORGE_PROFILE"
echo "Lint passed."
exit 0
SCRIPT_EOF
chmod +x /app/packages/libbase/scripts/lint.sh

# --- svc-auth: hooks (pre_test, post_test) and targets (lint, format) ---
cat >> /app/packages/svc-auth/package.forge << 'PKG_EOF'

[hooks]
pre_test = scripts/pre_test.sh
post_test = scripts/post_test.sh

[targets]
lint = scripts/lint.sh
format = scripts/format.sh
PKG_EOF

mkdir -p /app/packages/svc-auth/scripts

cat > /app/packages/svc-auth/scripts/pre_test.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[svc-auth] pre_test hook running"
exit 0
SCRIPT_EOF
chmod +x /app/packages/svc-auth/scripts/pre_test.sh

cat > /app/packages/svc-auth/scripts/post_test.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[svc-auth] post_test hook running"
exit 0
SCRIPT_EOF
chmod +x /app/packages/svc-auth/scripts/post_test.sh

cat > /app/packages/svc-auth/scripts/lint.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[svc-auth] Running lint..."
echo "Lint passed."
exit 0
SCRIPT_EOF
chmod +x /app/packages/svc-auth/scripts/lint.sh

cat > /app/packages/svc-auth/scripts/format.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[svc-auth] Running format..."
echo "Format done."
exit 0
SCRIPT_EOF
chmod +x /app/packages/svc-auth/scripts/format.sh

# --- libcrypto: hook with post_build ---
cat >> /app/packages/libcrypto/package.forge << 'PKG_EOF'

[hooks]
post_build = scripts/post_build.sh
PKG_EOF

mkdir -p /app/packages/libcrypto/scripts

cat > /app/packages/libcrypto/scripts/post_build.sh << 'SCRIPT_EOF'
#!/bin/bash
echo "[libcrypto] post_build hook running"
exit 0
SCRIPT_EOF
chmod +x /app/packages/libcrypto/scripts/post_build.sh

# ======================================================================
# 6. Rewrite internal test suite (full rewrite, cumulative + R8 tests)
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
echo "=== Section Parser Tests ==="

# Test parse_section for hooks
hooks_out=$(parse_section "libbase" "hooks")
assert_contains "libbase hooks has pre_build" "$hooks_out" "pre_build=scripts/pre_build.sh"
assert_contains "libbase hooks has post_build" "$hooks_out" "post_build=scripts/post_build.sh"

# Test parse_section for targets
targets_out=$(parse_section "libbase" "targets")
assert_contains "libbase targets has lint" "$targets_out" "lint=scripts/lint.sh"

# Test parse_hooks
parse_hooks "libbase"
assert_eq "libbase pre_build hook" "scripts/pre_build.sh" "${HOOKS_pre_build:-}"
assert_eq "libbase post_build hook" "scripts/post_build.sh" "${HOOKS_post_build:-}"

# Test parse_targets
parse_targets "svc-auth"
assert_eq "svc-auth lint target" "scripts/lint.sh" "${TARGETS_lint:-}"
assert_eq "svc-auth format target" "scripts/format.sh" "${TARGETS_format:-}"

# Package without hooks/targets should have empty
parse_hooks "libnet"
assert_eq "libnet has no pre_build hook" "" "${HOOKS_pre_build:-}"

parse_targets "libnet"
assert_eq "libnet has no targets" "0" "${#TARGETS_LIST[@]}"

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

# ==================================================================
echo ""
echo "=== Hook Execution Tests ==="

# Clear and rebuild to test hooks
./forge clean --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1

# Build libbase -- should run pre_build and post_build hooks
build_out=$(./forge build --package libbase 2>&1)
assert_contains "build runs pre_build hook" "$build_out" "pre_build hook running"
assert_contains "build runs post_build hook" "$build_out" "post_build hook running"

# Test svc-auth -- should run pre_test and post_test hooks
# First build svc-auth and deps
./forge build --all > /dev/null 2>&1
test_out=$(./forge test --package svc-auth 2>&1)
assert_contains "test runs pre_test hook" "$test_out" "pre_test hook running"
assert_contains "test runs post_test hook" "$test_out" "post_test hook running"

# ==================================================================
echo ""
echo "=== Custom Target Tests ==="

./forge journal clear > /dev/null 2>&1

# Run lint target on all packages
target_out=$(./forge run lint --all 2>&1)
assert_contains "run lint shows libbase label" "$target_out" "[libbase:lint]"
assert_contains "run lint shows svc-auth label" "$target_out" "[svc-auth:lint]"
assert_contains "run lint shows lint output" "$target_out" "Lint passed"

# Run lint on specific package
target_pkg=$(./forge run lint --package svc-auth 2>&1)
assert_contains "run lint --package shows svc-auth" "$target_pkg" "[svc-auth:lint]"

# Run format on svc-auth
target_fmt=$(./forge run format --package svc-auth 2>&1)
assert_contains "run format --package svc-auth" "$target_fmt" "Format done"

# ==================================================================
echo ""
echo "=== Hook and Target Listing Tests ==="

# List all hooks
hooks_list=$(./forge hooks 2>&1)
assert_contains "hooks list shows libbase pre_build" "$hooks_list" "pre_build"
assert_contains "hooks list shows libbase" "$hooks_list" "libbase"
assert_contains "hooks list shows svc-auth" "$hooks_list" "svc-auth"

# List hooks for specific package
hooks_pkg=$(./forge hooks --package libbase 2>&1)
assert_contains "hooks --package libbase shows pre_build" "$hooks_pkg" "pre_build"
assert_contains "hooks --package libbase shows post_build" "$hooks_pkg" "post_build"

# List hooks for package with no hooks
hooks_none=$(./forge hooks --package libnet 2>&1)
assert_contains "hooks --package libnet shows none" "$hooks_none" "No hooks configured"

# List all targets
targets_list=$(./forge targets 2>&1)
assert_contains "targets list shows lint" "$targets_list" "lint"
assert_contains "targets list shows libbase" "$targets_list" "libbase"

# List targets for specific package
targets_pkg=$(./forge targets --package svc-auth 2>&1)
assert_contains "targets --package svc-auth shows lint" "$targets_pkg" "lint"
assert_contains "targets --package svc-auth shows format" "$targets_pkg" "format"

# List targets for package with no targets
targets_none=$(./forge targets --package libnet 2>&1)
assert_contains "targets --package libnet shows none" "$targets_none" "No targets configured"

# ==================================================================
echo ""
echo "=== Journal Hook and Target Events ==="

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1

# Check hook_run events in journal
JOURNAL_FILE="$FORGE_ROOT/.forge_journal/events.jsonl"
if [[ -f "$JOURNAL_FILE" ]]; then
    hook_events=$(jq -c 'select(.event == "hook_run")' "$JOURNAL_FILE" 2>/dev/null)
    ((TOTAL++))
    if [[ -n "$hook_events" ]]; then
        echo "  PASS: hook_run events in journal"
        ((PASSED++))
    else
        echo "  FAIL: expected hook_run events in journal"
        ((FAILED++))
    fi

    # Check hook field
    hook_field=$(echo "$hook_events" | head -1 | jq -r '.hook' 2>/dev/null)
    assert_eq "hook_run has hook field" "pre_build" "$hook_field"
fi

# Run a target and check target_run event
./forge journal clear > /dev/null 2>&1
./forge run lint --package libbase > /dev/null 2>&1

if [[ -f "$JOURNAL_FILE" ]]; then
    target_events=$(jq -c 'select(.event == "target_run")' "$JOURNAL_FILE" 2>/dev/null)
    ((TOTAL++))
    if [[ -n "$target_events" ]]; then
        echo "  PASS: target_run events in journal"
        ((PASSED++))
    else
        echo "  FAIL: expected target_run events in journal"
        ((FAILED++))
    fi

    target_field=$(echo "$target_events" | head -1 | jq -r '.target' 2>/dev/null)
    assert_eq "target_run has target field" "lint" "$target_field"
fi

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

echo "Round 8 solution applied successfully."
