#!/bin/bash

# Test script for Round 5: Security Response Headers
PASS=0
FAIL=0
TOTAL=0
BASE="http://localhost:9090"
ADMIN_KEY=""

log_test() { TOTAL=$((TOTAL + 1)); echo "TEST $TOTAL: $1"; }
pass() { PASS=$((PASS + 1)); echo "  PASS"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
assert_status() {
    if [ "$2" != "$1" ]; then fail "expected status $1, got $2 ($3)"; return 1; fi; return 0
}

echo "=== Building application ==="
cd /app
rm -f mlops-gateway 2>/dev/null
go build -o mlops-gateway . 2>&1
if [ $? -ne 0 ]; then
    echo "Build failed"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# Clean ALL state for fresh test (agents may store data in various files)
cp /app/data/config.json /tmp/test_config_backup.json 2>/dev/null || true
find /app/data -name "*.json" ! -name "config.json" -delete 2>/dev/null || true
rm -rf /app/data/state/ /app/data/db/ /app/data/*.db /app/data/*.sqlite 2>/dev/null || true
if [ -f /tmp/test_config_backup.json ]; then
    cp /tmp/test_config_backup.json /app/data/config.json
fi

# Kill any existing process on port 9090
pkill -9 -f '/app/' 2>/dev/null || true
pkill -9 -f 'mlops' 2>/dev/null || true
pkill -9 -f 'mlplatform' 2>/dev/null || true
pkill -9 -f 'gateway' 2>/dev/null || true
sleep 1
if nc -z localhost 9090 2>/dev/null; then
    PORT_INODE=$(awk '/:238A /{print $10}' /proc/net/tcp 2>/dev/null | head -1)
    if [ -n "$PORT_INODE" ] && [ "$PORT_INODE" != "0" ]; then
        for p in /proc/[0-9]*/fd; do
            pid=${p#/proc/}; pid=${pid%/fd}
            if ls -la "$p" 2>/dev/null | grep -q "socket:\[$PORT_INODE\]"; then
                kill -9 "$pid" 2>/dev/null || true
            fi
        done
    fi
    sleep 1
fi

echo "=== Starting server ==="
./mlops-gateway &
SERVER_PID=$!
sleep 2

if ! kill -0 $SERVER_PID 2>/dev/null; then
    echo "Server failed to start"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

cleanup() { kill $SERVER_PID 2>/dev/null; wait $SERVER_PID 2>/dev/null; }
trap cleanup EXIT

# Test 1: Health check returns X-Content-Type-Options: nosniff
log_test "Health check returns X-Content-Type-Options: nosniff"
HEADERS=$(curl -s -D - -o /dev/null "$BASE/api/v1/health")
if echo "$HEADERS" | grep -qi 'X-Content-Type-Options: nosniff'; then
    pass
else
    fail "Missing X-Content-Type-Options: nosniff header"
fi

# Test 2: Health check returns X-Frame-Options: DENY
log_test "Health check returns X-Frame-Options: DENY"
if echo "$HEADERS" | grep -qi 'X-Frame-Options: DENY'; then
    pass
else
    fail "Missing X-Frame-Options: DENY header"
fi

# Test 3: Health check returns Strict-Transport-Security
log_test "Health check returns Strict-Transport-Security"
if echo "$HEADERS" | grep -qi 'Strict-Transport-Security'; then
    pass
else
    fail "Missing Strict-Transport-Security header"
fi

# Register admin for further tests
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin5","password":"Admin5Pass!","role":"admin"}')
ADMIN_KEY=$(echo "$RESP" | head -1 | jq -r '.api_key')

# ============================================================
# REGRESSION: Basic functionality from prior rounds
# ============================================================
log_test "Regression: Health check"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "health"; then
    pass
fi

log_test "Regression: Create and list model"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"regression-model","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "create model"; then
    REG_MODEL_ID=$(echo "$RESP" | head -1 | jq -r '.id')
    pass
fi

log_test "Regression: List models"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models" \
    -H "Authorization: Bearer $ADMIN_KEY")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "list models"; then
    pass
fi

log_test "Regression: Login with valid credentials"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin5","password":"Admin5Pass!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# Test 4: Auth endpoint returns Cache-Control: no-store
log_test "Login endpoint returns Cache-Control: no-store"
LOGIN_HEADERS=$(curl -s -D - -o /dev/null -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin5","password":"Admin5Pass!"}')
if echo "$LOGIN_HEADERS" | grep -qi 'Cache-Control: no-store'; then
    pass
else
    fail "Missing Cache-Control: no-store on auth endpoint"
fi

# Test 5: Admin endpoint returns Cache-Control: no-store
log_test "Admin metrics endpoint returns Cache-Control: no-store"
ADMIN_HEADERS=$(curl -s -D - -o /dev/null "$BASE/api/v1/admin/metrics" \
    -H "Authorization: Bearer $ADMIN_KEY")
if echo "$ADMIN_HEADERS" | grep -qi 'Cache-Control: no-store'; then
    pass
else
    fail "Missing Cache-Control: no-store on admin endpoint"
fi

# Test 6: Non-auth endpoint does NOT have Cache-Control: no-store
log_test "Models endpoint does NOT have Cache-Control: no-store"
MODEL_HEADERS=$(curl -s -D - -o /dev/null "$BASE/api/v1/models" \
    -H "Authorization: Bearer $ADMIN_KEY")
if echo "$MODEL_HEADERS" | grep -qi 'Cache-Control: no-store'; then
    fail "Models endpoint should not have Cache-Control: no-store"
else
    pass
fi

# Test 7: Models endpoint still has security headers
log_test "Models endpoint has X-Content-Type-Options"
if echo "$MODEL_HEADERS" | grep -qi 'X-Content-Type-Options: nosniff'; then
    pass
else
    fail "Missing X-Content-Type-Options on models endpoint"
fi

# Test 8: Functional regression - model creation still works
log_test "Model creation still works"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"sec-test-model","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "create model"; then pass; fi

# Results
echo ""
echo "=================================="
echo "Results: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "=================================="

if [ "$FAIL" -eq 0 ]; then
    REWARD="1.0"
else
    if [ "$PASS" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
fi

echo "Reward: $REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
