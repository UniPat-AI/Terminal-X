#!/usr/bin/env bash
set -euo pipefail

# Round 8: Service health tracking
# Changes:
# - health set/get/list/filter subcommands
# - lock enforcement on health set
# - HEALTH history events with previous_state
# - status shows health state per service
# - scale-up blocked on unhealthy services (single + --all)
# - promote blocked on unhealthy source services

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_health before main dispatch
health_command = '''# ---- health ----

cmd_health() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh health <environment> [<service> [set <state>]]"
        exit 1
    fi

    local environment="$1"
    shift

    if [[ $# -eq 0 ]]; then
        python3 - "$environment" "" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
filter_state = sys.argv[2] if sys.argv[2] else None

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

for svc_name in sorted(state.get("services", {}).keys()):
    svc_state = state["services"][svc_name]
    h_info = health_data.get(svc_name, {})
    if h_info.get("state_snapshot") == svc_state:
        h_state = h_info.get("state", "healthy")
    else:
        h_state = "healthy"
    if filter_state and h_state != filter_state:
        continue
    print(f"{svc_name}: {h_state}")
PYEOF
        return
    fi

    # Check for --filter flag
    if [[ "$1" == "--filter" ]]; then
        shift
        if [[ $# -lt 1 ]]; then
            echo "ERROR: usage: pipeline.sh health <environment> --filter <state>"
            exit 1
        fi
        local filter_state="$1"
        if [[ "$filter_state" != "healthy" && "$filter_state" != "unhealthy" && "$filter_state" != "degraded" ]]; then
            echo "ERROR: invalid health state '$filter_state' (must be healthy, unhealthy, or degraded)"
            exit 1
        fi
        python3 - "$environment" "$filter_state" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
filter_state = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

for svc_name in sorted(state.get("services", {}).keys()):
    svc_state = state["services"][svc_name]
    h_info = health_data.get(svc_name, {})
    if h_info.get("state_snapshot") == svc_state:
        h_state = h_info.get("state", "healthy")
    else:
        h_state = "healthy"
    if h_state == filter_state:
        print(f"{svc_name}: {h_state}")
PYEOF
        return
    fi

    local service="$1"
    shift

    if [[ $# -eq 0 ]]; then
        python3 - "$environment" "$service" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
service = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

services = data.get("services", {})
if service not in services:
    print(f"ERROR: unknown service '{service}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

if service not in state.get("services", {}):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

current_state = state["services"][service]

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

h_info = health_data.get(service, {})
if h_info.get("state_snapshot") == current_state:
    h_state = h_info.get("state", "healthy")
else:
    h_state = "healthy"
print(f"{service}: {h_state}")
PYEOF
        return
    fi

    if [[ "$1" != "set" ]]; then
        echo "ERROR: unknown health subcommand '$1'"
        exit 1
    fi
    shift

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh health <environment> <service> set <state>"
        exit 1
    fi

    local new_state="$1"

    python3 - "$environment" "$service" "$new_state" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
service = sys.argv[2]
new_state = sys.argv[3]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

services_def = data.get("services", {})
if service not in services_def:
    print(f"ERROR: unknown service '{service}'")
    sys.exit(0)

if new_state not in ("healthy", "unhealthy", "degraded"):
    print(f"ERROR: invalid health state '{new_state}' (must be healthy, unhealthy, or degraded)")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

if service not in state.get("services", {}):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

current_state = state["services"][service]

health_dir = "/app/.pipeline/health"
os.makedirs(health_dir, exist_ok=True)
health_file = f"{health_dir}/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

h_info = health_data.get(service, {})
if h_info.get("state_snapshot") == current_state:
    previous_state = h_info.get("state", "healthy")
else:
    previous_state = "healthy"

health_data[service] = {"state": new_state, "state_snapshot": current_state}
with open(health_file, "w") as hf:
    json.dump(health_data, hf)

print(f"HEALTH {environment}/{service} set to {new_state} (was {previous_state})")
PYEOF
    # We need to also write the HEALTH event — do it via separate python call
    # to avoid complicating the above block
    python3 - "$environment" "$service" << 'PYEOF'
import json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service = sys.argv[2]

# Re-read health data to get the state and previous_state
health_file = f"/app/.pipeline/health/{environment}.json"
with open(health_file) as hf:
    health_data = json.load(hf)

state_file = f"/app/.pipeline/state/{environment}.json"
with open(state_file) as sf:
    state = json.load(sf)

current_state = state["services"][service]
h_info = health_data.get(service, {})
new_state = h_info.get("state", "healthy")

# We need the previous state — but it was already overwritten.
# Instead, embed event writing in the main block.
PYEOF
}

'''

# Actually, let's rewrite cmd_health with event writing integrated
health_command = '''# ---- health ----

cmd_health() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh health <environment> [<service> [set <state>]]"
        exit 1
    fi

    local environment="$1"
    shift

    if [[ $# -eq 0 ]]; then
        python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

for svc_name in sorted(state.get("services", {}).keys()):
    svc_state = state["services"][svc_name]
    h_info = health_data.get(svc_name, {})
    if h_info.get("state_snapshot") == svc_state:
        h_state = h_info.get("state", "healthy")
    else:
        h_state = "healthy"
    print(f"{svc_name}: {h_state}")
PYEOF
        return
    fi

    # Check for --filter flag
    if [[ "$1" == "--filter" ]]; then
        shift
        if [[ $# -lt 1 ]]; then
            echo "ERROR: usage: pipeline.sh health <environment> --filter <state>"
            exit 1
        fi
        local filter_state="$1"
        if [[ "$filter_state" != "healthy" && "$filter_state" != "unhealthy" && "$filter_state" != "degraded" ]]; then
            echo "ERROR: invalid health state '$filter_state' (must be healthy, unhealthy, or degraded)"
            exit 1
        fi
        python3 - "$environment" "$filter_state" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
filter_state = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

for svc_name in sorted(state.get("services", {}).keys()):
    svc_state = state["services"][svc_name]
    h_info = health_data.get(svc_name, {})
    if h_info.get("state_snapshot") == svc_state:
        h_state = h_info.get("state", "healthy")
    else:
        h_state = "healthy"
    if h_state == filter_state:
        print(f"{svc_name}: {h_state}")
PYEOF
        return
    fi

    local service="$1"
    shift

    if [[ $# -eq 0 ]]; then
        python3 - "$environment" "$service" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
service = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

services = data.get("services", {})
if service not in services:
    print(f"ERROR: unknown service '{service}'")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

if service not in state.get("services", {}):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

current_state = state["services"][service]

health_file = f"/app/.pipeline/health/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

h_info = health_data.get(service, {})
if h_info.get("state_snapshot") == current_state:
    h_state = h_info.get("state", "healthy")
else:
    h_state = "healthy"
print(f"{service}: {h_state}")
PYEOF
        return
    fi

    if [[ "$1" != "set" ]]; then
        echo "ERROR: unknown health subcommand '$1'"
        exit 1
    fi
    shift

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh health <environment> <service> set <state>"
        exit 1
    fi

    local new_state="$1"

    check_lock "$environment"

    python3 - "$environment" "$service" "$new_state" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service = sys.argv[2]
new_state = sys.argv[3]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

services_def = data.get("services", {})
if service not in services_def:
    print(f"ERROR: unknown service '{service}'")
    sys.exit(0)

if new_state not in ("healthy", "unhealthy", "degraded"):
    print(f"ERROR: invalid health state '{new_state}' (must be healthy, unhealthy, or degraded)")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

if service not in state.get("services", {}):
    print(f"ERROR: {service} is not deployed to {environment}")
    sys.exit(0)

current_state = state["services"][service]

health_dir = "/app/.pipeline/health"
os.makedirs(health_dir, exist_ok=True)
health_file = f"{health_dir}/{environment}.json"
health_data = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        health_data = json.load(hf)

h_info = health_data.get(service, {})
if h_info.get("state_snapshot") == current_state:
    previous_state = h_info.get("state", "healthy")
else:
    previous_state = "healthy"

health_data[service] = {"state": new_state, "state_snapshot": current_state}
with open(health_file, "w") as hf:
    json.dump(health_data, hf)

events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "HEALTH", "service": service, "version": "-", "state": new_state, "previous_state": previous_state}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"HEALTH {environment}/{service} set to {new_state} (was {previous_state})")
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', health_command + '# ---- main dispatch ----')

# 2. Update status to show health state per service
old_status_svc = '''        print(f"{svc_name}: {info['version']} (deployed at {iso_ts}) [{rep_count} replicas]")'''

new_status_svc = '''        hf_path = f"/app/.pipeline/health/{environment}.json"
        hf_data = {}
        if os.path.isfile(hf_path):
            with open(hf_path) as hfr:
                hf_data = json.load(hfr)
        hf_entry = hf_data.get(svc_name, {})
        if hf_entry.get("state_snapshot") == current_svc_state:
            hf_state = hf_entry.get("state", "healthy")
        else:
            hf_state = "healthy"
        print(f"{svc_name}: {info['version']} (deployed at {iso_ts}) [{rep_count} replicas] [{hf_state.upper()}]")'''

content = content.replace(old_status_svc, new_status_svc)

# 3. Update history to handle HEALTH events
old_history = '''    elif action == "SCALE":
        replicas = event.get("replicas", 1)
        previous = event.get("previous", 1)
        print(f"{iso_ts} SCALE {service} from {previous} to {replicas} replicas")'''

new_history = '''    elif action == "SCALE":
        replicas = event.get("replicas", 1)
        previous = event.get("previous", 1)
        print(f"{iso_ts} SCALE {service} from {previous} to {replicas} replicas")
    elif action == "HEALTH":
        state_val = event.get("state", "healthy")
        prev_state = event.get("previous_state", "healthy")
        print(f"{iso_ts} HEALTH {service} {prev_state} -> {state_val}")'''

content = content.replace(old_history, new_history)

# 4. Update dispatch to include health
old_dispatch = '''    scale) cmd_scale "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''    scale) cmd_scale "$@" ;;
    health) cmd_health "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

# 5. Add health check to scale set (single service) — block scale-up on unhealthy
old_scale_set = '''    previous = rep_info.get("count", 1)
else:
    previous = 1

replicas[service] = {"count": count, "state_snapshot": current_state}'''

new_scale_set = '''    previous = rep_info.get("count", 1)
else:
    previous = 1

health_file = f"/app/.pipeline/health/{environment}.json"
if os.path.isfile(health_file):
    with open(health_file) as hf:
        hdata = json.load(hf)
    svc_h = hdata.get(service, {})
    if svc_h.get("state_snapshot") == current_state:
        h_state = svc_h.get("state", "healthy")
    else:
        h_state = "healthy"
    if h_state == "unhealthy" and count > previous:
        print(f"ERROR: cannot scale up unhealthy service '{service}' in {environment}")
        sys.exit(0)

replicas[service] = {"count": count, "state_snapshot": current_state}'''

content = content.replace(old_scale_set, new_scale_set)

# 6. Add health check to scale --all — block if any unhealthy service would scale up
old_scale_all = '''    with open(replicas_file) as rf:
        replicas = json.load(rf)

events_dir = "/app/.pipeline/events"'''

new_scale_all = '''    with open(replicas_file) as rf:
        replicas = json.load(rf)

health_file = f"/app/.pipeline/health/{environment}.json"
hdata = {}
if os.path.isfile(health_file):
    with open(health_file) as hf:
        hdata = json.load(hf)
for svc_name in sorted(services.keys()):
    svc_h = hdata.get(svc_name, {})
    current_state_h = services[svc_name]
    if svc_h.get("state_snapshot") == current_state_h:
        h_state = svc_h.get("state", "healthy")
    else:
        h_state = "healthy"
    if h_state == "unhealthy":
        rep_info_h = replicas.get(svc_name, {})
        if rep_info_h.get("state_snapshot") == current_state_h:
            prev_h = rep_info_h.get("count", 1)
        else:
            prev_h = 1
        if count > prev_h:
            print(f"ERROR: cannot scale up unhealthy service '{svc_name}' in {environment}")
            sys.exit(0)

events_dir = "/app/.pipeline/events"'''

content = content.replace(old_scale_all, new_scale_all)

# 7. Add health check to promote — block unhealthy source services
old_promote = '''for svc_name in order:
    src_info = source_state["services"][svc_name]
    tgt_info = target_state.get("services", {}).get(svc_name)
    src_version = src_info.get("version", "unknown")'''

new_promote = '''for svc_name in order:
    src_info = source_state["services"][svc_name]

    health_file = f"/app/.pipeline/health/{source_env}.json"
    if os.path.isfile(health_file):
        with open(health_file) as hf:
            hdata = json.load(hf)
        svc_h = hdata.get(svc_name, {})
        if svc_h.get("state_snapshot") == src_info:
            h_state = svc_h.get("state", "healthy")
        else:
            h_state = "healthy"
        if h_state == "unhealthy":
            print(f"ERROR: cannot promote unhealthy service '{svc_name}' from {source_env}")
            sys.exit(0)

    tgt_info = target_state.get("services", {}).get(svc_name)
    src_version = src_info.get("version", "unknown")'''

content = content.replace(old_promote, new_promote)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
