#!/bin/bash

# Test script for Round 7: Webhook URL SSRF Protection
# Verifies that webhook creation rejects private/internal IPs, localhost, and non-http schemes

PASS=0
FAIL=0
TOTAL=0
BASE="http://localhost:9090"
ADMIN_KEY=""

log_test() {
    TOTAL=$((TOTAL + 1))
    echo "TEST $TOTAL: $1"
}

pass() {
    PASS=$((PASS + 1))
    echo "  PASS"
}

fail() {
    FAIL=$((FAIL + 1))
    echo "  FAIL: $1"
}

assert_status() {
    local expected="$1"
    local actual="$2"
    local msg="$3"
    if [ "$actual" != "$expected" ]; then
        fail "expected status $expected, got $actual ($msg)"
        return 1
    fi
    return 0
}

assert_json_field() {
    local json="$1"
    local field="$2"
    local expected="$3"
    local actual
    actual=$(echo "$json" | jq -r "$field" 2>/dev/null)
    if [ "$actual" != "$expected" ]; then
        fail "expected $field=$expected, got $actual"
        return 1
    fi
    return 0
}

# --- Setup ---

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

# Start server
echo "=== Starting server ==="
./mlops-gateway &
SERVER_PID=$!
sleep 2

# Check server is running
if ! kill -0 $SERVER_PID 2>/dev/null; then
    echo "Server failed to start"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

cleanup() {
    kill $SERVER_PID 2>/dev/null
    wait $SERVER_PID 2>/dev/null
}
trap cleanup EXIT

# Register admin user
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"ssrfadmin","password":"Str0ngP@ss!","role":"admin"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
ADMIN_KEY=$(echo "$BODY" | jq -r '.api_key')

if [ -z "$ADMIN_KEY" ] || [ "$ADMIN_KEY" = "null" ]; then
    echo "Failed to register admin user, cannot proceed"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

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
    -d '{"username":"ssrfadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# ============================================================
# Test 1: Webhook creation with valid external URL succeeds
# ============================================================
log_test "Webhook creation with valid external URL succeeds"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"https://example.com/webhook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "valid webhook"; then
    assert_json_field "$BODY" '.url' 'https://example.com/webhook' && pass || true
fi

# ============================================================
# Test 2: Webhook creation with http://127.0.0.1/hook fails with 400
# ============================================================
log_test "Reject webhook URL http://127.0.0.1/hook (loopback)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://127.0.0.1/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "127.0.0.1 rejected"; then
    pass
fi

# ============================================================
# Test 3: Webhook creation with http://10.0.0.1/hook fails with 400
# ============================================================
log_test "Reject webhook URL http://10.0.0.1/hook (private class A)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://10.0.0.1/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "10.0.0.1 rejected"; then
    pass
fi

# ============================================================
# Test 4: Webhook creation with http://localhost/hook fails with 400
# ============================================================
log_test "Reject webhook URL http://localhost/hook"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://localhost/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "localhost rejected"; then
    pass
fi

# ============================================================
# Test 5: Webhook creation with http://169.254.169.254/metadata fails
# ============================================================
log_test "Reject webhook URL http://169.254.169.254/metadata (link-local/cloud metadata)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://169.254.169.254/metadata","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "169.254.169.254 rejected"; then
    pass
fi

# ============================================================
# Test 6: Webhook creation with http://192.168.1.1/hook fails
# ============================================================
log_test "Reject webhook URL http://192.168.1.1/hook (private class C)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://192.168.1.1/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "192.168.1.1 rejected"; then
    pass
fi

# ============================================================
# Test 7: Webhook creation with http://172.16.0.1/hook fails
# ============================================================
log_test "Reject webhook URL http://172.16.0.1/hook (private class B)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://172.16.0.1/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "172.16.0.1 rejected"; then
    pass
fi

# ============================================================
# Test 8: Webhook creation with ftp:// scheme fails
# ============================================================
log_test "Reject webhook URL with ftp:// scheme"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"ftp://example.com/hook","events":["model.created"]}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "ftp scheme rejected"; then
    pass
fi

# ============================================================
# Test 9: Webhook with valid http URL also works
# ============================================================
log_test "Webhook creation with http:// valid URL also succeeds"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url":"http://203.0.113.50:8080/webhook","events":["model.deleted"]}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "valid http webhook"; then
    pass
fi

# ============================================================
# Test 10: Webhook listing still works
# ============================================================
log_test "Webhook listing endpoint still works"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/webhooks" \
    -H "Authorization: Bearer $ADMIN_KEY")
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "list webhooks"; then
    # Should have at least 2 valid webhooks we created
    COUNT=$(echo "$BODY" | jq 'length' 2>/dev/null)
    if [ "$COUNT" -ge 2 ] 2>/dev/null; then
        pass
    else
        fail "Expected at least 2 webhooks, got $COUNT"
    fi
fi

# ============================================================
# Results
# ============================================================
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
