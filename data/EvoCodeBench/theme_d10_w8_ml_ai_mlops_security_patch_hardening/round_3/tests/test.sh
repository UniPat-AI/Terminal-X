#!/bin/bash

# Test script for Round 3: Request Body Size Limits
# Verifies http.MaxBytesReader is applied, normal requests pass,
# oversized requests are rejected.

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
log_test "Health check works"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "health"; then
    pass
fi

# ============================================================
# Test 2: Register admin with normal body
# ============================================================
log_test "Register admin with normal body size"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin3","password":"Adm1nP@ss!","role":"admin"}')
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$STATUS" "register admin"; then
    ADMIN_KEY=$(echo "$BODY" | jq -r '.api_key')
    pass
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
    -d '{"username":"admin3","password":"Adm1nP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# ============================================================
# Test 3: Create model with normal body succeeds
# ============================================================
log_test "Create model with normal body succeeds"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"test-model","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "create model"; then
    pass
fi

# ============================================================
# Test 4: Login with normal body works
# ============================================================
log_test "Login with normal body works"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username":"admin3","password":"Adm1nP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# ============================================================
# Test 5: Oversized request body (>10MB) is rejected
# ============================================================
log_test "Oversized request body (>10MB) is rejected"
TMPFILE=$(mktemp)
printf '{"name":"huge-model","framework":"pytorch","description":"' > "$TMPFILE"
dd if=/dev/zero bs=1024 count=11264 2>/dev/null | tr '\0' 'A' >> "$TMPFILE"
printf '"}' >> "$TMPFILE"

RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    --data-binary @"$TMPFILE" \
    --max-time 10)
STATUS=$(echo "$RESP" | tail -1)
rm -f "$TMPFILE"

# MaxBytesReader in Go 1.22 triggers HTTP 413 automatically
if [ "$STATUS" = "413" ] || [ "$STATUS" = "400" ]; then
    pass
else
    fail "expected status 413 or 400 for oversized body, got $STATUS"
fi

# ============================================================
# Test 6: Oversized login body is rejected
# ============================================================
log_test "Oversized login body (>10MB) is rejected"
TMPFILE2=$(mktemp)
printf '{"username":"admin3","password":"' > "$TMPFILE2"
dd if=/dev/zero bs=1024 count=11264 2>/dev/null | tr '\0' 'B' >> "$TMPFILE2"
printf '"}' >> "$TMPFILE2"

RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    --data-binary @"$TMPFILE2" \
    --max-time 10)
STATUS=$(echo "$RESP" | tail -1)
rm -f "$TMPFILE2"

if [ "$STATUS" = "413" ] || [ "$STATUS" = "400" ]; then
    pass
else
    fail "expected status 413 or 400 for oversized login body, got $STATUS"
fi

# ============================================================
# Test 7: Server still works after rejecting oversized request
# ============================================================
log_test "Server still healthy after rejecting oversized request"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "health after rejection"; then
    pass
fi

# ============================================================
# Test 8: Normal model creation works after oversized rejection
# ============================================================
log_test "Normal model creation works after oversized rejection"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"post-rejection-model","framework":"onnx"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "201" "$STATUS" "create model after rejection"; then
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
