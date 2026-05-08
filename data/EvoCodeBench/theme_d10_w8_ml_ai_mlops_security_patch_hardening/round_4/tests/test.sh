#!/bin/bash

# Test script for Round 4: Model Name Input Validation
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

# Register admin
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin4","password":"Admin4Pass!","role":"admin"}')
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
    -d '{"username":"admin4","password":"Admin4Pass!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# Test 1: Valid model name accepted
log_test "Valid model name accepted"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"my-valid-model_v1","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "valid name"; then pass; fi

# Test 2: Path traversal rejected
log_test "Path traversal name rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"../../etc/passwd","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "path traversal"; then pass; fi

# Test 3: Slash in name rejected
log_test "Slash in name rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"model/evil","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "slash"; then pass; fi

# Test 4: Shell metacharacter semicolon rejected
log_test "Shell metachar semicolon rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"model;rm -rf /","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "semicolon"; then pass; fi

# Test 5: Shell metacharacter pipe rejected
log_test "Shell metachar pipe rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"model|cat /etc/passwd","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "pipe"; then pass; fi

# Test 6: Name > 128 chars rejected
log_test "Name > 128 characters rejected"
LONG_NAME=$(printf 'a%.0s' $(seq 1 130))
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d "{\"name\":\"$LONG_NAME\",\"framework\":\"pytorch\"}")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "long name"; then pass; fi

# Test 7: Name exactly 128 chars accepted
log_test "Name exactly 128 characters accepted"
EXACT_NAME=$(printf 'b%.0s' $(seq 1 128))
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d "{\"name\":\"$EXACT_NAME\",\"framework\":\"pytorch\"}")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "128 chars"; then pass; fi

# Test 8: Dollar sign rejected
log_test "Dollar sign in name rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"model$var","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "dollar"; then pass; fi

# Test 9: Backslash rejected
log_test "Backslash in name rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"model\\evil","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "400" "$STATUS" "backslash"; then pass; fi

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
