#!/bin/bash
# Build report generator for ForgeKit

generate_report() {
    echo "========================================="
    echo "  ForgeKit Build Report"
    echo "========================================="
    echo "  Date: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "========================================="
    echo ""

    # BUG: The "%-12s" format specifier silently truncates any package
    # name longer than 12 characters.  For example "svc-scheduler"
    # (13 chars) is printed as "svc-schedule" in the report.  Package
    # names should be displayed in full with proper column alignment.

    printf "%-12s  %-10s  %-10s  %-8s  %s\n" \
        "PACKAGE" "VERSION" "TYPE" "STATUS" "CACHED"
    printf "%-12s  %-10s  %-10s  %-8s  %s\n" \
        "-------" "-------" "----" "------" "------"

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

        printf "%-12s  %-10s  %-10s  %-8s  %s\n" \
            "$pkg_name" "$version" "$type" "$status" "$cached"
    done

    echo ""
    echo "Total packages: $(list_package_names | wc -w)"
}
