#!/bin/bash
# Dependency graph resolution for ForgeKit
#
# Provides topological-sort-based build ordering and
# dependency tree queries.

# Build an associative array mapping package -> comma-separated deps
build_dep_map() {
    declare -gA DEP_MAP
    # Reset
    for k in "${!DEP_MAP[@]}"; do unset "DEP_MAP[$k]"; done

    local pkg_name deps_str
    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        deps_str="${MANIFEST_deps:-}"
        DEP_MAP[$pkg_name]="$deps_str"
    done
}

# -------------------------------------------------------------------
# Topological sort via DFS
#
# BUG: The visited flag is only set AFTER recursing into children.
#      If there is a cycle (A -> B -> A), the function will recurse
#      forever because neither A nor B is marked visited when the
#      cycle is re-entered.  There is no "currently visiting" state
#      that would allow the algorithm to detect the back-edge.
# -------------------------------------------------------------------
resolve_build_order() {
    build_dep_map

    declare -A _visited
    local _order=""

    _topo_visit() {
        local node="$1"

        # Already finished
        [[ "${_visited[$node]:-}" == "done" ]] && return 0

        # Recurse into dependencies first
        local deps="${DEP_MAP[$node]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                _topo_visit "$dep"
            done
        fi

        _visited[$node]="done"
        _order="$_order $node"
    }

    for pkg in $(list_package_names); do
        _topo_visit "$pkg"
    done

    echo "$_order"
}

# Resolve the build chain for a single target (inclusive)
resolve_deps_for() {
    local target="$1"
    build_dep_map

    declare -A _visited
    local _order=""

    _dep_visit() {
        local node="$1"
        [[ "${_visited[$node]:-}" == "done" ]] && return 0

        local deps="${DEP_MAP[$node]:-}"
        if [[ -n "$deps" ]]; then
            local IFS=','
            for dep in $deps; do
                dep="${dep// /}"
                [[ -z "$dep" ]] && continue
                _dep_visit "$dep"
            done
        fi

        _visited[$node]="done"
        _order="$_order $node"
    }

    _dep_visit "$target"
    echo "$_order"
}

# Pretty-print the dependency tree (recursive, indented)
show_dep_tree() {
    local name="$1"
    local indent="${2:-0}"

    # Ensure the dep map exists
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

# Return all transitive dependencies (not including the package itself)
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
