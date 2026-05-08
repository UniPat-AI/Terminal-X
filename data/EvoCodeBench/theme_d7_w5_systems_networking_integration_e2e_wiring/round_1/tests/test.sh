#!/bin/bash

# Round 1 Test: Service Mesh Health Router (Enhanced)
# Tests the integrated components: health monitor, traffic router, CLI tool,
# circuit breaker, connection limits, and config reload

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
# TEST GROUP 13: Graceful Shutdown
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
