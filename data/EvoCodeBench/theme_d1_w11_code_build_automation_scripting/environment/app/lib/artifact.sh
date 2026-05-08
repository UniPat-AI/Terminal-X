#!/bin/bash
# Artifact packaging for ForgeKit
#
# Packs a package's build output into a distributable tarball.

pack_artifact() {
    local pkg_name="$1"
    local pkg_dir
    pkg_dir=$(get_package_dir "$pkg_name")

    parse_manifest "$pkg_name"
    local version="${MANIFEST_version:-0.0.0}"

    local build_dir="$pkg_dir/build"
    if [[ ! -d "$build_dir" ]]; then
        log_error "Build directory not found for $pkg_name. Run 'forge build' first."
        return 1
    fi

    local artifact_dir="$FORGE_ROOT/artifacts"
    mkdir -p "$artifact_dir"

    local artifact_name="${pkg_name}-${version}.tar.gz"

    # BUG: The tarball only contains build/ output.
    # It should also include a deps.manifest file listing the direct
    # dependencies and their versions so downstream deployment tooling
    # can verify compatibility.  Currently there is no such metadata,
    # making it impossible to check whether two artifacts were built
    # against compatible dependency versions.

    tar -czf "$artifact_dir/$artifact_name" \
        -C "$pkg_dir" \
        build/ 2>/dev/null

    if [[ $? -ne 0 ]]; then
        log_error "Failed to create artifact for $pkg_name"
        return 1
    fi

    log_info "Packed artifact: $artifact_name -> $artifact_dir/$artifact_name"
    echo "$artifact_dir/$artifact_name"
}
