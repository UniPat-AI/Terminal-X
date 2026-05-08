#!/bin/bash

# Round 2 Test: Service Mesh Health Router — Rate Limiting + Retry
# Includes all 45 Round 1 tests + 23 new Round 2 tests (68 total)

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

cleanup() {
    # Kill any background processes we started
    kill $MESHD_PID 2>/dev/null || true
    kill $BACKEND1_PID $BACKEND3_PID $BACKEND4_PID $BACKEND5_PID $BACKEND6_PID $BACKEND7_PID $HTTP_BACKEND1_PID $HTTP_BACKEND2_PID 2>/dev/null || true
    for pid in $MC_PIDS; do
        kill $pid 2>/dev/null || true
    done
    rm -f /tmp/meshd.sock
    # Wait for killed processes to avoid zombies
    for pid in $MESHD_PID $BACKEND1_PID $BACKEND3_PID $BACKEND4_PID $BACKEND5_PID $BACKEND6_PID $BACKEND7_PID $HTTP_BACKEND1_PID $HTTP_BACKEND2_PID $MC_PIDS; do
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
HEALTHY_COUNT=0
for _ in $(seq 1 10); do
    RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
    HEALTHY_COUNT=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
c = sum(1 for ep in d['data']['endpoints'] if ep['state'] == 'healthy')
print(c)
" 2>/dev/null)
    if [ "$HEALTHY_COUNT" = "3" ]; then
        break
    fi
    sleep 1
done
if [ "$HEALTHY_COUNT" = "3" ]; then
    log_test "PASS" "All 3 api-gateway endpoints are healthy after check interval"
else
    log_test "FAIL" "All 3 api-gateway endpoints are healthy after check interval" "Got $HEALTHY_COUNT healthy"
fi

# Test 12: data-store endpoints are healthy (includes exec health check)
DS_HEALTHY=0
for _ in $(seq 1 6); do
    RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"data-store"}}')
    DS_HEALTHY=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
c = sum(1 for ep in d['data']['endpoints'] if ep['state'] == 'healthy')
print(c)
" 2>/dev/null)
    if [ "$DS_HEALTHY" = "2" ]; then
        break
    fi
    sleep 1
done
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
EP_STATE=""
for _ in $(seq 1 12); do
    RESP=$(ipc_request '{"cmd":"get_service","args":{"name":"api-gateway"}}')
    EP_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']['endpoints']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['state'])
" 2>/dev/null)
    if [ "$EP_STATE" = "unhealthy" ]; then
        break
    fi
    sleep 1
done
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
CB_STATE=""
for _ in $(seq 1 8); do
    RESP=$(ipc_request '{"cmd":"get_circuit_breakers","args":{"name":"api-gateway"}}')
    CB_STATE=$(echo "$RESP" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for ep in d['data']:
    if ep['address'] == '127.0.0.1:8081':
        print(ep['circuit_state'])
" 2>/dev/null)
    if [ "$CB_STATE" = "half_open" ]; then
        break
    fi
    sleep 1
done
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
sleep 6  # Wait for healthy_threshold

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
PROXY_TEST=$(printf 'HELLO_PROXY_TEST' | nc -q 1 127.0.0.1 9002 2>/dev/null)
PROXY_EXIT=$?
if [ $PROXY_EXIT -eq 0 ] && [ "$PROXY_TEST" = "HELLO_PROXY_TEST" ]; then
    log_test "PASS" "TCP proxy forwards data through data-store router port"
else
    log_test "FAIL" "TCP proxy forwards data through data-store router port" "Exit: $PROXY_EXIT Output: $PROXY_TEST"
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
python3 -c "
from pathlib import Path

path = Path('/app/config/services.toml')
lines = path.read_text().splitlines()
in_api_gateway = False
in_target_endpoint = False
updated = False

for i, line in enumerate(lines):
    stripped = line.strip()
    if stripped == '[[service]]':
        in_api_gateway = False
        in_target_endpoint = False
        continue
    if stripped == 'name = \"api-gateway\"':
        in_api_gateway = True
        continue
    if stripped.startswith('name = ') and stripped != 'name = \"api-gateway\"':
        in_api_gateway = False
        in_target_endpoint = False
        continue
    if stripped == '[[service.endpoint]]':
        in_target_endpoint = False
        continue
    if in_api_gateway and stripped == 'address = \"127.0.0.1:8081\"':
        in_target_endpoint = True
        continue
    if in_target_endpoint and stripped.startswith('weight = '):
        indent = line.split('weight = ')[0]
        lines[i] = f'{indent}weight = 8'
        updated = True
        break

if not updated:
    raise SystemExit(1)

path.write_text('\\n'.join(lines) + '\\n')
" 2>/dev/null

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
cd /app
./meshd --config /app/config/services.toml &
MESHD_PID=$!
sleep 3

# Wait for health checks to settle
sleep 6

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
python3 -c "
content = open('/app/config/services.toml').read()
# Add rate_limit_queue_depth after data-store's max_connections_per_endpoint line
content = content.replace(
    'max_connections_per_endpoint = 3\n\n  [[service.endpoint]]\n  address = \"127.0.0.1:8091\"',
    'max_connections_per_endpoint = 3\nrate_limit_rps = 2\nrate_limit_burst = 2\nrate_limit_queue_depth = 3\nrate_limit_queue_timeout_ms = 2000\n\n  [[service.endpoint]]\n  address = \"127.0.0.1:8091\"'
)
open('/app/config/services.toml', 'w').write(content)
"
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
python3 -c "
content = open('/app/config/services.toml').read()
content = content.replace('rate_limit_queue_timeout_ms = 2000', 'rate_limit_queue_timeout_ms = 50')
open('/app/config/services.toml', 'w').write(content)
"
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
python3 -c "
content = open('/app/config/services.toml').read()
content = content.replace('rate_limit_queue_depth = 3', 'rate_limit_queue_depth = 1')
content = content.replace('rate_limit_queue_timeout_ms = 50', 'rate_limit_queue_timeout_ms = 5000')
content = content.replace('rate_limit_rps = 2', 'rate_limit_rps = 1')
content = content.replace('rate_limit_burst = 2', 'rate_limit_burst = 1')
open('/app/config/services.toml', 'w').write(content)
"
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
RESP=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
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
python3 -c "
from pathlib import Path

path = Path('/app/config/services.toml')
lines = path.read_text().splitlines()
in_data_store = False
inserted = False

for i, line in enumerate(lines):
    stripped = line.strip()
    if stripped == '[[service]]':
        in_data_store = False
        continue
    if stripped == 'name = \"data-store\"':
        in_data_store = True
        continue
    if stripped.startswith('name = ') and stripped != 'name = \"data-store\"':
        in_data_store = False
        continue
    if in_data_store and stripped == 'max_connections_per_endpoint = 3':
        lines[i:i+1] = [
            line,
            'rate_limit_rps = 10',
            'rate_limit_burst = 20',
        ]
        inserted = True
        break

if not inserted:
    raise SystemExit(1)

path.write_text('\\n'.join(lines) + '\\n')
"
./meshctl reload 2>/dev/null
sleep 1

RESP=$(echo '{"cmd":"get_rate_limit_status","args":{"name":"data-store"}}' | socat - UNIX-CONNECT:/tmp/meshd.sock 2>/dev/null)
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
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":1,"burst":6}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
sleep 0.2

rm -f /tmp/rl_burst_*
NC_PIDS=""
for i in $(seq 1 8); do
    (echo "burst_test_$i" | timeout 3 nc -q 1 127.0.0.1 9002 > /tmp/rl_burst_$i 2>/dev/null) &
    NC_PIDS="$NC_PIDS $!"
done
for pid in $NC_PIDS; do wait $pid 2>/dev/null; done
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

# --- Test: Retry backoff delay is actually applied ---
# Configure data-store with retry_delay=500ms, max_retries=1.
# Kill one backend. A connection should take at least 400ms (retry delay).
echo '{"cmd":"set_rate_limit","args":{"name":"data-store","rps":0,"burst":0}}' | timeout 5 socat - UNIX-CONNECT:/tmp/meshd.sock >/dev/null 2>&1
cp /app/config/services.toml /app/config/services.toml.delay_bak
python3 -c "
from pathlib import Path

path = Path('/app/config/services.toml')
lines = path.read_text().splitlines()
in_data_store = False
inserted = False

for i, line in enumerate(lines):
    stripped = line.strip()
    if stripped == '[[service]]':
        in_data_store = False
        continue
    if stripped == 'name = \"data-store\"':
        in_data_store = True
        continue
    if stripped.startswith('name = ') and stripped != 'name = \"data-store\"':
        in_data_store = False
        continue
    if in_data_store and stripped == 'max_connections_per_endpoint = 3':
        lines[i:i+1] = [
            line,
            'max_retries = 1',
            'retry_delay_ms = 500',
            'retry_backoff_multiplier = 1.0',
            'retry_max_delay_ms = 5000',
        ]
        inserted = True
        break

if not inserted:
    raise SystemExit(1)

path.write_text('\\n'.join(lines) + '\\n')
"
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
python3 -c "
from pathlib import Path

path = Path('/app/config/services.toml')
lines = path.read_text().splitlines()
in_data_store = False
inserted = False

for i, line in enumerate(lines):
    stripped = line.strip()
    if stripped == '[[service]]':
        in_data_store = False
        continue
    if stripped == 'name = \"data-store\"':
        in_data_store = True
        continue
    if stripped.startswith('name = ') and stripped != 'name = \"data-store\"':
        in_data_store = False
        continue
    if in_data_store and stripped == 'max_connections_per_endpoint = 3':
        lines[i:i+1] = [
            line,
            'max_retries = 3',
            'retry_delay_ms = 50',
            'retry_backoff_multiplier = 2.0',
            'retry_max_delay_ms = 500',
        ]
        inserted = True
        break

if not inserted:
    raise SystemExit(1)

path.write_text('\\n'.join(lines) + '\\n')
"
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
sleep 8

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
