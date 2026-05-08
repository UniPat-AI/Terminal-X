#!/usr/bin/env bash
set -euo pipefail

# Round 5: Environment locking
# Changes:
# - lock/unlock commands (extension)
# - lock enforcement on deploy, promote, rollback, restore
# - lock status in status detail view
# - lock --list to show all locks

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Insert check_lock helper function before cmd_deploy
check_lock_fn = '''# ---- lock check helper ----

check_lock() {
    local env="$1"
    local lock_file="/app/.pipeline/locks/${env}.json"
    if [[ -f "$lock_file" ]]; then
        local reason
        reason=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['reason'])" "$lock_file")
        echo "ERROR: ${env} is locked (${reason})"
        exit 1
    fi
}

'''

content = content.replace('# ---- deploy ----', check_lock_fn + '# ---- deploy ----')

# 2. Add lock check to cmd_deploy (before python3 call)
content = content.replace(
    '    python3 - "$environment" "$target_service" "$dry_run" << \'PYEOF\'',
    '    check_lock "$environment"\n\n    python3 - "$environment" "$target_service" "$dry_run" << \'PYEOF\'',
    1
)

# 3. Add lock check to cmd_promote (target env only)
content = content.replace(
    '    python3 - "$source_env" "$target_env" "$target_service" "$dry_run" "$force" << \'PYEOF\'',
    '    check_lock "$target_env"\n\n    python3 - "$source_env" "$target_env" "$target_service" "$dry_run" "$force" << \'PYEOF\'',
    1
)

# 4. Add lock check to cmd_rollback
content = content.replace(
    '    python3 - "$environment" "$service_name" "$to_version" << \'PYEOF\'',
    '    check_lock "$environment"\n\n    python3 - "$environment" "$service_name" "$to_version" << \'PYEOF\'',
    1
)

# 5. Add lock check to cmd_restore
content = content.replace(
    '    python3 - "$environment" "$snapshot_id" << \'PYEOF\'',
    '    check_lock "$environment"\n\n    python3 - "$environment" "$snapshot_id" << \'PYEOF\'',
    1
)

# 6. Update cmd_status detail view to show lock status
old_status_detail = '''    for svc_name in sorted(state.get("services", {}).keys()):
        info = state["services"][svc_name]
        iso_ts = info.get("iso_timestamp", datetime.fromtimestamp(info["timestamp"], tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
        print(f"{svc_name}: {info[\'version\']} (deployed at {iso_ts})")'''

new_status_detail = '''    lock_file = f"/app/.pipeline/locks/{environment}.json"
    if os.path.isfile(lock_file):
        with open(lock_file) as lf:
            lock_data = json.load(lf)
        print(f"[LOCKED: {lock_data[\'reason\']}]")
    for svc_name in sorted(state.get("services", {}).keys()):
        info = state["services"][svc_name]
        iso_ts = info.get("iso_timestamp", datetime.fromtimestamp(info["timestamp"], tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
        print(f"{svc_name}: {info[\'version\']} (deployed at {iso_ts})")'''

content = content.replace(old_status_detail, new_status_detail)

# 7. Add cmd_lock and cmd_unlock before main dispatch
lock_commands = '''# ---- lock ----

cmd_lock() {
    ensure_manifest

    if [[ "${1:-}" == "--list" ]]; then
        python3 << 'PYEOF'
import os, json, sys

locks_dir = "/app/.pipeline/locks"
if not os.path.isdir(locks_dir):
    sys.exit(0)

entries = []
for fname in sorted(os.listdir(locks_dir)):
    if fname.endswith(".json"):
        env_name = fname[:-5]
        with open(f"{locks_dir}/{fname}") as lf:
            lock_data = json.load(lf)
        entries.append((env_name, lock_data))

for env_name, lock_data in entries:
    reason = lock_data.get("reason", "manual lock")
    locked_since = lock_data.get("locked_since", "unknown")
    print(f"{env_name}: {reason} (locked since {locked_since})")
PYEOF
        return
    fi

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh lock <environment> [--reason REASON]"
        exit 1
    fi

    local environment="$1"; shift
    local reason="manual lock"

    if [[ "${1:-}" == "--reason" ]]; then
        shift
        reason="$*"
    fi

    python3 - "$environment" "$reason" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
reason = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment {environment}")
    sys.exit(0)

locks_dir = "/app/.pipeline/locks"
os.makedirs(locks_dir, exist_ok=True)

lock_file = f"{locks_dir}/{environment}.json"
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
lock_data = {"reason": reason, "locked_since": ts}

with open(lock_file, "w") as lf:
    json.dump(lock_data, lf)

# Write LOCK event to history
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "LOCK", "service": "-", "version": "-", "reason": reason}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"LOCKED {environment}: {reason}")
PYEOF
}

# ---- unlock ----

cmd_unlock() {
    ensure_manifest

    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh unlock <environment>"
        exit 1
    fi

    local environment="$1"

    python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment {environment}")
    sys.exit(0)

lock_file = f"/app/.pipeline/locks/{environment}.json"
if os.path.isfile(lock_file):
    os.remove(lock_file)

# Write UNLOCK event to history
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "UNLOCK", "service": "-", "version": "-"}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"UNLOCKED {environment}")
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', lock_commands + '# ---- main dispatch ----')

# 8. Update cmd_history to handle LOCK/UNLOCK events
old_history_print = '''    if action == "PROMOTE":
        source_env = event.get("source_env", "unknown")
        forced = event.get("forced", False)
        suffix = " (forced)" if forced else ""
        print(f"{iso_ts} {action} {service} {version} from {source_env}{suffix}")
    elif action == "RESTORE":
        snap_id = event.get("snapshot_id", "?")
        print(f"{iso_ts} {action} {service} {version} from snapshot #{snap_id}")
    else:
        print(f"{iso_ts} {action} {service} {version}")'''

new_history_print = '''    if action == "LOCK":
        reason = event.get("reason", "")
        print(f"{iso_ts} LOCK {reason}")
    elif action == "UNLOCK":
        print(f"{iso_ts} UNLOCK")
    elif action == "PROMOTE":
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

# 9. Update dispatch to include lock and unlock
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
    snapshot) cmd_snapshot "$@" ;;
    restore) cmd_restore "$@" ;;
    *) echo "ERROR: unknown command \'$command\'"; exit 1 ;;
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
    lock) cmd_lock "$@" ;;
    unlock) cmd_unlock "$@" ;;
    *) echo "ERROR: unknown command \'$command\'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
