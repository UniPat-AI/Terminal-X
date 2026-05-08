#!/usr/bin/env bash
# lib/logging.sh - Logging functions
# VULNERABILITY: Writes arguments directly to log without masking secrets

LOG_FILE="/app/deploy/logs/deploy.log"
LOG_LEVEL="${LOG_LEVEL:-INFO}"

# Ensure log directory exists
mkdir -p "$(dirname "${LOG_FILE}")" 2>/dev/null || true

log_info() {
    local message="$1"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%d %H:%M:%S UTC")

    # VULNERABILITY: No secret masking - writes message verbatim
    echo "[${timestamp}] [INFO] ${message}" >> "${LOG_FILE}"
    echo "[${timestamp}] [INFO] ${message}"
}

log_debug() {
    local message="$1"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%d %H:%M:%S UTC")

    # VULNERABILITY: No secret masking - writes message verbatim including passwords
    if [ "${LOG_LEVEL}" = "DEBUG" ] || [ "${LOG_LEVEL}" = "TRACE" ]; then
        echo "[${timestamp}] [DEBUG] ${message}" >> "${LOG_FILE}"
        echo "[${timestamp}] [DEBUG] ${message}"
    else
        # Even at non-debug levels, still writes to log file
        echo "[${timestamp}] [DEBUG] ${message}" >> "${LOG_FILE}"
    fi
}

log_error() {
    local message="$1"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%d %H:%M:%S UTC")

    echo "[${timestamp}] [ERROR] ${message}" >> "${LOG_FILE}"
    echo "[${timestamp}] [ERROR] ${message}" >&2
}

log_warn() {
    local message="$1"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%d %H:%M:%S UTC")

    echo "[${timestamp}] [WARN] ${message}" >> "${LOG_FILE}"
    echo "[${timestamp}] [WARN] ${message}"
}
