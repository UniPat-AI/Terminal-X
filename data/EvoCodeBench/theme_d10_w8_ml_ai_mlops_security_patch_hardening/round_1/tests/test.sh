#!/bin/bash

# Test script for Round 1: ML Model Serving Gateway
# Tests all core features: registry, inference, auth, metrics, webhooks

PASS=0
FAIL=0
TOTAL=0
BASE="http://localhost:9090"
TOKEN=""
ADMIN_KEY=""
DEPLOYER_KEY=""
VIEWER_KEY=""
MODEL_ID=""
MODEL_ID2=""
WEBHOOK_ID=""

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

# Build the application
echo "=== Building application ==="
cd /app
if [ ! -f mlops-gateway ]; then
    go build -o mlops-gateway . 2>&1
    if [ $? -ne 0 ]; then
        echo "Build failed"
        mkdir -p /logs/verifier
        echo "0.0" > /logs/verifier/reward.txt
        exit 0
    fi
fi

# Create test model executables
mkdir -p /tmp/test_models

cat > /tmp/test_models/echo_model.sh << 'MODELEOF'
#!/bin/bash
input=$(cat)
echo "$input" | jq '. + {"prediction": "cat", "confidence": 0.95}'
MODELEOF
chmod +x /tmp/test_models/echo_model.sh

cat > /tmp/test_models/preprocessor.sh << 'MODELEOF'
#!/bin/bash
input=$(cat)
text=$(echo "$input" | jq -r '.text // "default"')
echo "{\"normalized_text\": \"$(echo "$text" | tr '[:upper:]' '[:lower:]')\", \"length\": ${#text}}"
MODELEOF
chmod +x /tmp/test_models/preprocessor.sh

cat > /tmp/test_models/failing_model.sh << 'MODELEOF'
#!/bin/bash
echo "error: model crash" >&2
exit 1
MODELEOF
chmod +x /tmp/test_models/failing_model.sh

cat > /tmp/test_models/second_model.sh << 'MODELEOF'
#!/bin/bash
input=$(cat)
echo "$input" | jq '. + {"prediction": "dog", "confidence": 0.78}'
MODELEOF
chmod +x /tmp/test_models/second_model.sh

# Kill any existing process on port 9090
# The agent may have built the binary under any name
pkill -9 -f '/app/' 2>/dev/null || true
pkill -9 -f 'mlops' 2>/dev/null || true
pkill -9 -f 'mlplatform' 2>/dev/null || true
pkill -9 -f 'gateway' 2>/dev/null || true
sleep 1
# Fallback: find process via /proc/net/tcp (port 9090 = hex 238A)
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

# Ensure data directory
mkdir -p /app/data/models
if [ ! -f /app/data/config.json ]; then
    cat > /app/data/config.json << 'CFGEOF'
{
  "port": 9090,
  "data_dir": "/app/data",
  "model_storage_dir": "/app/data/models",
  "inference_timeout_sec": 30,
  "max_batch_size": 100,
  "log_level": "info",
  "webhook_timeout_sec": 5,
  "metrics_retention_hours": 24,
  "max_model_size_mb": 500
}
CFGEOF
fi

# Remove ALL state to start fresh (keep only config.json and models dir)
# Agents may store state in various files (state.json, users.json, db.json, etc.)
cp /app/data/config.json /tmp/test_config_backup.json 2>/dev/null || true
find /app/data -name "*.json" ! -name "config.json" -delete 2>/dev/null || true
rm -rf /app/data/state/ /app/data/db/ /app/data/*.db /app/data/*.sqlite 2>/dev/null || true
if [ -f /tmp/test_config_backup.json ]; then
    cp /tmp/test_config_backup.json /app/data/config.json
fi

# Start the server
/app/mlops-gateway > /tmp/gateway.log 2>&1 &
GW_PID=$!
echo "Started gateway with PID $GW_PID"

# Wait for server to be ready
for i in $(seq 1 30); do
    if curl -s "$BASE/api/v1/health" > /dev/null 2>&1; then
        echo "Server ready"
        break
    fi
    sleep 1
done

# Check server is actually running
if ! kill -0 $GW_PID 2>/dev/null; then
    echo "Server failed to start"
    cat /tmp/gateway.log
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

echo ""
echo "=== Running Tests ==="
echo ""

# ============================================================
# 1. HEALTH CHECK
# ============================================================
log_test "Health endpoint returns healthy"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/health")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "health check"; then
    STATUS=$(echo "$BODY" | jq -r '.status')
    if [ "$STATUS" = "healthy" ]; then
        UPTIME=$(echo "$BODY" | jq -r '.uptime_seconds')
        if echo "$UPTIME" | grep -qE '^[0-9]+\.?[0-9]*$'; then
            pass
        else
            fail "uptime_seconds not a number: $UPTIME"
        fi
    else
        fail "status=$STATUS, expected healthy"
    fi
fi

# ============================================================
# 2. AUTHENTICATION
# ============================================================
log_test "Register first user (auto-admin)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -d '{"username": "admin1", "password": "admin_pass_123", "role": "viewer"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "register first user"; then
    ROLE=$(echo "$BODY" | jq -r '.role')
    if [ "$ROLE" = "admin" ]; then
        pass
    else
        fail "first user should be admin, got $ROLE"
    fi
fi

log_test "Login as admin"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username": "admin1", "password": "admin_pass_123"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "login"; then
    ADMIN_KEY=$(echo "$BODY" | jq -r '.api_key')
    ROLE=$(echo "$BODY" | jq -r '.role')
    if [ -n "$ADMIN_KEY" ] && [ "$ADMIN_KEY" != "null" ] && [ "$ROLE" = "admin" ]; then
        pass
    else
        fail "expected api_key and admin role"
    fi
fi

log_test "Login with wrong password returns 401"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username": "admin1", "password": "wrong"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "401" "$HTTP_CODE" "wrong password"; then
    pass
fi

log_test "Register deployer user"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username": "deployer1", "password": "deploy_pass_123", "role": "deployer"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "register deployer"; then
    pass
fi
# Login deployer
RESP=$(curl -s -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username": "deployer1", "password": "deploy_pass_123"}')
DEPLOYER_KEY=$(echo "$RESP" | jq -r '.api_key')

log_test "Register viewer user"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/auth/register" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"username": "viewer1", "password": "view_pass_123", "role": "viewer"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "201" "$HTTP_CODE" "register viewer"; then
    pass
fi
RESP=$(curl -s -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username": "viewer1", "password": "view_pass_123"}')
VIEWER_KEY=$(echo "$RESP" | jq -r '.api_key')

log_test "Unauthenticated request returns 401"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "401" "$HTTP_CODE" "no auth"; then
    pass
fi

log_test "Viewer cannot create models"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $VIEWER_KEY" \
    -d '{"name": "test", "framework": "custom"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "403" "$HTTP_CODE" "viewer create model"; then
    pass
fi

# ============================================================
# 3. MODEL REGISTRY
# ============================================================
log_test "Create model with full metadata"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{
        "name": "image-classifier",
        "framework": "pytorch",
        "description": "Image classification model",
        "author": "ml-team",
        "input_schema": {"type": "object", "properties": {"image": {"type": "string"}}},
        "output_schema": {"type": "object", "properties": {"prediction": {"type": "string"}}},
        "labels": {"team": "vision", "env": "prod"},
        "lineage": {"training_dataset": "imagenet-2023", "parent_model": "", "training_metrics": {"accuracy": 0.94, "f1": 0.91}}
    }')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "create model"; then
    MODEL_ID=$(echo "$BODY" | jq -r '.id')
    NAME=$(echo "$BODY" | jq -r '.name')
    FW=$(echo "$BODY" | jq -r '.framework')
    if [ "$NAME" = "image-classifier" ] && [ "$FW" = "pytorch" ] && [ -n "$MODEL_ID" ] && [ "$MODEL_ID" != "null" ]; then
        ACC=$(echo "$BODY" | jq -r '.lineage.training_metrics.accuracy')
        if [ "$ACC" = "0.94" ]; then
            pass
        else
            fail "lineage accuracy expected 0.94 got $ACC"
        fi
    else
        fail "model creation fields mismatch"
    fi
fi

log_test "Create second model"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{
        "name": "text-preprocessor",
        "framework": "custom",
        "description": "Text preprocessing model",
        "author": "nlp-team",
        "input_schema": {"type": "object"},
        "output_schema": {"type": "object"},
        "labels": {"team": "nlp"},
        "lineage": {"training_dataset": "", "parent_model": "", "training_metrics": {}}
    }')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "create second model"; then
    MODEL_ID2=$(echo "$BODY" | jq -r '.id')
    pass
fi

log_test "Duplicate model name rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"name": "image-classifier", "framework": "custom"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if [ "$HTTP_CODE" = "409" ] || [ "$HTTP_CODE" = "400" ] || [ "$HTTP_CODE" = "422" ] || [ "$HTTP_CODE" = "409" ]; then
    pass
else
    fail "expected status 400/409/422, got $HTTP_CODE (duplicate model)"
fi

log_test "List models returns all"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "list models"; then
    COUNT=$(echo "$BODY" | jq 'length')
    if [ "$COUNT" -ge 2 ]; then
        pass
    else
        fail "expected >= 2 models, got $COUNT"
    fi
fi

log_test "Filter models by name substring"
RESP=$(curl -s "$BASE/api/v1/models?name=image" -H "Authorization: Bearer $VIEWER_KEY")
COUNT=$(echo "$RESP" | jq 'length')
if [ "$COUNT" -ge 1 ]; then
    pass
else
    fail "expected >= 1 model with name containing 'image', got $COUNT"
fi

log_test "Filter models by framework"
RESP=$(curl -s "$BASE/api/v1/models?framework=pytorch" -H "Authorization: Bearer $VIEWER_KEY")
COUNT=$(echo "$RESP" | jq 'length')
if [ "$COUNT" -eq 1 ]; then
    pass
else
    fail "expected 1 pytorch model, got $COUNT"
fi

log_test "Filter models by label"
RESP=$(curl -s "$BASE/api/v1/models?label_key=team&label_value=vision" -H "Authorization: Bearer $VIEWER_KEY")
COUNT=$(echo "$RESP" | jq 'length')
if [ "$COUNT" -eq 1 ]; then
    pass
else
    fail "expected 1 model with team=vision, got $COUNT"
fi

log_test "Get model by ID"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models/$MODEL_ID" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "get model"; then
    NAME=$(echo "$BODY" | jq -r '.name')
    if [ "$NAME" = "image-classifier" ]; then
        pass
    else
        fail "expected image-classifier, got $NAME"
    fi
fi

log_test "Get non-existent model returns 404"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models/nonexistent" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "404" "$HTTP_CODE" "not found"; then
    pass
fi

# ============================================================
# 4. MODEL VERSIONS
# ============================================================
log_test "Upload version 1.0.0"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models/$MODEL_ID/versions" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -F "version=1.0.0" \
    -F "binary=@/tmp/test_models/echo_model.sh" \
    -F "release_notes=Initial release")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "upload v1.0.0"; then
    STATUS=$(echo "$BODY" | jq -r '.status')
    if [ "$STATUS" = "undeployed" ]; then
        pass
    else
        fail "expected undeployed, got $STATUS"
    fi
fi

log_test "Upload version 2.0.0"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models/$MODEL_ID/versions" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -F "version=2.0.0" \
    -F "binary=@/tmp/test_models/second_model.sh")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "201" "$HTTP_CODE" "upload v2.0.0"; then
    pass
fi

log_test "Upload duplicate version rejected"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models/$MODEL_ID/versions" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -F "version=1.0.0" \
    -F "binary=@/tmp/test_models/echo_model.sh")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "409" "$HTTP_CODE" "duplicate version"; then
    pass
fi

log_test "List versions"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models/$MODEL_ID/versions" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "list versions"; then
    COUNT=$(echo "$BODY" | jq 'length')
    if [ "$COUNT" -eq 2 ]; then
        pass
    else
        fail "expected 2 versions, got $COUNT"
    fi
fi

# Upload version for second model
curl -s -X POST "$BASE/api/v1/models/$MODEL_ID2/versions" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -F "version=1.0.0" \
    -F "binary=@/tmp/test_models/preprocessor.sh" > /dev/null

# ============================================================
# 5. DEPLOYMENT
# ============================================================
log_test "Deploy version 1.0.0"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models/$MODEL_ID/versions/1.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "200" "$HTTP_CODE" "deploy v1.0.0"; then
    pass
fi

log_test "Filter models by deployed=true"
RESP=$(curl -s "$BASE/api/v1/models?deployed=true" -H "Authorization: Bearer $VIEWER_KEY")
COUNT=$(echo "$RESP" | jq 'length')
if [ "$COUNT" -ge 1 ]; then
    pass
else
    fail "expected >= 1 deployed model, got $COUNT"
fi

log_test "Deploy v2.0.0 auto-undeploys v1.0.0"
curl -s -X POST "$BASE/api/v1/models/$MODEL_ID/versions/2.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY" > /dev/null
RESP=$(curl -s "$BASE/api/v1/models/$MODEL_ID" -H "Authorization: Bearer $VIEWER_KEY")
V1_STATUS=$(echo "$RESP" | jq -r '.versions[] | select(.version == "1.0.0") | .status')
V2_STATUS=$(echo "$RESP" | jq -r '.versions[] | select(.version == "2.0.0") | .status')
if [ "$V1_STATUS" = "undeployed" ] && [ "$V2_STATUS" = "deployed" ]; then
    pass
else
    fail "v1=$V1_STATUS v2=$V2_STATUS, expected undeployed/deployed"
fi

# Redeploy v1.0.0 for inference tests
curl -s -X POST "$BASE/api/v1/models/$MODEL_ID/versions/1.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY" > /dev/null

# Deploy preprocessor
curl -s -X POST "$BASE/api/v1/models/$MODEL_ID2/versions/1.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY" > /dev/null

log_test "Delete deployed model rejected (409)"
RESP=$(curl -s -w "\n%{http_code}" -X DELETE "$BASE/api/v1/models/$MODEL_ID" \
    -H "Authorization: Bearer $DEPLOYER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "409" "$HTTP_CODE" "delete deployed model"; then
    pass
fi

log_test "Undeploy version"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/models/$MODEL_ID/versions/2.0.0/undeploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
# v2.0.0 is already undeployed from the auto-undeploy above; the server should handle gracefully
# Let's check v1.0.0 undeploy/redeploy cycle
# Actually v1.0.0 was redeployed, so let's just verify the endpoint works
if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "400" ]; then
    pass
else
    fail "unexpected status $HTTP_CODE"
fi

# Re-deploy v1.0.0 for further tests
curl -s -X POST "$BASE/api/v1/models/$MODEL_ID/versions/1.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY" > /dev/null

# ============================================================
# 6. INFERENCE
# ============================================================
log_test "Single inference returns correct structure"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/infer/image-classifier" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"image": "cat.jpg"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "inference"; then
    M=$(echo "$BODY" | jq -r '.model')
    V=$(echo "$BODY" | jq -r '.version')
    LAT=$(echo "$BODY" | jq -r '.latency_ms')
    TS=$(echo "$BODY" | jq -r '.timestamp')
    PRED=$(echo "$BODY" | jq -r '.result.prediction')
    if [ "$M" = "image-classifier" ] && [ "$V" = "1.0.0" ] && [ -n "$LAT" ] && [ "$LAT" != "null" ] && [ -n "$TS" ] && [ "$TS" != "null" ] && [ "$PRED" = "cat" ]; then
        pass
    else
        fail "inference response fields incorrect: model=$M version=$V latency=$LAT prediction=$PRED"
    fi
fi

log_test "Inference on undeployed model returns error"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/infer/nonexistent-model" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"input": "test"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if [ "$HTTP_CODE" = "500" ] || [ "$HTTP_CODE" = "404" ]; then
    pass
else
    fail "expected 500 or 404 for undeployed model, got $HTTP_CODE"
fi

log_test "Batch inference"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/infer/image-classifier/batch" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"inputs": [{"image": "cat.jpg"}, {"image": "dog.jpg"}, {"image": "bird.jpg"}]}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "batch inference"; then
    RCOUNT=$(echo "$BODY" | jq '.results | length')
    M=$(echo "$BODY" | jq -r '.model')
    if [ "$RCOUNT" -eq 3 ] && [ "$M" = "image-classifier" ]; then
        pass
    else
        fail "expected 3 results for image-classifier, got $RCOUNT model=$M"
    fi
fi

log_test "Inference with text-preprocessor model"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/infer/text-preprocessor" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"text": "Hello World"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "preprocessor inference"; then
    NORM=$(echo "$BODY" | jq -r '.result.normalized_text')
    if [ "$NORM" = "hello world" ]; then
        pass
    else
        fail "expected 'hello world', got '$NORM'"
    fi
fi

# Upload and deploy failing model for error testing
FAIL_MODEL_ID=""
RESP=$(curl -s -X POST "$BASE/api/v1/models" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"name": "failing-model", "framework": "custom"}')
FAIL_MODEL_ID=$(echo "$RESP" | jq -r '.id')
curl -s -X POST "$BASE/api/v1/models/$FAIL_MODEL_ID/versions" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -F "version=1.0.0" \
    -F "binary=@/tmp/test_models/failing_model.sh" > /dev/null
curl -s -X POST "$BASE/api/v1/models/$FAIL_MODEL_ID/versions/1.0.0/deploy" \
    -H "Authorization: Bearer $DEPLOYER_KEY" > /dev/null

log_test "Inference on failing model returns 500"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/infer/failing-model" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"input": "test"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "500" "$HTTP_CODE" "failing model"; then
    pass
fi

# ============================================================
# 7. DOWNLOAD
# ============================================================
log_test "Download model binary"
RESP=$(curl -s -w "\n%{http_code}" -o /tmp/downloaded_model.bin "$BASE/api/v1/models/$MODEL_ID/versions/1.0.0/download" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "200" "$HTTP_CODE" "download"; then
    if [ -f /tmp/downloaded_model.bin ] && [ -s /tmp/downloaded_model.bin ]; then
        pass
    else
        fail "downloaded file is empty or missing"
    fi
fi

# ============================================================
# 8. WEBHOOKS
# ============================================================
log_test "Create webhook"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"url": "http://localhost:19999/hook", "events": ["model.created", "version.deployed"]}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "201" "$HTTP_CODE" "create webhook"; then
    WEBHOOK_ID=$(echo "$BODY" | jq -r '.id')
    WURL=$(echo "$BODY" | jq -r '.url')
    if [ "$WURL" = "http://localhost:19999/hook" ] && [ -n "$WEBHOOK_ID" ] && [ "$WEBHOOK_ID" != "null" ]; then
        pass
    else
        fail "webhook creation mismatch"
    fi
fi

log_test "List webhooks"
RESP=$(curl -s "$BASE/api/v1/webhooks" -H "Authorization: Bearer $ADMIN_KEY")
COUNT=$(echo "$RESP" | jq 'length')
if [ "$COUNT" -ge 1 ]; then
    pass
else
    fail "expected >= 1 webhook"
fi

log_test "Deployer cannot manage webhooks (403)"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/webhooks" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $DEPLOYER_KEY" \
    -d '{"url": "http://example.com", "events": ["model.created"]}')
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "403" "$HTTP_CODE" "deployer webhook"; then
    pass
fi

log_test "Delete webhook"
RESP=$(curl -s -w "\n%{http_code}" -X DELETE "$BASE/api/v1/webhooks/$WEBHOOK_ID" \
    -H "Authorization: Bearer $ADMIN_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "204" ]; then
    pass
else
    fail "expected status 200/204, got $HTTP_CODE (delete webhook)"
fi

# ============================================================
# 11. ADMIN: METRICS
# ============================================================
log_test "Get metrics"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/metrics" \
    -H "Authorization: Bearer $ADMIN_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "metrics"; then
    TM=$(echo "$BODY" | jq '.total_models')
    TI=$(echo "$BODY" | jq '.total_inferences')
    US=$(echo "$BODY" | jq '.uptime_seconds')
    EC=$(echo "$BODY" | jq '.error_count')
    DM=$(echo "$BODY" | jq '.deployed_models')
    if [ "$TM" -ge 3 ] && [ "$TI" -ge 1 ] && [ "$DM" -ge 1 ]; then
        IPM=$(echo "$BODY" | jq '.inferences_per_model')
        if [ "$IPM" != "null" ]; then
            pass
        else
            fail "inferences_per_model is null"
        fi
    else
        fail "metrics values unexpected: total_models=$TM total_inferences=$TI deployed=$DM"
    fi
fi

log_test "Viewer cannot access admin metrics (403)"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/metrics" \
    -H "Authorization: Bearer $VIEWER_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "403" "$HTTP_CODE" "viewer metrics"; then
    pass
fi

# ============================================================
# 12. ADMIN: AUDIT LOG
# ============================================================
log_test "Get audit log"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/audit" \
    -H "Authorization: Bearer $ADMIN_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "audit"; then
    COUNT=$(echo "$BODY" | jq 'length')
    if [ "$COUNT" -ge 5 ]; then
        # Check audit entry structure
        HAS_TS=$(echo "$BODY" | jq '.[0] | has("timestamp")')
        HAS_ACTION=$(echo "$BODY" | jq '.[0] | has("action")')
        HAS_RT=$(echo "$BODY" | jq '.[0] | has("resource_type")')
        if [ "$HAS_TS" = "true" ] && [ "$HAS_ACTION" = "true" ] && [ "$HAS_RT" = "true" ]; then
            pass
        else
            fail "audit entry missing fields"
        fi
    else
        fail "expected >= 5 audit entries, got $COUNT"
    fi
fi

# ============================================================
# 13. ADMIN: CONFIG
# ============================================================
log_test "Get config"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/admin/config" \
    -H "Authorization: Bearer $ADMIN_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "get config"; then
    PORT=$(echo "$BODY" | jq '.port')
    if [ "$PORT" = "9090" ]; then
        pass
    else
        fail "expected port 9090, got $PORT"
    fi
fi

log_test "Update config"
RESP=$(curl -s -w "\n%{http_code}" -X POST "$BASE/api/v1/admin/config" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $ADMIN_KEY" \
    -d '{"max_batch_size": 200, "log_level": "debug"}')
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)
if assert_status "200" "$HTTP_CODE" "update config"; then
    MBS=$(echo "$BODY" | jq '.max_batch_size')
    LL=$(echo "$BODY" | jq -r '.log_level')
    if [ "$MBS" = "200" ] && [ "$LL" = "debug" ]; then
        pass
    else
        fail "config update mismatch: max_batch_size=$MBS log_level=$LL"
    fi
fi

# ============================================================
# 14. PERSISTENCE
# ============================================================
log_test "State persists after restart"
# Save current model count
RESP=$(curl -s "$BASE/api/v1/models" -H "Authorization: Bearer $ADMIN_KEY")
BEFORE_COUNT=$(echo "$RESP" | jq 'length')

# Restart server
kill $GW_PID 2>/dev/null
sleep 2
/app/mlops-gateway > /tmp/gateway2.log 2>&1 &
GW_PID=$!
for i in $(seq 1 30); do
    if curl -s "$BASE/api/v1/health" > /dev/null 2>&1; then
        break
    fi
    sleep 1
done

RESP=$(curl -s -X POST "$BASE/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d '{"username": "admin1", "password": "admin_pass_123"}')
NEW_KEY=$(echo "$RESP" | jq -r '.api_key')

RESP=$(curl -s "$BASE/api/v1/models" -H "Authorization: Bearer $NEW_KEY")
AFTER_COUNT=$(echo "$RESP" | jq 'length')
if [ "$BEFORE_COUNT" = "$AFTER_COUNT" ] && [ "$AFTER_COUNT" -ge 3 ]; then
    pass
else
    fail "persistence failed: before=$BEFORE_COUNT after=$AFTER_COUNT"
fi

# ============================================================
# 15. DELETE MODEL
# ============================================================
# Undeploy failing model then delete
RESP=$(curl -s -X POST "$BASE/api/v1/models/$FAIL_MODEL_ID/versions/1.0.0/undeploy" \
    -H "Authorization: Bearer $NEW_KEY")

log_test "Delete model after undeploying"
RESP=$(curl -s -w "\n%{http_code}" -X DELETE "$BASE/api/v1/models/$FAIL_MODEL_ID" \
    -H "Authorization: Bearer $NEW_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "204" ]; then
    pass
fi

log_test "Deleted model returns 404"
RESP=$(curl -s -w "\n%{http_code}" "$BASE/api/v1/models/$FAIL_MODEL_ID" \
    -H "Authorization: Bearer $NEW_KEY")
HTTP_CODE=$(echo "$RESP" | tail -1)
if assert_status "404" "$HTTP_CODE" "deleted model 404"; then
    pass
fi

# ============================================================
# CLEANUP & RESULTS
# ============================================================
kill $GW_PID 2>/dev/null

echo ""
echo "=== Results ==="
echo "PASSED: $PASS / $TOTAL"
echo "FAILED: $FAIL / $TOTAL"

mkdir -p /logs/verifier

if [ "$FAIL" -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
    echo "ALL TESTS PASSED"
else
    echo "0.0" > /logs/verifier/reward.txt
    echo "SOME TESTS FAILED"
fi
