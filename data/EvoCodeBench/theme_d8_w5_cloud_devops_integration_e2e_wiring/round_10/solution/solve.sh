#!/usr/bin/env bash
set -euo pipefail

# Round 10: Environment Cloning
# Changes:
# - clone command: pipeline.sh clone <source_env> <target_env_name> [--max-replicas N]
# - copies state, replicas, bounds, health, config, quotas from source to target
# - does NOT copy locks, events, snapshots
# - adds environment to pipeline.yaml
# - CLONE event in target env's event log
# - history display: <ts> CLONE from <source_env>
# - lock enforcement: blocked if source locked
# - validation order: source exists -> target doesn't exist -> source not locked -> valid --max-replicas

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_clone before main dispatch
clone_command = '''# ---- clone ----

cmd_clone() {
    ensure_manifest

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh clone <source_env> <target_env_name> [--max-replicas N]"
        exit 1
    fi

    local source_env="$1"
    local target_env="$2"
    shift 2

    local max_replicas=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --max-replicas)
                shift
                if [[ $# -lt 1 ]]; then
                    echo "ERROR: --max-replicas requires a value"
                    exit 1
                fi
                max_replicas="$1"
                shift
                ;;
            *) echo "ERROR: unknown option '$1'"; exit 1 ;;
        esac
    done

    python3 - "$source_env" "$target_env" "$max_replicas" << 'PYEOF'
import yaml, sys, json, os, time, shutil
from datetime import datetime, timezone

source_env = sys.argv[1]
target_env = sys.argv[2]
max_replicas_arg = sys.argv[3]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})

# Validation 1: source exists
if source_env not in environments:
    print(f"ERROR: unknown environment '{source_env}'")
    sys.exit(0)

# Validation 2: target does NOT exist
if target_env in environments:
    print(f"ERROR: environment '{target_env}' already exists")
    sys.exit(0)

state_markers = [
    f"/app/.pipeline/state/{target_env}.json",
    f"/app/.pipeline/replicas/{target_env}.json",
    f"/app/.pipeline/bounds/{target_env}.json",
    f"/app/.pipeline/health/{target_env}.json",
    f"/app/.pipeline/config/{target_env}.json",
    f"/app/.pipeline/quotas/{target_env}.json",
    f"/app/.pipeline/locks/{target_env}.json",
    f"/app/.pipeline/events/{target_env}.jsonl",
    f"/app/.pipeline/snapshots/{target_env}",
]
if any(os.path.exists(path) for path in state_markers):
    print(f"ERROR: environment '{target_env}' already exists")
    sys.exit(0)

# Validation 3: source not locked
lock_file = f"/app/.pipeline/locks/{source_env}.json"
if os.path.isfile(lock_file):
    with open(lock_file) as lf:
        lock_data = json.load(lf)
    reason = lock_data.get("reason", "no reason")
    print(f"ERROR: {source_env} is locked ({reason})")
    sys.exit(0)

# Validation 4: --max-replicas valid
source_config = environments[source_env]
if max_replicas_arg:
    try:
        mr = int(max_replicas_arg)
        if mr < 1:
            raise ValueError()
    except ValueError:
        print(f"ERROR: invalid max-replicas '{max_replicas_arg}'")
        sys.exit(0)
    max_replicas = mr
else:
    max_replicas = source_config.get("max_replicas", 3)

# Copy state files
dirs_to_copy = ["state", "replicas", "bounds", "health", "config", "quotas"]
for d in dirs_to_copy:
    src_file = f"/app/.pipeline/{d}/{source_env}.json"
    if os.path.isfile(src_file):
        tgt_dir = f"/app/.pipeline/{d}"
        os.makedirs(tgt_dir, exist_ok=True)
        tgt_file = f"{tgt_dir}/{target_env}.json"
        shutil.copy2(src_file, tgt_file)

# Count services
state_file = f"/app/.pipeline/state/{target_env}.json"
num_services = 0
if os.path.isfile(state_file):
    with open(state_file) as sf:
        st = json.load(sf)
    num_services = len(st.get("services", {}))

# Add environment to pipeline.yaml
source_port = source_config.get("health_check_port", 8080)
new_env = {
    "deploy_target": f"/deployments/{target_env}",
    "health_check_port": source_port,
    "max_replicas": max_replicas
}
data["environments"][target_env] = new_env
with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False)

# Write CLONE event to target events
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{target_env}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "CLONE", "service": "-", "version": "-", "source": source_env}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"CLONE {source_env} -> {target_env} ({num_services} services)")
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', clone_command + '# ---- main dispatch ----')

# 2. Update dispatch to include clone
old_dispatch = '''    quota) cmd_quota "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''    quota) cmd_quota "$@" ;;
    clone) cmd_clone "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

# 3. Update history to handle CLONE events
old_history = '''    elif action == "QUOTA_REMOVE":
        resource = event.get("resource", "")
        print(f"{iso_ts} QUOTA_REMOVE {resource}")'''

new_history = '''    elif action == "QUOTA_REMOVE":
        resource = event.get("resource", "")
        print(f"{iso_ts} QUOTA_REMOVE {resource}")
    elif action == "CLONE":
        source = event.get("source", "")
        print(f"{iso_ts} CLONE from {source}")'''

content = content.replace(old_history, new_history)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
