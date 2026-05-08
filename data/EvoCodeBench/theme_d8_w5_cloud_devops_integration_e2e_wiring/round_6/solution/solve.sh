#!/usr/bin/env bash
set -euo pipefail

# Round 6: Environment config management
# Changes:
# - config set/get/list/diff subcommands
# - lock enforcement on config set
# - CONFIG_SET history events
# - status shows config count

python3 << 'SOLVE_SCRIPT_END'
import re

with open("/app/pipeline.sh") as f:
    content = f.read()

# 1. Add cmd_config before main dispatch
config_command = '''# ---- config ----

cmd_config() {
    ensure_manifest

    local subcmd="${1:-}"
    if [[ -z "$subcmd" ]]; then
        echo "ERROR: usage: pipeline.sh config <set|get|list|diff> ..."
        exit 1
    fi
    shift

    case "$subcmd" in
        set) cmd_config_set "$@" ;;
        get) cmd_config_get "$@" ;;
        list) cmd_config_list "$@" ;;
        diff) cmd_config_diff "$@" ;;
        delete) cmd_config_delete "$@" ;;
        export) cmd_config_export "$@" ;;
        import) cmd_config_import "$@" ;;
        *) echo "ERROR: unknown config subcommand '$subcmd'"; exit 1 ;;
    esac
}

cmd_config_set() {
    if [[ $# -lt 3 ]]; then
        echo "ERROR: usage: pipeline.sh config set <environment> <KEY> <VALUE>"
        exit 1
    fi

    local environment="$1"
    local key="$2"
    shift 2
    local value="$*"

    if ! [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        echo "ERROR: invalid key '$key'"
        exit 1
    fi

    check_lock "$environment"

    python3 - "$environment" "$key" "$value" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
key = sys.argv[2]
value = sys.argv[3]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

config_dir = "/app/.pipeline/config"
os.makedirs(config_dir, exist_ok=True)
config_file = f"{config_dir}/{environment}.json"

config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

config[key] = value

with open(config_file, "w") as cf:
    json.dump(config, cf)

# Write CONFIG_SET event
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "CONFIG_SET", "service": "-", "version": "-", "key": key, "value": value}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"CONFIG {environment}: {key}={value}")
PYEOF
}

cmd_config_get() {
    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh config get <environment> <KEY>"
        exit 1
    fi

    local environment="$1"
    local key="$2"

    python3 - "$environment" "$key" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
key = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

config_file = f"/app/.pipeline/config/{environment}.json"
config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

if key not in config:
    print(f"ERROR: key '{key}' not found in {environment}")
    sys.exit(0)

print(config[key])
PYEOF
}

cmd_config_list() {
    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh config list <environment>"
        exit 1
    fi

    local environment="$1"

    python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

config_file = f"/app/.pipeline/config/{environment}.json"
config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

for k in sorted(config.keys()):
    print(f"{k}={config[k]}")
PYEOF
}

cmd_config_diff() {
    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh config diff <env1> <env2>"
        exit 1
    fi

    local env1="$1"
    local env2="$2"

    python3 - "$env1" "$env2" << 'PYEOF'
import yaml, sys, json, os

env1 = sys.argv[1]
env2 = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if env1 not in environments:
    print(f"ERROR: unknown environment '{env1}'")
    sys.exit(0)
if env2 not in environments:
    print(f"ERROR: unknown environment '{env2}'")
    sys.exit(0)

config1 = {}
config2 = {}
config_file1 = f"/app/.pipeline/config/{env1}.json"
config_file2 = f"/app/.pipeline/config/{env2}.json"
if os.path.isfile(config_file1):
    with open(config_file1) as cf:
        config1 = json.load(cf)
if os.path.isfile(config_file2):
    with open(config_file2) as cf:
        config2 = json.load(cf)

all_keys = sorted(set(list(config1.keys()) + list(config2.keys())))

for k in all_keys:
    if k in config1 and k not in config2:
        print(f"+ {k}={config1[k]} (only in {env1})")
    elif k not in config1 and k in config2:
        print(f"- {k}={config2[k]} (only in {env2})")
    elif config1[k] != config2[k]:
        print(f"~ {k}: {config1[k]} -> {config2[k]}")
PYEOF
}

cmd_config_delete() {
    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh config delete <environment> <KEY>"
        exit 1
    fi

    local environment="$1"
    local key="$2"

    if ! [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        echo "ERROR: invalid key '$key'"
        exit 1
    fi

    check_lock "$environment"

    python3 - "$environment" "$key" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
key = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

config_dir = "/app/.pipeline/config"
config_file = f"{config_dir}/{environment}.json"

config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

if key not in config:
    print(f"ERROR: key '{key}' not found in {environment}")
    sys.exit(0)

del config[key]

with open(config_file, "w") as cf:
    json.dump(config, cf)

# Write CONFIG_DELETE event
events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"
now_unix = int(time.time())
ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "CONFIG_DELETE", "service": "-", "version": "-", "key": key}
with open(events_file, "a") as ef:
    ef.write(json.dumps(event) + "\\n")

print(f"CONFIG {environment}: deleted {key}")
PYEOF
}

cmd_config_export() {
    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh config export <environment>"
        exit 1
    fi

    local environment="$1"

    python3 - "$environment" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

config_file = f"/app/.pipeline/config/{environment}.json"
config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

print(json.dumps(dict(sorted(config.items()))))
PYEOF
}

cmd_config_import() {
    if [[ $# -lt 1 ]]; then
        echo "ERROR: usage: pipeline.sh config import <environment>"
        exit 1
    fi

    local environment="$1"

    check_lock "$environment"

    local json_input
    json_input=$(cat)

    python3 - "$environment" "$json_input" << 'PYEOF'
import yaml, sys, json, os, re, time
from datetime import datetime, timezone

environment = sys.argv[1]
json_input = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})
if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

try:
    import_data = json.loads(json_input)
except json.JSONDecodeError:
    print("ERROR: invalid JSON")
    sys.exit(0)

if not isinstance(import_data, dict):
    print("ERROR: imported config must be a JSON object")
    sys.exit(0)

key_pattern = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*$')
for k in sorted(import_data.keys()):
    if not key_pattern.match(k):
        print(f"ERROR: invalid key '{k}'")
        sys.exit(0)
    if not isinstance(import_data[k], str):
        print(f"ERROR: value for key '{k}' must be a string")
        sys.exit(0)

config_dir = "/app/.pipeline/config"
os.makedirs(config_dir, exist_ok=True)
config_file = f"{config_dir}/{environment}.json"

config = {}
if os.path.isfile(config_file):
    with open(config_file) as cf:
        config = json.load(cf)

events_dir = "/app/.pipeline/events"
os.makedirs(events_dir, exist_ok=True)
events_file = f"{events_dir}/{environment}.jsonl"

for k in sorted(import_data.keys()):
    v = import_data[k]
    config[k] = v
    now_unix = int(time.time())
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    event = {"timestamp": now_unix, "iso_timestamp": ts, "action": "CONFIG_SET", "service": "-", "version": "-", "key": k, "value": v}
    with open(events_file, "a") as ef:
        ef.write(json.dumps(event) + "\\n")
    print(f"CONFIG {environment}: {k}={v}")

with open(config_file, "w") as cf:
    json.dump(config, cf)
PYEOF
}

'''

content = content.replace('# ---- main dispatch ----', config_command + '# ---- main dispatch ----')

# 2. Update cmd_status to show config count
old_status_lock = '''    lock_file = f"/app/.pipeline/locks/{environment}.json"
    if os.path.isfile(lock_file):
        with open(lock_file) as lf:
            lock_data = json.load(lf)
        print(f"[LOCKED: {lock_data[\'reason\']}]")
    for svc_name in sorted(state.get("services", {}).keys()):'''

new_status_lock = '''    lock_file = f"/app/.pipeline/locks/{environment}.json"
    if os.path.isfile(lock_file):
        with open(lock_file) as lf:
            lock_data = json.load(lf)
        print(f"[LOCKED: {lock_data[\'reason\']}]")
    config_file = f"/app/.pipeline/config/{environment}.json"
    if os.path.isfile(config_file):
        with open(config_file) as cf:
            cfg = json.load(cf)
        if cfg:
            print(f"Config: {len(cfg)} variables")
    for svc_name in sorted(state.get("services", {}).keys()):'''

content = content.replace(old_status_lock, new_status_lock)

# 3. Update history to handle CONFIG_SET events
old_history = '''    if action == "LOCK":
        reason = event.get("reason", "")
        print(f"{iso_ts} LOCK {reason}")
    elif action == "UNLOCK":
        print(f"{iso_ts} UNLOCK")'''

new_history = '''    if action == "LOCK":
        reason = event.get("reason", "")
        print(f"{iso_ts} LOCK {reason}")
    elif action == "UNLOCK":
        print(f"{iso_ts} UNLOCK")
    elif action == "CONFIG_SET":
        key = event.get("key", "")
        value = event.get("value", "")
        print(f"{iso_ts} CONFIG_SET {key}={value}")
    elif action == "CONFIG_DELETE":
        key = event.get("key", "")
        print(f"{iso_ts} CONFIG_DELETE {key}")'''

content = content.replace(old_history, new_history)

# 4. Update dispatch to include config
old_dispatch = '''    lock) cmd_lock "$@" ;;
    unlock) cmd_unlock "$@" ;;
    *) echo "ERROR: unknown command \'$command\'"; exit 1 ;;
esac'''

new_dispatch = '''    lock) cmd_lock "$@" ;;
    unlock) cmd_unlock "$@" ;;
    config) cmd_config "$@" ;;
    *) echo "ERROR: unknown command \'$command\'"; exit 1 ;;
esac'''

content = content.replace(old_dispatch, new_dispatch)

with open("/app/pipeline.sh", "w") as f:
    f.write(content)

SOLVE_SCRIPT_END

chmod +x /app/pipeline.sh
