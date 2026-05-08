#!/usr/bin/env bash
set -euo pipefail

# Round 3: Semantic versioning migration
# 1. Add version fields to pipeline.yaml
# 2. Rewrite pipeline.sh with semver support, conflict detection, bump command

# Step 1: Add version fields to pipeline.yaml
python3 << 'PYEOF'
import yaml

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

versions = {
    "api-gateway": "2.1.0",
    "user-service": "1.3.0",
    "order-service": "1.0.0",
    "notification-service": "0.8.0",
    "analytics-service": "1.9.0"
}

for svc, ver in versions.items():
    if svc in data.get("services", {}):
        data["services"][svc]["version"] = ver

with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False, sort_keys=False)
PYEOF

# Step 2: Rewrite pipeline.sh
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
    mkdir -p "$PIPELINE_DIR"/{builds,tests,deploys,state,events}
}

# ---- validate ----

cmd_validate() {
    ensure_manifest
    python3 << 'PYEOF'
import yaml, sys, re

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

for svc_name, svc_conf in services.items():
    if "version" not in svc_conf:
        print(f"ERROR: service '{svc_name}' missing required field 'version'")
        sys.exit(0)
    version = str(svc_conf["version"])
    if not re.match(r'^\d+\.\d+\.\d+$', version):
        print(f"ERROR: service '{svc_name}' has invalid version format '{version}'")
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
        svc_version = str(svc_conf.get("version", "0.0.0"))
        artifact_content = f"{svc_name}:{svc_version}+build.{ts}"
        artifact_path = os.path.join(build_dir, "artifact.txt")
        with open(artifact_path, "w") as af:
            af.write(artifact_content)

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
events_path = f"/app/.pipeline/events/{environment}.jsonl"
os.makedirs(f"/app/.pipeline/state", exist_ok=True)
os.makedirs(f"/app/.pipeline/deploys/{environment}", exist_ok=True)
os.makedirs(f"/app/.pipeline/events", exist_ok=True)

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

    with open(events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "DEPLOY", "service": svc_name, "version": version}
        ef.write(json.dumps(event) + "\n")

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
    ef.write(json.dumps(event) + "\n")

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

# ---- promote ----

cmd_promote() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh promote <source-env> <target-env> [options]"
        exit 1
    fi

    local source_env="$1"; shift
    local target_env="$1"; shift
    local target_service=""
    local dry_run=false
    local force=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --service) target_service="$2"; shift 2 ;;
            --dry-run) dry_run=true; shift ;;
            --force) force=true; shift ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$source_env" "$target_env" "$target_service" "$dry_run" "$force" << 'PYEOF'
import yaml, sys, json, os, time
from datetime import datetime, timezone

source_env = sys.argv[1]
target_env = sys.argv[2]
target_service = sys.argv[3] if sys.argv[3] else None
dry_run = sys.argv[4] == "true"
force = sys.argv[5] == "true"

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})
environments = data.get("environments", {})

if source_env not in environments:
    print(f"ERROR: unknown environment '{source_env}'")
    sys.exit(0)

if target_env not in environments:
    print(f"ERROR: unknown environment '{target_env}'")
    sys.exit(0)

if target_service and target_service not in services:
    print(f"ERROR: unknown service '{target_service}'")
    sys.exit(0)

source_state_path = f"/app/.pipeline/state/{source_env}.json"
target_state_path = f"/app/.pipeline/state/{target_env}.json"
target_events_path = f"/app/.pipeline/events/{target_env}.jsonl"

if os.path.isfile(source_state_path):
    with open(source_state_path) as sf:
        source_state = json.load(sf)
else:
    source_state = {"environment": source_env, "services": {}}

if os.path.isfile(target_state_path):
    with open(target_state_path) as sf:
        target_state = json.load(sf)
else:
    target_state = {"environment": target_env, "services": {}}

def get_deps(svc, services, visited=None):
    if visited is None:
        visited = set()
    if svc in visited:
        return visited
    visited.add(svc)
    for dep in services[svc].get("depends_on", []):
        get_deps(dep, services, visited)
    return visited

def extract_semver(version_str):
    parts = version_str.split(":")
    if len(parts) >= 2:
        ver_part = ":".join(parts[1:])
        if "+build." in ver_part:
            semver_str = ver_part.split("+build.")[0]
            sv_parts = semver_str.split(".")
            if len(sv_parts) == 3:
                try:
                    return (int(sv_parts[0]), int(sv_parts[1]), int(sv_parts[2]))
                except ValueError:
                    return None
    return None

source_services = set(source_state.get("services", {}).keys())

if target_service:
    candidate = get_deps(target_service, services)
    to_promote = candidate & source_services
else:
    to_promote = source_services

in_degree = {s: 0 for s in to_promote}
dependents = {s: [] for s in to_promote}
for svc_name in to_promote:
    for dep in services[svc_name].get("depends_on", []):
        if dep in to_promote:
            dependents[dep].append(svc_name)
            in_degree[svc_name] += 1

queue = sorted([s for s in to_promote if in_degree[s] == 0])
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
    print(f"DRY-RUN promote from {source_env} to {target_env}:")
    for svc_name in order:
        src_info = source_state["services"][svc_name]
        tgt_info = target_state.get("services", {}).get(svc_name)
        src_version = src_info.get("version", "unknown")

        if tgt_info:
            tgt_version = tgt_info.get("version", "unknown")
            if tgt_version == src_version:
                continue
            src_sv = extract_semver(src_version)
            tgt_sv = extract_semver(tgt_version)
            if src_sv and tgt_sv and tgt_sv > src_sv:
                print(f"  Would conflict {svc_name} (downgrade)")
                continue
        print(f"  Would promote {svc_name}")
    sys.exit(0)

os.makedirs(os.path.dirname(target_state_path), exist_ok=True)
os.makedirs(os.path.dirname(target_events_path), exist_ok=True)
os.makedirs(f"/app/.pipeline/deploys/{target_env}", exist_ok=True)

promoted_count = 0
skipped_count = 0
conflict_count = 0

for svc_name in order:
    src_info = source_state["services"][svc_name]
    tgt_info = target_state.get("services", {}).get(svc_name)
    src_version = src_info.get("version", "unknown")

    if tgt_info:
        tgt_version = tgt_info.get("version", "unknown")

        if tgt_version == src_version:
            print(f"PROMOTE {svc_name} -> {target_env}: SKIP (same version)")
            skipped_count += 1
            continue

        src_sv = extract_semver(src_version)
        tgt_sv = extract_semver(tgt_version)

        if src_sv and tgt_sv and tgt_sv > src_sv:
            if force:
                ts = int(time.time())
                iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
                target_state["services"][svc_name] = {
                    "version": src_version,
                    "timestamp": ts,
                    "iso_timestamp": iso_ts
                }
                deploy_record = {
                    "service": svc_name,
                    "environment": target_env,
                    "timestamp": ts,
                    "status": "deployed",
                    "version": src_version
                }
                with open(f"/app/.pipeline/deploys/{target_env}/{svc_name}.json", "w") as df:
                    json.dump(deploy_record, df)
                with open(target_events_path, "a") as ef:
                    event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "PROMOTE", "service": svc_name, "version": src_version, "source_env": source_env, "forced": True}
                    ef.write(json.dumps(event) + "\n")
                print(f"PROMOTE {svc_name} -> {target_env} OK (forced)")
                promoted_count += 1
                continue
            else:
                src_sv_str = ".".join(str(x) for x in src_sv)
                tgt_sv_str = ".".join(str(x) for x in tgt_sv)
                print(f"CONFLICT: {svc_name} -> {target_env}: downgrade ({src_sv_str} < {tgt_sv_str})")
                conflict_count += 1
                continue

    ts = int(time.time())
    iso_ts = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    target_state["services"][svc_name] = {
        "version": src_version,
        "timestamp": ts,
        "iso_timestamp": iso_ts
    }

    deploy_record = {
        "service": svc_name,
        "environment": target_env,
        "timestamp": ts,
        "status": "deployed",
        "version": src_version
    }
    with open(f"/app/.pipeline/deploys/{target_env}/{svc_name}.json", "w") as df:
        json.dump(deploy_record, df)

    with open(target_events_path, "a") as ef:
        event = {"timestamp": ts, "iso_timestamp": iso_ts, "action": "PROMOTE", "service": svc_name, "version": src_version, "source_env": source_env}
        ef.write(json.dumps(event) + "\n")

    print(f"PROMOTE {svc_name} -> {target_env} OK")
    promoted_count += 1

print(f"Promoted {promoted_count}, skipped {skipped_count}, conflicts {conflict_count}")

with open(target_state_path, "w") as sf:
    json.dump(target_state, sf, indent=2)
PYEOF
}

# ---- diff ----

cmd_diff() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh diff <env1> <env2>"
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

state1_path = f"/app/.pipeline/state/{env1}.json"
state2_path = f"/app/.pipeline/state/{env2}.json"

if os.path.isfile(state1_path):
    with open(state1_path) as sf:
        state1 = json.load(sf).get("services", {})
else:
    state1 = {}

if os.path.isfile(state2_path):
    with open(state2_path) as sf:
        state2 = json.load(sf).get("services", {})
else:
    state2 = {}

def parse_version(version_str):
    parts = version_str.split(":")
    if len(parts) >= 2:
        ver_part = ":".join(parts[1:])
        if "+build." in ver_part:
            semver_str, build_part = ver_part.split("+build.", 1)
            sv_parts = semver_str.split(".")
            if len(sv_parts) == 3:
                try:
                    semver = (int(sv_parts[0]), int(sv_parts[1]), int(sv_parts[2]))
                    build_ts = int(build_part)
                    return semver, build_ts
                except ValueError:
                    pass
        try:
            return (0, 0, 0), int(parts[1])
        except ValueError:
            pass
    return (0, 0, 0), 0

all_services = sorted(set(list(state1.keys()) + list(state2.keys())))

for svc in all_services:
    in1 = svc in state1
    in2 = svc in state2
    if in1 and in2:
        v1 = state1[svc].get("version", "unknown")
        v2 = state2[svc].get("version", "unknown")
        if v1 == v2:
            print(f"SAME: {svc} ({v1})")
        else:
            sv1, ts1 = parse_version(v1)
            sv2, ts2 = parse_version(v2)
            if sv1 > sv2 or (sv1 == sv2 and ts1 > ts2):
                print(f"DIFFERS: {svc} {v1} vs {v2} ({env1} newer)")
            elif sv2 > sv1 or (sv1 == sv2 and ts2 > ts1):
                print(f"DIFFERS: {svc} {v1} vs {v2} ({env2} newer)")
            else:
                print(f"DIFFERS: {svc} {v1} vs {v2}")
    elif in1:
        v1 = state1[svc].get("version", "unknown")
        print(f"ONLY_IN {env1}: {svc} ({v1})")
    else:
        v2 = state2[svc].get("version", "unknown")
        print(f"ONLY_IN {env2}: {svc} ({v2})")
PYEOF
}

# ---- history ----

cmd_history() {
    ensure_manifest
    ensure_pipeline_dir

    if [[ $# -lt 1 ]]; then
        echo "ERROR: environment argument required"
        exit 1
    fi

    local environment="$1"; shift
    local target_service=""
    local limit=10

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --service) target_service="$2"; shift 2 ;;
            --limit) limit="$2"; shift 2 ;;
            *) echo "ERROR: unknown option $1"; exit 1 ;;
        esac
    done

    python3 - "$environment" "$target_service" "$limit" << 'PYEOF'
import yaml, sys, json, os

environment = sys.argv[1]
target_service = sys.argv[2] if sys.argv[2] else None
limit = int(sys.argv[3])

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

environments = data.get("environments", {})

if environment not in environments:
    print(f"ERROR: unknown environment '{environment}'")
    sys.exit(0)

events_path = f"/app/.pipeline/events/{environment}.jsonl"

if not os.path.isfile(events_path):
    sys.exit(0)

events = []
with open(events_path) as ef:
    for line in ef:
        line = line.strip()
        if line:
            events.append(json.loads(line))

if target_service:
    events = [e for e in events if e.get("service") == target_service]

events.reverse()
events = events[:limit]

for event in events:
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
        print(f"{iso_ts} {action} {service} {version}")
PYEOF
}

# ---- bump ----

cmd_bump() {
    ensure_manifest

    if [[ $# -lt 2 ]]; then
        echo "ERROR: usage: pipeline.sh bump <service> <major|minor|patch>"
        exit 1
    fi

    local service="$1"
    local level="$2"

    python3 - "$service" "$level" << 'PYEOF'
import yaml, sys, re

service = sys.argv[1]
level = sys.argv[2]

with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)

services = data.get("services", {})

if service not in services:
    print(f"ERROR: unknown service '{service}'")
    sys.exit(0)

old_ver = str(services[service].get("version", "0.0.0"))
parts = old_ver.split(".")
if len(parts) != 3:
    print(f"ERROR: invalid version format '{old_ver}'")
    sys.exit(0)

major, minor, patch = int(parts[0]), int(parts[1]), int(parts[2])

if level == "major":
    major += 1
    minor = 0
    patch = 0
elif level == "minor":
    minor += 1
    patch = 0
elif level == "patch":
    patch += 1
else:
    print(f"ERROR: unknown bump level '{level}'")
    sys.exit(0)

new_ver = f"{major}.{minor}.{patch}"
services[service]["version"] = new_ver

with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False, sort_keys=False)

print(f"BUMP {service} {old_ver} -> {new_ver}")
PYEOF
}

# ---- main dispatch ----

if [[ $# -lt 1 ]]; then
    echo "ERROR: no command specified"
    echo "Usage: pipeline.sh <command> [options]"
    echo "Commands: validate, order, build, test, deploy, status, rollback, graph, promote, diff, history, bump"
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
    promote) cmd_promote "$@" ;;
    diff) cmd_diff "$@" ;;
    history) cmd_history "$@" ;;
    bump) cmd_bump "$@" ;;
    *) echo "ERROR: unknown command '$command'"; exit 1 ;;
esac
SCRIPTEOF

chmod +x /app/pipeline.sh
