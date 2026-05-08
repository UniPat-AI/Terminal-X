#!/usr/bin/env bash
# lib/config.sh - Configuration loader
# VULNERABILITY: Sources env files without permission checking
# VULNERABILITY: No validation for CHANGEME_ placeholder values

CONFIG_LOADED=0

load_config() {
    local config_file="$1"

    if [ ! -f "${config_file}" ]; then
        echo "ERROR: Configuration file not found: ${config_file}" >&2
        return 1
    fi

    # VULNERABILITY: No permission check before sourcing
    # Should verify file is not world-readable (group/other bits must be 0)

    # VULNERABILITY: Direct sourcing without any validation
    source "${config_file}"

    # Export all loaded variables
    export DB_HOST DB_PORT DB_USER DB_NAME DB_PASSWORD
    export API_KEY SMTP_PASSWORD SLACK_WEBHOOK ENCRYPTION_KEY
    export APP_URL

    CONFIG_LOADED=1

    return 0
}

get_config_value() {
    local key="$1"
    local default="${2:-}"

    local value
    value=$(eval echo "\${${key}:-${default}}")
    echo "${value}"
}

validate_required_vars() {
    local required_vars=("DB_HOST" "DB_PORT" "DB_USER" "DB_NAME" "DB_PASSWORD" "APP_URL")
    local missing=0

    for var in "${required_vars[@]}"; do
        local value
        value=$(eval echo "\${${var}:-}")
        if [ -z "${value}" ]; then
            echo "ERROR: Required variable ${var} is not set" >&2
            missing=$((missing + 1))
        fi
    done

    if [ ${missing} -gt 0 ]; then
        echo "ERROR: ${missing} required variable(s) missing" >&2
        return 1
    fi

    return 0
}
