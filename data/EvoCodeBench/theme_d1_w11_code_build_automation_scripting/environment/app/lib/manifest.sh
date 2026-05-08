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

    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip empty lines and comments
        [[ "$line" =~ ^[[:space:]]*$ ]] && continue
        [[ "$line" =~ ^[[:space:]]*# ]] && continue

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

            # BUG: Does not handle backslash line continuation.
            # If the value ends with '\', the next line(s) should be
            # appended (minus the backslash). Currently, the trailing
            # backslash is kept and continuation lines are ignored.

            export "MANIFEST_${key}=${value}"
        fi
    done < "$manifest_file"
}

# Convenience: parse and return a single value
get_manifest_value() {
    local pkg_name="$1"
    local key="$2"
    parse_manifest "$pkg_name"
    local var="MANIFEST_${key}"
    echo "${!var:-}"
}
