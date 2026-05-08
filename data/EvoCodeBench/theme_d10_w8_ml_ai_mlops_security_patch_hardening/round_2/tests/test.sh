#!/bin/bash

# Test script for Round 2: Password Hashing Security Fix
# Verifies that passwords are now hashed (not plaintext) while all auth still works

PASS=0
FAIL=0
TOTAL=0
BASE="http://localhost:9090"
ADMIN_KEY=""
DEPLOYER_KEY=""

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

assert_json_field_exists() {
    local json="$1"
    local field="$2"
    local actual
    actual=$(echo "$json" | jq -r "$field" 2>/dev/null)
    if [ "$actual" = "null" ] || [ -z "$actual" ]; then
        fail "expected $field to exist"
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
# Test 1: Health check still works
# ============================================================
log_test "Health check"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "health"; then
    assert_json_field "$BODY" '.status' 'healthy' && pass || true
fi

# ============================================================
# Test 2: Register first user (admin) still works
# ============================================================
log_test "Register admin user"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"secadmin","password":"Str0ngP@ss!","role":"admin"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "register admin"; then
    assert_json_field "$BODY" '.username' 'secadmin' && pass || true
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

# ============================================================
# Test 3: Login with correct password works
# ============================================================
log_test "Login with correct password"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"secadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "login correct"; then
    assert_json_field_exists "$BODY" '.api_key' && pass || true
fi

# ============================================================
# Test 4: Login with wrong password fails
# ============================================================
log_test "Login with wrong password fails"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"secadmin","password":"wrongpassword"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "401" "$STATUS" "login wrong pwd"; then
    pass
fi

# ============================================================
# Test 5: Register second user (deployer) via admin
# ============================================================
log_test "Register deployer user"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username":"deployer2","password":"D3pl0y#Me","role":"deployer"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "register deployer"; then
    assert_json_field "$BODY" '.role' 'deployer' && pass || true
    DEPLOYER_KEY=$(echo "$BODY" | jq -r '.api_key')
fi

# ============================================================
# Test 6: Login with deployer credentials
# ============================================================
log_test "Login deployer"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"deployer2","password":"D3pl0y#Me"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "login deployer"; then
    assert_json_field "$BODY" '.role' 'deployer' && pass || true
fi

# ============================================================
# Test 7: Password NOT stored in plaintext in state file
# ============================================================
log_test "Password is NOT stored as plaintext in data files"
# Force a state save by creating a model
curl -s -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"hash-test-model","framework":"pytorch"}' > /dev/null

# Check ALL JSON files in /app/data/ for plaintext passwords
DATA_FILES=$(find /app/data -name "*.json" -type f 2>/dev/null)
if [ -z "$DATA_FILES" ]; then
    fail "No data files found in /app/data/"
else
    FOUND_PLAIN=0
    for df in $DATA_FILES; do
        if grep -q '"Str0ngP@ss!"' "$df" 2>/dev/null; then
            fail "Plaintext password 'Str0ngP@ss!' found in $df"
            FOUND_PLAIN=1
            break
        fi
        if grep -q '"D3pl0y#Me"' "$df" 2>/dev/null; then
            fail "Plaintext password 'D3pl0y#Me' found in $df"
            FOUND_PLAIN=1
            break
        fi
    done
    if [ "$FOUND_PLAIN" -eq 0 ]; then
        pass
    fi
fi

# ============================================================
# Test 8: Password field contains salt:hash format
# ============================================================
log_test "Password stored in salt:hash format"
FOUND_HASH=0
for df in $(find /app/data -name "*.json" -type f 2>/dev/null); do
    # Try multiple jq paths for password field extraction
    for jq_path in \
        '.users | to_entries | .[0].value.password' \
        '.users | to_entries | .[0].value.Password' \
        '.Users | to_entries | .[0].value.password' \
        '.Users | to_entries | .[0].value.Password' \
        '.[0].password' \
        '.[0].Password' \
        '.users[0].password' \
        '.users[0].Password' \
        '.Users[0].password' \
        '.Users[0].Password' \
        'to_entries | .[0].value.password' \
        'to_entries | .[0].value.Password'; do
        STORED_PW=$(jq -r "$jq_path" "$df" 2>/dev/null)
        if [ -n "$STORED_PW" ] && [ "$STORED_PW" != "null" ]; then
            if echo "$STORED_PW" | grep -qE '^[0-9a-fA-F]{16,}:[0-9a-fA-F]{64}$'; then
                FOUND_HASH=1
                break 2
            fi
        fi
    done
    # Fallback: grep for any hex:hex pattern in the file
    if grep -qE '[0-9a-fA-F]{16,}:[0-9a-fA-F]{64}' "$df" 2>/dev/null; then
        FOUND_HASH=1
        break
    fi
done
if [ "$FOUND_HASH" -eq 1 ]; then
    pass
else
    fail "No salt:hash format password found in data files"
fi

# ============================================================
# Test 9: Server restart preserves hashed passwords - login still works
# ============================================================
log_test "Restart server - login still works with hashed passwords"
kill $SERVER_PID 2>/dev/null
wait $SERVER_PID 2>/dev/null
sleep 1

./mlops-gateway &
SERVER_PID=$!
sleep 2

RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"secadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login after restart"; then
    pass
fi

# ============================================================
# Test 10: Deployer login also works after restart
# ============================================================
log_test "Deployer login works after restart"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"deployer2","password":"D3pl0y#Me"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "deployer login after restart"; then
    pass
fi

# ============================================================
# Test 11: Authenticated endpoint still works (model list)
# ============================================================
log_test "Authenticated endpoint works with API key"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models" \
    -H "Authorization: Bearer $ADMIN_KEY")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "list models"; then
    pass
fi

# ============================================================
# Test 12: Duplicate user registration still fails
# ============================================================
log_test "Duplicate user registration fails"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username":"secadmin","password":"anotherpass","role":"admin"}')
STATUS=$(echo "$RESP" | tail -1)
if [ "$STATUS" = "409" ] || [ "$STATUS" = "400" ] || [ "$STATUS" = "422" ]; then
    pass
else
    fail "expected status 400/409/422, got $STATUS (duplicate user)"
fi

# ============================================================
# Test 13: Unauthenticated request still rejected
# ============================================================
log_test "Unauthenticated request rejected"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "401" "$STATUS" "no auth"; then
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
    REWARD="0.0"
fi

echo "Reward: $REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
