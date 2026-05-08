#!/usr/bin/env bash
set -euo pipefail

# Round 9: Resource quotas
# Changes:
# - quota set/get/list/remove/check subcommands
# - deploy enforcement for max_services
# - scale enforcement for max_total_replicas (single + --all)
# - QUOTA_SET/QUOTA_REMOVE history events
# - status shows quota info
# - lock enforcement on quota mutations

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_quota before main dispatch
quota_command = '''# ---- quota ----

cmd_quota() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh quota <environment> <set|get|list|remove|--check>"
        exit 1
    fi

    local environment="$1"
    shift

    if [[ $# -eq 0 ]]; then
        echo "ERROR: usage: pipeline.sh quota <environment> <set|get|list|remove|--check>"
        exit 1
    fi

    local subcmd="$1"
    shift

    case "$subcmd" in
        set)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: usage: pipeline.sh quota <environment> set <resource> <limit>"
                exit 1
            fi
            local resource="$1"
            local limit_val="$2"
            check_lock "$environment"
            python3 - "$environment" "$resource" "$limit_val" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
resource = sys.argv[2]
limit_str = sys.argv[3]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

if resource not in ("max_services", "max_total_replicas"):
    print(f"ERROR: unknown quota resource '{resource}' (must be max_services or max_total_replicas)")
    sys.exit(0)

try:
    limit = int(limit_str)
    if limit < 1:
        raise ValueError()
except ValueError:
    print(f"ERROR: invalid quota limit '{limit_str}'")
    sys.exit(0)

quotas_dir = "/app/.pipeline/quotas"
os.makedirs(quotas_dir, exist_ok=True)
quotas_file = f"{quotas_dir}/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

quotas[resource] = limit
with open(quotas_file, "w") as qf:
    json.dump(quotas, qf)

events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "QUOTA_SET", "service": "-", "version": "-", "resource": resource, "limit": limit}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"QUOTA {environment}: {resource}={limit}")
PYEOF
            ;;
        get)
            if [[ $# -lt 1 ]]; then
                echo "ERROR: usage: pipeline.sh quota <environment> get <resource>"
                exit 1
            fi
            local resource="$1"
            python3 - "$environment" "$resource" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
resource = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

if resource not in ("max_services", "max_total_replicas"):
    print(f"ERROR: unknown quota resource '{resource}' (must be max_services or max_total_replicas)")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
state = {"services": {}}
if os.path.isfile(state_file):
    with open(state_file) as sf:
        state = json.load(sf)

services = state.get("services", {})

if resource == "max_services":
    usage = len(services)
elif resource == "max_total_replicas":
    replicas_file = f"/app/.pipeline/replicas/{environment}.json"
    replicas = {}
    if os.path.isfile(replicas_file):
        with open(replicas_file) as rf:
            replicas = json.load(rf)
    total = 0
    for svc_name in services:
        svc_state = services[svc_name]
        rep_info = replicas.get(svc_name, {})
        if rep_info.get("state_snapshot") == svc_state:
            total += rep_info.get("count", 1)
        else:
            total += 1
    usage = total

quotas_file = f"/app/.pipeline/quotas/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

if resource in quotas:
    print(f"{resource}: {quotas[resource]} (current: {usage})")
else:
    print(f"{resource}: not set (current: {usage})")
PYEOF
            ;;
        list)
            python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

quotas_file = f"/app/.pipeline/quotas/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

if not quotas:
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
state = {"services": {}}
if os.path.isfile(state_file):
    with open(state_file) as sf:
        state = json.load(sf)

services = state.get("services", {})
replicas_file = f"/app/.pipeline/replicas/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

total_replicas = 0
for svc_name in services:
    svc_state = services[svc_name]
    rep_info = replicas.get(svc_name, {})
    if rep_info.get("state_snapshot") == svc_state:
        total_replicas += rep_info.get("count", 1)
    else:
        total_replicas += 1

for resource in sorted(quotas.keys()):
    limit = quotas[resource]
    if resource == "max_services":
        usage = len(services)
    elif resource == "max_total_replicas":
        usage = total_replicas
    else:
        usage = 0
    print(f"{resource}: {limit} (current: {usage})")
PYEOF
            ;;
        remove)
            if [[ $# -lt 1 ]]; then
                echo "ERROR: usage: pipeline.sh quota <environment> remove <resource>"
                exit 1
            fi
            local resource="$1"
            check_lock "$environment"
            python3 - "$environment" "$resource" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
resource = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

if resource not in ("max_services", "max_total_replicas"):
    print(f"ERROR: unknown quota resource '{resource}' (must be max_services or max_total_replicas)")
    sys.exit(0)

quotas_file = f"/app/.pipeline/quotas/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

if resource not in quotas:
    print(f"ERROR: quota '{resource}' not set in {environment}")
    sys.exit(0)

del quotas[resource]
with open(quotas_file, "w") as qf:
    json.dump(quotas, qf)

events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "QUOTA_REMOVE", "service": "-", "version": "-", "resource": resource}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"QUOTA {environment}: removed {resource}")
PYEOF
            ;;
        --check)
            python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

quotas_file = f"/app/.pipeline/quotas/{environment}.json"
quotas = {}
if os.path.isfile(quotas_file):
    with open(quotas_file) as qf:
        quotas = json.load(qf)

if not quotas:
    print("All quotas OK")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
state = {"services": {}}
if os.path.isfile(state_file):
    with open(state_file) as sf:
        state = json.load(sf)

services = state.get("services", {})
replicas_file = f"/app/.pipeline/replicas/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

total_replicas = 0
for svc_name in services:
    svc_state = services[svc_name]
    rep_info = replicas.get(svc_name, {})
    if rep_info.get("state_snapshot") == svc_state:
        total_replicas += rep_info.get("count", 1)
    else:
        total_replicas += 1

exceeded = 0
for resource in sorted(quotas.keys()):
    limit = quotas[resource]
    if resource == "max_services":
        usage = len(services)
    elif resource == "max_total_replicas":
        usage = total_replicas
    else:
        usage = 0
    if usage > limit:
        print(f"{resource}: EXCEEDED ({usage}/{limit})")
        exceeded += 1
    else:
        print(f"{resource}: OK ({usage}/{limit})")

if exceeded > 0:
    print(f"{exceeded} quota(s) exceeded")
else:
    print("All quotas OK")
PYEOF
            ;;
        *) echo "ERROR: unknown quota subcommand '$subcmd'"; exit 1 ;;
    esac
}

'''

content = content.replace('# ---- main dispatch ----', quota_command + '# ---- main dispatch ----')

# 2. Update status to show quota info (after config line)
old_status_config = '''    config_file = f"/app/.pipeline/config/{environment}.json"
    if os.path.isfile(config_file):
        with open(config_file) as cf:
            cfg = json.load(cf)
        if cfg:
            print(f"Config: {len(cfg)} variables")
    for svc_name in sorted(state.get("services", {}).keys()):'''

new_status_config = '''    config_file = f"/app/.pipeline/config/{environment}.json"
    if os.path.isfile(config_file):
        with open(config_file) as cf:
            cfg = json.load(cf)
        if cfg:
            print(f"Config: {len(cfg)} variables")
    quotas_file = f"/app/.pipeline/quotas/{environment}.json"
    if os.path.isfile(quotas_file):
        with open(quotas_file) as qqf:
            quotas = json.load(qqf)
        if quotas:
            replicas_file_q = f"/app/.pipeline/replicas/{environment}.json"
            replicas_q = {}
            if os.path.isfile(replicas_file_q):
                with open(replicas_file_q) as rqf:
                    replicas_q = json.load(rqf)
            total_rep = 0
            for sn in state.get("services", {}):
                si = state["services"][sn]
                ri = replicas_q.get(sn, {})
                if ri.get("state_snapshot") == si:
                    total_rep += ri.get("count", 1)
                else:
                    total_rep += 1
            parts = []
            for res in sorted(quotas.keys()):
                lim = quotas[res]
                if res == "max_services":
                    usg = len(state.get("services", {}))
                elif res == "max_total_replicas":
                    usg = total_rep
                else:
                    usg = 0
                parts.append(f"{res}={lim} ({usg}/{lim})")
            print(f"Quotas: {', '.join(parts)}")
    for svc_name in sorted(state.get("services", {}).keys()):'''

content = content.replace(old_status_config, new_status_config)

# 3. Update history to handle QUOTA events
old_history = '''    elif action == "HEALTH":
        state_val = event.get("state", "healthy")
        prev_state = event.get("previous_state", "healthy")
        print(f"{iso_ts} HEALTH {service} {prev_state} -> {state_val}")'''

new_history = '''    elif action == "HEALTH":
        state_val = event.get("state", "healthy")
        prev_state = event.get("previous_state", "healthy")
        print(f"{iso_ts} HEALTH {service} {prev_state} -> {state_val}")
    elif action == "QUOTA_SET":
        resource = event.get("resource", "")
        limit_val = event.get("limit", 0)
        print(f"{iso_ts} QUOTA_SET {resource}={limit_val}")
    elif action == "QUOTA_REMOVE":
        resource = event.get("resource", "")
        print(f"{iso_ts} QUOTA_REMOVE {resource}")'''

content = content.replace(old_history, new_history)

# 4. Update dispatch to include quota
old_dispatch = '''    health) cmd_health "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''    health) cmd_health "$@" ;;
    quota) cmd_quota "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

# 5. Add max_services quota check to deploy
# Target: in the deploy Python code, after state loading and before the deploy loop
# The deploy loop starts with "for svc_name in order:"
# We need to add quota check inside the loop, before the actual deployment
# But it should only check NEW services (not re-deploys)
old_deploy_loop = '''    state["services"][svc_name] = {
        "version": version,
        "timestamp": ts,
        "iso_timestamp": iso_ts
    }'''

new_deploy_loop = '''    quotas_file_d = f"/app/.pipeline/quotas/{environment}.json"
    quotas_d = {}
    if os.path.isfile(quotas_file_d):
        with open(quotas_file_d) as qdf:
            quotas_d = json.load(qdf)
    if "max_services" in quotas_d and svc_name not in state.get("services", {}):
        current_count = len(state.get("services", {}))
        if current_count + 1 > quotas_d["max_services"]:
            print(f"ERROR: deploying {svc_name} would exceed max_services quota ({current_count + 1}/{quotas_d['max_services']}) in {environment}")
            continue

    state["services"][svc_name] = {
        "version": version,
        "timestamp": ts,
        "iso_timestamp": iso_ts
    }'''

content = content.replace(old_deploy_loop, new_deploy_loop)

# 6. Add max_total_replicas check to scale set (after health check, before replica update)
old_scale_health_end = '''    if h_state == "unhealthy" and count > previous:
        print(f"ERROR: cannot scale up unhealthy service '{service}' in {environment}")
        sys.exit(0)

replicas[service] = {"count": count, "state_snapshot": current_state}'''

new_scale_health_end = '''    if h_state == "unhealthy" and count > 1:
        print(f"ERROR: cannot scale up unhealthy service '{service}' in {environment}")
        sys.exit(0)

quotas_file = f"/app/.pipeline/quotas/{environment}.json"
if os.path.isfile(quotas_file):
    with open(quotas_file) as qqf:
        quotas_d = json.load(qqf)
    if "max_total_replicas" in quotas_d:
        state_file_q = f"/app/.pipeline/state/{environment}.json"
        with open(state_file_q) as sqf:
            state_q = json.load(sqf)
        total = 0
        for sn in state_q.get("services", {}):
            if sn == service:
                continue
            svc_st = state_q["services"][sn]
            ri = replicas.get(sn, {})
            if ri.get("state_snapshot") == svc_st:
                total += ri.get("count", 1)
            else:
                total += 1
        projected = total + count
        if projected > quotas_d["max_total_replicas"]:
            print(f"ERROR: scaling {service} to {count} would exceed max_total_replicas quota ({projected}/{quotas_d['max_total_replicas']}) in {environment}")
            sys.exit(0)

replicas[service] = {"count": count, "state_snapshot": current_state}'''

content = content.replace(old_scale_health_end, new_scale_health_end)

# 7. Add max_total_replicas check to scale --all (after health check, before events_dir)
old_scale_all_events = '''            print(f"ERROR: cannot scale up unhealthy service '{svc_name}' in {environment}")
            sys.exit(0)

events_dir = "/app/.pipeline/events"'''

new_scale_all_events = '''            print(f"ERROR: cannot scale up unhealthy service '{svc_name}' in {environment}")
            sys.exit(0)

quotas_file_a = f"/app/.pipeline/quotas/{environment}.json"
if os.path.isfile(quotas_file_a):
    with open(quotas_file_a) as qqaf:
        quotas_a = json.load(qqaf)
    if "max_total_replicas" in quotas_a:
        projected = count * len(services)
        if projected > quotas_a["max_total_replicas"]:
            print(f"ERROR: scaling all to {count} would exceed max_total_replicas quota ({projected}/{quotas_a['max_total_replicas']}) in {environment}")
            sys.exit(0)

events_dir = "/app/.pipeline/events"'''

content = content.replace(old_scale_all_events, new_scale_all_events)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
