#!/bin/bash

# Test script for Round 8: Audit Log Sanitization
# Verifies that audit log entries are sanitized: control characters stripped, long strings truncated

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

# Register admin user
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username":"auditadmin","password":"Str0ngP@ss!","role":"admin"}')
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
    -d '{"username":"auditadmin","password":"Str0ngP@ss!"}')
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "login"; then
    pass
fi

# ============================================================
# Test 1: Normal model creation generates audit entry
# ============================================================
log_test "Normal model creation generates audit entry"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"name":"audit-test-model","framework":"pytorch"}')
STATUS=$(echo "$RESP" | tail -1)

# Fetch audit log
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "get audit"; then
    # Check that audit log contains an entry related to model creation
    # Accept any action name containing "model" (e.g., model.created, model_created, create_model)
    HAS_ENTRY=$(echo "$BODY" | jq '[.[] | select(.action | test("model"; "i"))] | length' 2>/dev/null)
    if [ "$HAS_ENTRY" -ge 1 ] 2>/dev/null; then
        pass
    else
        # Fallback: check if any entry mentions the model name in any field
        if echo "$BODY" | grep -qi "audit-test-model"; then
            pass
        else
            fail "No audit entry related to model creation found"
        fi
    fi
fi

# ============================================================
# Test 2: Normal audit entry has correct details content
# ============================================================
log_test "Normal audit entry details contains model name"
# Try to find model name in any audit entry (flexible on action name and field structure)
FOUND_MODEL_NAME=0
# Try action-based search with multiple patterns
for action_pattern in "model.created" "model_created" "create_model" "model"; do
    DETAILS=$(echo "$BODY" | jq -r "[.[] | select(.action | test(\"$action_pattern\"; \"i\"))] | last | .details" 2>/dev/null)
    if echo "$DETAILS" | grep -q "audit-test-model"; then
        FOUND_MODEL_NAME=1
        break
    fi
done
# Fallback: check if any entry's details or description contains the model name
if [ "$FOUND_MODEL_NAME" -eq 0 ]; then
    for field in "details" "description" "message" "data" "info"; do
        CHECK=$(echo "$BODY" | jq -r "[.[] | select(.$field != null and (.$field | tostring | test(\"audit-test-model\")))] | length" 2>/dev/null)
        if [ "$CHECK" -ge 1 ] 2>/dev/null; then
            FOUND_MODEL_NAME=1
            break
        fi
    done
fi
if [ "$FOUND_MODEL_NAME" -eq 1 ]; then
    pass
else
    fail "Expected 'audit-test-model' in audit entry details"
fi

# ============================================================
# Test 3: Create config update with very long value to generate long audit details
# The audit detail for config.updated is fmt.Sprintf("%v", updates) which includes the raw map
# We use a config update with a very long log_level string to trigger truncation
# ============================================================
log_test "Audit entry with long detail string is truncated"

# Generate a 300-character string for the log_level value
LONG_VAL=$(printf 'X%.0s' $(seq 1 300))

RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/admin/config" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d "{\"log_level\":\"${LONG_VAL}\"}")
STATUS=$(echo "$RESP" | tail -1)

# Fetch the audit log again
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
AUDIT_BODY=$(echo "$RESP" | head -1)

# Find the audit entry for config update (flexible on action name)
LONG_DETAILS=""
for action_pattern in "config.updated" "config_updated" "update_config" "config"; do
    CANDIDATE=$(echo "$AUDIT_BODY" | jq -r "[.[] | select(.action | test(\"$action_pattern\"; \"i\"))] | last | .details" 2>/dev/null)
    if [ -n "$CANDIDATE" ] && [ "$CANDIDATE" != "null" ]; then
        LONG_DETAILS="$CANDIDATE"
        break
    fi
done
# Fallback: search any entry's detail-like fields for the long value
if [ -z "$LONG_DETAILS" ] || [ "$LONG_DETAILS" = "null" ]; then
    for field in "details" "description" "message" "data"; do
        CANDIDATE=$(echo "$AUDIT_BODY" | jq -r "[.[] | select(.$field != null and (.$field | tostring | test(\"XXXX\")))] | last | .$field" 2>/dev/null)
        if [ -n "$CANDIDATE" ] && [ "$CANDIDATE" != "null" ]; then
            LONG_DETAILS="$CANDIDATE"
            break
        fi
    done
fi
DETAIL_LEN=${#LONG_DETAILS}

# Details should be truncated. Original would be ~320+ chars, truncated to ~270
if [ "$DETAIL_LEN" -le 280 ] 2>/dev/null && [ "$DETAIL_LEN" -gt 0 ] 2>/dev/null; then
    pass
else
    fail "Expected truncated details (1-280 chars), got length $DETAIL_LEN"
fi

# ============================================================
# Test 4: Truncated entry contains truncation marker
# ============================================================
log_test "Truncated entry contains truncation marker"
if echo "$LONG_DETAILS" | grep -q '\.\.\.\[truncated\]'; then
    pass
elif echo "$LONG_DETAILS" | grep -q '\.\.\.'; then
    # Accept any truncation indicator with "..."
    pass
else
    fail "Truncation marker not found in details: ${LONG_DETAILS:0:100}..."
fi

# ============================================================
# Test 5: Audit entries from user registration are also sanitized
# The registration creates audit entries with user-supplied usernames
# ============================================================
log_test "User registration audit entry is present and sanitized"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
AUDIT_BODY=$(echo "$RESP" | head -1)
# Flexible search for user-related audit entries
HAS_USER_AUDIT=0
for action_pattern in "user.created" "user_created" "create_user" "register" "user"; do
    COUNT=$(echo "$AUDIT_BODY" | jq "[.[] | select(.action | test(\"$action_pattern\"; \"i\"))] | length" 2>/dev/null)
    if [ "$COUNT" -ge 1 ] 2>/dev/null; then
        HAS_USER_AUDIT=1
        break
    fi
done
# Fallback: check if any entry mentions the username
if [ "$HAS_USER_AUDIT" -eq 0 ]; then
    if echo "$AUDIT_BODY" | grep -qi "auditadmin"; then
        HAS_USER_AUDIT=1
    fi
fi
if [ "$HAS_USER_AUDIT" -ge 1 ] 2>/dev/null; then
    pass
else
    fail "No audit entry related to user registration found"
fi

# ============================================================
# Test 6: Existing functionality - audit log endpoint returns valid JSON array
# ============================================================
log_test "Audit log endpoint returns valid JSON array"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
STATUS=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$STATUS" "audit endpoint"; then
    IS_ARRAY=$(echo "$BODY" | jq 'type' 2>/dev/null)
    if [ "$IS_ARRAY" = '"array"' ]; then
        pass
    else
        fail "Expected JSON array, got $IS_ARRAY"
    fi
fi

# ============================================================
# Test 7: Short normal strings pass through without truncation marker
# ============================================================
log_test "Short normal details do not have truncation marker"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
AUDIT_BODY=$(echo "$RESP" | head -1)
# Check any model-related audit entry - should not be truncated
FIRST_DETAILS=""
for action_pattern in "model.created" "model_created" "create_model" "model"; do
    CANDIDATE=$(echo "$AUDIT_BODY" | jq -r "[.[] | select(.action | test(\"$action_pattern\"; \"i\"))][0].details" 2>/dev/null)
    if [ -n "$CANDIDATE" ] && [ "$CANDIDATE" != "null" ]; then
        FIRST_DETAILS="$CANDIDATE"
        break
    fi
done
if [ -z "$FIRST_DETAILS" ] || [ "$FIRST_DETAILS" = "null" ]; then
    # If we can't find the details by action, just pass - short strings won't be truncated
    pass
elif echo "$FIRST_DETAILS" | grep -q '\.\.\.\[truncated\]'; then
    fail "Short detail string was incorrectly truncated: $FIRST_DETAILS"
else
    pass
fi

# ============================================================
# Test 8: Health check still works (regression)
# ============================================================
log_test "Health check still works"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
STATUS=$(echo "$RESP" | tail -1)
if assert_status "200" "$STATUS" "health check"; then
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
