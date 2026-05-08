#!/bin/bash
# Build cache management for ForgeKit
#
# Uses timestamp-based caching: each package records a "last built"
# timestamp; a rebuild is triggered when source files are newer.

FORGE_CACHE_DIR="${FORGE_ROOT}/.forge_cache"

init_cache() {
    mkdir -p "$FORGE_CACHE_DIR"
}

# Newest mtime among all files under a package's src/ directory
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

    # Also check Makefile
    if [[ -f "$pkg_dir/Makefile" ]]; then
        mtime=$(stat -c %Y "$pkg_dir/Makefile" 2>/dev/null || echo 0)
        if (( mtime > latest )); then
            latest=$mtime
        fi
    fi

    echo "$latest"
}

# Check whether the cached build is still valid.
#
# BUG: Only compares the package's own source timestamps against its
#      cached build timestamp.  It does NOT check whether any of the
#      package's transitive dependencies have been rebuilt more
#      recently.  This means that modifying libbase and rebuilding it
#      will NOT trigger a rebuild of libcrypto (which depends on
#      libbase) during an incremental build.
is_cache_valid() {
    local pkg_name="$1"
    init_cache
    local cache_file="$FORGE_CACHE_DIR/${pkg_name}.stamp"

    if [[ ! -f "$cache_file" ]]; then
        return 1  # No cache -> rebuild
    fi

    local cached_time
    cached_time=$(cat "$cache_file")

    local src_mtime
    src_mtime=$(get_src_mtime "$pkg_name")

    if (( src_mtime > cached_time )); then
        return 1  # Source newer than cache -> rebuild
    fi

    return 0  # Cache is valid
}

# Record the current time as the build timestamp for a package
update_cache() {
    local pkg_name="$1"
    init_cache
    date +%s > "$FORGE_CACHE_DIR/${pkg_name}.stamp"
}

# Remove cache entry for a package
invalidate_cache() {
    local pkg_name="$1"
    rm -f "$FORGE_CACHE_DIR/${pkg_name}.stamp"
}

# Wipe the entire cache directory
clean_cache() {
    rm -rf "$FORGE_CACHE_DIR"
}
