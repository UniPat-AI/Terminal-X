#!/usr/bin/env bash
# rollback.sh - Deployment rollback logic
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_ENV="${1:-production}"

# Source libraries
source "${SCRIPT_DIR}/lib/config.sh"
source "${SCRIPT_DIR}/lib/logging.sh"

RELEASES_DIR="/app/releases"
CURRENT_LINK="/app/current"

get_previous_release() {
    if [ -d "${RELEASES_DIR}" ]; then
        ls -1t "${RELEASES_DIR}" | sed -n '2p'
    fi
}

rollback() {
    local previous
    previous=$(get_previous_release)

    if [ -z "${previous}" ]; then
        log_info "No previous release found, cannot rollback"
        exit 1
    fi

    log_info "Rolling back to previous release: ${previous}"

    # Update symlink to previous release
    ln -sfn "${RELEASES_DIR}/${previous}" "${CURRENT_LINK}"

    log_info "Symlink updated to ${RELEASES_DIR}/${previous}"
    log_info "Rollback completed successfully"
}

# Main
log_info "=== Rollback Started for ${DEPLOY_ENV} ==="
rollback
log_info "=== Rollback Completed ==="
