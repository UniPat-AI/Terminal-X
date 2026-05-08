#!/usr/bin/env bash
set -euo pipefail

# Round 7: Service replica scaling
# Changes:
# - scale set/get/list subcommands
# - scale --all batch scaling
# - lock enforcement on scale set
# - SCALE history events with previous count
# - status shows replica count per service
# - deploy/rollback/promote reset replicas to 1 (via version comparison)

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_scale before main dispatch
scale_command = '''# ---- scale ----

cmd_scale() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh scale <environment> [<service> [<count>]]"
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

replicas_file = f"/app/.pipeline/replicas/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

for svc_name in sorted(state.get("services", {}).keys()):
    svc_state = state["services"][svc_name]
    rep_info = replicas.get(svc_name, {})
    if rep_info.get("state_snapshot") == svc_state:
        count = rep_info.get("count", 1)
    else:
        count = 1
    print(f"{svc_name}: {count} replicas")
PYEOF
        return
    fi

    # Check for --all flag
    if [[ "$1" == "--all" ]]; then
        shift
        if [[ $# -lt 1 ]]; then
            echo "ERROR: usage: pipeline.sh scale <environment> --all <count>"
            exit 1
        fi
        local count="$1"
        check_lock "$environment"
        python3 - "$environment" "$count" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
count_str = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

try:
    count = int(count_str)
    if count < 1:
        raise ValueError()
except ValueError:
    print(f"ERROR: invalid replica count '{count_str}'")
    sys.exit(0)

max_replicas = environments[environment].get("max_replicas", 999)
if count > max_replicas:
    print(f"ERROR: {count} exceeds max_replicas ({max_replicas}) for {environment}")
    sys.exit(0)

state_file = f"/app/.pipeline/state/{environment}.json"
if not os.path.isfile(state_file):
    print(f"ERROR: no services deployed in {environment}")
    sys.exit(0)

with open(state_file) as sf:
    state = json.load(sf)

services = state.get("services", {})
if not services:
    print(f"ERROR: no services deployed in {environment}")
    sys.exit(0)

# Pre-check: validate bounds for ALL services before applying any changes
bounds_file = f"/app/.pipeline/bounds/{environment}.json"
bounds = {}
if os.path.isfile(bounds_file):
    with open(bounds_file) as bf:
        bounds = json.load(bf)
for svc_name in sorted(services.keys()):
    if svc_name in bounds:
        b = bounds[svc_name]
        if count < b["min"] or count > b["max"]:
            print(f"ERROR: {count} violates bounds [{b['min']}..{b['max']}] for {svc_name} in {environment}")
            sys.exit(0)

replicas_dir = "/app/.pipeline/replicas"
os.makedirs(replicas_dir, exist_ok=True)
replicas_file = f"{replicas_dir}/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"

scaled_count = 0
for svc_name in sorted(services.keys()):
    current_state = services[svc_name]
    rep_info = replicas.get(svc_name, {})
    if rep_info.get("state_snapshot") == current_state:
        previous = rep_info.get("count", 1)
    else:
        previous = 1

    replicas[svc_name] = {"count": count, "state_snapshot": current_state}

    now_unix = int(time.time())
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "SCALE", "service": svc_name, "version": "-", "replicas": count, "previous": previous}
    with open(events_file, "a") as ef:
        ef.write(json.dumps(event) + "\\n")

    print(f"SCALED {environment}/{svc_name} to {count} replicas (was {previous})")
    scaled_count += 1

with open(replicas_file, "w") as rf:
    json.dump(replicas, rf)

print(f"Scaled {scaled_count} services to {count} replicas")
PYEOF
        return
    fi

    local service="$1"
    shift

    # Check for --bounds flag
    if [[ $# -ge 1 && "$1" == "--bounds" ]]; then
        shift
        if [[ $# -eq 0 ]]; then
            # Get bounds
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

bounds_file = f"/app/.pipeline/bounds/{environment}.json"
bounds = {}
if os.path.isfile(bounds_file):
    with open(bounds_file) as bf:
        bounds = json.load(bf)

if service in bounds:
    b = bounds[service]
    print(f"{service}: bounds [{b['min']}..{b['max']}]")
else:
    print(f"{service}: no bounds set")
PYEOF
            return
        fi

        # Set bounds
        local bounds_min="$1"
        local bounds_max="${2:-}"
        check_lock "$environment"
        python3 - "$environment" "$service" "$bounds_min" "$bounds_max" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service = sys.argv[2]
min_str = sys.argv[3]
max_str = sys.argv[4]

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

try:
    bmin = int(min_str)
    if bmin < 1:
        raise ValueError()
except ValueError:
    print("ERROR: invalid bounds: min must be >= 1")
    sys.exit(0)

try:
    bmax = int(max_str)
except ValueError:
    print("ERROR: invalid bounds: max must be a positive integer")
    sys.exit(0)

if bmax < bmin:
    print("ERROR: invalid bounds: max must be >= min")
    sys.exit(0)

env_max = environments[environment].get("max_replicas", 999)
if bmax > env_max:
    print(f"ERROR: invalid bounds: max ({bmax}) exceeds max_replicas ({env_max}) for {environment}")
    sys.exit(0)

# Store bounds
bounds_dir = "/app/.pipeline/bounds"
os.makedirs(bounds_dir, exist_ok=True)
bounds_file = f"{bounds_dir}/{environment}.json"
bounds = {}
if os.path.isfile(bounds_file):
    with open(bounds_file) as bf:
        bounds = json.load(bf)
bounds[service] = {"min": bmin, "max": bmax}
with open(bounds_file, "w") as bf:
    json.dump(bounds, bf)

print(f"BOUNDS {environment}/{service} set to [{bmin}..{bmax}]")

# Auto-adjust current replica count if needed
current_state = state["services"][service]
replicas_dir = "/app/.pipeline/replicas"
os.makedirs(replicas_dir, exist_ok=True)
replicas_file = f"{replicas_dir}/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

rep_info = replicas.get(service, {})
if rep_info.get("state_snapshot") == current_state:
    current_count = rep_info.get("count", 1)
else:
    current_count = 1

adjusted = None
if current_count < bmin:
    adjusted = bmin
elif current_count > bmax:
    adjusted = bmax

if adjusted is not None:
    previous = current_count
    replicas[service] = {"count": adjusted, "state_snapshot": current_state}
    with open(replicas_file, "w") as rf:
        json.dump(replicas, rf)

    events_dir = "/app/.pipeline/events"
    os.makedirs(events_dir, exist_ok=True)
    events_file = f"{events_dir}/{environment}.jsonl"
    now_unix = int(time.time())
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "SCALE", "service": service, "version": "-", "replicas": adjusted, "previous": previous}
    with open(events_file, "a") as ef:
        ef.write(json.dumps(event) + "\\n")

    print(f"SCALED {environment}/{service} to {adjusted} replicas (was {previous})")
PYEOF
        return
    fi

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

replicas_file = f"/app/.pipeline/replicas/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

rep_info = replicas.get(service, {})
if rep_info.get("state_snapshot") == current_state:
    count = rep_info.get("count", 1)
else:
    count = 1
print(f"{service}: {count} replicas")
PYEOF
        return
    fi

    local count="$1"

    check_lock "$environment"

    python3 - "$environment" "$service" "$count" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service = sys.argv[2]
count_str = sys.argv[3]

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

try:
    count = int(count_str)
    if count < 1:
        raise ValueError()
except ValueError:
    print(f"ERROR: invalid replica count '{count_str}'")
    sys.exit(0)

# Validation order per spec: env → service → valid integer → deployed → env max_replicas → service bounds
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

max_replicas = environments[environment].get("max_replicas", 999)
if count > max_replicas:
    print(f"ERROR: {count} exceeds max_replicas ({max_replicas}) for {environment}")
    sys.exit(0)

# Check service-level bounds
bounds_file = f"/app/.pipeline/bounds/{environment}.json"
bounds = {}
if os.path.isfile(bounds_file):
    with open(bounds_file) as bf:
        bounds = json.load(bf)
if service in bounds:
    b = bounds[service]
    if count < b["min"] or count > b["max"]:
        print(f"ERROR: {count} violates bounds [{b['min']}..{b['max']}] for {service} in {environment}")
        sys.exit(0)

replicas_dir = "/app/.pipeline/replicas"
os.makedirs(replicas_dir, exist_ok=True)
replicas_file = f"{replicas_dir}/{environment}.json"
replicas = {}
if os.path.isfile(replicas_file):
    with open(replicas_file) as rf:
        replicas = json.load(rf)

rep_info = replicas.get(service, {})
if rep_info.get("state_snapshot") == current_state:
    previous = rep_info.get("count", 1)
else:
    previous = 1

replicas[service] = {"count": count, "state_snapshot": current_state}

with open(replicas_file, "w") as rf:
    json.dump(replicas, rf)

# Write SCALE event
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "SCALE", "service": service, "version": "-", "replicas": count, "previous": previous}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"SCALED {environment}/{service} to {count} replicas (was {previous})")
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', scale_command + '# ---- main dispatch ----')

# 2. Update status to show replica count per service
old_status_svc = '''        print(f"{svc_name}: {info['version']} (deployed at {iso_ts})")'''

new_status_svc = '''        replicas_file = f"/app/.pipeline/replicas/{environment}.json"
        rep_data = {}
        if os.path.isfile(replicas_file):
            with open(replicas_file) as rf:
                rep_data = json.load(rf)
        current_svc_state = info
        rep_info = rep_data.get(svc_name, {})
        if rep_info.get("state_snapshot") == current_svc_state:
            rep_count = rep_info.get("count", 1)
        else:
            rep_count = 1
        print(f"{svc_name}: {info['version']} (deployed at {iso_ts}) [{rep_count} replicas]")'''

content = content.replace(old_status_svc, new_status_svc)

# 3. Update history to handle SCALE events with previous count
old_history = '''    elif action == "CONFIG_DELETE":
        key = event.get("key", "")
        print(f"{iso_ts} CONFIG_DELETE {key}")'''

new_history = '''    elif action == "CONFIG_DELETE":
        key = event.get("key", "")
        print(f"{iso_ts} CONFIG_DELETE {key}")
    elif action == "SCALE":
        replicas = event.get("replicas", 1)
        previous = event.get("previous", 1)
        print(f"{iso_ts} SCALE {service} from {previous} to {replicas} replicas")'''

content = content.replace(old_history, new_history)

# 4. Update dispatch to include scale
old_dispatch = '''    config) cmd_config "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''    config) cmd_config "$@" ;;
    scale) cmd_scale "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
