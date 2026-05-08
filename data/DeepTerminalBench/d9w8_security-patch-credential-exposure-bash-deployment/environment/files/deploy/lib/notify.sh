#!/usr/bin/env bash
# lib/notify.sh - Slack/email notification sender
# VULNERABILITY: Webhook URL exposed in curl command line

NOTIFY_TIMEOUT=10

send_slack_notification() {
    local message="$1"
    local channel="${2:-#deployments}"

    if [ -z "${SLACK_WEBHOOK:-}" ]; then
        echo "WARN: SLACK_WEBHOOK not set, skipping notification" >&2
        return 0
    fi

    local payload
    payload=$(cat <<EOF
{
    "channel": "${channel}",
    "username": "deploy-bot",
    "text": "${message}",
    "icon_emoji": ":rocket:"
}
EOF
)

    # VULNERABILITY: Webhook URL passed directly as command-line argument
    # Visible in ps output and /proc/*/cmdline (CWE-214)
    curl -s -X POST "${SLACK_WEBHOOK}" \
        -H "Content-Type: application/json" \
        -d "${payload}" \
        --max-time "${NOTIFY_TIMEOUT}" \
        >/dev/null 2>&1 || {
        echo "WARN: Failed to send Slack notification" >&2
        return 0
    }
}

send_email_notification() {
    local recipient="$1"
    local subject="$2"
    local body="$3"

    if command -v mail >/dev/null 2>&1; then
        echo "${body}" | mail -s "${subject}" "${recipient}" 2>/dev/null || {
            echo "WARN: Failed to send email notification" >&2
        }
    fi
}
