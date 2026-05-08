#!/bin/bash
# Build executor for ForgeKit
#
# Builds packages by running their Makefile in the correct environment.

# Set up FORGE_CFLAGS / FORGE_LDFLAGS for a package.
# BUG: Only sets up paths for *direct* dependencies.
#      Transitive dependency include/lib paths are not added.
#      Currently harmless because no header exposes transitive types,
#      but will break as soon as a public header includes a transitive
#      dependency header.
setup_build_env() {
    local pkg_name="$1"
    parse_manifest "$pkg_name"

    local cflags=""
    local ldflags=""
    local libs=""
    local deps="${MANIFEST_deps:-}"

    if [[ -n "$deps" ]]; then
        local IFS=','
        for dep in $deps; do
            dep="${dep// /}"
            [[ -z "$dep" ]] && continue
            local dep_dir
            dep_dir=$(get_package_dir "$dep")
            cflags="$cflags -I${dep_dir}/src"
            ldflags="$ldflags -L${dep_dir}/build"
            # For services linking against libraries
            parse_manifest "$dep"
            if [[ "${MANIFEST_type:-}" == "library" ]]; then
                local libname="${dep#lib}"
                libs="$libs ${dep_dir}/build/${dep}.a"
            fi
        done
    fi

    export FORGE_CFLAGS="$cflags"
    export FORGE_LDFLAGS="$ldflags"
    export FORGE_LIBS="$libs"
}

# Build a single package
build_package() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    if [[ ! -d "$pkg_dir" ]]; then
        log_error "Package directory not found: $pkg_dir"
        return 1
    fi

    # Check cache
    if is_cache_valid "$pkg_name" 2>/dev/null; then
        log_info "[$pkg_name] Up to date (cached)"
        return 0
    fi

    log_info "[$pkg_name] Building..."

    # Parse manifest for build command
    parse_manifest "$pkg_name"
    local build_cmd="${MANIFEST_command:-make}"

    # Set up build environment
    setup_build_env "$pkg_name"

    # Execute build
    if ! (cd "$pkg_dir" && eval "$build_cmd" 2>&1); then
        log_error "[$pkg_name] Build failed"
        return 1
    fi

    # Update cache
    update_cache "$pkg_name"

    log_info "[$pkg_name] Build successful"
    return 0
}

# Run tests for a single package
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
