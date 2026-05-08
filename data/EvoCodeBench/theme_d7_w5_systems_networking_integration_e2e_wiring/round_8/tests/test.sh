#!/bin/bash

# Round 8 Test: Service Mesh Health Router — Half-Open Batch Probes + Connection Mirroring
# Includes all 128 Round 7 tests + 12 new Round 8 tests (140 total)

PASS=0
FAIL=0
TOTAL=0

log_test() {
    TOTAL=$((TOTAL + 1))
    if [ "$1" = "PASS" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $2"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $2 — $3"
    fi
}

ipc_request() {
    printf '%s' "$1" | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null
}

set_global_fields_in_config() {
    python3 - "$@" <<'PY'
from pathlib import Path
import sys

updates = []
for arg in sys.argv[1:]:
    key, value = arg.split("=", 1)
    updates.append((key, value))

path = Path("/app/config/services.toml")
lines = path.read_text().splitlines()

first_service = next((i for i, line in enumerate(lines) if line.strip() == "[[service]]"), len(lines))
header = lines[:first_service]
update_keys = {key for key, _ in updates}

filtered = []
for line in header:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("["):
        key = stripped.split("=", 1)[0].strip()
        if key in update_keys:
            continue
    filtered.append(line)

insert_at = None
for i, line in enumerate(filtered):
    if line.strip().startswith("circuit_breaker_timeout_ms ="):
        insert_at = i + 1
        break
if insert_at is None:
    insert_at = len(filtered)

new_header = filtered[:insert_at] + [f"{key} = {value}" for key, value in updates] + filtered[insert_at:]
lines = new_header + lines[first_service:]
path.write_text("\n".join(lines) + "\n")
PY
}

set_service_fields_in_config() {
    local service_name="$1"
    shift
    python3 - "$service_name" "$@" <<'PY'
from pathlib import Path
import sys

service_name = sys.argv[1]
updates = []
for arg in sys.argv[2:]:
    key, value = arg.split("=", 1)
    updates.append((key, value))

path = Path("/app/config/services.toml")
lines = path.read_text().splitlines()

service_start = None
service_end = len(lines)
for i, line in enumerate(lines):
    if line.strip() != "[[service]]":
        continue
    end = len(lines)
    for j in range(i + 1, len(lines)):
        if lines[j].strip() == "[[service]]":
            end = j
            break
    block = lines[i:end]
    if any(item.strip() == f'name = "{service_name}"' for item in block):
        service_start = i
        service_end = end
        break

if service_start is None:
    raise SystemExit(1)

endpoint_start = None
for i in range(service_start + 1, service_end):
    if lines[i].strip() == "[[service.endpoint]]":
        endpoint_start = i
        break

if endpoint_start is None:
    raise SystemExit(1)

service_header = lines[service_start:endpoint_start]
update_keys = {key for key, _ in updates}
filtered_header = []
for line in service_header:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("["):
        key = stripped.split("=", 1)[0].strip()
        if key in update_keys:
            continue
    filtered_header.append(line)

insert_at = None
for i, line in enumerate(filtered_header):
    if line.strip().startswith("max_connections_per_endpoint ="):
        insert_at = i + 1
        break

if insert_at is None:
    insert_at = len(filtered_header)

new_header = (
    filtered_header[:insert_at]
    + [f"{key} = {value}" for key, value in updates]
    + filtered_header[insert_at:]
)

lines = lines[:service_start] + new_header + lines[endpoint_start:]
path.write_text("\n".join(lines) + "\n")
PY
}

set_endpoint_weight_in_config() {
    local service_name="$1"
    local endpoint_addr="$2"
    local weight="$3"
    python3 - "$service_name" "$endpoint_addr" "$weight" <<'PY'
from pathlib import Path
import sys

service_name, endpoint_addr, weight = sys.argv[1:4]
path = Path("/app/config/services.toml")
lines = path.read_text().splitlines()

service_start = None
service_end = len(lines)
for i, line in enumerate(lines):
    if line.strip() != "[[service]]":
        continue
    end = len(lines)
    for j in range(i + 1, len(lines)):
        if lines[j].strip() == "[[service]]":
            end = j
            break
    block = lines[i:end]
    if any(item.strip() == f'name = "{service_name}"' for item in block):
        service_start = i
        service_end = end
        break

if service_start is None:
    raise SystemExit(1)

target_found = False
for i in range(service_start, service_end):
    if lines[i].strip() == f'address = "{endpoint_addr}"':
        for j in range(i + 1, service_end):
            stripped = lines[j].strip()
            if stripped == "[[service.endpoint]]" or stripped == "[[service]]":
                break
            if stripped.startswith("weight = "):
                indent = lines[j].split("weight = ", 1)[0]
                lines[j] = f"{indent}weight = {weight}"
                target_found = True
                break
        if target_found:
            break

if not target_found:
    raise SystemExit(1)

path.write_text("\n".join(lines) + "\n")
PY
}

wait_until() {
    local timeout_secs="$1"
    shift
    local deadline=$((SECONDS + timeout_secs))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if "$@"; then
            return 0
        fi
        sleep 1
    done
    "$@"
}

service_connection_count_at_least() {
    local service_name="$1"
    local min_count="$2"
    local count
    count=$(echo "{\"cmd\":\"get_connections\",\"args\":{\"name\":\"${service_name}\"}}" | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); print(len(d["data"]["connections"]))' 2>/dev/null)
    [ "${count:-0}" -ge "$min_count" ]
}

service_has_healthy_count() {
    local service_name="$1"
    local expected_count="$2"
    local resp
    local healthy_count
    resp=$(ipc_request "{\"cmd\":\"get_service\",\"args\":{\"name\":\"${service_name}\"}}")
    healthy_count=$(echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(sum(1 for ep in d["data"]["endpoints"] if ep.get("state") == "healthy"))
' 2>/dev/null)
    [ "$healthy_count" = "$expected_count" ]
}

service_has_open_circuit_count_at_least() {
    local service_name="$1"
    local min_count="$2"
    local resp
    local open_count
    resp=$(ipc_request "{\"cmd\":\"get_circuit_breakers\",\"args\":{\"name\":\"${service_name}\"}}")
    open_count=$(echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(sum(1 for ep in d["data"] if ep.get("circuit_state") in ("open", "half_open")))
' 2>/dev/null)
    [ "${open_count:-0}" -ge "$min_count" ] 2>/dev/null
}

endpoint_circuit_state_in() {
    local service_name="$1"
    local endpoint_addr="$2"
    local allowed_states_csv="$3"
    local resp
    local state
    resp=$(ipc_request "{\"cmd\":\"get_circuit_breakers\",\"args\":{\"name\":\"${service_name}\"}}")
    state=$(echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
endpoint = sys.argv[1]
for ep in d["data"]:
    if ep.get("address") == endpoint:
        print(ep.get("circuit_state", ""))
        break
' "$endpoint_addr" 2>/dev/null)
    case ",$allowed_states_csv," in
        *,"$state",*) return 0 ;;
    esac
    return 1
}

endpoint_is_warming_up() {
    local service_name="$1"
    local endpoint_addr="$2"
    local resp
    local warming
    resp=$(ipc_request "{\"cmd\":\"get_service\",\"args\":{\"name\":\"${service_name}\"}}")
    warming=$(echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
endpoint = sys.argv[1]
for ep in d["data"]["endpoints"]:
    if ep.get("address") == endpoint:
        print("true" if ep.get("warming_up", False) else "false")
        break
' "$endpoint_addr" 2>/dev/null)
    [ "$warming" = "true" ]
}

endpoint_warmup_complete() {
    local service_name="$1"
    local endpoint_addr="$2"
    local resp
    local status
    resp=$(ipc_request "{\"cmd\":\"get_warmup_status\",\"args\":{\"name\":\"${service_name}\"}}")
    status=$(echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
endpoint = sys.argv[1]
for ep in d["data"]:
    if ep.get("endpoint") == endpoint:
        done = (not ep.get("warming_up", True)) and ep.get("effective_weight") == ep.get("config_weight")
        print("done" if done else "pending")
        break
' "$endpoint_addr" 2>/dev/null)
    [ "$status" = "done" ]
}

cleanup() {
    # Kill any background processes we started
    kill $MESHD_PID 2>/dev/null || true
    kill $BACKEND1_PID $BACKEND3_PID $BACKEND4_PID $BACKEND5_PID $BACKEND6_PID $BACKEND7_PID $HTTP_BACKEND1_PID $HTTP_BACKEND2_PID 2>/dev/null || true
    for pid in $MC_PIDS; do
        kill $pid 2>/dev/null || true
    done
    for pid in $R3_BG_PIDS; do
        kill $pid 2>/dev/null || true
    done
    rm -f /tmp/meshd.sock
    # Wait for killed processes to avoid zombies
    for pid in $MESHD_PID $BACKEND1_PID $BACKEND3_PID $BACKEND4_PID $BACKEND5_PID $BACKEND6_PID $BACKEND7_PID $HTTP_BACKEND1_PID $HTTP_BACKEND2_PID $MC_PIDS $R3_BG_PIDS; do
        wait $pid 2>/dev/null
    done
}
trap cleanup EXIT

# =====================================================
# TEST GROUP 1: Build Verification
# =====================================================

echo "=== Build Verification ==="

cd /app

# Test 1: Go module exists and is valid
if [ -f "go.mod" ]; then
    log_test "PASS" "go.mod exists"
else
    log_test "FAIL" "go.mod exists" "go.mod not found"
fi

# Test 2: Project compiles
BUILD_OUTPUT=$(go build ./... 2>&1)
if [ $? -eq 0 ]; then
    log_test "PASS" "Project compiles with go build ./..."
else
    log_test "FAIL" "Project compiles with go build ./..." "Build failed: $BUILD_OUTPUT"
fi

# Find and build the meshd and meshctl binaries
MESHD_FOUND=0
MESHCTL_FOUND=0

for pkg in $(go list ./... 2>/dev/null); do
    base=$(basename "$pkg")
    if [ "$base" = "meshd" ]; then
        go build -o meshd "$pkg" 2>/dev/null && MESHD_FOUND=1
    elif [ "$base" = "meshctl" ]; then
        go build -o meshctl "$pkg" 2>/dev/null && MESHCTL_FOUND=1
    fi
done

# Fallback: check if go build ./... already produced the binaries
if [ "$MESHD_FOUND" = "0" ] && [ -f "$GOPATH/bin/meshd" ]; then
    cp "$GOPATH/bin/meshd" ./meshd && MESHD_FOUND=1
fi
if [ "$MESHCTL_FOUND" = "0" ] && [ -f "$GOPATH/bin/meshctl" ]; then
    cp "$GOPATH/bin/meshctl" ./meshctl && MESHCTL_FOUND=1
fi

# Test 3: meshd binary exists
if [ "$MESHD_FOUND" = "1" ] && [ -f "meshd" ]; then
    log_test "PASS" "meshd binary builds successfully"
else
    log_test "FAIL" "meshd binary builds successfully" "Cannot find or build meshd binary"
fi

# Test 4: meshctl binary exists
if [ "$MESHCTL_FOUND" = "1" ] && [ -f "meshctl" ]; then
    log_test "PASS" "meshctl binary builds successfully"
else
    log_test "FAIL" "meshctl binary builds successfully" "Cannot find or build meshctl binary"
fi

# =====================================================
# TEST GROUP 2: Configuration
# =====================================================

echo ""
echo "=== Configuration ==="

# Test 5: Config file exists
if [ -f "config/services.toml" ]; then
    log_test "PASS" "Config file exists at config/services.toml"
else
    log_test "FAIL" "Config file exists at config/services.toml" "File not found"
fi

# =====================================================
# TEST GROUP 3: Start Backend Services (mock)
# =====================================================

echo ""
echo "=== Starting Mock Backends ==="

# Start TCP-only backends using socat
socat TCP-LISTEN:8081,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND1_PID=$!

# HTTP backend on 8082 (for api-gateway http check)
python3 -c "
import http.server, socketserver, threading
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/healthz':
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'OK')
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *a): pass
s = socketserver.TCPServer(('127.0.0.1', 8082), H)
s.serve_forever()
" &
HTTP_BACKEND1_PID=$!

socat TCP-LISTEN:8083,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND3_PID=$!

# data-store backends
socat TCP-LISTEN:8091,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND4_PID=$!

socat TCP-LISTEN:8092,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND5_PID=$!

# cache-layer backends
socat TCP-LISTEN:8071,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND6_PID=$!

socat TCP-LISTEN:8072,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND7_PID=$!

# HTTP backend on 8073 (for cache-layer http check)
python3 -c "
import http.server, socketserver
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/health':
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'ok healthy')
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *a): pass
s = socketserver.TCPServer(('127.0.0.1', 8073), H)
s.serve_forever()
" &
HTTP_BACKEND2_PID=$!

sleep 1

# =====================================================
# TEST GROUP 4: Daemon Startup and IPC
# =====================================================

echo ""
echo "=== Daemon Startup and IPC ==="

# Remove any stale access log so tests start clean
rm -f /app/logs/access.log /app/logs/access.log.1

# Start meshd
cd /app
./meshd --config /app/config/services.toml &
MESHD_PID=$!
sleep 3

# Test 6: meshd process is running
if kill -0 $MESHD_PID 2>/dev/null; then
    log_test "PASS" "meshd daemon is running"
else
    log_test "FAIL" "meshd daemon is running" "meshd process not found"
fi

# Test 7: Unix socket exists
if [ -S /tmp/meshd.sock ]; then
    log_test "PASS" "Unix domain socket /tmp/meshd.sock exists"
else
    log_test "FAIL" "Unix domain socket /tmp/meshd.sock exists" "Socket not found"
fi

# Test 8: IPC list_services command works
RESP=$(echo '{"cmd":"list_services"}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
if echo "$RESP" | python3 -c "import sys,json; d=json.load(sys.stdin); assert d['status']=='ok'" 2>/dev/null; then
    log_test "PASS" "list_services IPC command returns ok status"
else
    log_test "FAIL" "list_services IPC command returns ok status" "Response: $RESP"
fi

# Test 9: list_services returns all 3 services
SVC_COUNT=$(echo "$RESP" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d['data']))" 2>/dev/null)
if [ "$SVC_COUNT" = "3" ]; then
    log_test "PASS" "list_services returns 3 services"
else
    log_test "FAIL" "list_services returns 3 services" "Got $SVC_COUNT services"
fi

# Test 10: get_service for api-gateway includes circuit_state
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
EP_WITH_CIRCUIT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eps = d['data']['endpoints']
count = sum(1 for ep in eps if 'circuit_state' in ep)
print(count)
" 2>/dev/null)
if [ "$EP_WITH_CIRCUIT" = "3" ]; then
    log_test "PASS" "get_service returns 3 endpoints with circuit_state"
else
    log_test "FAIL" "get_service returns 3 endpoints with circuit_state" "Got $EP_WITH_CIRCUIT"
fi

# =====================================================
# TEST GROUP 5: Health Monitoring
# =====================================================

echo ""
echo "=== Health Monitoring ==="

# Test 11: Endpoints become healthy after threshold
wait_until 12 service_has_healthy_count api-gateway 3 >/dev/null 2>&1
RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
HEALTHY_COUNT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
c = sum(1 for ep in d['data']['endpoints'] if ep['state'] == 'healthy')
print(c)
" 2>/dev/null)
if [ "$HEALTHY_COUNT" = "3" ]; then
    log_test "PASS" "All 3 api-gateway endpoints are healthy after check interval"
else
    log_test "FAIL" "All 3 api-gateway endpoints are healthy after check interval" "Got $HEALTHY_COUNT healthy"
fi

# Test 12: data-store endpoints are healthy (includes exec health check)
wait_until 12 service_has_healthy_count data-store 2 >/dev/null 2>&1
RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"data-store"}}')
DS_HEALTHY=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
c = sum(1 for ep in d['data']['endpoints'] if ep['state'] == 'healthy')
print(c)
" 2>/dev/null)
if [ "$DS_HEALTHY" = "2" ]; then
    log_test "PASS" "Both data-store endpoints healthy (including exec health check)"
else
    log_test "FAIL" "Both data-store endpoints healthy (including exec health check)" "Got $DS_HEALTHY healthy"
fi

# Test 13: Health log records state transitions
RESP=$(echo '{"cmd":"get_health_log","args":{"name":"api-gateway","last_n":50}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
LOG_COUNT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
events = d['data']
transitions = [e for e in events if e.get('new_state') == 'healthy']
print(len(transitions))
" 2>/dev/null)
if [ "$LOG_COUNT" -ge 3 ] 2>/dev/null; then
    log_test "PASS" "Health log records endpoint state transitions to healthy"
else
    log_test "FAIL" "Health log records endpoint state transitions to healthy" "Got $LOG_COUNT healthy transitions"
fi

# Test 14: Endpoint becomes unhealthy after backend dies
kill $BACKEND1_PID 2>/dev/null
wait $BACKEND1_PID 2>/dev/null
# Need unhealthy_threshold=3 consecutive failures, interval=2s
wait_until 12 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 open >/dev/null 2>&1
RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
EP_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['state'])
" 2>/dev/null)
if [ "$EP_STATE" = "unhealthy" ]; then
    log_test "PASS" "Endpoint transitions to unhealthy after backend dies"
else
    log_test "FAIL" "Endpoint transitions to unhealthy after backend dies" "State is $EP_STATE"
fi

# =====================================================
# TEST GROUP 6: Circuit Breaker
# =====================================================

echo ""
echo "=== Circuit Breaker ==="

# Test 15: Circuit breaker opens after unhealthy transition
RESP=$(echo '{"cmd":"get_circuit_breakers","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CB_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['circuit_state'])
" 2>/dev/null)
if [ "$CB_STATE" = "open" ]; then
    log_test "PASS" "Circuit breaker opens after unhealthy transition"
else
    log_test "FAIL" "Circuit breaker opens after unhealthy transition" "State: $CB_STATE"
fi

# Test 16: meshctl circuits shows circuit states
CIRCUITS_OUTPUT=$(./meshctl circuits api-gateway 2>/dev/null)
if echo "$CIRCUITS_OUTPUT" | grep -q "ENDPOINT" && echo "$CIRCUITS_OUTPUT" | grep -q "CIRCUIT" && echo "$CIRCUITS_OUTPUT" | grep -q "PROBE"; then
    log_test "PASS" "meshctl circuits produces table with expected headers"
else
    log_test "FAIL" "meshctl circuits produces table with expected headers" "Output: $CIRCUITS_OUTPUT"
fi

# Test 17: Resolve skips circuit-open endpoint
# Set other endpoints' weights to 0 so only 8081 would be candidate
./meshctl set-weight api-gateway 127.0.0.1:8082 0 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8083 0 2>/dev/null
sleep 1
RESOLVE_OUT=$(./meshctl resolve api-gateway 2>&1)
RESOLVE_EXIT=$?
# Should fail: 8081 is circuit-open, others are weight-0
if [ $RESOLVE_EXIT -ne 0 ] || echo "$RESOLVE_OUT" | grep -qi "error"; then
    log_test "PASS" "Resolve fails when only endpoint has circuit open"
else
    log_test "FAIL" "Resolve fails when only endpoint has circuit open" "Got: $RESOLVE_OUT"
fi
# Restore weights
./meshctl set-weight api-gateway 127.0.0.1:8082 3 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8083 2 2>/dev/null

# Test 18: Circuit transitions to half_open after timeout
# circuit_breaker_timeout_ms = 5000; poll until the transition happens
wait_until 8 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 half_open >/dev/null 2>&1
RESP=$(ipc_request '{"cmd":"get_circuit_breakers","args":{"name":"api-gateway"}}')
CB_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['circuit_state'])
" 2>/dev/null)
if [ "$CB_STATE" = "half_open" ]; then
    log_test "PASS" "Circuit transitions to half_open after timeout"
else
    log_test "FAIL" "Circuit transitions to half_open after timeout" "State: $CB_STATE"
fi

# Test 19: reset-circuit works
RC_OUTPUT=$(./meshctl reset-circuit api-gateway 127.0.0.1:8081 2>/dev/null)
if echo "$RC_OUTPUT" | grep -q "OK"; then
    log_test "PASS" "meshctl reset-circuit returns OK"
else
    log_test "FAIL" "meshctl reset-circuit returns OK" "Output: $RC_OUTPUT"
fi

# Test 20: Circuit is closed after reset
RESP=$(echo '{"cmd":"get_circuit_breakers","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CB_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['circuit_state'])
" 2>/dev/null)
if [ "$CB_STATE" = "closed" ]; then
    log_test "PASS" "Circuit is closed after manual reset"
else
    log_test "FAIL" "Circuit is closed after manual reset" "State: $CB_STATE"
fi

# Restart backend for further tests
socat TCP-LISTEN:8081,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND1_PID=$!
wait_until 12 service_has_healthy_count api-gateway 3 >/dev/null 2>&1

# =====================================================
# TEST GROUP 7: CLI Tool (meshctl)
# =====================================================

echo ""
echo "=== CLI Tool (meshctl) ==="

# Test 21: meshctl status command produces tabular output with CIRCUIT column
STATUS_OUTPUT=$(./meshctl status 2>/dev/null)
if echo "$STATUS_OUTPUT" | grep -q "SERVICE" && echo "$STATUS_OUTPUT" | grep -q "ENDPOINT" && echo "$STATUS_OUTPUT" | grep -q "STATE" && echo "$STATUS_OUTPUT" | grep -q "CIRCUIT"; then
    log_test "PASS" "meshctl status produces tabular output with headers including CIRCUIT"
else
    log_test "FAIL" "meshctl status produces tabular output with headers including CIRCUIT" "Output: $STATUS_OUTPUT"
fi

# Test 22: meshctl status shows all services
SVC_LINES=$(echo "$STATUS_OUTPUT" | grep -c "127.0.0.1" 2>/dev/null || echo 0)
if [ "$SVC_LINES" -ge 8 ]; then
    log_test "PASS" "meshctl status lists all 8 endpoints across services"
else
    log_test "FAIL" "meshctl status lists all 8 endpoints across services" "Found $SVC_LINES endpoint lines"
fi

# Test 23: meshctl stats outputs valid JSON with rejected_connections
STATS_OUTPUT=$(./meshctl stats api-gateway 2>/dev/null)
if echo "$STATS_OUTPUT" | python3 -c "
import sys, json
d = json.load(sys.stdin)
required = {
    'address', 'total_connections', 'active_connections', 'bytes_in',
    'bytes_out', 'avg_latency_ms', 'errors', 'rejected_connections'
}
assert 'service' in d and 'endpoints' in d
assert isinstance(d['endpoints'], list) and d['endpoints']
assert all(required.issubset(ep) for ep in d['endpoints'])
" 2>/dev/null; then
    log_test "PASS" "meshctl stats outputs valid JSON with service stats"
else
    log_test "FAIL" "meshctl stats outputs valid JSON with service stats" "Output: $STATS_OUTPUT"
fi

# Test 24: meshctl set-weight works
SW_OUTPUT=$(./meshctl set-weight api-gateway 127.0.0.1:8083 10 2>/dev/null)
if echo "$SW_OUTPUT" | grep -q "OK"; then
    log_test "PASS" "meshctl set-weight returns OK"
else
    log_test "FAIL" "meshctl set-weight returns OK" "Output: $SW_OUTPUT"
fi

# Test 25: Verify weight was changed
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
NEW_WEIGHT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8083':
        print(ep['weight'])
" 2>/dev/null)
if [ "$NEW_WEIGHT" = "10" ]; then
    log_test "PASS" "set-weight actually changed the endpoint weight to 10"
else
    log_test "FAIL" "set-weight actually changed the endpoint weight to 10" "Weight is $NEW_WEIGHT"
fi

# Restore weight
./meshctl set-weight api-gateway 127.0.0.1:8083 2 2>/dev/null

# Test 26: meshctl drain works
DRAIN_OUTPUT=$(./meshctl drain api-gateway 127.0.0.1:8082 2>/dev/null)
if echo "$DRAIN_OUTPUT" | grep -q "OK"; then
    log_test "PASS" "meshctl drain returns OK"
else
    log_test "FAIL" "meshctl drain returns OK" "Output: $DRAIN_OUTPUT"
fi

# Test 27: Drained endpoint state is draining
sleep 1
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
DRAIN_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8082':
        print(ep['state'])
" 2>/dev/null)
if [ "$DRAIN_STATE" = "draining" ]; then
    log_test "PASS" "Drained endpoint has state 'draining'"
else
    log_test "FAIL" "Drained endpoint has state 'draining'" "State is $DRAIN_STATE"
fi

# Test 28: meshctl health-log produces JSON array
HL_OUTPUT=$(./meshctl health-log api-gateway --last 5 2>/dev/null)
if echo "$HL_OUTPUT" | python3 -c "import sys,json; d=json.load(sys.stdin); assert isinstance(d, list)" 2>/dev/null; then
    log_test "PASS" "meshctl health-log returns JSON array"
else
    log_test "FAIL" "meshctl health-log returns JSON array" "Output: $HL_OUTPUT"
fi

# Test 29: meshctl resolve returns an endpoint address
RESOLVE_OUTPUT=$(./meshctl resolve cache-layer 2>/dev/null)
if echo "$RESOLVE_OUTPUT" | grep -qE "^127\.0\.0\.1:[0-9]+$"; then
    log_test "PASS" "meshctl resolve returns a valid endpoint address"
else
    log_test "FAIL" "meshctl resolve returns a valid endpoint address" "Output: $RESOLVE_OUTPUT"
fi

# =====================================================
# TEST GROUP 8: Traffic Routing
# =====================================================

echo ""
echo "=== Traffic Routing ==="

# Test 30: Router listens on configured service ports
if nc -z 127.0.0.1 9001 2>/dev/null; then
    log_test "PASS" "Router listens on port 9001 (api-gateway)"
else
    log_test "FAIL" "Router listens on port 9001 (api-gateway)" "Port 9001 not open"
fi

if nc -z 127.0.0.1 9002 2>/dev/null; then
    log_test "PASS" "Router listens on port 9002 (data-store)"
else
    log_test "FAIL" "Router listens on port 9002 (data-store)" "Port 9002 not open"
fi

if nc -z 127.0.0.1 9003 2>/dev/null; then
    log_test "PASS" "Router listens on port 9003 (cache-layer)"
else
    log_test "FAIL" "Router listens on port 9003 (cache-layer)" "Port 9003 not open"
fi

# Test 33: TCP proxy forwards data through the router
PROXY_TEST=$(echo "HELLO_PROXY_TEST" | nc -q 1 127.0.0.1 9002 2>/dev/null)
if [ "$PROXY_TEST" = "HELLO_PROXY_TEST" ]; then
    log_test "PASS" "TCP proxy forwards connection through data-store router port"
else
    log_test "FAIL" "TCP proxy forwards connection through data-store router port" "Got: $PROXY_TEST"
fi

# Test 34: Routing stats track total connections
NC_PIDS=""
for i in $(seq 1 4); do
    echo "test$i" | nc -q 1 127.0.0.1 9002 2>/dev/null &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do
    wait $pid 2>/dev/null
done
NC_PIDS=""
sleep 1

RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
TOTAL_CONNS=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = sum(ep.get('total_connections', 0) for ep in d['data'].get('endpoints', []))
print(total)
" 2>/dev/null)
if [ "$TOTAL_CONNS" -ge 4 ] 2>/dev/null; then
    log_test "PASS" "Stats track total connections for data-store"
else
    log_test "FAIL" "Stats track total connections for data-store" "Total connections: $TOTAL_CONNS"
fi

# =====================================================
# TEST GROUP 9: Max Connections Per Endpoint
# =====================================================

echo ""
echo "=== Max Connections Per Endpoint ==="

# data-store has max_connections_per_endpoint = 3
# Set 8092 weight to 0 so only 8091 is eligible
./meshctl set-weight data-store 127.0.0.1:8092 0 2>/dev/null
sleep 1

# Open 3 long-lived connections to fill 8091
MC_PIDS=""
for i in 1 2 3; do
    (sleep 60 | nc 127.0.0.1 9002 >/dev/null 2>&1) &
    MC_PIDS="$MC_PIDS $!"
done
sleep 3

# Test 35: Active connections reached limit
RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
ACTIVE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data'].get('endpoints', []):
    if ep['address'] == '127.0.0.1:8091':
        print(ep.get('active_connections', 0))
" 2>/dev/null)
if [ "$ACTIVE" = "3" ]; then
    log_test "PASS" "3 active connections to endpoint at max_connections limit"
else
    log_test "FAIL" "3 active connections to endpoint at max_connections limit" "Active: $ACTIVE"
fi

# Test 36: 4th connection is rejected when all at capacity
REJECT_TEST=$(echo "test_reject" | nc -w 2 127.0.0.1 9002 2>/dev/null)
REJECT_EXIT=$?
if [ $REJECT_EXIT -ne 0 ] || [ -z "$REJECT_TEST" ]; then
    log_test "PASS" "Connection rejected when all endpoints at max_connections"
else
    log_test "FAIL" "Connection rejected when all endpoints at max_connections" "Connection succeeded unexpectedly"
fi

# Test 37: rejected_connections tracked in stats
RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
REJECTED=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = sum(ep.get('rejected_connections', 0) for ep in d['data'].get('endpoints', []))
print(total)
" 2>/dev/null)
if [ "$REJECTED" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "Stats track rejected_connections"
else
    log_test "FAIL" "Stats track rejected_connections" "Rejected: $REJECTED"
fi

# Cleanup: kill long-lived connections and restore weight
for pid in $MC_PIDS; do
    kill $pid 2>/dev/null
    wait $pid 2>/dev/null
done
MC_PIDS=""
./meshctl set-weight data-store 127.0.0.1:8092 1 2>/dev/null
sleep 1

# =====================================================
# TEST GROUP 10: Config Reload (SIGHUP)
# =====================================================

echo ""
echo "=== Config Reload ==="

# Backup original config
cp /app/config/services.toml /app/config/services.toml.bak

# Modify config: change api-gateway 8081 weight from 5 to 8
set_endpoint_weight_in_config api-gateway 127.0.0.1:8081 8

# Send SIGHUP to trigger reload
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Test 38: SIGHUP reload updated endpoint weight
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
NEW_W=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['weight'])
" 2>/dev/null)
if [ "$NEW_W" = "8" ]; then
    log_test "PASS" "SIGHUP reload updated endpoint weight"
else
    log_test "FAIL" "SIGHUP reload updated endpoint weight" "Weight: $NEW_W"
fi

# Restore config and test meshctl reload
cp /app/config/services.toml.bak /app/config/services.toml

# Test 39: meshctl reload works
RELOAD_OUT=$(./meshctl reload 2>/dev/null)
if echo "$RELOAD_OUT" | grep -q "OK"; then
    log_test "PASS" "meshctl reload returns OK"
else
    log_test "FAIL" "meshctl reload returns OK" "Output: $RELOAD_OUT"
fi

# Test 40: Reload via CLI restored original weight
sleep 1
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RESTORED_W=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['weight'])
" 2>/dev/null)
if [ "$RESTORED_W" = "5" ]; then
    log_test "PASS" "Config reload via meshctl restored original weight"
else
    log_test "FAIL" "Config reload via meshctl restored original weight" "Weight: $RESTORED_W"
fi

# Clean up backup
rm -f /app/config/services.toml.bak

# =====================================================
# TEST GROUP 11: Connection rejected when no healthy endpoints
# =====================================================

echo ""
echo "=== No Healthy Endpoints Rejection ==="

# Test 41: Connection to service with no healthy endpoints is rejected
./meshctl drain cache-layer 127.0.0.1:8071 2>/dev/null
./meshctl drain cache-layer 127.0.0.1:8072 2>/dev/null
./meshctl drain cache-layer 127.0.0.1:8073 2>/dev/null
sleep 1

REJECT_TEST=$(echo "test" | nc -w 2 127.0.0.1 9003 2>/dev/null)
REJECT_EXIT=$?
if [ $REJECT_EXIT -ne 0 ] || [ -z "$REJECT_TEST" ]; then
    log_test "PASS" "Connection rejected when no healthy endpoints available"
else
    log_test "FAIL" "Connection rejected when no healthy endpoints available" "Connection succeeded unexpectedly"
fi

# =====================================================
# TEST GROUP 12: Weight = 0 behavior
# =====================================================

echo ""
echo "=== Weight Zero Behavior ==="

# Test 42: Setting weight to 0 effectively disables endpoint without marking unhealthy
./meshctl set-weight data-store 127.0.0.1:8091 0 2>/dev/null
sleep 1

RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
EP_INFO=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8091':
        print(ep['state'], ep['weight'])
" 2>/dev/null)
if echo "$EP_INFO" | grep -q "healthy 0"; then
    log_test "PASS" "Weight 0 keeps endpoint healthy but with weight 0"
else
    log_test "FAIL" "Weight 0 keeps endpoint healthy but with weight 0" "Got: $EP_INFO"
fi

# Test 43: resolve should not return weight-0 endpoint
RESOLVE_DS=$(./meshctl resolve data-store 2>/dev/null)
if [ "$RESOLVE_DS" = "127.0.0.1:8092" ]; then
    log_test "PASS" "Resolve skips weight-0 endpoint and returns the other one"
else
    log_test "FAIL" "Resolve skips weight-0 endpoint and returns the other one" "Got: $RESOLVE_DS"
fi

# Restore weight
./meshctl set-weight data-store 127.0.0.1:8091 1 2>/dev/null

# =====================================================
# TEST GROUP 13: Graceful Shutdown (moved to end, before R2 tests restart meshd)
# =====================================================

echo ""
echo "=== Graceful Shutdown ==="

# Test 44: SIGTERM triggers graceful shutdown
kill -TERM $MESHD_PID 2>/dev/null
sleep 15

if ! kill -0 $MESHD_PID 2>/dev/null; then
    log_test "PASS" "meshd exits after receiving SIGTERM"
else
    log_test "FAIL" "meshd exits after receiving SIGTERM" "Process still running"
    kill -9 $MESHD_PID 2>/dev/null
fi

# Test 45: Unix socket is cleaned up after shutdown
# Give extra time for socket cleanup (accesslog flush can delay shutdown)
sleep 4
if [ ! -S /tmp/meshd.sock ]; then
    log_test "PASS" "Unix socket cleaned up after shutdown"
else
    log_test "FAIL" "Unix socket cleaned up after shutdown" "Socket still exists"
fi

# =====================================================
# ROUND 2 TESTS: Rate Limiting and Retry
# Restart meshd for Round 2 tests
# =====================================================

echo ""
echo "=== Restarting meshd for Round 2 Tests ==="

rm -f /tmp/meshd.sock
rm -f /app/logs/access.log /app/logs/access.log.1
cd /app
./meshd --config /app/config/services.toml &
MESHD_PID=$!
sleep 3

# Wait for health checks to settle
wait_until 12 service_has_healthy_count api-gateway 3 >/dev/null 2>&1
wait_until 12 service_has_healthy_count data-store 2 >/dev/null 2>&1

# =====================================================
# TEST GROUP R2-1: Rate Limiting IPC and CLI
# =====================================================

echo ""
echo "=== Rate Limiting IPC and CLI ==="

# Test 46: set_rate_limit IPC command returns ok
RESP=$(echo '{"cmd":"set_rate_limit","args":{"name":"api-gateway","rps":100,"burst":100}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
if echo "$RESP" | python3 -c "import sys,json; d=json.load(sys.stdin); assert d['status']=='ok'" 2>/dev/null; then
    log_test "PASS" "set_rate_limit IPC command returns ok"
else
    log_test "FAIL" "set_rate_limit IPC command returns ok" "Response: $RESP"
fi

# Test 47: rate-limit CLI produces table with expected headers
RL_OUTPUT=$(./meshctl rate-limit api-gateway 2>/dev/null)
if echo "$RL_OUTPUT" | grep -q "SERVICE" && echo "$RL_OUTPUT" | grep -q "RPS" && echo "$RL_OUTPUT" | grep -q "BURST" && echo "$RL_OUTPUT" | grep -q "TOKENS" && echo "$RL_OUTPUT" | grep -q "QUEUED" && echo "$RL_OUTPUT" | grep -q "RATE_LIMITED" && echo "$RL_OUTPUT" | grep -q "QUEUE_TIMEOUTS"; then
    log_test "PASS" "meshctl rate-limit produces table with expected headers"
else
    log_test "FAIL" "meshctl rate-limit produces table with expected headers" "Output: $RL_OUTPUT"
fi

# Reset api-gateway rate limit to unlimited for other tests
echo '{"cmd":"set_rate_limit","args":{"name":"api-gateway","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1

# =====================================================
# TEST GROUP R2-2: Rate Limiting Behavior
# =====================================================

echo ""
echo "=== Rate Limiting Behavior ==="

# Set a very low rate limit on data-store: 2 rps, burst 2, no queue
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":2,"burst":2}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Test 48: Rate limiting rejects connections when tokens exhausted
# Fire 6 connections in PARALLEL; first 2 should succeed (burst), rest rejected
rm -f /tmp/rl_result_*
NC_PIDS=""
for i in $(seq 1 6); do
    (echo "rate_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 > /tmp/rl_result_$i 2>/dev/null) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
NC_PIDS=""
SUCCEED=0
REJECTED_COUNT=0
for i in $(seq 1 6); do
    if [ -s /tmp/rl_result_$i ]; then
        SUCCEED=$((SUCCEED + 1))
    else
        REJECTED_COUNT=$((REJECTED_COUNT + 1))
    fi
done
rm -f /tmp/rl_result_*
if [ "$REJECTED_COUNT" -ge 2 ] 2>/dev/null; then
    log_test "PASS" "Rate limiting rejects connections when tokens exhausted"
else
    log_test "FAIL" "Rate limiting rejects connections when tokens exhausted" "Only $REJECTED_COUNT rejected out of 6"
fi

# Test 49: Queue works — connections wait and succeed when tokens replenish
# Set rate limit with queue
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":5,"burst":5}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 2

# Reconfigure: low rps but allow queuing
RESP=$(echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":2,"burst":2}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
sleep 1

# Modify config to set queue depth for data-store
cp /app/config/services.toml /app/config/services.toml.bak
set_service_fields_in_config data-store rate_limit_rps=2 rate_limit_burst=2 rate_limit_queue_depth=3 rate_limit_queue_timeout_ms=2000
./meshctl reload 2>/dev/null
sleep 2

# Send connections: burst fills, then queued ones should wait and eventually succeed
QUEUE_SUCCESS=0
for i in $(seq 1 4); do
    RESULT=$(echo "queue_test_$i" | nc -q 2 127.0.0.1 9002 2>/dev/null)
    if [ -n "$RESULT" ]; then
        QUEUE_SUCCESS=$((QUEUE_SUCCESS + 1))
    fi
done
if [ "$QUEUE_SUCCESS" -ge 3 ] 2>/dev/null; then
    log_test "PASS" "Queued connections succeed when tokens replenish"
else
    log_test "FAIL" "Queued connections succeed when tokens replenish" "Only $QUEUE_SUCCESS succeeded out of 4"
fi

# Test 50: Queue timeout causes rejection
# Set very short timeout via config
set_service_fields_in_config data-store rate_limit_rps=2 rate_limit_burst=2 rate_limit_queue_depth=3 rate_limit_queue_timeout_ms=50
./meshctl reload 2>/dev/null
sleep 2

# Fire 5 connections in PARALLEL with burst=2 and 50ms timeout.
# 2 get tokens, 3 queue. At rps=2, token takes 500ms — all 3 timeout at 50ms.
rm -f /tmp/rl_timeout_*
NC_PIDS=""
for i in $(seq 1 5); do
    (echo "timeout_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 > /tmp/rl_timeout_$i 2>/dev/null) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
NC_PIDS=""
TIMEOUT_REJECTED=0
for i in $(seq 1 5); do
    if [ ! -s /tmp/rl_timeout_$i ]; then
        TIMEOUT_REJECTED=$((TIMEOUT_REJECTED + 1))
    fi
done
rm -f /tmp/rl_timeout_*
if [ "$TIMEOUT_REJECTED" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "Queue timeout causes connection rejection"
else
    log_test "FAIL" "Queue timeout causes connection rejection" "Connection succeeded unexpectedly"
fi

# Test 51: Queue depth exceeded causes rejection
# Set queue_depth to 1, very low rps
set_service_fields_in_config data-store rate_limit_rps=1 rate_limit_burst=1 rate_limit_queue_depth=1 rate_limit_queue_timeout_ms=5000
./meshctl reload 2>/dev/null
sleep 2

# Fire 4 connections in PARALLEL. With burst=1, queue_depth=1:
# 1 gets token, 1 queues, 2 rejected immediately (queue full).
rm -f /tmp/rl_depth_*
NC_PIDS=""
for i in $(seq 1 4); do
    (echo "depth_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 > /tmp/rl_depth_$i 2>/dev/null) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
NC_PIDS=""
DEPTH_REJECTED=0
for i in $(seq 1 4); do
    if [ ! -s /tmp/rl_depth_$i ]; then
        DEPTH_REJECTED=$((DEPTH_REJECTED + 1))
    fi
done
rm -f /tmp/rl_depth_*
if [ "$DEPTH_REJECTED" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "Queue depth exceeded causes connection rejection"
else
    log_test "FAIL" "Queue depth exceeded causes connection rejection" "Connection succeeded unexpectedly"
fi

# =====================================================
# TEST GROUP R2-3: Rate Limit Stats
# =====================================================

echo ""
echo "=== Rate Limit Stats ==="

# Test 52: rate_limited stat is tracked
RESP=$(ipc_request '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}')
RL_STAT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
rl = data.get('rate_limited', 0)
print(rl)
" 2>/dev/null)
if [ "$RL_STAT" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "rate_limited stat is tracked in get_rate_limit_status"
else
    log_test "FAIL" "rate_limited stat is tracked in get_rate_limit_status" "rate_limited: $RL_STAT"
fi

# Test 53: queued stat is tracked
QUEUED_STAT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
q = data.get('queued', 0)
print(q)
" 2>/dev/null)
if [ "$QUEUED_STAT" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "queued stat is tracked in get_rate_limit_status"
else
    log_test "FAIL" "queued stat is tracked in get_rate_limit_status" "queued: $QUEUED_STAT"
fi

# Test 54: queue_timeouts stat is tracked
QT_STAT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
qt = data.get('queue_timeouts', 0)
print(qt)
" 2>/dev/null)
if [ "$QT_STAT" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "queue_timeouts stat is tracked in get_rate_limit_status"
else
    log_test "FAIL" "queue_timeouts stat is tracked in get_rate_limit_status" "queue_timeouts: $QT_STAT"
fi

# Restore config
cp /app/config/services.toml.bak /app/config/services.toml
./meshctl reload 2>/dev/null
sleep 1

# =====================================================
# TEST GROUP R2-4: set-rate-limit CLI
# =====================================================

echo ""
echo "=== set-rate-limit CLI ==="

# Test 55: set-rate-limit CLI updates rate and prints OK
SRL_OUTPUT=$(./meshctl set-rate-limit data-store 50 100 2>/dev/null)
if echo "$SRL_OUTPUT" | grep -q "OK"; then
    log_test "PASS" "meshctl set-rate-limit prints OK"
else
    log_test "FAIL" "meshctl set-rate-limit prints OK" "Output: $SRL_OUTPUT"
fi

# Reset rate limit
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1

# =====================================================
# TEST GROUP R2-5: Rate Limit Reload
# =====================================================

echo ""
echo "=== Rate Limit Config Reload ==="

# Test 56: Rate limit reloadable via config reload
cp /app/config/services.toml /app/config/services.toml.bak
set_service_fields_in_config data-store rate_limit_rps=10 rate_limit_burst=20
./meshctl reload 2>/dev/null
sleep 1

RESP=$(ipc_request '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}')
RELOAD_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if data.get('rps') == 10 and data.get('burst') == 20 and 'tokens_available' in data:
    print('ok')
else:
    print('rps=%s burst=%s' % (data.get('rps'), data.get('burst')))
" 2>/dev/null)
if [ "$RELOAD_CHECK" = "ok" ]; then
    log_test "PASS" "Rate limit config reloadable via config reload"
else
    log_test "FAIL" "Rate limit config reloadable via config reload" "Response: $RESP"
fi

# Restore config
cp /app/config/services.toml.bak /app/config/services.toml
./meshctl reload 2>/dev/null
rm -f /app/config/services.toml.bak
sleep 1

# =====================================================
# TEST GROUP R2-5b: Advanced Rate Limiting
# =====================================================

echo ""
echo "=== Advanced Rate Limiting ==="

# --- Test: Burst independently configurable from RPS ---
# Set rps=1, burst=6 on data-store. With burst=6 the first 6
# connections should be admitted immediately even though rps is only 1.
# First accumulate tokens using actual connection arrivals at high rps,
# then lower rps while preserving the token count.
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":10,"burst":6}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1
echo "prefill_burst" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
# Now lower rps — tokens are preserved at the current bucket level
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":6}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 0.2

rm -f /tmp/rl_burst_*
for i in $(seq 1 8); do
    echo "burst_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 > /tmp/rl_burst_$i 2>/dev/null
    sleep 0.05
done
BURST_OK=0
for i in $(seq 1 8); do
    if [ -s /tmp/rl_burst_$i ]; then
        BURST_OK=$((BURST_OK + 1))
    fi
done
rm -f /tmp/rl_burst_*
if [ "$BURST_OK" -ge 4 ] 2>/dev/null; then
    log_test "PASS" "Burst independently configurable from RPS (burst=6 with rps=1)"
else
    log_test "FAIL" "Burst independently configurable from RPS (burst=6 with rps=1)" "Only $BURST_OK succeeded out of 8 (expected >=4)"
fi

# --- Test: Token bucket refill caps at burst ---
# Set rps=10, burst=3. Exhaust tokens, wait 500ms. Refill should be
# 10*0.5=5, capped at burst=3. Query via IPC to verify.
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":10,"burst":3}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1
# Exhaust all tokens
for i in $(seq 1 5); do
    echo "exhaust_$i" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
done
sleep 0.6
RESP=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
TOKENS=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d['data'].get('tokens_available', 0))
" 2>/dev/null)
TOKENS_OK=$(python3 -c "print('yes' if float('${TOKENS}') >= 2.0 else 'no')" 2>/dev/null)
if [ "$TOKENS_OK" = "yes" ]; then
    log_test "PASS" "Token bucket refills continuously and caps at burst"
else
    log_test "FAIL" "Token bucket refills continuously and caps at burst" "tokens_available=$TOKENS after 600ms with rps=10 burst=3 (expected >= 2.0)"
fi

# --- Test: get_rate_limit_status includes rps and burst fields ---
RPS_FIELD=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
rps = data.get('rps', data.get('current_rps', None))
burst = data.get('burst', data.get('current_burst', None))
if rps is not None and burst is not None:
    print('ok')
else:
    print('missing')
" 2>/dev/null)
if [ "$RPS_FIELD" = "ok" ]; then
    log_test "PASS" "get_rate_limit_status includes rps and burst fields"
else
    log_test "FAIL" "get_rate_limit_status includes rps and burst fields" "Response: $RESP"
fi

# --- Test: Token count capped on set_rate_limit ---
# Current: rps=10, burst=3, tokens should be near 3.
# Set burst=2. Tokens must be capped at 2.
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":10,"burst":2}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 0.2
RESP2=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
TOKENS2=$(echo "$RESP2" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d['data'].get('tokens_available', 0))
" 2>/dev/null)
CAPPED_OK=$(python3 -c "print('yes' if float('${TOKENS2}') <= 2.5 else 'no')" 2>/dev/null)
if [ "$CAPPED_OK" = "yes" ]; then
    log_test "PASS" "Token count capped to new burst on set_rate_limit"
else
    log_test "FAIL" "Token count capped to new burst on set_rate_limit" "tokens=$TOKENS2 after setting burst=2"
fi

# --- Test: Rate limit rejection does NOT open circuit breaker ---
# Set very low rate limit (rps=1, burst=1, no queue). Fire 8 connections.
# 7 will be rate-limited. Circuit breakers should remain closed.
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 2
# Reset circuits first
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
./meshctl reset-circuit data-store 127.0.0.1:8092 2>/dev/null
sleep 1
NC_PIDS=""
for i in $(seq 1 8); do
    (echo "rl_cb_test_$i" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
sleep 1
CB_RESP=$(echo '{"cmd":"get_circuit_breakers","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CB_OPEN=$(echo "$CB_RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data']:
    if ep['circuit_state'] in ('open', 'half_open'):
        total += 1
print(total)
" 2>/dev/null)
if [ "$CB_OPEN" = "0" ]; then
    log_test "PASS" "Rate limit rejection does not open circuit breaker"
else
    log_test "FAIL" "Rate limit rejection does not open circuit breaker" "Open/half-open circuits: $CB_OPEN"
fi

# --- Test: Stats invariant — rate_limited >= queue_timeouts ---
RESP3=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
INVARIANT=$(echo "$RESP3" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
rl = data.get('rate_limited', 0)
qt = data.get('queue_timeouts', 0)
if rl >= qt:
    print('ok')
else:
    print('fail rl=%d qt=%d' % (rl, qt))
" 2>/dev/null)
if [ "$INVARIANT" = "ok" ]; then
    log_test "PASS" "Stats invariant: rate_limited >= queue_timeouts"
else
    log_test "FAIL" "Stats invariant: rate_limited >= queue_timeouts" "$INVARIANT"
fi

# --- Test: Retry backoff delay is actually applied ---
# Configure data-store with retry_delay=500ms, max_retries=1.
# Kill one backend. A connection should take at least 400ms (retry delay).
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
cp /app/config/services.toml /app/config/services.toml.delay_bak
set_service_fields_in_config data-store max_retries=1 retry_delay_ms=500 retry_backoff_multiplier=1.0 retry_max_delay_ms=5000
./meshctl reload 2>/dev/null
sleep 2
kill $BACKEND4_PID 2>/dev/null; wait $BACKEND4_PID 2>/dev/null
sleep 0.5
START_T=$(date +%s%N)
echo "delay_test" | nc -q 2 127.0.0.1 9002 >/dev/null 2>&1
END_T=$(date +%s%N)
ELAPSED_MS=$(( (END_T - START_T) / 1000000 ))
if [ "$ELAPSED_MS" -ge 400 ] 2>/dev/null; then
    log_test "PASS" "Retry backoff delay is actually applied (${ELAPSED_MS}ms >= 400ms)"
else
    log_test "FAIL" "Retry backoff delay is actually applied (${ELAPSED_MS}ms >= 400ms)" "Only ${ELAPSED_MS}ms elapsed"
fi
# Restart backend
socat TCP-LISTEN:8091,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND4_PID=$!
sleep 1
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
cp /app/config/services.toml.delay_bak /app/config/services.toml
./meshctl reload 2>/dev/null
rm -f /app/config/services.toml.delay_bak
sleep 1

# --- Test: Rate limiting isolated between services ---
# data-store was rate-limited. api-gateway should be unaffected.
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1
# Fire 5 connections to api-gateway — all should succeed (no rate limit).
AG_OK=0
for i in $(seq 1 5); do
    RESULT=$(echo "isol_test_$i" | nc -q 2 127.0.0.1 9001 2>/dev/null)
    if [ -n "$RESULT" ]; then
        AG_OK=$((AG_OK + 1))
    fi
done
if [ "$AG_OK" -ge 4 ] 2>/dev/null; then
    log_test "PASS" "Rate limiting isolated between services"
else
    log_test "FAIL" "Rate limiting isolated between services" "Only $AG_OK api-gateway connections succeeded (expected >=4)"
fi

# Reset rate limits
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# =====================================================
# TEST GROUP R2-6: Retry Behavior
# =====================================================

echo ""
echo "=== Retry Behavior ==="

# Configure max_retries for data-store BEFORE killing any backend.
# This way health state remains "healthy" when we kill a backend and
# immediately send connections — the router selects the dead endpoint,
# dial fails, and the retry path is exercised.
cp /app/config/services.toml /app/config/services.toml.bak
set_service_fields_in_config data-store max_retries=3 retry_delay_ms=50 retry_backoff_multiplier=2.0 retry_max_delay_ms=500
./meshctl reload 2>/dev/null
sleep 2

# Now kill 8091. Health state is still "healthy" — it takes
# unhealthy_threshold (3) * health_interval_ms (2000ms) = ~6 seconds
# for the health monitor to mark it unhealthy. We test within that window.
kill $BACKEND4_PID 2>/dev/null
wait $BACKEND4_PID 2>/dev/null
sleep 0.5

# Test 57: Retry on backend failure picks different endpoint
# data-store uses least-connections. With both endpoints at 0 active
# connections, it picks lowest address (8091). Dial to 8091 fails
# (process killed, connection refused), retry picks 8092, succeeds.
RETRY_SUCCESS=0
for i in $(seq 1 5); do
    RESULT=$(echo "retry_test_$i" | nc -q 2 127.0.0.1 9002 2>/dev/null)
    if [ -n "$RESULT" ]; then
        RETRY_SUCCESS=$((RETRY_SUCCESS + 1))
    fi
done
if [ "$RETRY_SUCCESS" -ge 3 ] 2>/dev/null; then
    log_test "PASS" "Retry picks different endpoint on backend failure"
else
    log_test "FAIL" "Retry picks different endpoint on backend failure" "Only $RETRY_SUCCESS succeeded out of 5"
fi

# Test 58: Retry respects max_retries limit
# Kill 8092 too — both backends dead but health state still "healthy" briefly.
# Router selects an endpoint, dial fails, retries exhaust, connection rejected.
kill $BACKEND5_PID 2>/dev/null
wait $BACKEND5_PID 2>/dev/null
sleep 0.5

# Reset circuits in case any were opened during test 57 dial failures
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
./meshctl reset-circuit data-store 127.0.0.1:8092 2>/dev/null
sleep 0.5

RETRY_FAIL_RESULT=$(echo "retry_fail_test" | nc -q 3 127.0.0.1 9002 2>/dev/null)
if [ -z "$RETRY_FAIL_RESULT" ]; then
    log_test "PASS" "Retry respects max_retries limit and rejects when exhausted"
else
    log_test "FAIL" "Retry respects max_retries limit and rejects when exhausted" "Connection succeeded unexpectedly"
fi

# Test 59: Retry failures count toward circuit breaker
# The retry path increments ConsecFail on each failed dial. After tests 57+58,
# both endpoints have accumulated failures. Wait for the health monitor
# to detect the dead backends and open circuits (needs ~6-8 seconds for
# unhealthy_threshold * health_interval to elapse).
# Note: circuit_breaker_timeout_ms = 5000, so circuits may transition to
# half_open during the wait. We check for both open and half_open.
wait_until 12 service_has_open_circuit_count_at_least data-store 1 >/dev/null 2>&1

RESP=$(echo '{"cmd":"get_circuit_breakers","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CB_FAILURES=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data']:
    if ep['circuit_state'] in ('open', 'half_open'):
        total += 1
print(total)
" 2>/dev/null)
if [ "$CB_FAILURES" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "Retry failures count toward circuit breaker (at least 1 endpoint opened)"
else
    log_test "FAIL" "Retry failures count toward circuit breaker (at least 1 endpoint opened)" "Open circuits: $CB_FAILURES"
fi

# Restart backends for remaining tests
socat TCP-LISTEN:8091,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND4_PID=$!
socat TCP-LISTEN:8092,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND5_PID=$!
sleep 1

# Reset circuits
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
./meshctl reset-circuit data-store 127.0.0.1:8092 2>/dev/null

# =====================================================
# TEST GROUP R2-7: Retry Stats
# =====================================================

echo ""
echo "=== Retry and Rate Limit Stats ==="

# Test 60: retries and retry_successes stats tracked
# Stats were accumulated during tests 57 and 58 above.
sleep 2
RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RETRY_STATS=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total_retries = 0
total_retry_success = 0
for ep in d['data'].get('endpoints', []):
    total_retries += ep.get('retries', 0)
    total_retry_success += ep.get('retry_successes', 0)
# Test 57 triggered successful retries, test 58 triggered failed retries
print('%d %d' % (total_retries, total_retry_success))
" 2>/dev/null)
RETRY_TOTAL=$(echo "$RETRY_STATS" | awk '{print $1}')
RETRY_SUCCESS_TOTAL=$(echo "$RETRY_STATS" | awk '{print $2}')
if [ "${RETRY_TOTAL:-0}" -ge 1 ] 2>/dev/null && [ "${RETRY_SUCCESS_TOTAL:-0}" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "retries and retry_successes stats are tracked"
else
    log_test "FAIL" "retries and retry_successes stats are tracked" "Retries: ${RETRY_TOTAL:-0} Retry successes: ${RETRY_SUCCESS_TOTAL:-0}"
fi

# Restore config
cp /app/config/services.toml.bak /app/config/services.toml
./meshctl reload 2>/dev/null
rm -f /app/config/services.toml.bak

# Wait for backends to become healthy after restoring config
wait_until 12 service_has_healthy_count data-store 2 >/dev/null 2>&1

# =====================================================
# ROUND 3 TESTS: Idle Timeout, Connection Tracking, Least-Conn Tie-Breaking
# =====================================================

echo ""
echo "=== Round 3: Least-Connections Tie-Breaking by Weight ==="

R3_BG_PIDS=""

# Ensure both data-store endpoints are healthy, circuits closed, weight known
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
./meshctl reset-circuit data-store 127.0.0.1:8092 2>/dev/null
sleep 1

# Test 61: Least-connections tie-breaking by weight (higher weight wins)
# Set 8091 weight=1, 8092 weight=5. Both at 0 active conns.
# The new tie-breaking logic picks highest weight first.
./meshctl set-weight data-store 127.0.0.1:8091 1 2>/dev/null
./meshctl set-weight data-store 127.0.0.1:8092 5 2>/dev/null
sleep 1

RESOLVE_WEIGHT=$(./meshctl resolve data-store 2>/dev/null)
if [ "$RESOLVE_WEIGHT" = "127.0.0.1:8092" ]; then
    log_test "PASS" "Least-connections tie-breaking picks higher weight endpoint (8092 w=5)"
else
    log_test "FAIL" "Least-connections tie-breaking picks higher weight endpoint (8092 w=5)" "Got: $RESOLVE_WEIGHT"
fi

# Test 62: Least-connections tie-breaking by address when weights equal
# Set both to weight=1. Tie-break by lowest address.
./meshctl set-weight data-store 127.0.0.1:8091 1 2>/dev/null
./meshctl set-weight data-store 127.0.0.1:8092 1 2>/dev/null
sleep 1

RESOLVE_ADDR=$(./meshctl resolve data-store 2>/dev/null)
if [ "$RESOLVE_ADDR" = "127.0.0.1:8091" ]; then
    log_test "PASS" "Least-connections tie-breaking picks lower address when weights equal (8091)"
else
    log_test "FAIL" "Least-connections tie-breaking picks lower address when weights equal (8091)" "Got: $RESOLVE_ADDR"
fi

# =====================================================
# TEST GROUP R3-2: idle_timeout_ms Config
# =====================================================

echo ""
echo "=== Round 3: Idle Timeout Config and Behavior ==="

# Test 63: idle_timeout_ms config field is recognized
cp /app/config/services.toml /app/config/services.toml.bak
set_service_fields_in_config data-store idle_timeout_ms=3000
./meshctl reload 2>/dev/null
sleep 1

RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"data-store"}}')
IDLE_CFG=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if isinstance(data, dict):
    itm = data.get('idle_timeout_ms', 'missing')
    print(itm)
else:
    print('missing')
" 2>/dev/null)
if [ "$IDLE_CFG" = "3000" ]; then
    log_test "PASS" "idle_timeout_ms config field recognized and returned in get_service"
else
    log_test "FAIL" "idle_timeout_ms config field recognized and returned in get_service" "Got: $IDLE_CFG"
fi

# Test 64: Connection closed after idle timeout
# Set idle_timeout_ms=2000 for data-store
set_service_fields_in_config data-store idle_timeout_ms=2000
./meshctl reload 2>/dev/null
sleep 1

# Open a long-lived idle connection (sleep sends no data)
(sleep 60 | nc 127.0.0.1 9002 >/dev/null 2>&1) &
IDLE_CONN_PID=$!
R3_BG_PIDS="$R3_BG_PIDS $IDLE_CONN_PID"
wait_until 5 service_connection_count_at_least data-store 1 >/dev/null 2>&1

# Verify the connection exists in the router's tracking
CONN_BEFORE=$(echo '{"cmd":"get_connections","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d['data']['connections']))" 2>/dev/null)

# Wait for idle timeout to trigger (2000ms + buffer)
sleep 3

# Check connection was closed by the router
CONN_AFTER=$(echo '{"cmd":"get_connections","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d['data']['connections']))" 2>/dev/null)

if [ "$CONN_BEFORE" -ge 1 ] 2>/dev/null && [ "$CONN_AFTER" = "0" ]; then
    log_test "PASS" "Idle connection closed after idle_timeout_ms expires"
else
    log_test "FAIL" "Idle connection closed after idle_timeout_ms expires" "Before: $CONN_BEFORE, After: $CONN_AFTER"
fi
# Cleanup
kill $IDLE_CONN_PID 2>/dev/null
wait $IDLE_CONN_PID 2>/dev/null
R3_BG_PIDS=$(echo "$R3_BG_PIDS" | sed "s/ *$IDLE_CONN_PID */ /g")

# Test 65: Connection NOT closed while active
# Set idle_timeout_ms=3000, then send data every 1 second for 4 seconds
set_service_fields_in_config data-store idle_timeout_ms=3000
./meshctl reload 2>/dev/null
sleep 1

# Script that sends a byte every 1 second for 4 seconds, keeping the connection active
(python3 -c "
import socket, time
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.connect(('127.0.0.1', 9002))
for i in range(4):
    s.send(b'ping\n')
    time.sleep(1)
s.close()
" >/dev/null 2>&1) &
ACTIVE_CONN_PID=$!
R3_BG_PIDS="$R3_BG_PIDS $ACTIVE_CONN_PID"
sleep 5

# After 4+ seconds with data every 1s, the connection should have completed naturally
# (idle_timeout_ms=3000, but we keep resetting with activity)
# The python process exits naturally after 4 iterations, so check if it
# ran the full duration (exit code 0) vs being killed early
wait $ACTIVE_CONN_PID 2>/dev/null
ACTIVE_EXIT=$?
R3_BG_PIDS=$(echo "$R3_BG_PIDS" | sed "s/ *$ACTIVE_CONN_PID */ /g")
if [ "$ACTIVE_EXIT" = "0" ]; then
    log_test "PASS" "Active connection not closed while data is being sent"
else
    log_test "FAIL" "Active connection not closed while data is being sent" "Exit code: $ACTIVE_EXIT"
fi

# Test 66: idle_timeouts stat incremented
# Test 64 above should have triggered at least 1 idle timeout
RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
IDLE_TIMEOUTS=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data'].get('endpoints', []):
    total += ep.get('idle_timeouts', 0)
print(total)
" 2>/dev/null)
if [ "$IDLE_TIMEOUTS" -ge 1 ] 2>/dev/null; then
    log_test "PASS" "idle_timeouts stat incremented after idle connection closed"
else
    log_test "FAIL" "idle_timeouts stat incremented after idle connection closed" "idle_timeouts: $IDLE_TIMEOUTS"
fi

# =====================================================
# TEST GROUP R3-3: get_connections IPC
# =====================================================

echo ""
echo "=== Round 3: Connection Tracking ==="

# Open a long-lived connection so we can inspect it
(sleep 60 | nc 127.0.0.1 9002 >/dev/null 2>&1) &
TRACK_CONN_PID=$!
R3_BG_PIDS="$R3_BG_PIDS $TRACK_CONN_PID"
sleep 2

# Test 67: get_connections returns active connections with required fields
RESP=$(echo '{"cmd":"get_connections","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CONN_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
conns = d['data']['connections']
if len(conns) >= 1:
    c = conns[0]
    required = ['endpoint', 'client', 'age_ms', 'idle_ms']
    if all(k in c for k in required):
        print('ok')
    else:
        print('missing_fields: ' + str([k for k in required if k not in c]))
else:
    print('no_connections')
" 2>/dev/null)
if [ "$CONN_CHECK" = "ok" ]; then
    log_test "PASS" "get_connections returns connections with endpoint, client, age_ms, idle_ms"
else
    log_test "FAIL" "get_connections returns connections with endpoint, client, age_ms, idle_ms" "Got: $CONN_CHECK"
fi

# Test 68: get_connections shows bytes_in and bytes_out fields
BYTES_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
conns = d['data']['connections']
if len(conns) >= 1:
    c = conns[0]
    if 'bytes_in' in c and 'bytes_out' in c:
        print('ok')
    else:
        print('missing_bytes_fields')
else:
    print('no_connections')
" 2>/dev/null)
if [ "$BYTES_CHECK" = "ok" ]; then
    log_test "PASS" "get_connections includes bytes_in and bytes_out fields"
else
    log_test "FAIL" "get_connections includes bytes_in and bytes_out fields" "Got: $BYTES_CHECK"
fi

# Test 69: meshctl connections produces table with correct headers
CONNS_OUTPUT=$(./meshctl connections data-store 2>/dev/null)
if echo "$CONNS_OUTPUT" | grep -q "ENDPOINT" && echo "$CONNS_OUTPUT" | grep -q "CLIENT" && echo "$CONNS_OUTPUT" | grep -q "AGE_MS" && echo "$CONNS_OUTPUT" | grep -q "IDLE_MS" && echo "$CONNS_OUTPUT" | grep -q "BYTES_IN" && echo "$CONNS_OUTPUT" | grep -q "BYTES_OUT"; then
    log_test "PASS" "meshctl connections produces table with correct headers"
else
    log_test "FAIL" "meshctl connections produces table with correct headers" "Output: $CONNS_OUTPUT"
fi

# Kill the tracking connection
kill $TRACK_CONN_PID 2>/dev/null
wait $TRACK_CONN_PID 2>/dev/null
R3_BG_PIDS=$(echo "$R3_BG_PIDS" | sed "s/ *$TRACK_CONN_PID */ /g")
sleep 1

# =====================================================
# TEST GROUP R3-4: Idle Timeout Edge Cases
# =====================================================

echo ""
echo "=== Round 3: Idle Timeout Edge Cases ==="

# Test 70: idle_timeout_ms=0 means disabled (no idle close)
set_service_fields_in_config data-store idle_timeout_ms=0
./meshctl reload 2>/dev/null
sleep 1

(sleep 60 | nc 127.0.0.1 9002 >/dev/null 2>&1) &
NO_IDLE_PID=$!
R3_BG_PIDS="$R3_BG_PIDS $NO_IDLE_PID"
sleep 3

if kill -0 $NO_IDLE_PID 2>/dev/null; then
    log_test "PASS" "idle_timeout_ms=0 disables idle timeout (connection alive after 3s)"
else
    log_test "FAIL" "idle_timeout_ms=0 disables idle timeout (connection alive after 3s)" "Connection was closed"
fi
kill $NO_IDLE_PID 2>/dev/null
wait $NO_IDLE_PID 2>/dev/null
R3_BG_PIDS=$(echo "$R3_BG_PIDS" | sed "s/ *$NO_IDLE_PID */ /g")

# Test 71: Config reload updates idle_timeout_ms from 0 to 2000
set_service_fields_in_config data-store idle_timeout_ms=2000
./meshctl reload 2>/dev/null
sleep 1

RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"data-store"}}')
IDLE_UPDATED=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if isinstance(data, dict):
    print(data.get('idle_timeout_ms', 'missing'))
else:
    print('missing')
" 2>/dev/null)
if [ "$IDLE_UPDATED" = "2000" ]; then
    log_test "PASS" "Config reload updates idle_timeout_ms from 0 to 2000"
else
    log_test "FAIL" "Config reload updates idle_timeout_ms from 0 to 2000" "Got: $IDLE_UPDATED"
fi

# Test 72: Idle timeout stat not incremented for non-idle closes
# Record current idle_timeouts count
RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
IDLE_BEFORE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data'].get('endpoints', []):
    total += ep.get('idle_timeouts', 0)
print(total)
" 2>/dev/null)

# Open a connection, send data immediately, and close it normally (not idle)
echo "quick_test_data" | nc -q 1 127.0.0.1 9002 >/dev/null 2>&1
sleep 1

RESP=$(echo '{"cmd":"get_stats","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
IDLE_AFTER=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data'].get('endpoints', []):
    total += ep.get('idle_timeouts', 0)
print(total)
" 2>/dev/null)
if [ "$IDLE_AFTER" = "$IDLE_BEFORE" ]; then
    log_test "PASS" "Idle timeout stat not incremented for non-idle connection close"
else
    log_test "FAIL" "Idle timeout stat not incremented for non-idle connection close" "Before: $IDLE_BEFORE, After: $IDLE_AFTER"
fi

# Restore config
cp /app/config/services.toml.bak /app/config/services.toml
./meshctl reload 2>/dev/null
rm -f /app/config/services.toml.bak

# Wait for health recovery after config restore
wait_until 12 service_has_healthy_count data-store 2 >/dev/null 2>&1

# =====================================================
# ROUND 4 TESTS: Per-Service Connection Limit Mode + Warm-up
# =====================================================

echo ""
echo "=== Round 4: Per-Service Connection Limit Mode ==="

# Test 73: connection_limit_mode field recognized in get_service response
RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CLM=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if isinstance(data, dict):
    print(data.get('connection_limit_mode', 'missing'))
else:
    print('missing')
" 2>/dev/null)
if [ "$CLM" = "per-service" ]; then
    log_test "PASS" "connection_limit_mode field is per-service for data-store"
else
    log_test "FAIL" "connection_limit_mode field is per-service for data-store" "Got: $CLM"
fi

# Test 74: Per-service mode enforces total limit across all endpoints
# data-store has max_connections_per_endpoint=3 in per-service mode = total 3
# Open 3 connections (can go to either endpoint)
R4_BG_PIDS=""
rm -f /tmp/r4_conn_*
for i in 1 2 3; do
    (sleep 60 | nc 127.0.0.1 9002 >/dev/null 2>&1) &
    R4_BG_PIDS="$R4_BG_PIDS $!"
done
sleep 2

# Check all 3 connected
RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
TOTAL_ACTIVE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
total = 0
for ep in d['data']['endpoints']:
    total += ep.get('active_connections', 0)
print(total)
" 2>/dev/null)

# Try a 4th connection - should be rejected
FOURTH_RESULT=$(echo "test_rejected" | timeout 3 nc -q 1 127.0.0.1 9002 2>/dev/null)

if [ "$TOTAL_ACTIVE" = "3" ] && [ -z "$FOURTH_RESULT" ]; then
    log_test "PASS" "Per-service mode limits total connections to 3 across all endpoints"
else
    log_test "FAIL" "Per-service mode limits total connections to 3 across all endpoints" "Active: $TOTAL_ACTIVE, 4th result: '$FOURTH_RESULT'"
fi

# Clean up per-service connections
for pid in $R4_BG_PIDS; do
    kill $pid 2>/dev/null
    wait $pid 2>/dev/null
done
R4_BG_PIDS=""
sleep 1

# Test 75: Per-endpoint mode still works for other services
# api-gateway uses per-endpoint (default), each endpoint has its own limit
RESP=$(echo '{"cmd":"get_service","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
AG_CLM=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if isinstance(data, dict):
    print(data.get('connection_limit_mode', 'missing'))
else:
    print('missing')
" 2>/dev/null)
if [ "$AG_CLM" = "per-endpoint" ]; then
    log_test "PASS" "api-gateway uses per-endpoint connection limit mode (default)"
else
    log_test "FAIL" "api-gateway uses per-endpoint connection limit mode (default)" "Got: $AG_CLM"
fi

# Test 76: Config reload can switch connection_limit_mode
cp /app/config/services.toml /app/config/services.toml.r4bak
set_service_fields_in_config data-store connection_limit_mode='"per-endpoint"'
./meshctl reload 2>/dev/null
sleep 1

RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CLM_AFTER=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d['data']
if isinstance(data, dict):
    print(data.get('connection_limit_mode', 'missing'))
else:
    print('missing')
" 2>/dev/null)
if [ "$CLM_AFTER" = "per-endpoint" ]; then
    log_test "PASS" "Config reload switches connection_limit_mode from per-service to per-endpoint"
else
    log_test "FAIL" "Config reload switches connection_limit_mode from per-service to per-endpoint" "Got: $CLM_AFTER"
fi

# Restore config
cp /app/config/services.toml.r4bak /app/config/services.toml
./meshctl reload 2>/dev/null
rm -f /app/config/services.toml.r4bak
sleep 1

echo ""
echo "=== Round 4: Endpoint Warm-up ==="

# Test 77: warmup_duration_ms recognized in config
# data-store endpoints should have warmup_duration_ms set
RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
WARMUP_PRESENT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eps = d['data']['endpoints']
has_warmup = any('warming_up' in ep for ep in eps)
print('yes' if has_warmup else 'no')
" 2>/dev/null)
if [ "$WARMUP_PRESENT" = "yes" ]; then
    log_test "PASS" "warming_up field present in get_service endpoint response"
else
    log_test "FAIL" "warming_up field present in get_service endpoint response" "Field not found"
fi

# Test 78: After reset-circuit, endpoint enters warm-up
# First, open circuit on 8091 by killing backend, then restart and reset
kill $BACKEND4_PID 2>/dev/null
wait $BACKEND4_PID 2>/dev/null
wait_until 12 endpoint_circuit_state_in data-store 127.0.0.1:8091 open,half_open >/dev/null 2>&1
# Restart backend
socat TCP-LISTEN:8091,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND4_PID=$!
sleep 1

# Reset circuit to trigger warm-up
./meshctl reset-circuit data-store 127.0.0.1:8091 2>/dev/null
wait_until 6 endpoint_is_warming_up data-store 127.0.0.1:8091 >/dev/null 2>&1

RESP=$(echo '{"cmd":"get_service","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
WARMING=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8091':
        print('true' if ep.get('warming_up', False) else 'false')
        break
" 2>/dev/null)
if [ "$WARMING" = "true" ]; then
    log_test "PASS" "Endpoint enters warm-up state after reset-circuit"
else
    log_test "FAIL" "Endpoint enters warm-up state after reset-circuit" "warming_up: $WARMING"
fi

# Test 79: During warm-up, effective_weight is 25% of config weight
RESP=$(echo '{"cmd":"get_warmup_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
WARMUP_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['endpoint'] == '127.0.0.1:8091':
        ew = ep.get('effective_weight', -1)
        cw = ep.get('config_weight', -1)
        # effective_weight should be max(1, floor(cw * 0.25))
        expected = max(1, cw // 4)
        if ew == expected:
            print('ok')
        else:
            print(f'mismatch: ew={ew} expected={expected} cw={cw}')
        break
else:
    print('endpoint_not_found')
" 2>/dev/null)
if [ "$WARMUP_CHECK" = "ok" ]; then
    log_test "PASS" "During warm-up, effective_weight is 25% of config weight"
else
    log_test "FAIL" "During warm-up, effective_weight is 25% of config weight" "$WARMUP_CHECK"
fi

# Test 80: After warm-up expires, effective_weight equals config_weight
# Wait for warm-up to expire.
wait_until 12 endpoint_warmup_complete data-store 127.0.0.1:8091 >/dev/null 2>&1

RESP=$(echo '{"cmd":"get_warmup_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
POST_WARMUP=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['endpoint'] == '127.0.0.1:8091':
        ew = ep.get('effective_weight', -1)
        cw = ep.get('config_weight', -1)
        wu = ep.get('warming_up', True)
        if not wu and ew == cw:
            print('ok')
        else:
            print(f'warming_up={wu} ew={ew} cw={cw}')
        break
else:
    print('endpoint_not_found')
" 2>/dev/null)
if [ "$POST_WARMUP" = "ok" ]; then
    log_test "PASS" "After warm-up expires, effective_weight equals config_weight"
else
    log_test "FAIL" "After warm-up expires, effective_weight equals config_weight" "$POST_WARMUP"
fi

# Test 81: get_warmup_status returns correct fields
RESP=$(echo '{"cmd":"get_warmup_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
FIELDS_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d['status'] != 'ok':
    print('bad_status')
elif not isinstance(d['data'], list) or len(d['data']) == 0:
    print('no_data')
else:
    ep = d['data'][0]
    required = ['endpoint', 'warming_up', 'warmup_remaining_ms', 'effective_weight', 'config_weight']
    missing = [f for f in required if f not in ep]
    if missing:
        print('missing: ' + ', '.join(missing))
    else:
        print('ok')
" 2>/dev/null)
if [ "$FIELDS_CHECK" = "ok" ]; then
    log_test "PASS" "get_warmup_status returns all required fields"
else
    log_test "FAIL" "get_warmup_status returns all required fields" "$FIELDS_CHECK"
fi

# Test 82: meshctl warmup produces table with correct headers
WARMUP_OUT=$(./meshctl warmup data-store 2>/dev/null)
if echo "$WARMUP_OUT" | grep -q "ENDPOINT" && echo "$WARMUP_OUT" | grep -q "WARMING_UP" && echo "$WARMUP_OUT" | grep -q "REMAINING_MS" && echo "$WARMUP_OUT" | grep -q "EFFECTIVE_WEIGHT" && echo "$WARMUP_OUT" | grep -q "CONFIG_WEIGHT"; then
    log_test "PASS" "meshctl warmup produces table with correct headers"
else
    log_test "FAIL" "meshctl warmup produces table with correct headers" "Output: $WARMUP_OUT"
fi

# =====================================================
# ROUND 5 TESTS: Access Logging
# =====================================================

echo ""
echo "=== Round 5: Access Logging ==="

# By this point many connections have been made (tests 30-82 generated traffic).
# Give async logger time to flush.
sleep 2

# Test 83: access.log file exists after connections have been made
if [ -f /app/logs/access.log ]; then
    log_test "PASS" "access.log file exists after connections"
else
    log_test "FAIL" "access.log file exists after connections" "/app/logs/access.log not found"
fi

# Test 84: Access log entries are valid JSON lines with required fields
VALID_LINES=$(python3 -c "
import json, sys
required = ['ts', 'service', 'client', 'endpoint', 'bytes_in', 'bytes_out', 'duration_ms', 'result', 'retried', 'retry_count']
valid = 0
total = 0
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            total += 1
            try:
                entry = json.loads(line)
                if all(k in entry for k in required):
                    valid += 1
            except json.JSONDecodeError:
                pass
    if total > 0 and valid == total:
        print('ok')
    elif total == 0:
        print('no_entries')
    else:
        print(f'invalid: {total - valid} of {total} entries missing fields or bad JSON')
except FileNotFoundError:
    print('file_not_found')
" 2>/dev/null)
if [ "$VALID_LINES" = "ok" ]; then
    log_test "PASS" "Access log entries are valid JSON lines with all required fields"
else
    log_test "FAIL" "Access log entries are valid JSON lines with all required fields" "$VALID_LINES"
fi

# Test 85: Successful connection writes access log with result="success"
# Make a successful connection through data-store
echo "access_log_success_test" | nc -q 1 127.0.0.1 9002 >/dev/null 2>&1
sleep 2

SUCCESS_ENTRY=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'success':
                    found = True
                    break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'no_success_entry')
" 2>/dev/null)
if [ "$SUCCESS_ENTRY" = "ok" ]; then
    log_test "PASS" "Successful connection writes access log with result=success"
else
    log_test "FAIL" "Successful connection writes access log with result=success" "$SUCCESS_ENTRY"
fi

# Test 86: Rate-limited connection writes access log with result="rejected_rate_limit"
# Set very low rate limit, fire burst to trigger rate limiting
echo '{"cmd":"set_rate_limit","args":{"name":"api-gateway","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Fire 5 connections in parallel to exhaust tokens
rm -f /tmp/r5_rl_*
NC_PIDS=""
for i in $(seq 1 5); do
    (echo "rl_log_test_$i" | timeout 3 nc -q 1 127.0.0.1 9001 > /tmp/r5_rl_$i 2>/dev/null) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
NC_PIDS=""
rm -f /tmp/r5_rl_*
sleep 2

# Reset rate limit
echo '{"cmd":"set_rate_limit","args":{"name":"api-gateway","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1

RL_LOG_ENTRY=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'rejected_rate_limit':
                    found = True
                    break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'no_rate_limit_entry')
" 2>/dev/null)
if [ "$RL_LOG_ENTRY" = "ok" ]; then
    log_test "PASS" "Rate-limited connection writes access log with result=rejected_rate_limit"
else
    log_test "FAIL" "Rate-limited connection writes access log with result=rejected_rate_limit" "$RL_LOG_ENTRY"
fi

# Test 87: get_access_log IPC returns last N entries as JSON array
RESP=$(echo '{"cmd":"get_access_log","args":{"last_n":5}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
AL_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') == 'ok' and isinstance(d.get('data'), list) and len(d['data']) <= 5 and len(d['data']) >= 1:
    print('ok')
else:
    print(f'bad: status={d.get(\"status\")} type={type(d.get(\"data\")).__name__} len={len(d.get(\"data\", []))}')
" 2>/dev/null)
if [ "$AL_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log IPC returns last N entries as JSON array"
else
    log_test "FAIL" "get_access_log IPC returns last N entries as JSON array" "$AL_CHECK"
fi

# Test 88: get_access_log with service filter returns only that service's entries
RESP=$(echo '{"cmd":"get_access_log","args":{"service":"data-store","last_n":50}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
SVC_FILTER_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data'), list):
    print('not_array')
elif len(d['data']) == 0:
    print('empty')
else:
    all_match = all(e.get('service') == 'data-store' for e in d['data'])
    if all_match:
        print('ok')
    else:
        services = set(e.get('service') for e in d['data'])
        print(f'mixed_services: {services}')
" 2>/dev/null)
if [ "$SVC_FILTER_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log with service filter returns only that service entries"
else
    log_test "FAIL" "get_access_log with service filter returns only that service entries" "$SVC_FILTER_CHECK"
fi

# Test 89: meshctl access-log prints JSON array
AL_OUTPUT=$(./meshctl access-log 2>/dev/null)
AL_CLI_CHECK=$(echo "$AL_OUTPUT" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if isinstance(d, list) and len(d) >= 1:
    print('ok')
else:
    print(f'bad: type={type(d).__name__} len={len(d) if isinstance(d, list) else \"n/a\"}')
" 2>/dev/null)
if [ "$AL_CLI_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-log prints JSON array"
else
    log_test "FAIL" "meshctl access-log prints JSON array" "Output: $(echo "$AL_OUTPUT" | head -c 200)"
fi

# Test 90: meshctl access-log with --last flag limits entries
AL_LAST_OUTPUT=$(./meshctl access-log --last 3 2>/dev/null)
AL_LAST_CHECK=$(echo "$AL_LAST_OUTPUT" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if isinstance(d, list) and len(d) <= 3 and len(d) >= 1:
    print('ok')
else:
    print(f'bad: type={type(d).__name__} len={len(d) if isinstance(d, list) else \"n/a\"}')
" 2>/dev/null)
if [ "$AL_LAST_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-log --last 3 limits entries to at most 3"
else
    log_test "FAIL" "meshctl access-log --last 3 limits entries to at most 3" "Output: $(echo "$AL_LAST_OUTPUT" | head -c 200)"
fi

# Test 91: Log rotation: writing >1MB creates access.log.1
# Generate many connections to fill up the log past 1MB
# Each log entry is roughly 150-300 bytes. Need ~4000-7000 entries for 1MB.
# We'll use a tight loop with parallel connections to fill it fast.
echo "Generating traffic for log rotation test..."
for batch in $(seq 1 40); do
    NC_PIDS=""
    for i in $(seq 1 200); do
        (echo "rotation_test_${batch}_${i}" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1) &
        NC_PIDS="$NC_PIDS $!"
    done
    for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
    NC_PIDS=""
done
# Give async logger time to flush all entries
sleep 5

# Check if rotation happened
if [ -f /app/logs/access.log.1 ]; then
    log_test "PASS" "Log rotation creates access.log.1 when access.log exceeds 1MB"
else
    # Check current file size — maybe not enough traffic yet
    CURRENT_SIZE=$(stat -c%s /app/logs/access.log 2>/dev/null || echo 0)
    log_test "FAIL" "Log rotation creates access.log.1 when access.log exceeds 1MB" "access.log.1 not found, current log size: $CURRENT_SIZE bytes"
fi

# Test 92: Access log entries include correct endpoint address
# Check both access.log and access.log.1 since rotation may have moved entries
ENDPOINT_CHECK=$(python3 -c "
import json
found_with_endpoint = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'success' and entry.get('endpoint', '') != '':
                        ep = entry['endpoint']
                        if ':' in ep and '127.0.0.1' in ep:
                            found_with_endpoint = True
                            break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found_with_endpoint:
        break
print('ok' if found_with_endpoint else 'no_endpoint_entry')
" 2>/dev/null)
if [ "$ENDPOINT_CHECK" = "ok" ]; then
    log_test "PASS" "Access log entries include correct endpoint address for successful connections"
else
    log_test "FAIL" "Access log entries include correct endpoint address for successful connections" "$ENDPOINT_CHECK"
fi

# =====================================================
# Test 93: get_access_log with result filter returns only matching entries
RESP=$(echo '{"cmd":"get_access_log","args":{"result":"success","last_n":50}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RESULT_FILTER_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data'), list):
    print('not_array')
elif len(d['data']) == 0:
    print('empty')
else:
    all_success = all(e.get('result') == 'success' for e in d['data'])
    if all_success:
        print('ok')
    else:
        results = set(e.get('result') for e in d['data'])
        print(f'mixed: {results}')
" 2>/dev/null)
if [ "$RESULT_FILTER_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log with result=success filter returns only success entries"
else
    log_test "FAIL" "get_access_log with result=success filter returns only success entries" "$RESULT_FILTER_CHECK"
fi

# Test 94: get_access_log with result filter for rejected_rate_limit
RESP=$(echo '{"cmd":"get_access_log","args":{"result":"rejected_rate_limit","last_n":50}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RL_FILTER_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data'), list):
    print('not_array')
elif len(d['data']) == 0:
    print('empty')
else:
    all_rl = all(e.get('result') == 'rejected_rate_limit' for e in d['data'])
    if all_rl:
        print('ok')
    else:
        results = set(e.get('result') for e in d['data'])
        print(f'mixed: {results}')
" 2>/dev/null)
if [ "$RL_FILTER_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log with result=rejected_rate_limit filter returns only rate-limit entries"
else
    log_test "FAIL" "get_access_log with result=rejected_rate_limit filter returns only rate-limit entries" "$RL_FILTER_CHECK"
fi

# Test 95: get_access_log combining service + result + last_n filters
RESP=$(echo '{"cmd":"get_access_log","args":{"service":"data-store","result":"success","last_n":3}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
COMBO_FILTER_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data'), list):
    print('not_array')
elif len(d['data']) == 0:
    print('empty')
elif len(d['data']) > 3:
    print(f'too_many: {len(d[\"data\"])}')
else:
    all_ok = all(e.get('service') == 'data-store' and e.get('result') == 'success' for e in d['data'])
    if all_ok:
        print('ok')
    else:
        print(f'filter_mismatch')
" 2>/dev/null)
if [ "$COMBO_FILTER_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log combining service + result + last_n filters works"
else
    log_test "FAIL" "get_access_log combining service + result + last_n filters works" "$COMBO_FILTER_CHECK"
fi

# Test 96: get_access_log with min_duration_ms filter
# Make a long connection to have an entry with non-zero duration
(echo "long_test_data"; sleep 2; echo "done") | timeout 5 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 1
RESP=$(echo '{"cmd":"get_access_log","args":{"min_duration_ms":500,"last_n":50}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
MIN_DUR_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data'), list):
    print('not_array')
elif len(d['data']) == 0:
    print('no_entries_above_500ms')
else:
    all_above = all(e.get('duration_ms', 0) >= 500 for e in d['data'])
    if all_above:
        print('ok')
    else:
        durs = [e.get('duration_ms', 0) for e in d['data']]
        print(f'below_threshold: min={min(durs)}')
" 2>/dev/null)
if [ "$MIN_DUR_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log with min_duration_ms filter returns only entries above threshold"
else
    log_test "FAIL" "get_access_log with min_duration_ms filter returns only entries above threshold" "$MIN_DUR_CHECK"
fi

# Test 97: get_access_stats returns correct structure
RESP=$(echo '{"cmd":"get_access_stats","args":{}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
STATS_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
    sys.exit()
data = d.get('data', {})
if not isinstance(data.get('total_requests'), int) or data['total_requests'] <= 0:
    print(f'bad_total: {data.get(\"total_requests\")}')
    sys.exit()
by_result = data.get('by_result', {})
if not isinstance(by_result, dict) or len(by_result) == 0:
    print(f'bad_by_result: {type(by_result).__name__} len={len(by_result) if isinstance(by_result, dict) else \"n/a\"}')
    sys.exit()
# Check that success exists and has required fields
if 'success' not in by_result:
    print(f'no_success_key: keys={list(by_result.keys())}')
    sys.exit()
s = by_result['success']
required = ['count', 'avg_duration_ms', 'total_bytes_in', 'total_bytes_out']
missing = [k for k in required if k not in s]
if missing:
    print(f'missing_fields: {missing}')
    sys.exit()
if not isinstance(s['count'], int) or s['count'] <= 0:
    print(f'bad_count: {s[\"count\"]}')
    sys.exit()
print('ok')
" 2>/dev/null)
if [ "$STATS_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_stats returns correct structure with total_requests and by_result"
else
    log_test "FAIL" "get_access_stats returns correct structure with total_requests and by_result" "$STATS_CHECK"
fi

# Test 98: get_access_stats with service filter
RESP=$(echo '{"cmd":"get_access_stats","args":{"service":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
STATS_SVC_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
elif not isinstance(d.get('data', {}).get('total_requests'), int):
    print('bad_structure')
elif d['data']['total_requests'] <= 0:
    print('zero_requests')
else:
    print('ok')
" 2>/dev/null)
if [ "$STATS_SVC_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_stats with service filter returns stats for that service"
else
    log_test "FAIL" "get_access_stats with service filter returns stats for that service" "$STATS_SVC_CHECK"
fi

# Test 99: meshctl access-stats prints table with correct headers
STATS_OUTPUT=$(./meshctl access-stats 2>/dev/null)
if echo "$STATS_OUTPUT" | grep -q "RESULT" && echo "$STATS_OUTPUT" | grep -q "COUNT" && echo "$STATS_OUTPUT" | grep -q "AVG_DURATION_MS" && echo "$STATS_OUTPUT" | grep -q "TOTAL_BYTES_IN" && echo "$STATS_OUTPUT" | grep -q "TOTAL_BYTES_OUT"; then
    log_test "PASS" "meshctl access-stats prints table with RESULT, COUNT, AVG_DURATION_MS, TOTAL_BYTES_IN, TOTAL_BYTES_OUT headers"
else
    log_test "FAIL" "meshctl access-stats prints table with correct headers" "Output: $(echo "$STATS_OUTPUT" | head -c 300)"
fi

# Test 100: meshctl access-stats shows success result type with data
STATS_OUTPUT=$(./meshctl access-stats 2>/dev/null)
STATS_ROW_CHECK=$(echo "$STATS_OUTPUT" | python3 -c "
import sys
lines = sys.stdin.read().strip().split('\n')
found_success = False
for line in lines[1:]:  # skip header
    parts = line.split()
    if len(parts) >= 5 and parts[0] == 'success':
        count = int(parts[1])
        if count > 0:
            found_success = True
            break
print('ok' if found_success else 'no_success_row')
" 2>/dev/null)
if [ "$STATS_ROW_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-stats shows success row with count > 0"
else
    log_test "FAIL" "meshctl access-stats shows success row with count > 0" "$STATS_ROW_CHECK"
fi

# Test 101: meshctl access-log --result flag filters entries
AL_RESULT_OUTPUT=$(./meshctl access-log --result success --last 10 2>/dev/null)
AL_RESULT_CHECK=$(echo "$AL_RESULT_OUTPUT" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if not isinstance(d, list) or len(d) == 0:
    print('empty_or_not_array')
else:
    all_success = all(e.get('result') == 'success' for e in d)
    if all_success:
        print('ok')
    else:
        print(f'mixed: {set(e.get(\"result\") for e in d)}')
" 2>/dev/null)
if [ "$AL_RESULT_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-log --result success filters to only success entries"
else
    log_test "FAIL" "meshctl access-log --result success filters to only success entries" "Output: $(echo "$AL_RESULT_OUTPUT" | head -c 200)"
fi

# Test 102: Access log byte tracking — success entries have non-zero bytes
BYTE_CHECK=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'success' and (entry.get('bytes_in', 0) > 0 or entry.get('bytes_out', 0) > 0):
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found:
        break
print('ok' if found else 'no_nonzero_bytes')
" 2>/dev/null)
if [ "$BYTE_CHECK" = "ok" ]; then
    log_test "PASS" "Access log success entries have non-zero bytes_in or bytes_out"
else
    log_test "FAIL" "Access log success entries have non-zero bytes_in or bytes_out" "$BYTE_CHECK"
fi

# Test 103: Access log contains idle_timeout result entries
# Trigger idle timeout: send data then wait for idle_timeout_ms (set to 5000 for data-store)
(echo "idle_test_data" | timeout 8 nc 127.0.0.1 9002) >/dev/null 2>&1 &
IDLE_PID=$!
sleep 7
kill $IDLE_PID 2>/dev/null; wait $IDLE_PID 2>/dev/null
sleep 1
IDLE_LOG_CHECK=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line: continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'idle_timeout':
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found: break
print('ok' if found else 'no_idle_timeout_entry')
" 2>/dev/null)
if [ "$IDLE_LOG_CHECK" = "ok" ]; then
    log_test "PASS" "Access log contains idle_timeout result entries"
else
    log_test "FAIL" "Access log contains idle_timeout result entries" "$IDLE_LOG_CHECK"
fi

# Test 104: Access log contains rejected_conn_limit entries
# data-store has per-service limit of 3, so saturate it
DS_PORT=9002
NC_HOLD_PIDS=""
for i in 1 2 3 4; do
    (sleep 10 | nc 127.0.0.1 $DS_PORT >/dev/null 2>&1) &
    NC_HOLD_PIDS="$NC_HOLD_PIDS $!"
    sleep 0.3
done
sleep 1
# The 4th connection should be rejected
# Kill held connections
for pid in $NC_HOLD_PIDS; do kill $pid 2>/dev/null; done
wait $NC_HOLD_PIDS 2>/dev/null
sleep 1
CONN_LIMIT_LOG_CHECK=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line: continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'rejected_conn_limit':
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found: break
print('ok' if found else 'no_rejected_conn_limit_entry')
" 2>/dev/null)
if [ "$CONN_LIMIT_LOG_CHECK" = "ok" ]; then
    log_test "PASS" "Access log contains rejected_conn_limit result entries"
else
    log_test "FAIL" "Access log contains rejected_conn_limit result entries" "$CONN_LIMIT_LOG_CHECK"
fi

# Test 105: get_access_stats total_requests equals sum of by_result counts
RESP=$(echo '{"cmd":"get_access_stats","args":{}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CONSISTENCY_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
    sys.exit()
data = d['data']
total = data.get('total_requests', -1)
by_result = data.get('by_result', {})
count_sum = sum(r.get('count', 0) for r in by_result.values())
if total == count_sum and total > 0:
    print('ok')
else:
    print(f'mismatch: total={total} sum={count_sum}')
" 2>/dev/null)
if [ "$CONSISTENCY_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_stats total_requests equals sum of per-result counts"
else
    log_test "FAIL" "get_access_stats total_requests equals sum of per-result counts" "$CONSISTENCY_CHECK"
fi

# Test 106: get_access_log with last_n=0 returns all matching entries (no limit)
echo '{"cmd":"get_access_log","args":{"last_n":0}}' | socat - UNIX-CONNECT:/tmp/meshd.sock > /tmp/al_all.json 2>/dev/null
echo '{"cmd":"get_access_log","args":{"last_n":20}}' | socat - UNIX-CONNECT:/tmp/meshd.sock > /tmp/al_20.json 2>/dev/null
ZERO_CHECK=$(python3 -c "
import json
all_resp = json.load(open('/tmp/al_all.json'))
twenty_resp = json.load(open('/tmp/al_20.json'))
all_data = all_resp.get('data', [])
twenty_data = twenty_resp.get('data', [])
if not isinstance(all_data, list) or not isinstance(twenty_data, list):
    print('bad_type')
elif len(all_data) > len(twenty_data):
    print('ok')
elif len(all_data) == len(twenty_data) and len(all_data) <= 20:
    print('ok')
else:
    print(f'all={len(all_data)} twenty={len(twenty_data)}')
" 2>/dev/null)
if [ "$ZERO_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_log with last_n=0 returns all entries (no limit)"
else
    log_test "FAIL" "get_access_log with last_n=0 returns all entries (no limit)" "$ZERO_CHECK"
fi

# Test 107: meshctl access-stats result types are sorted alphabetically
STATS_OUTPUT=$(./meshctl access-stats 2>/dev/null)
SORT_CHECK=$(echo "$STATS_OUTPUT" | python3 -c "
import sys
lines = sys.stdin.read().strip().split('\n')
if len(lines) < 2:
    print('too_few_lines')
else:
    results = []
    for line in lines[1:]:
        parts = line.split()
        if parts:
            results.append(parts[0])
    if results == sorted(results):
        print('ok')
    else:
        print(f'unsorted: {results}')
" 2>/dev/null)
if [ "$SORT_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-stats result types are sorted alphabetically"
else
    log_test "FAIL" "meshctl access-stats result types are sorted alphabetically" "$SORT_CHECK"
fi

# Test 108: get_access_stats avg_duration_ms for rejected entries is a non-negative integer
RESP=$(echo '{"cmd":"get_access_stats","args":{}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
REJECT_DUR_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
    sys.exit()
by_result = d['data'].get('by_result', {})
bad = []
for result_type, stats in by_result.items():
    if result_type.startswith('rejected_'):
        value = stats.get('avg_duration_ms', -1)
        if not isinstance(value, int) or value < 0:
            bad.append(f'{result_type}={value}')
if bad:
    print(f'invalid: {bad}')
elif not any(r.startswith('rejected_') for r in by_result):
    print('no_rejected_types')
else:
    print('ok')
" 2>/dev/null)
if [ "$REJECT_DUR_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_stats avg_duration_ms for rejected entries is a non-negative integer"
else
    log_test "FAIL" "get_access_stats avg_duration_ms for rejected entries is a non-negative integer" "$REJECT_DUR_CHECK"
fi

# Test 109: get_access_stats includes multiple result types
RESP=$(echo '{"cmd":"get_access_stats","args":{}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
MULTI_TYPE_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
    sys.exit()
by_result = d['data'].get('by_result', {})
types = list(by_result.keys())
if len(types) >= 2:
    print('ok')
else:
    print(f'only_{len(types)}_types: {types}')
" 2>/dev/null)
if [ "$MULTI_TYPE_CHECK" = "ok" ]; then
    log_test "PASS" "get_access_stats includes at least 2 different result types"
else
    log_test "FAIL" "get_access_stats includes at least 2 different result types" "$MULTI_TYPE_CHECK"
fi

# Test 110: meshctl access-stats for specific service shows filtered data
STATS_SVC_OUTPUT=$(./meshctl access-stats data-store 2>/dev/null)
SVC_STATS_CLI_CHECK=$(echo "$STATS_SVC_OUTPUT" | python3 -c "
import sys
lines = sys.stdin.read().strip().split('\n')
if len(lines) < 2:
    print('too_few_lines')
else:
    # Should have header + at least one data row
    header = lines[0]
    if 'RESULT' in header and 'COUNT' in header:
        has_data = False
        for line in lines[1:]:
            parts = line.split()
            if len(parts) >= 2:
                try:
                    count = int(parts[1])
                    if count > 0:
                        has_data = True
                        break
                except ValueError:
                    pass
        print('ok' if has_data else 'no_data_rows')
    else:
        print(f'bad_header: {header[:80]}')
" 2>/dev/null)
if [ "$SVC_STATS_CLI_CHECK" = "ok" ]; then
    log_test "PASS" "meshctl access-stats data-store shows filtered stats with data"
else
    log_test "FAIL" "meshctl access-stats data-store shows filtered stats with data" "$SVC_STATS_CLI_CHECK"
fi

# ROUND 6 TESTS: Access Log Fixes
# =====================================================

echo ""
echo "=== Round 6: Access Log Fixes ==="

# Test 111: Queue timeout increments both queue_timeouts and rate_limited
# Add rate limit + queue config to data-store and reload
set_service_fields_in_config data-store rate_limit_rps=1 rate_limit_burst=1 rate_limit_queue_depth=1 rate_limit_queue_timeout_ms=200
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Set data-store rps=1, burst=1 via IPC (in case reload didn't apply)
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Record baseline stats
BASELINE=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
BASELINE_QT=$(echo "$BASELINE" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('data',{}).get('queue_timeouts',0))" 2>/dev/null)
BASELINE_RL=$(echo "$BASELINE" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('data',{}).get('rate_limited',0))" 2>/dev/null)

# Exhaust token
echo "qt_test_0" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 0.1

# Send more — will queue and timeout (200ms)
NC_PIDS=""
for i in $(seq 1 3); do
    (echo "qt_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 >/dev/null 2>&1) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
NC_PIDS=""
sleep 1

# Check deltas
RESP=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
QT_RL_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d.get('data', {})
qt = data.get('queue_timeouts', 0) - $BASELINE_QT
rl = data.get('rate_limited', 0) - $BASELINE_RL
# queue_timeouts delta >= 1 AND rate_limited delta >= queue_timeouts delta
if qt >= 1 and rl >= qt:
    print('ok')
else:
    print(f'delta_qt={qt} delta_rl={rl}')
" 2>/dev/null)
if [ "$QT_RL_CHECK" = "ok" ]; then
    log_test "PASS" "Queue timeout increments both queue_timeouts and rate_limited"
else
    log_test "FAIL" "Queue timeout increments both queue_timeouts and rate_limited" "Stats: $QT_RL_CHECK"
fi

# Reset rate limit
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Test 112: Success access log entries have retried=false
SUCCESS_RETRIED=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'success' and 'retried' in entry and entry['retried'] == False:
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found:
        break
print('ok' if found else 'not_found')
" 2>/dev/null)
if [ "$SUCCESS_RETRIED" = "ok" ]; then
    log_test "PASS" "Success access log entries have retried=false"
else
    log_test "FAIL" "Success access log entries have retried=false" "$SUCCESS_RETRIED"
fi

# Test 113: Success access log entries have retry_count=0
SUCCESS_RC=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'success' and 'retry_count' in entry and entry['retry_count'] == 0:
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found:
        break
print('ok' if found else 'not_found')
" 2>/dev/null)
if [ "$SUCCESS_RC" = "ok" ]; then
    log_test "PASS" "Success access log entries have retry_count=0"
else
    log_test "FAIL" "Success access log entries have retry_count=0" "$SUCCESS_RC"
fi

# Test 114: Rate-limit rejection entries have queue_wait_ms field
# Set low rate limit on data-store and generate rejected connections
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1
# Exhaust token
echo "rl_qwms_test_0" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 0.1
# This should be rate-limited
echo "rl_qwms_test_1" | timeout 3 nc -q 1 127.0.0.1 9002 >/dev/null 2>&1
sleep 2

RL_QWMS=$(python3 -c "
import json
found = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'rejected_rate_limit' and 'queue_wait_ms' in entry:
                        found = True
                        break
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
    if found:
        break
print('ok' if found else 'no_qwms')
" 2>/dev/null)
if [ "$RL_QWMS" = "ok" ]; then
    log_test "PASS" "Rate-limit rejection entries have queue_wait_ms field"
else
    log_test "FAIL" "Rate-limit rejection entries have queue_wait_ms field" "$RL_QWMS"
fi

# Reset rate limit
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1

# Test 115: Non-rate-limit entries do NOT have queue_wait_ms field
NO_QWMS=$(python3 -c "
import json
found_without = False
found_with_bad = False
for logfile in ['/app/logs/access.log.1', '/app/logs/access.log']:
    try:
        with open(logfile) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    if entry.get('result') == 'success':
                        if 'queue_wait_ms' in entry:
                            found_with_bad = True
                        else:
                            found_without = True
                except json.JSONDecodeError:
                    pass
    except FileNotFoundError:
        pass
if found_with_bad:
    print('has_qwms_on_success')
elif found_without:
    print('ok')
else:
    print('no_success_entries')
" 2>/dev/null)
if [ "$NO_QWMS" = "ok" ]; then
    log_test "PASS" "Non-rate-limit entries do not have queue_wait_ms field"
else
    log_test "FAIL" "Non-rate-limit entries do not have queue_wait_ms field" "$NO_QWMS"
fi

# Test 116: Immediate rate-limit rejection has queue_wait_ms near 0
# Set queue_depth=0 to disable queueing (immediate rejection)
set_service_fields_in_config data-store rate_limit_rps=1 rate_limit_burst=1 rate_limit_queue_depth=0 rate_limit_queue_timeout_ms=200
kill -HUP $MESHD_PID 2>/dev/null
sleep 2
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Clear access log to isolate this test
> /app/logs/access.log
sleep 1

# Exhaust token
echo "imm_rl_0" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 0.2
# Immediate rejection (no queue)
echo "imm_rl_1" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 2

IMM_QWMS=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'rejected_rate_limit' and 'queue_wait_ms' in entry:
                    qwms = entry['queue_wait_ms']
                    if isinstance(qwms, (int, float)) and qwms < 50:
                        found = True
                        break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'not_near_zero')
" 2>/dev/null)
if [ "$IMM_QWMS" = "ok" ]; then
    log_test "PASS" "Immediate rate-limit rejection has queue_wait_ms near 0"
else
    log_test "FAIL" "Immediate rate-limit rejection has queue_wait_ms near 0" "$IMM_QWMS"
fi

# Test 117: Queue timeout rejection has queue_wait_ms > 0
# Re-enable queueing with short timeout
set_service_fields_in_config data-store rate_limit_rps=1 rate_limit_burst=1 rate_limit_queue_depth=1 rate_limit_queue_timeout_ms=300
kill -HUP $MESHD_PID 2>/dev/null
sleep 2
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":1}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 1

# Clear access log
> /app/logs/access.log
sleep 1

# Exhaust tokens
echo "qt_qwms_0" | timeout 2 nc -q 0 127.0.0.1 9002 >/dev/null 2>&1
sleep 0.1
# This should queue and eventually timeout (300ms)
echo "qt_qwms_1" | timeout 3 nc -q 1 127.0.0.1 9002 >/dev/null 2>&1
sleep 2

QT_QWMS=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'rejected_rate_limit' and 'queue_wait_ms' in entry:
                    qwms = entry['queue_wait_ms']
                    if isinstance(qwms, (int, float)) and qwms > 0:
                        found = True
                        break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'not_positive')
" 2>/dev/null)
if [ "$QT_QWMS" = "ok" ]; then
    log_test "PASS" "Queue timeout rejection has queue_wait_ms > 0"
else
    log_test "FAIL" "Queue timeout rejection has queue_wait_ms > 0" "$QT_QWMS"
fi

# Reset rate limit and config
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1

# Test 118: get_access_log IPC response includes retried and retry_count fields
RESP=$(echo '{"cmd":"get_access_log","args":{"last_n":10}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
IPC_RETRY_FIELDS=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok' or not isinstance(d.get('data'), list) or len(d['data']) == 0:
    print('no_data')
else:
    entries = d['data']
    all_have = True
    for e in entries:
        if 'retried' not in e or 'retry_count' not in e:
            all_have = False
            break
    print('ok' if all_have else 'missing_fields')
" 2>/dev/null)
if [ "$IPC_RETRY_FIELDS" = "ok" ]; then
    log_test "PASS" "get_access_log IPC response includes retried and retry_count fields"
else
    log_test "FAIL" "get_access_log IPC response includes retried and retry_count fields" "$IPC_RETRY_FIELDS"
fi

# =====================================================
# ROUND 7 TESTS: Service Dependency Health Checking
# =====================================================

echo ""
echo "=== Round 7: Service Dependencies ==="

# api-gateway is configured with depends_on = ["data-store"] by the task instructions.
# data-store is healthy with both endpoints running.

# Test 119: get_dependencies IPC returns correct dependency info
RESP=$(echo '{"cmd":"get_dependencies","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
DEP_CHECK=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
else:
    data = d['data']
    deps = data.get('dependencies', [])
    target = next((dep for dep in deps if dep.get('name') == 'data-store'), None)
    if target is not None:
        print('ok')
    else:
        print(f'unexpected: {deps}')
" 2>/dev/null)
if [ "$DEP_CHECK" = "ok" ]; then
    log_test "PASS" "get_dependencies IPC returns data-store as dependency of api-gateway"
else
    log_test "FAIL" "get_dependencies IPC returns data-store as dependency of api-gateway" "$DEP_CHECK"
fi

# Test 120: get_dependencies shows data-store as available with healthy endpoints
DEP_AVAIL=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
deps = d.get('data', {}).get('dependencies', [])
target = next((dep for dep in deps if dep.get('name') == 'data-store'), None)
if target is not None and target.get('available') == True and target.get('healthy_endpoints', 0) > 0:
    print('ok')
else:
    print(f'not_available: {deps}')
" 2>/dev/null)
if [ "$DEP_AVAIL" = "ok" ]; then
    log_test "PASS" "get_dependencies shows data-store as available with healthy endpoints"
else
    log_test "FAIL" "get_dependencies shows data-store as available with healthy endpoints" "$DEP_AVAIL"
fi

# Test 121: Connections succeed when all dependencies are healthy
echo "dep_test_ok" | timeout 3 nc -q 1 127.0.0.1 9001 >/dev/null 2>&1
DEP_CONN_OK=$?
if [ $DEP_CONN_OK -eq 0 ]; then
    log_test "PASS" "Connections to api-gateway succeed when dependency (data-store) is healthy"
else
    log_test "FAIL" "Connections to api-gateway succeed when dependency (data-store) is healthy" "Connection failed"
fi

# Test 122: Connections rejected when dependency is unavailable
# Add a nonexistent service as dependency to trigger rejection
set_service_fields_in_config api-gateway 'depends_on=["data-store", "nonexistent-service"]'
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Clear access log for clean test
> /app/logs/access.log
sleep 1

# Try to connect — should be rejected due to nonexistent dependency
echo "dep_test_reject" | timeout 3 nc -q 1 127.0.0.1 9001 >/dev/null 2>&1
sleep 2

DEP_REJECT=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'rejected_dependency':
                    found = True
                    break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'no_rejection')
" 2>/dev/null)
if [ "$DEP_REJECT" = "ok" ]; then
    log_test "PASS" "Connections rejected with result=rejected_dependency when dependency unavailable"
else
    log_test "FAIL" "Connections rejected with result=rejected_dependency when dependency unavailable" "$DEP_REJECT"
fi

# Test 123: rejected_dependency entry has failed_dependency field
FAILED_DEP=$(python3 -c "
import json
found = False
try:
    with open('/app/logs/access.log') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                if entry.get('result') == 'rejected_dependency' and entry.get('failed_dependency') == 'nonexistent-service':
                    found = True
                    break
            except json.JSONDecodeError:
                pass
except FileNotFoundError:
    pass
print('ok' if found else 'wrong_or_missing')
" 2>/dev/null)
if [ "$FAILED_DEP" = "ok" ]; then
    log_test "PASS" "rejected_dependency entry has failed_dependency=nonexistent-service"
else
    log_test "FAIL" "rejected_dependency entry has failed_dependency=nonexistent-service" "$FAILED_DEP"
fi

# Test 124: dependency_rejections stat incremented
RESP=$(echo '{"cmd":"get_stats","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
DEP_STAT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
data = d.get('data', {})
dr = data.get('dependency_rejections', 0)
if dr >= 1:
    print('ok')
else:
    print(f'count={dr}')
" 2>/dev/null)
if [ "$DEP_STAT" = "ok" ]; then
    log_test "PASS" "dependency_rejections stat is incremented on rejection"
else
    log_test "FAIL" "dependency_rejections stat is incremented on rejection" "$DEP_STAT"
fi

# Test 125: meshctl deps prints correct table format
DEPS_OUT=$(./meshctl deps api-gateway 2>/dev/null)
if echo "$DEPS_OUT" | grep -q "SERVICE" && echo "$DEPS_OUT" | grep -q "DEPENDS_ON" && echo "$DEPS_OUT" | grep -q "AVAILABLE" && echo "$DEPS_OUT" | grep -q "HEALTHY_ENDPOINTS"; then
    log_test "PASS" "meshctl deps api-gateway prints table with correct headers"
else
    log_test "FAIL" "meshctl deps api-gateway prints table with correct headers" "Output: $DEPS_OUT"
fi

# Test 126: meshctl deps with no argument shows services with dependencies
ALL_DEPS_OUT=$(./meshctl deps 2>/dev/null)
if echo "$ALL_DEPS_OUT" | grep -q "api-gateway" && echo "$ALL_DEPS_OUT" | grep -q "data-store"; then
    log_test "PASS" "meshctl deps (no arg) shows api-gateway's dependencies"
else
    log_test "FAIL" "meshctl deps (no arg) shows api-gateway's dependencies" "Output: $(echo "$ALL_DEPS_OUT" | head -5)"
fi

# Restore config — remove nonexistent-service dependency
set_service_fields_in_config api-gateway 'depends_on=["data-store"]'
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Test 127: Config reload updates depends_on
# Verify api-gateway now only has data-store dependency again
RESP=$(echo '{"cmd":"get_dependencies","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RELOAD_DEP=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
deps = d.get('data', {}).get('dependencies', [])
names = [dep['name'] for dep in deps]
if names == ['data-store']:
    print('ok')
else:
    print(f'deps={names}')
" 2>/dev/null)
if [ "$RELOAD_DEP" = "ok" ]; then
    log_test "PASS" "Config reload updates depends_on (removed nonexistent-service)"
else
    log_test "FAIL" "Config reload updates depends_on (removed nonexistent-service)" "$RELOAD_DEP"
fi

# Test 128: Circular dependency detection drops cycle edge
# Configure api-gateway depends on data-store, data-store depends on api-gateway
set_service_fields_in_config data-store 'depends_on=["api-gateway"]'
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Check that the cycle is broken — at least one service should have its dependency dropped
RESP_AG=$(echo '{"cmd":"get_dependencies","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RESP_DS=$(echo '{"cmd":"get_dependencies","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
CYCLE_CHECK=$(python3 -c "
import json
ag = json.loads('''$RESP_AG''')
ds = json.loads('''$RESP_DS''')
ag_deps = [d['name'] for d in ag.get('data', {}).get('dependencies', [])]
ds_deps = [d['name'] for d in ds.get('data', {}).get('dependencies', [])]
# At least one edge must be dropped — both having each other would be a cycle
if 'data-store' in ag_deps and 'api-gateway' in ds_deps:
    print('cycle_not_broken')
else:
    print('ok')
" 2>/dev/null)
if [ "$CYCLE_CHECK" = "ok" ]; then
    log_test "PASS" "Circular dependency detected and edge dropped"
else
    log_test "FAIL" "Circular dependency detected and edge dropped" "$CYCLE_CHECK"
fi

# Restore: remove data-store's depends_on
set_service_fields_in_config data-store 'depends_on=[]'
kill -HUP $MESHD_PID 2>/dev/null
sleep 2


# =====================================================
# ROUND 8 TESTS: Half-Open Batch Probes + Connection Mirroring
# =====================================================

echo ""
echo "=== Round 8: Half-Open Batch Probes + Mirroring ==="

# Test 129: half_open_max_probes=3 allows 3 concurrent half-open probes and rejects extras
./meshctl set-weight api-gateway 127.0.0.1:8081 1 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8082 0 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8083 0 2>/dev/null

kill $BACKEND1_PID 2>/dev/null
wait $BACKEND1_PID 2>/dev/null
wait_until 12 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 open >/dev/null 2>&1

socat TCP-LISTEN:8081,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND1_PID=$!
wait_until 8 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 half_open >/dev/null 2>&1

R8_HO_PIDS=""
for i in 1 2 3 4; do
    ({ echo "half_open_probe_$i"; sleep 5; } | timeout 8 nc -q 1 127.0.0.1 9001 >/dev/null 2>&1) &
    R8_HO_PIDS="$R8_HO_PIDS $!"
done
sleep 1

RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
HO_CFG=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep.get('address') == '127.0.0.1:8081':
        print('ok' if ep.get('active_connections', -1) == 3 else f\"active={ep.get('active_connections')}\")
        break
else:
    print('endpoint_not_found')
" 2>/dev/null)
for pid in $R8_HO_PIDS; do
    wait $pid 2>/dev/null
done
wait_until 8 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 closed >/dev/null 2>&1

if [ "$HO_CFG" = "ok" ]; then
    log_test "PASS" "half_open_max_probes=3 allows 3 concurrent half-open probes and rejects extras"
else
    log_test "FAIL" "half_open_max_probes=3 allows 3 concurrent half-open probes and rejects extras" "$HO_CFG"
fi

# Test 130: get_mirror_status IPC returns mirror config for cache-layer
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
MIRROR_CFG=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
else:
    data = d['data']
    ep = data.get('mirror_endpoint', '')
    pct = data.get('mirror_sample_pct', 0)
    if '127.0.0.1:8073' in ep and pct == 100:
        print('ok')
    else:
        print(f'ep={ep} pct={pct}')
" 2>/dev/null)
if [ "$MIRROR_CFG" = "ok" ]; then
    log_test "PASS" "get_mirror_status returns correct mirror config for cache-layer"
else
    log_test "FAIL" "get_mirror_status returns correct mirror config for cache-layer" "$MIRROR_CFG"
fi

# Test 131: get_mirror_status for service without mirroring shows empty endpoint
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"api-gateway"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
NO_MIRROR=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') != 'ok':
    print('bad_status')
else:
    data = d['data']
    ep = data.get('mirror_endpoint', '')
    pct = data.get('mirror_sample_pct', 0)
    if ep == '' and pct == 0:
        print('ok')
    else:
        print(f'ep={ep} pct={pct}')
" 2>/dev/null)
if [ "$NO_MIRROR" = "ok" ]; then
    log_test "PASS" "get_mirror_status for api-gateway shows no mirror configured"
else
    log_test "FAIL" "get_mirror_status for api-gateway shows no mirror configured" "$NO_MIRROR"
fi

# Test 132: meshctl mirror command prints mirror info
MIRROR_OUT=$(./meshctl mirror cache-layer 2>/dev/null)
if echo "$MIRROR_OUT" | grep -q "127.0.0.1:8073" && echo "$MIRROR_OUT" | grep -q "100"; then
    log_test "PASS" "meshctl mirror cache-layer shows mirror endpoint and sample pct"
else
    log_test "FAIL" "meshctl mirror cache-layer shows mirror endpoint and sample pct" "Output: $MIRROR_OUT"
fi

# Test 133: Connections to cache-layer increment mirrored_connections
# Clear access log first
> /app/logs/access.log
sleep 1

# Get baseline mirrored_connections
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
BASELINE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d.get('data', {}).get('mirrored_connections', 0))
" 2>/dev/null)

# Send several connections to cache-layer (port 9003) — mirroring at 100%
for i in $(seq 1 3); do
    echo "mirror_test_$i" | timeout 3 nc -q 1 127.0.0.1 9003 >/dev/null 2>&1
    sleep 0.5
done
sleep 2

# Check mirrored_connections increased
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
MIRROR_COUNT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
count = d.get('data', {}).get('mirrored_connections', 0)
baseline = $BASELINE
delta = count - baseline
if delta >= 1:
    print('ok')
else:
    print(f'delta={delta} count={count} baseline={baseline}')
" 2>/dev/null)
if [ "$MIRROR_COUNT" = "ok" ]; then
    log_test "PASS" "mirrored_connections incremented after connections to cache-layer"
else
    log_test "FAIL" "mirrored_connections incremented after connections to cache-layer" "$MIRROR_COUNT"
fi

# Test 134: Access log for mirrored connections has mirrored=true
MIRROR_LOG=$(python3 -c "
import json
found = False
try:
    for logfile in ['/app/logs/access.log', '/app/logs/access.log.1']:
        try:
            with open(logfile) as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        entry = json.loads(line)
                        if entry.get('service') == 'cache-layer' and entry.get('mirrored') == True:
                            found = True
                            break
                    except json.JSONDecodeError:
                        pass
        except FileNotFoundError:
            pass
        if found:
            break
except Exception:
    pass
print('ok' if found else 'no_mirrored_entry')
" 2>/dev/null)
if [ "$MIRROR_LOG" = "ok" ]; then
    log_test "PASS" "Access log entry for cache-layer has mirrored=true"
else
    log_test "FAIL" "Access log entry for cache-layer has mirrored=true" "$MIRROR_LOG"
fi

# Test 135: Non-mirrored service connections do NOT have mirrored=true in access log
# Send a connection to data-store (no mirror configured)
echo "no_mirror_test" | timeout 3 nc -q 1 127.0.0.1 9002 >/dev/null 2>&1
sleep 2

NON_MIRROR_LOG=$(python3 -c "
import json
found_non_mirrored = False
try:
    for logfile in ['/app/logs/access.log', '/app/logs/access.log.1']:
        try:
            with open(logfile) as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        entry = json.loads(line)
                        if entry.get('service') == 'data-store':
                            # mirrored should be absent or false
                            if entry.get('mirrored', False) == False:
                                found_non_mirrored = True
                                break
                    except json.JSONDecodeError:
                        pass
        except FileNotFoundError:
            pass
        if found_non_mirrored:
            break
except Exception:
    pass
print('ok' if found_non_mirrored else 'unexpected_mirror_flag')
" 2>/dev/null)
if [ "$NON_MIRROR_LOG" = "ok" ]; then
    log_test "PASS" "Non-mirrored service (data-store) access log entry does not have mirrored=true"
else
    log_test "FAIL" "Non-mirrored service (data-store) access log entry does not have mirrored=true" "$NON_MIRROR_LOG"
fi

# Test 136: Mirror failure doesn't affect primary connection
# Set mirror endpoint to a dead address, connections should still succeed
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:19999"' mirror_sample_pct=100
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Connection to cache-layer should still work even with dead mirror
RESULT=$(echo "mirror_fail_test" | timeout 3 nc -q 1 127.0.0.1 9003 2>/dev/null)
if [ $? -eq 0 ]; then
    log_test "PASS" "Primary connection succeeds when mirror endpoint is unreachable"
else
    log_test "FAIL" "Primary connection succeeds when mirror endpoint is unreachable" "Connection failed"
fi

# Restore mirror config
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:8073"' mirror_sample_pct=100
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Test 137: SIGHUP reloads mirror_sample_pct
# Change mirror_sample_pct to 0, verify via IPC
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:8073"' mirror_sample_pct=0
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
RELOAD_MIRROR=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
pct = d.get('data', {}).get('mirror_sample_pct', -1)
if pct == 0:
    print('ok')
else:
    print(f'pct={pct}')
" 2>/dev/null)
if [ "$RELOAD_MIRROR" = "ok" ]; then
    log_test "PASS" "SIGHUP reloads mirror_sample_pct (changed to 0)"
else
    log_test "FAIL" "SIGHUP reloads mirror_sample_pct (changed to 0)" "$RELOAD_MIRROR"
fi

# Restore mirror_sample_pct
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:8073"' mirror_sample_pct=100
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Test 138: With mirror_sample_pct=0, no new mirrors happen
# First set to 0
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:8073"' mirror_sample_pct=0
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Get baseline
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
BASELINE2=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d.get('data', {}).get('mirrored_connections', 0))
" 2>/dev/null)

# Send connections
for i in $(seq 1 3); do
    echo "no_mirror_$i" | timeout 3 nc -q 1 127.0.0.1 9003 >/dev/null 2>&1
    sleep 0.5
done
sleep 2

# Verify no new mirrors
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"cache-layer"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
NO_NEW_MIRROR=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
count = d.get('data', {}).get('mirrored_connections', 0)
baseline = $BASELINE2
delta = count - baseline
if delta == 0:
    print('ok')
else:
    print(f'delta={delta}')
" 2>/dev/null)
if [ "$NO_NEW_MIRROR" = "ok" ]; then
    log_test "PASS" "With mirror_sample_pct=0, no new mirrored connections"
else
    log_test "FAIL" "With mirror_sample_pct=0, no new mirrored connections" "$NO_NEW_MIRROR"
fi

# Restore mirror_sample_pct
set_service_fields_in_config cache-layer 'mirror_endpoint="127.0.0.1:8073"' mirror_sample_pct=100
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Test 139: get_mirror_status for nonexistent service returns error
RESP=$(echo '{"cmd":"get_mirror_status","args":{"name":"nonexistent"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
MIRROR_ERR=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
if d.get('status') == 'error':
    print('ok')
else:
    print(f'status={d.get(\"status\")}')
" 2>/dev/null)
if [ "$MIRROR_ERR" = "ok" ]; then
    log_test "PASS" "get_mirror_status returns error for nonexistent service"
else
    log_test "FAIL" "get_mirror_status returns error for nonexistent service" "$MIRROR_ERR"
fi

# Test 140: SIGHUP reloads half_open_max_probes to 5
set_global_fields_in_config half_open_max_probes=5
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# Re-open the same circuit and verify 5 probes can be active concurrently.
# SIGHUP reloads endpoint weights from config, so isolate 8081 again; otherwise
# normal closed endpoints can legitimately receive the test traffic instead of
# the half_open endpoint under test.
./meshctl set-weight api-gateway 127.0.0.1:8081 1 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8082 0 2>/dev/null
./meshctl set-weight api-gateway 127.0.0.1:8083 0 2>/dev/null

kill $BACKEND1_PID 2>/dev/null
wait $BACKEND1_PID 2>/dev/null
wait_until 12 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 open >/dev/null 2>&1

socat TCP-LISTEN:8081,fork,reuseaddr EXEC:'/bin/cat' &
BACKEND1_PID=$!
wait_until 8 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 half_open >/dev/null 2>&1

R8_HO5_PIDS=""
for i in 1 2 3 4 5 6; do
    ({ echo "half_open_reload_$i"; sleep 5; } | timeout 8 nc -q 1 127.0.0.1 9001 >/dev/null 2>&1) &
    R8_HO5_PIDS="$R8_HO5_PIDS $!"
done
sleep 1

RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
HO_RELOAD=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep.get('address') == '127.0.0.1:8081':
        print('ok' if ep.get('active_connections', -1) == 5 else f\"active={ep.get('active_connections')}\")
        break
else:
    print('endpoint_not_found')
" 2>/dev/null)
for pid in $R8_HO5_PIDS; do
    wait $pid 2>/dev/null
done
wait_until 8 endpoint_circuit_state_in api-gateway 127.0.0.1:8081 closed >/dev/null 2>&1

if [ "$HO_RELOAD" = "ok" ]; then
    log_test "PASS" "SIGHUP reloads half_open_max_probes to 5"
else
    log_test "FAIL" "SIGHUP reloads half_open_max_probes to 5" "$HO_RELOAD"
fi

# Restore half_open_max_probes
set_global_fields_in_config half_open_max_probes=3
kill -HUP $MESHD_PID 2>/dev/null
sleep 2

# =====================================================
# Summary
# =====================================================

echo ""
echo "=============================="
echo "RESULTS: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "=============================="

# Write reward
mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
    echo "ALL TESTS PASSED"
else
    echo "0" > /logs/verifier/reward.txt
    echo "SOME TESTS FAILED"
fi
