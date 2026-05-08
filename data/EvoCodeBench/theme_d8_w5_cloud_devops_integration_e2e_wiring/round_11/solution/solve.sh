#!/usr/bin/env bash
set -euo pipefail

# Round 11: Audit Report
# Changes:
# - audit command: pipeline.sh audit <environment> [--section <name>] [--json]
# - full report with 7 sections: deployment, replicas, health, quotas, config, lock, activity
# - section filtering with --section
# - JSON output with --json
# - read-only: no events, works on locked envs
# - validation: env exists -> section valid -> no --json+--section combo

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_audit before main dispatch
audit_command = '''# ---- audit ----

cmd_audit() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh audit <environment> [--section <name>] [--json]"
        exit 1
    fi

    local environment="$1"
    shift

    local section=""
    local json_mode=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --section)
                shift
                if [[ $# -lt 1 ]]; then
                    echo "ERROR: --section requires a value"
                    exit 1
                fi
                section="$1"
                shift
                ;;
            --json)
                json_mode="1"
                shift
                ;;
            *) echo "ERROR: unknown option '"'"'$1'"'"'"; exit 1 ;;
        esac
    done

    python3 - "$environment" "$section" "$json_mode" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
section_filter = sys.argv[2]
json_mode = sys.argv[3] == "1"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})

# Validation 1: env exists
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

# Validation 2: section valid
valid_sections = ["deployment", "replicas", "health", "quotas", "config", "lock", "activity"]
if section_filter and section_filter not in valid_sections:
    print(f"ERROR: unknown section '{section_filter}' (valid: deployment, replicas, health, quotas, config, lock, activity)")
    sys.exit(0)

# Validation 3: no --json + --section combo
if json_mode and section_filter:
    print("ERROR: --json and --section cannot be combined")
    sys.exit(0)

# Load state
state_file = f"/app/.pipeline/state/{environment}.json"
state = {"services": {}}
if os.path.isfile(state_file):
    with open(state_file) as sf:
        state = json.load(sf)
services = state.get("services", {})

# Load replicas
replicas_file = f"/app/.pipeline/replicas/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

# Load health
health_file = f"/app/.pipeline/health/{environment}.json"
health = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health = json.load(hf)

# Load quotas
quotas_file = f"/app/.pipeline/quotas/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

# Load config
config_file = f"/app/.pipeline/config/{environment}.json"
config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

# Load lock
lock_file = f"/app/.pipeline/locks/{environment}.json"
lock_data = None
if os.path.isfile(lock_file):
    with open(lock_file) as lf:
        lock_data = json.load(lf)

# Load events
events_file = f"/app/.pipeline/events/{environment}.jsonl"
events = []
if os.path.isfile(events_file):
    with open(events_file) as ef:
        for line in ef:
            line = line.strip()
            if line:
                events.append(json.loads(line))
events.reverse()
recent_events = events[:10]

# Helper: get replica count for a service
def get_replica_count(svc_name):
    svc_state = services.get(svc_name)
    rep_info = replicas.get(svc_name, {})
    if rep_info.get("state_snapshot") == svc_state:
        return rep_info.get("count", 1)
    return 1

# Helper: get health state for a service
def get_health_state(svc_name):
    svc_state = services.get(svc_name)
    h_info = health.get(svc_name, {})
    if h_info.get("state_snapshot") == svc_state:
        return h_info.get("state", "healthy")
    return "healthy"

# Helper: format event for display
def format_event(event):
    iso_ts = event.get("iso_timestamp", "")
    action = event.get("action", "")
    service = event.get("service", "-")
    version = event.get("version", "-")
    if action == "DEPLOY":
        return f"{iso_ts} DEPLOY {service} {version}"
    elif action == "ROLLBACK":
        from_v = event.get("from_version", "")
        to_v = event.get("to_version", "")
        return f"{iso_ts} ROLLBACK {service} {from_v} -> {to_v}"
    elif action == "PROMOTE":
        source = event.get("source", "")
        target = event.get("target", "")
        return f"{iso_ts} PROMOTE {source}->{target} {service} {version}"
    elif action == "RESTORE":
        snap = event.get("snapshot", "")
        return f"{iso_ts} RESTORE from snapshot {snap}"
    elif action == "LOCK":
        reason = event.get("reason", "")
        return f"{iso_ts} LOCK {reason}"
    elif action == "UNLOCK":
        return f"{iso_ts} UNLOCK"
    elif action == "CONFIG_SET":
        key = event.get("key", "")
        value = event.get("value", "")
        return f"{iso_ts} CONFIG_SET {key}={value}"
    elif action == "CONFIG_DELETE":
        key = event.get("key", "")
        return f"{iso_ts} CONFIG_DELETE {key}"
    elif action == "SCALE":
        previous = event.get("previous", event.get("from", ""))
        replicas = event.get("replicas", event.get("to", ""))
        return f"{iso_ts} SCALE {service} from {previous} to {replicas} replicas"
    elif action == "HEALTH":
        h_state = event.get("state", "healthy")
        prev = event.get("previous_state", "healthy")
        return f"{iso_ts} HEALTH {service} {prev} -> {h_state}"
    elif action == "QUOTA_SET":
        resource = event.get("resource", "")
        limit_val = event.get("limit", 0)
        return f"{iso_ts} QUOTA_SET {resource}={limit_val}"
    elif action == "QUOTA_REMOVE":
        resource = event.get("resource", "")
        return f"{iso_ts} QUOTA_REMOVE {resource}"
    elif action == "CLONE":
        source = event.get("source", "")
        return f"{iso_ts} CLONE from {source}"
    else:
        return f"{iso_ts} {action}"

# Helper: get event details (text after action)
def get_event_details(event):
    action = event.get("action", "")
    service = event.get("service", "-")
    version = event.get("version", "-")
    if action == "DEPLOY":
        return f"{service} {version}"
    elif action == "ROLLBACK":
        from_v = event.get("from_version", "")
        to_v = event.get("to_version", "")
        return f"{service} {from_v} -> {to_v}"
    elif action == "PROMOTE":
        source = event.get("source", "")
        target = event.get("target", "")
        return f"{source}->{target} {service} {version}"
    elif action == "RESTORE":
        snap = event.get("snapshot", "")
        return f"from snapshot {snap}"
    elif action == "LOCK":
        return event.get("reason", "")
    elif action == "UNLOCK":
        return ""
    elif action == "CONFIG_SET":
        key = event.get("key", "")
        value = event.get("value", "")
        return f"{key}={value}"
    elif action == "CONFIG_DELETE":
        return event.get("key", "")
    elif action == "SCALE":
        previous = event.get("previous", event.get("from", ""))
        replicas = event.get("replicas", event.get("to", ""))
        return f"{service} from {previous} to {replicas} replicas"
    elif action == "HEALTH":
        h_state = event.get("state", "healthy")
        prev = event.get("previous_state", "healthy")
        return f"{service} {prev} -> {h_state}"
    elif action == "QUOTA_SET":
        resource = event.get("resource", "")
        limit_val = event.get("limit", 0)
        return f"{resource}={limit_val}"
    elif action == "QUOTA_REMOVE":
        return event.get("resource", "")
    elif action == "CLONE":
        return f"from {event.get('source', '')}"
    else:
        return ""

# Compute quota usage
def compute_quota_usage():
    total_replicas = 0
    for sn in services:
        total_replicas += get_replica_count(sn)
    result = {}
    for resource in sorted(quotas.keys()):
        limit = quotas[resource]
        if resource == "max_services":
            usage = len(services)
        elif resource == "max_total_replicas":
            usage = total_replicas
        else:
            usage = 0
        status = "OK" if usage <= limit else "EXCEEDED"
        result[resource] = {"limit": limit, "current": usage, "status": status}
    return result

if json_mode:
    report = {}
    report["environment"] = environment

    # deployment
    dep = {}
    for sn in sorted(services.keys()):
        si = services[sn]
        dep[sn] = {"version": si.get("version", ""), "timestamp": si.get("iso_timestamp", "")}
    report["deployment"] = dep

    # replicas
    rep = {}
    for sn in sorted(services.keys()):
        rep[sn] = get_replica_count(sn)
    report["replicas"] = rep

    # health
    hlth = {}
    for sn in sorted(services.keys()):
        hlth[sn] = get_health_state(sn)
    report["health"] = hlth

    # quotas
    report["quotas"] = compute_quota_usage()

    # config
    report["config"] = sorted(config.keys())

    # lock
    if lock_data:
        report["lock"] = {"locked": True, "reason": lock_data.get("reason", "")}
    else:
        report["lock"] = {"locked": False, "reason": None}

    # activity
    acts = []
    for ev in recent_events:
        acts.append({
            "timestamp": ev.get("iso_timestamp", ""),
            "action": ev.get("action", ""),
            "details": get_event_details(ev)
        })
    report["activity"] = acts

    print(json.dumps(report))
else:
    # Human-readable report
    sections_to_show = valid_sections if not section_filter else [section_filter]

    section_titles = {
        "deployment": "Deployment Summary",
        "replicas": "Replica Summary",
        "health": "Health Summary",
        "quotas": "Quota Status",
        "config": "Config Variables",
        "lock": "Lock Status",
        "activity": "Recent Activity"
    }

    print(f"=== Audit Report: {environment} ===")

    for sec in valid_sections:
        if sec not in sections_to_show:
            continue
        print(f"--- {section_titles[sec]} ---")

        if sec == "deployment":
            if not services:
                print("  (no services deployed)")
            else:
                for sn in sorted(services.keys()):
                    si = services[sn]
                    ver = si.get("version", "")
                    iso = si.get("iso_timestamp", "")
                    print(f"  {sn}: {ver} (deployed {iso})")

        elif sec == "replicas":
            if not services:
                print("  (no services deployed)")
            else:
                for sn in sorted(services.keys()):
                    cnt = get_replica_count(sn)
                    print(f"  {sn}: {cnt} replicas")

        elif sec == "health":
            if not services:
                print("  (no services deployed)")
            else:
                for sn in sorted(services.keys()):
                    st = get_health_state(sn)
                    print(f"  {sn}: {st}")

        elif sec == "quotas":
            if not quotas:
                print("  (no quotas set)")
            else:
                qu = compute_quota_usage()
                for resource in sorted(qu.keys()):
                    info = qu[resource]
                    print(f"  {resource}: {info['limit']} (current: {info['current']}) [{info['status']}]")

        elif sec == "config":
            if not config:
                print("  (no config variables)")
            else:
                for key in sorted(config.keys()):
                    print(f"  {key}")

        elif sec == "lock":
            if lock_data:
                reason = lock_data.get("reason", "")
                print(f"  Locked: {reason}")
            else:
                print("  Unlocked")

        elif sec == "activity":
            if not recent_events:
                print("  (no events)")
            else:
                for ev in recent_events:
                    formatted = format_event(ev)
                    print(f"  {formatted}")

    print(f"=== End Audit Report ===")
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', audit_command + '# ---- main dispatch ----')

# 2. Update dispatch to include audit
old_dispatch = '''    clone) cmd_clone "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''    clone) cmd_clone "$@" ;;
    audit) cmd_audit "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
