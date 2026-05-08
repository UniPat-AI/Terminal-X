#!/usr/bin/env bash
set -euo pipefail

cat > /app/pipeline.sh << 'SCRIPTEOF'
#!/usr/bin/env bash

MANIFEST="/app/pipeline.yaml"
PIPELINE_DIR="/app/.pipeline"

ensure_manifest() {
    if [ ! -f "$MANIFEST" ]; then
        echo "ERROR: manifest not found at $MANIFEST"
        exit 1
    fi
}

ensure_pipeline_dir() {
    mkdir -p "$PIPELINE_DIR"/{builds,tests,deploys,state}
}

# ---- validate ----

cmd_validate() {
    ensure_manifest
    python3 << 'PYEOF'
import yaml, sys

with open("/app/pipeline.yaml") as f:
    try:
        data = yaml.safe_load(f)
    except yaml.YAMLError as e:
        print(f"ERROR: YAML syntax error: {e}")
        sys.exit(0)

if not data or "services" not in data:
    print("ERROR: missing 'services' section")
    sys.exit(0)

if "environments" not in data:
    print("ERROR: missing 'environments' section")
    sys.exit(0)

services = data.get("services", {})
environments = data.get("environments", {})

required_svc_fields = ["path", "build_cmd", "test_cmd", "port", "depends_on", "health_endpoint"]
required_env_fields = ["deploy_target", "health_check_port", "max_replicas"]

for env_name, env_conf in environments.items():
    for field in required_env_fields:
        if field not in env_conf:
            print(f"ERROR: environment '{env_name}' missing required field '{field}'")
            sys.exit(0)

for svc_name, svc_conf in services.items():
    for field in required_svc_fields:
        if field not in svc_conf:
            print(f"ERROR: service '{svc_name}' missing required field '{field}'")
            sys.exit(0)

ports = {}
for svc_name, svc_conf in services.items():
    port = svc_conf["port"]
    if port in ports:
        print(f"ERROR: duplicate port {port} used by '{ports[port]}' and '{svc_name}'")
        sys.exit(0)
    ports[port] = svc_name

for svc_name, svc_conf in services.items():
    for dep in svc_conf.get("depends_on", []):
        if dep not in services:
            print(f"ERROR: service '{svc_name}' depends on undefined service '{dep}'")
            sys.exit(0)

def has_cycle(services):
    visited = set()
    rec_stack = set()
    def dfs(node):
        visited.add(node)
        rec_stack.add(node)
        for dep in services[node].get("depends_on", []):
            if dep not in visited:
                if dfs(dep):
                    return True
            elif dep in rec_stack:
                return True
        rec_stack.discard(node)
        return False
    for svc in services:
        if svc not in visited:
            if dfs(svc):
                return True
    return False

if has_cycle(services):
    print("ERROR: circular dependency detected")
    sys.exit(0)

print("VALID")
PYEOF
}

# ---- order ----

cmd_order() {
    ensure_manifest
    python3 << 'PYEOF'
import yaml, sys

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})

in_degree = {s: 0 for s in services}
dependents = {s: [] for s in services}

for svc_name, svc_conf in services.items():
    for dep in svc_conf.get("depends_on", []):
        dependents[dep].append(svc_name)
        in_degree[svc_name] += 1

queue = sorted([s for s in services if in_degree[s] == 0])
result = []

while queue:
    node = queue.pop(0)
    result.append(node)
    for dep in sorted(dependents[node]):
        in_degree[dep] -= 1
        if in_degree[dep] == 0:
            inserted = False
            for i, q in enumerate(queue):
                if dep < q:
                    queue.insert(i, dep)
                    inserted = True
                    break
            if not inserted:
                queue.append(dep)

for svc in result:
    print(svc)
PYEOF
}

# ---- build ----

cmd_build() {
    ensure_manifest
    ensure_pipeline_dir

    local target_service=""
    local parallel=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --service) target_service="$2"; shift 2 ;;
            --parallel) parallel=true; shift ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$target_service" "$parallel" << 'PYEOF'
import yaml, sys, json, os, time

target_service = sys.argv[1] if sys.argv[1] else None
parallel = sys.argv[2] == "true"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})

if target_service and target_service not in services:
    print(f"ERROR: unknown service '{target_service}'")
    sys.exit(0)

def get_deps(svc, services, visited=None):
    if visited is None:
        visited = set()
    if svc in visited:
        return visited
    visited.add(svc)
    for dep in services[svc].get("depends_on", []):
        get_deps(dep, services, visited)
    return visited

if target_service:
    to_build = get_deps(target_service, services)
else:
    to_build = set(services.keys())

in_degree = {s: 0 for s in to_build}
dependents = {s: [] for s in to_build}

for svc_name in to_build:
    for dep in services[svc_name].get("depends_on", []):
        if dep in to_build:
            dependents[dep].append(svc_name)
            in_degree[svc_name] += 1

if parallel:
    remaining = dict(in_degree)
    while remaining:
        wave = sorted([s for s in remaining if remaining[s] == 0])
        if not wave:
            break
        print(",".join(wave))
        for s in wave:
            del remaining[s]
            for dep in dependents.get(s, []):
                if dep in remaining:
                    remaining[dep] -= 1
else:
    queue = sorted([s for s in to_build if in_degree[s] == 0])
    order = []
    while queue:
        node = queue.pop(0)
        order.append(node)
        for dep in sorted(dependents.get(node, [])):
            in_degree[dep] -= 1
            if in_degree[dep] == 0:
                inserted = False
                for i, q in enumerate(queue):
                    if dep < q:
                        queue.insert(i, dep)
                        inserted = True
                        break
                if not inserted:
                    queue.append(dep)

    for svc_name in order:
        svc_conf = services[svc_name]
        svc_path = os.path.join("/app", svc_conf["path"])
        build_dir = os.path.join(svc_path, "build")

        if not os.path.isdir(svc_path):
            print(f"BUILD {svc_name} FAIL: service path does not exist")
            continue

        os.makedirs(build_dir, exist_ok=True)
        ts = int(time.time())
        artifact_path = os.path.join(build_dir, "artifact.txt")
        with open(artifact_path, "w") as af:
            af.write(f"{svc_name}:{ts}:built")

        build_record = {
            "service": svc_name,
            "status": "success",
            "timestamp": ts,
            "artifact": artifact_path
        }
        os.makedirs("/app/.pipeline/builds", exist_ok=True)
        with open(f"/app/.pipeline/builds/{svc_name}.json", "w") as bf:
            json.dump(build_record, bf)

        print(f"BUILD {svc_name} OK")
PYEOF
}

# ---- test ----

cmd_test() {
    ensure_manifest
    ensure_pipeline_dir

    local target_service=""
    local fail_fast=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --service) target_service="$2"; shift 2 ;;
            --fail-fast) fail_fast=true; shift ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$target_service" "$fail_fast" << 'PYEOF'
import yaml, sys, json, os, time

target_service = sys.argv[1] if sys.argv[1] else None
fail_fast = sys.argv[2] == "true"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})

if target_service and target_service not in services:
    print(f"ERROR: unknown service '{target_service}'")
    sys.exit(0)

if target_service:
    to_test = [target_service]
else:
    in_degree = {s: 0 for s in services}
    dependents = {s: [] for s in services}
    for svc_name, svc_conf in services.items():
        for dep in svc_conf.get("depends_on", []):
            dependents[dep].append(svc_name)
            in_degree[svc_name] += 1
    queue = sorted([s for s in services if in_degree[s] == 0])
    to_test = []
    while queue:
        node = queue.pop(0)
        to_test.append(node)
        for dep in sorted(dependents[node]):
            in_degree[dep] -= 1
            if in_degree[dep] == 0:
                inserted = False
                for i, q in enumerate(queue):
                    if dep < q:
                        queue.insert(i, dep)
                        inserted = True
                        break
                if not inserted:
                    queue.append(dep)

for svc_name in to_test:
    svc_conf = services[svc_name]
    svc_path = os.path.join("/app", svc_conf["path"])
    artifact = os.path.join(svc_path, "build", "artifact.txt")

    ts = int(time.time())
    if os.path.isfile(artifact):
        status = "pass"
        reason = ""
        print(f"TEST {svc_name} PASS")
    else:
        status = "fail"
        reason = "not built"
        print(f"TEST {svc_name} FAIL: not built")

    test_record = {
        "service": svc_name,
        "status": status,
        "timestamp": ts,
        "reason": reason
    }
    os.makedirs("/app/.pipeline/tests", exist_ok=True)
    with open(f"/app/.pipeline/tests/{svc_name}.json", "w") as tf:
        json.dump(test_record, tf)

    if fail_fast and status == "fail":
        break
PYEOF
}

# ---- deploy ----

cmd_deploy() {
    ensure_manifest
    ensure_pipeline_dir

    local environment=""
    local target_service=""
    local dry_run=false

    if [[ $# -lt 1 ]]; then
        echo "ERROR: environment argument required"
        exit 1
    fi

    environment="$1"; shift

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --service) target_service="$2"; shift 2 ;;
            --dry-run) dry_run=true; shift ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$environment" "$target_service" "$dry_run" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

environment = sys.argv[1]
target_service = sys.argv[2] if sys.argv[2] else None
dry_run = sys.argv[3] == "true"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})
environments = data.get("environments", {})

if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

if target_service and target_service not in services:
    print(f"ERROR: unknown service '{target_service}'")
    sys.exit(0)

def get_deps(svc, services, visited=None):
    if visited is None:
        visited = set()
    if svc in visited:
        return visited
    visited.add(svc)
    for dep in services[svc].get("depends_on", []):
        get_deps(dep, services, visited)
    return visited

if target_service:
    to_deploy = get_deps(target_service, services)
else:
    to_deploy = set(services.keys())

in_degree = {s: 0 for s in to_deploy}
dependents = {s: [] for s in to_deploy}
for svc_name in to_deploy:
    for dep in services[svc_name].get("depends_on", []):
        if dep in to_deploy:
            dependents[dep].append(svc_name)
            in_degree[svc_name] += 1

queue = sorted([s for s in to_deploy if in_degree[s] == 0])
order = []
while queue:
    node = queue.pop(0)
    order.append(node)
    for dep in sorted(dependents.get(node, [])):
        in_degree[dep] -= 1
        if in_degree[dep] == 0:
            inserted = False
            for i, q in enumerate(queue):
                if dep < q:
                    queue.insert(i, dep)
                    inserted = True
                    break
            if not inserted:
                queue.append(dep)

if dry_run:
    print(f"DRY-RUN deploy to {environment}:")
    for svc_name in order:
        print(f"  Would deploy {svc_name}")
    sys.exit(0)

state_path = f"/app/.pipeline/state/{environment}.json"
os.makedirs(f"/app/.pipeline/state", exist_ok=True)
os.makedirs(f"/app/.pipeline/deploys/{environment}", exist_ok=True)

if os.path.isfile(state_path):
    with open(state_path) as sf:
        state = json.load(sf)
else:
    state = {"environment": environment, "services": {}}

for svc_name in order:
    test_path = f"/app/.pipeline/tests/{svc_name}.json"
    if not os.path.isfile(test_path):
        print(f"DEPLOY {svc_name} -> {environment} FAIL: tests not passing")
        continue
    with open(test_path) as tf:
        test_result = json.load(tf)
    if test_result.get("status") != "pass":
        print(f"DEPLOY {svc_name} -> {environment} FAIL: tests not passing")
        continue

    svc_conf = services[svc_name]
    artifact_path = os.path.join("/app", svc_conf["path"], "build", "artifact.txt")
    if os.path.isfile(artifact_path):
        with open(artifact_path) as af:
            version = af.read().strip()
    else:
        version = "unknown"

    ts = int(time.time())
    iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    deploy_record = {
        "service": svc_name,
        "environment": environment,
        "timestamp": ts,
        "status": "deployed",
        "version": version
    }
    with open(f"/app/.pipeline/deploys/{environment}/{svc_name}.json", "w") as df:
        json.dump(deploy_record, df)

    state["services"][svc_name] = {
        "version": version,
        "timestamp": ts,
        "iso_timestamp": iso_ts
    }

    print(f"DEPLOY {svc_name} -> {environment} OK")

with open(state_path, "w") as sf:
    json.dump(state, sf, indent=2)
PYEOF
}

# ---- status ----

cmd_status() {
    ensure_manifest
    ensure_pipeline_dir

    local environment="${1:-}"

    python3 - "$environment" << 'PYEOF'
import json, sys, os, yaml
from datetime import datetime, timezone

environment = sys.argv[1] if sys.argv[1] else None
state_dir = "/app/.pipeline/state"

if not os.path.isdir(state_dir):
    if environment:
        print(f"ERROR: no deployment state found for '{environment}'")
    else:
        print("No deployments found.")
    sys.exit(0)

if environment:
    state_path = f"{state_dir}/{environment}.json"
    if not os.path.isfile(state_path):
        print(f"ERROR: no deployment state found for '{environment}'")
        sys.exit(0)
    with open(state_path) as sf:
        state = json.load(sf)
    for svc_name in sorted(state.get("services", {}).keys()):
        info = state["services"][svc_name]
        iso_ts = info.get("iso_timestamp", datetime.fromtimestamp(info["timestamp"], tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
        print(f"{svc_name}: {info['version']} (deployed at {iso_ts})")
else:
    with open("/app/pipeline.yaml") as mf:
        manifest = yaml.safe_load(mf)
    for env_name in sorted(manifest.get("environments", {}).keys()):
        state_path = f"{state_dir}/{env_name}.json"
        if os.path.isfile(state_path):
            with open(state_path) as sf:
                state = json.load(sf)
            count = len(state.get("services", {}))
        else:
            count = 0
        print(f"{env_name}: {count} services deployed")
PYEOF
}

# ---- rollback ----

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
import json, sys, os

environment = sys.argv[1]
service_name = sys.argv[2]

state_path = f"/app/.pipeline/state/{environment}.json"
deploy_path = f"/app/.pipeline/deploys/{environment}/{service_name}.json"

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

print(f"ROLLBACK {service_name} from {environment} OK")
PYEOF
}

# ---- graph ----

cmd_graph() {
    ensure_manifest

    local format="text"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --format) format="$2"; shift 2 ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$format" << 'PYEOF'
import yaml, sys

fmt = sys.argv[1]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})

if fmt == "dot":
    print("digraph pipeline {")
    for svc_name, svc_conf in sorted(services.items()):
        for dep in sorted(svc_conf.get("depends_on", [])):
            print(f'  "{dep}" -> "{svc_name}";')
    print("}")
else:
    roots = sorted([s for s in services if not services[s].get("depends_on", [])])
    # Build reverse map: for each service, which services depend on it
    dependents = {s: [] for s in services}
    for svc_name, svc_conf in services.items():
        for dep in svc_conf.get("depends_on", []):
            dependents[dep].append(svc_name)

    def print_tree(node, depth=0, ancestors=None):
        if ancestors is None:
            ancestors = set()
        print("  " * depth + node)
        if node in ancestors:
            return
        new_ancestors = ancestors | {node}
        for child in sorted(dependents.get(node, [])):
            print_tree(child, depth + 1, new_ancestors)

    for root in roots:
        print_tree(root)
PYEOF
}

# ---- main dispatch ----

if [[ $# -lt 1 ]]; then
    echo "ERROR: no command specified"
    echo "Usage: pipeline.sh <command> [options]"
    echo "Commands: validate, order, build, test, deploy, status, rollback, graph"
    exit 1
fi

command="$1"; shift

case "$command" in
    validate) cmd_validate ;;
    order) cmd_order ;;
    build) cmd_build "$@" ;;
    test) cmd_test "$@" ;;
    deploy) cmd_deploy "$@" ;;
    status) cmd_status "$@" ;;
    rollback) cmd_rollback "$@" ;;
    graph) cmd_graph "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac
SCRIPTEOF

chmod +x /app/pipeline.sh
