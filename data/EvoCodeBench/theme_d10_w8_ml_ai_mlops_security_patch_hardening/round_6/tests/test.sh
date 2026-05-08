#!/bin/bash

# Test script for Round 6: Rate Limiting on Authentication Endpoints
# Verifies that login is limited to 5/min, register to 3/min per IP, and non-auth endpoints are unaffected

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

# ============================================================
# Test 1: Health check works
# ============================================================
log_test "Health check"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "health"; then
    assert_json_field "$BODY" '.status' 'healthy' && pass || true
fi

# ============================================================
# Test 2: Register first user (admin) - under rate limit
# ============================================================
log_test "Register admin user (under rate limit)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!","role":"admin"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "register admin"; then
    assert_json_field "$BODY" '.username' 'ratelimitadmin' && pass || true
    ADMIN_KEY=$(echo "$BODY" | jq -r '.api_key')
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
    -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# ============================================================
# Test 3: Login succeeds (under rate limit)
# ============================================================
log_test "Login succeeds under rate limit"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "login ok"; then
    pass
fi

# ============================================================
# Test 4: Send more rapid login attempts - should eventually be rate limited
# Previous logins consumed some slots; after 5 total the next should get 429
# ============================================================
log_test "Login rate limit triggers 429"
# Fire several more logins to ensure we exceed the 5/min limit
for i in 1 2 3 4 5; do
    curl -s -o /dev/null -X POST "$BASE/api/v1/auth/login" \
        -H "Content-Type: application/json" \
        -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!"}'
done

# This attempt should definitely be rate limited
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "429" "$STATUS" "login rate limited"; then
    pass
fi

# ============================================================
# Test 5: Rate limited response has proper error message
# ============================================================
log_test "Rate limited response has error body"
# Use same attempt - should still be blocked
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"ratelimitadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "429" "$STATUS" "still rate limited"; then
    # Check that response contains an error field
    ERROR_MSG=$(echo "$BODY" | jq -r '.error' 2>/dev/null)
    if [ -n "$ERROR_MSG" ] && [ "$ERROR_MSG" != "null" ]; then
        pass
    else
        fail "429 response missing error JSON body"
    fi
fi

# ============================================================
# Test 6: Non-auth endpoint is NOT rate limited
# ============================================================
log_test "Non-auth endpoint (health) is not rate limited"
ALL_OK=true
for i in $(seq 1 10); do
    RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
    STATUS=$(echo "$RESP" | tail -1)
    if [ "$STATUS" != "200" ]; then
        ALL_OK=false
        break
    fi
done
if [ "$ALL_OK" = "true" ]; then
    pass
else
    fail "Health endpoint was rate limited (got status $STATUS)"
fi

# ============================================================
# Test 7: Authenticated models endpoint is NOT rate limited
# ============================================================
log_test "Authenticated endpoint (models) is not rate limited"
ALL_OK=true
for i in $(seq 1 10); do
    RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models" \
        -H "Authorization: Bearer $ADMIN_KEY")
    STATUS=$(echo "$RESP" | tail -1)
    if [ "$STATUS" != "200" ]; then
        ALL_OK=false
        break
    fi
done
if [ "$ALL_OK" = "true" ]; then
    pass
else
    fail "Models endpoint was rate limited (got status $STATUS)"
fi

# ============================================================
# Test 8: Register rate limit is stricter (3 per minute)
# We already used 1 register slot above. Use 2 more, then the 4th should fail.
# ============================================================
log_test "4th register attempt returns 429 (rate limited)"
# Register attempts 2 and 3 (should succeed or fail for other reasons, but not 429)
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username":"reguser2","password":"P@ssw0rd2!","role":"viewer"}')
STATUS2=$(echo "$RESP" | tail -1)

RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username":"reguser3","password":"P@ssw0rd3!","role":"viewer"}')
STATUS3=$(echo "$RESP" | tail -1)

# 4th register attempt - should hit rate limit
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username":"reguser4","password":"P@ssw0rd4!","role":"viewer"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "429" "$STATUS" "4th register rate limited"; then
    pass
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
