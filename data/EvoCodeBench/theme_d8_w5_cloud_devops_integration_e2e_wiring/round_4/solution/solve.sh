#!/usr/bin/env bash
set -euo pipefail

# Round 4: Fix rollback to restore previous version + snapshot/restore commands
# Changes:
# - rollback now restores previous version from event history (correction)
# - rollback --to-version flag (extension)
# - snapshot command (extension)
# - restore command (extension)
# - history shows RESTORE events (extension)

# Read current pipeline.sh and apply patches via Python
python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Replace cmd_rollback function
old_rollback = '''# ---- rollback ----

cmd_rollback() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh rollback <environment> <service_name>"
        exit 1
    fi

    local environment="$1"
    local service_name="$2"

    python3 - "$environment" "$service_name" << 'PYEOF'
import json, sys, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service_name = sys.argv[2]

state_path = f"/app/.pipeline/state/{environment}.json"
deploy_path = f"/app/.pipeline/deploys/{environment}/{service_name}.json"
events_path = f"/app/.pipeline/events/{environment}.jsonl"

if not os.path.isfile(state_path):
    print(f"ROLLBACK {service_name} from {environment} FAIL: not deployed")
    sys.exit(0)

with open(state_path) as sf:
    state = json.load(sf)

if service_name not in state.get("services", {}):
    print(f"ROLLBACK {service_name} from {environment} FAIL: not deployed")
    sys.exit(0)

del state["services"][service_name]
with open(state_path, "w") as sf:
    json.dump(state, sf, indent=2)

if os.path.isfile(deploy_path):
    os.remove(deploy_path)

ts = int(time.time())
iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
os.makedirs(os.path.dirname(events_path), exist_ok=True)
with open(events_path, "a") as ef:
    event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "ROLLBACK", "service": service_name, "version": "-"}
    ef.write(json.dumps(event) + "\\n")

print(f"ROLLBACK {service_name} from {environment} OK")
PYEOF
}'''

new_rollback = '''# ---- rollback ----

cmd_rollback() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh rollback <environment> <service_name> [--to-version <version>]"
        exit 1
    fi

    local environment="$1"
    local service_name="$2"
    shift 2
    local to_version=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --to-version) to_version="$2"; shift 2 ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$environment" "$service_name" "$to_version" << 'PYEOF'
import json, sys, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
service_name = sys.argv[2]
to_version = sys.argv[3] if sys.argv[3] else None

state_path = f"/app/.pipeline/state/{environment}.json"
deploy_path = f"/app/.pipeline/deploys/{environment}/{service_name}.json"
events_path = f"/app/.pipeline/events/{environment}.jsonl"

if not os.path.isfile(state_path):
    print(f"ROLLBACK {service_name} from {environment} FAIL: not deployed")
    sys.exit(0)

with open(state_path) as sf:
    state = json.load(sf)

if service_name not in state.get("services", {}):
    print(f"ROLLBACK {service_name} from {environment} FAIL: not deployed")
    sys.exit(0)

current_version = state["services"][service_name].get("version", "unknown")

events = []
if os.path.isfile(events_path):
    with open(events_path) as ef:
        for line in ef:
            line = line.strip()
            if line:
                events.append(json.loads(line))

if to_version:
    found = False
    for ev in events:
        if ev.get("service") == service_name and ev.get("action") != "ROLLBACK" and ev.get("version") == to_version:
            found = True
            break
    if not found:
        print(f"ERROR: version not found in history for {service_name}")
        sys.exit(0)
    state["services"][service_name] = {
        "version": to_version,
        "timestamp": int(time.time()),
        "iso_timestamp": datetime.fromtimestamp(int(time.time()), tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    }
    with open(state_path, "w") as sf:
        json.dump(state, sf, indent=2)
    ts = int(time.time())
    iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with open(events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "ROLLBACK", "service": service_name, "version": to_version}
        ef.write(json.dumps(event) + "\\n")
    print(f"ROLLBACK {service_name} from {environment}: {current_version} -> {to_version}")
    sys.exit(0)

svc_events = [e for e in events if e.get("service") == service_name and e.get("action") != "ROLLBACK"]
if len(svc_events) >= 2:
    previous = svc_events[-2]
    prev_version = previous.get("version", "unknown")
    state["services"][service_name] = {
        "version": prev_version,
        "timestamp": int(time.time()),
        "iso_timestamp": datetime.fromtimestamp(int(time.time()), tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    }
    with open(state_path, "w") as sf:
        json.dump(state, sf, indent=2)
    ts = int(time.time())
    iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with open(events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "ROLLBACK", "service": service_name, "version": prev_version}
        ef.write(json.dumps(event) + "\\n")
    print(f"ROLLBACK {service_name} from {environment}: {current_version} -> {prev_version}")
else:
    del state["services"][service_name]
    with open(state_path, "w") as sf:
        json.dump(state, sf, indent=2)
    if os.path.isfile(deploy_path):
        os.remove(deploy_path)
    ts = int(time.time())
    iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with open(events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "ROLLBACK", "service": service_name, "version": "-"}
        ef.write(json.dumps(event) + "\\n")
    print(f"ROLLBACK {service_name} from {environment}: {current_version} -> (removed)")
PYEOF
}'''

content = content.replace(old_rollback, new_rollback)

# 2. Add snapshot command before main dispatch
snapshot_cmd = '''# ---- snapshot ----

cmd_snapshot() {
    ensure_manifest
    ensure_pipeline_dir

    local list_mode=false
    local environment=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --list)
                list_mode=true; shift
                if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
                    environment="$1"; shift
                fi
                ;;
            *)
                if [ -z "$environment" ]; then
                    environment="$1"; shift
                else
                    echo "ERROR: unknown option $1"; exit 1
                fi
                ;;
        esac
    done

    if [ -z "$environment" ]; then
        echo "ERROR: environment argument required"
        exit 1
    fi

    python3 - "$environment" "$list_mode" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
list_mode = sys.argv[2] == "true"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})

if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

snapshots_path = f"/app/.pipeline/snapshots/{environment}.json"
os.makedirs(f"/app/.pipeline/snapshots", exist_ok=True)

if os.path.isfile(snapshots_path):
    with open(snapshots_path) as sf:
        snapshots = json.load(sf)
else:
    snapshots = []

if list_mode:
    for snap in snapshots:
        snap_id = snap["id"]
        iso_ts = snap["iso_timestamp"]
        n_services = len(snap["services"])
        print(f"#{snap_id} {iso_ts} ({n_services} services)")
    sys.exit(0)

state_path = f"/app/.pipeline/state/{environment}.json"
if os.path.isfile(state_path):
    with open(state_path) as sf:
        state = json.load(sf)
else:
    state = {"environment": environment, "services": {}}

ts = int(time.time())
iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

snap_id = len(snapshots) + 1
snapshot = {
    "id": snap_id,
    "timestamp": ts,
    "iso_timestamp": iso_ts,
    "environment": environment,
    "services": dict(state.get("services", {}))
}
snapshots.append(snapshot)

with open(snapshots_path, "w") as sf:
    json.dump(snapshots, sf, indent=2)

n_services = len(snapshot["services"])
print(f"SNAPSHOT {environment} #{snap_id} ({n_services} services)")
PYEOF
}

# ---- restore ----

cmd_restore() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh restore <environment> <snapshot_id>"
        exit 1
    fi

    local environment="$1"
    local snapshot_id="$2"

    python3 - "$environment" "$snapshot_id" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
snapshot_id = int(sys.argv[2])

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})

if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

snapshots_path = f"/app/.pipeline/snapshots/{environment}.json"
if not os.path.isfile(snapshots_path):
    print(f"ERROR: no snapshots for '{environment}'")
    sys.exit(0)

with open(snapshots_path) as sf:
    snapshots = json.load(sf)

target_snap = None
for snap in snapshots:
    if snap["id"] == snapshot_id:
        target_snap = snap
        break

if not target_snap:
    print(f"ERROR: snapshot #{snapshot_id} not found for '{environment}'")
    sys.exit(0)

state_path = f"/app/.pipeline/state/{environment}.json"
events_path = f"/app/.pipeline/events/{environment}.jsonl"
os.makedirs(os.path.dirname(state_path), exist_ok=True)
os.makedirs(os.path.dirname(events_path), exist_ok=True)

ts = int(time.time())
iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

new_state = {
    "environment": environment,
    "services": {}
}

for svc_name in sorted(target_snap["services"].keys()):
    svc_info = target_snap["services"][svc_name]
    new_state["services"][svc_name] = {
        "version": svc_info["version"],
        "timestamp": ts,
        "iso_timestamp": iso_ts
    }
    with open(events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "RESTORE", "service": svc_name, "version": svc_info["version"], "snapshot_id": snapshot_id}
        ef.write(json.dumps(event) + "\\n")
    print(f"RESTORE {svc_name} -> {environment} ({svc_info['version']})")

with open(state_path, "w") as sf:
    json.dump(new_state, sf, indent=2)

print(f"Restored {len(target_snap['services'])} services from snapshot #{snapshot_id}")
PYEOF
}'''

# Insert before the main dispatch section
content = content.replace('# ---- main dispatch ----', snapshot_cmd + '\n\n# ---- main dispatch ----')

# 3. Update history to show RESTORE events
old_history_print = '''for event in events:
    iso_ts = event.get("iso_timestamp", "unknown")
    action = event.get("action", "unknown")
    service = event.get("service", "unknown")
    version = event.get("version", "-")
    if action == "PROMOTE":
        source_env = event.get("source_env", "unknown")
        forced = event.get("forced", False)
        suffix = " (forced)" if forced else ""
        print(f"{iso_ts} {action} {service} {version} from {source_env}{suffix}")
    else:
        print(f"{iso_ts} {action} {service} {version}")'''

new_history_print = '''for event in events:
    iso_ts = event.get("iso_timestamp", "unknown")
    action = event.get("action", "unknown")
    service = event.get("service", "unknown")
    version = event.get("version", "-")
    if action == "PROMOTE":
        source_env = event.get("source_env", "unknown")
        forced = event.get("forced", False)
        suffix = " (forced)" if forced else ""
        print(f"{iso_ts} {action} {service} {version} from {source_env}{suffix}")
    elif action == "RESTORE":
        snap_id = event.get("snapshot_id", "?")
        print(f"{iso_ts} {action} {service} {version} from snapshot #{snap_id}")
    else:
        print(f"{iso_ts} {action} {service} {version}")'''

content = content.replace(old_history_print, new_history_print)

# 4. Update dispatch to include snapshot and restore
old_dispatch = '''case "$command" in
    validate) cmd_validate ;;
    order) cmd_order ;;
    build) cmd_build "$@" ;;
    test) cmd_test "$@" ;;
    deploy) cmd_deploy "$@" ;;
    status) cmd_status "$@" ;;
    rollback) cmd_rollback "$@" ;;
    graph) cmd_graph "$@" ;;
    promote) cmd_promote "$@" ;;
    diff) cmd_diff "$@" ;;
    history) cmd_history "$@" ;;
    bump) cmd_bump "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

new_dispatch = '''case "$command" in
    validate) cmd_validate ;;
    order) cmd_order ;;
    build) cmd_build "$@" ;;
    test) cmd_test "$@" ;;
    deploy) cmd_deploy "$@" ;;
    status) cmd_status "$@" ;;
    rollback) cmd_rollback "$@" ;;
    graph) cmd_graph "$@" ;;
    promote) cmd_promote "$@" ;;
    diff) cmd_diff "$@" ;;
    history) cmd_history "$@" ;;
    bump) cmd_bump "$@" ;;
    snapshot) cmd_snapshot "$@" ;;
    restore) cmd_restore "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
