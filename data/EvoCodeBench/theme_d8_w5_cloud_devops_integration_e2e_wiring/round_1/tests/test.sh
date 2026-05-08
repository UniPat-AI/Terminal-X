#!/usr/bin/env bash
# Round 1 test: multi-service deployment pipeline orchestrator

PASS=0
FAIL=0
TOTAL=0

check() {
    local desc="$1"
    local expected="$2"
    local actual="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$actual" = "$expected" ]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        echo "  Expected: $expected"
        echo "  Actual:   $actual"
        FAIL=$((FAIL + 1))
    fi
}

check_contains() {
    local desc="$1"
    local needle="$2"
    local haystack="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$haystack" | grep -qF -- "$needle"; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        echo "  Expected to contain: $needle"
        echo "  Actual: $haystack"
        FAIL=$((FAIL + 1))
    fi
}

check_not_contains() {
    local desc="$1"
    local needle="$2"
    local haystack="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$haystack" | grep -qF -- "$needle"; then
        echo "FAIL: $desc"
        echo "  Should NOT contain: $needle"
        echo "  Actual: $haystack"
        FAIL=$((FAIL + 1))
    else
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    fi
}

check_starts_with() {
    local desc="$1"
    local prefix="$2"
    local actual="$3"
    TOTAL=$((TOTAL + 1))
    if [[ "$actual" == "$prefix"* ]]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        echo "  Expected to start with: $prefix"
        echo "  Actual: $actual"
        FAIL=$((FAIL + 1))
    fi
}

# ==============================
# 1. Validate command
# ==============================
echo "=== Testing validate ==="

OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check "validate valid manifest" "VALID" "$OUTPUT"

cp /app/pipeline.yaml /tmp/pipeline_backup.yaml

# Test invalid: YAML syntax
cat > /app/pipeline.yaml <<'EOF'
services:
  broken: [unterminated
EOF
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_starts_with "validate YAML syntax error starts with ERROR" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Test invalid: missing service field
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
del data['services']['api-gateway']['port']
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate missing field detects error" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Test invalid: duplicate ports
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
data['services']['user-service']['port'] = 8080
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate duplicate ports" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Test invalid: circular dependency
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
data['services']['api-gateway']['depends_on'] = ['notification-service']
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate circular dependency" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Test invalid: undefined dependency
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
data['services']['api-gateway']['depends_on'] = ['nonexistent-service']
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate undefined dependency" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Test invalid: missing env field
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
del data['environments']['staging']['deploy_target']
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate missing env field" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# ==============================
# 2. Order command
# ==============================
echo ""
echo "=== Testing order ==="

OUTPUT=$(bash /app/pipeline.sh order 2>&1)

# api-gateway must come first (no deps)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check "order first service is api-gateway" "api-gateway" "$FIRST_LINE"

# notification-service depends on order-service, must come after
ORDER_POS_ORDER=$(echo "$OUTPUT" | grep -n "order-service" | cut -d: -f1)
ORDER_POS_NOTIF=$(echo "$OUTPUT" | grep -n "notification-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$ORDER_POS_ORDER" ] && [ -n "$ORDER_POS_NOTIF" ] && [ "$ORDER_POS_ORDER" -lt "$ORDER_POS_NOTIF" ]; then
    echo "PASS: order-service before notification-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: order-service should come before notification-service"
    echo "  order-service pos: $ORDER_POS_ORDER, notification-service pos: $ORDER_POS_NOTIF"
    FAIL=$((FAIL + 1))
fi

# user-service depends on api-gateway, must come after
ORDER_POS_API=$(echo "$OUTPUT" | grep -n "api-gateway" | cut -d: -f1)
ORDER_POS_USER=$(echo "$OUTPUT" | grep -n "user-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$ORDER_POS_API" ] && [ -n "$ORDER_POS_USER" ] && [ "$ORDER_POS_API" -lt "$ORDER_POS_USER" ]; then
    echo "PASS: api-gateway before user-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: api-gateway should come before user-service"
    FAIL=$((FAIL + 1))
fi

# analytics-service depends on user-service AND order-service
ORDER_POS_ANALYTICS=$(echo "$OUTPUT" | grep -n "analytics-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$ORDER_POS_USER" ] && [ -n "$ORDER_POS_ORDER" ] && [ -n "$ORDER_POS_ANALYTICS" ] && \
   [ "$ORDER_POS_USER" -lt "$ORDER_POS_ANALYTICS" ] && [ "$ORDER_POS_ORDER" -lt "$ORDER_POS_ANALYTICS" ]; then
    echo "PASS: analytics-service after both user-service and order-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: analytics-service should come after both user-service and order-service"
    FAIL=$((FAIL + 1))
fi

# Should have 5 services total
LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "order outputs 5 services" "5" "$LINE_COUNT"

# ==============================
# 3. Build command
# ==============================
echo ""
echo "=== Testing build ==="

# Build all services
OUTPUT=$(bash /app/pipeline.sh build 2>&1)
check_contains "build all - api-gateway OK" "BUILD api-gateway OK" "$OUTPUT"
check_contains "build all - user-service OK" "BUILD user-service OK" "$OUTPUT"
check_contains "build all - order-service OK" "BUILD order-service OK" "$OUTPUT"
check_contains "build all - notification-service OK" "BUILD notification-service OK" "$OUTPUT"
check_contains "build all - analytics-service OK" "BUILD analytics-service OK" "$OUTPUT"

# Verify build order: api-gateway must be built before user-service
BUILD_POS_API=$(echo "$OUTPUT" | grep -n "BUILD api-gateway OK" | cut -d: -f1)
BUILD_POS_USER=$(echo "$OUTPUT" | grep -n "BUILD user-service OK" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$BUILD_POS_API" ] && [ -n "$BUILD_POS_USER" ] && [ "$BUILD_POS_API" -lt "$BUILD_POS_USER" ]; then
    echo "PASS: build order: api-gateway before user-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: build order: api-gateway should be built before user-service"
    FAIL=$((FAIL + 1))
fi

# Check build artifact exists and has correct format
TOTAL=$((TOTAL + 1))
if [ -f "/app/services/api-gateway/build/artifact.txt" ]; then
    ARTIFACT_CONTENT=$(cat /app/services/api-gateway/build/artifact.txt)
    if echo "$ARTIFACT_CONTENT" | grep -qE '^api-gateway:[0-9]+:built$'; then
        echo "PASS: build artifact format correct (api-gateway)"
        PASS=$((PASS + 1))
    else
        echo "FAIL: build artifact format wrong: $ARTIFACT_CONTENT"
        FAIL=$((FAIL + 1))
    fi
else
    echo "FAIL: build artifact missing for api-gateway"
    FAIL=$((FAIL + 1))
fi

TOTAL=$((TOTAL + 1))
if [ -f "/app/services/order-service/build/artifact.txt" ]; then
    ARTIFACT_CONTENT=$(cat /app/services/order-service/build/artifact.txt)
    if echo "$ARTIFACT_CONTENT" | grep -qE '^order-service:[0-9]+:built$'; then
        echo "PASS: build artifact format correct (order-service)"
        PASS=$((PASS + 1))
    else
        echo "FAIL: build artifact format wrong: $ARTIFACT_CONTENT"
        FAIL=$((FAIL + 1))
    fi
else
    echo "FAIL: build artifact missing for order-service"
    FAIL=$((FAIL + 1))
fi

# Build service with missing path should fail at service level
python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
data['services']['notification-service']['path'] = 'services/missing-notification'
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh build --service notification-service 2>&1)
check_contains "build missing path emits service failure" "BUILD notification-service FAIL:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

# Build single service with deps
rm -rf /app/services/*/build
OUTPUT=$(bash /app/pipeline.sh build --service order-service 2>&1)
check_contains "build single - order-service OK" "BUILD order-service OK" "$OUTPUT"
check_contains "build single - api-gateway built (dep)" "BUILD api-gateway OK" "$OUTPUT"
check_contains "build single - user-service built (dep)" "BUILD user-service OK" "$OUTPUT"
check_not_contains "build single - notification-service not built" "BUILD notification-service" "$OUTPUT"
check_not_contains "build single - analytics-service not built" "BUILD analytics-service" "$OUTPUT"

# Parallel build waves
OUTPUT=$(bash /app/pipeline.sh build --parallel 2>&1)
# First wave: api-gateway (only root with no deps)
FIRST_WAVE=$(echo "$OUTPUT" | head -n1)
check "parallel first wave is api-gateway" "api-gateway" "$FIRST_WAVE"

# Count waves - should be at least 3 levels deep
WAVE_COUNT=$(echo "$OUTPUT" | wc -l)
TOTAL=$((TOTAL + 1))
if [ "$WAVE_COUNT" -ge 3 ]; then
    echo "PASS: parallel build has >= 3 waves ($WAVE_COUNT)"
    PASS=$((PASS + 1))
else
    echo "FAIL: parallel build should have >= 3 waves, got $WAVE_COUNT"
    FAIL=$((FAIL + 1))
fi

# Second wave should contain user-service
SECOND_WAVE=$(echo "$OUTPUT" | sed -n '2p')
check_contains "parallel second wave has user-service" "user-service" "$SECOND_WAVE"

# Parallel build waves for restricted service set
OUTPUT=$(bash /app/pipeline.sh build --service order-service --parallel 2>&1)
check "parallel restricted wave 1" "api-gateway" "$(echo "$OUTPUT" | sed -n '1p')"
check "parallel restricted wave 2" "user-service" "$(echo "$OUTPUT" | sed -n '2p')"
check "parallel restricted wave 3" "order-service" "$(echo "$OUTPUT" | sed -n '3p')"
check "parallel restricted outputs 3 waves" "3" "$(echo "$OUTPUT" | wc -l)"

# Build unknown service
OUTPUT=$(bash /app/pipeline.sh build --service nonexistent 2>&1)
check_starts_with "build unknown service error starts with ERROR" "ERROR:" "$OUTPUT"

# ==============================
# 4. Test command
# ==============================
echo ""
echo "=== Testing test command ==="

# Test without building - should fail
rm -rf /app/services/*/build
OUTPUT=$(bash /app/pipeline.sh test --service api-gateway 2>&1)
check_contains "test without build fails" "FAIL" "$OUTPUT"

# Build then test
bash /app/pipeline.sh build > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh test 2>&1)
check_contains "test all after build - api-gateway PASS" "TEST api-gateway PASS" "$OUTPUT"
check_contains "test all after build - user-service PASS" "TEST user-service PASS" "$OUTPUT"
check_contains "test all after build - order-service PASS" "TEST order-service PASS" "$OUTPUT"
check_contains "test all after build - notification-service PASS" "TEST notification-service PASS" "$OUTPUT"
check_contains "test all after build - analytics-service PASS" "TEST analytics-service PASS" "$OUTPUT"

# Test single service
OUTPUT=$(bash /app/pipeline.sh test --service order-service 2>&1)
check_contains "test single service" "TEST order-service PASS" "$OUTPUT"
# Should only test the named service
LINE_COUNT=$(echo "$OUTPUT" | grep -c "TEST ")
check "test single outputs 1 result" "1" "$LINE_COUNT"

# Test fail-fast
rm -rf /app/services/*/build
mkdir -p /app/services/api-gateway/build
echo "api-gateway:$(date +%s):built" > /app/services/api-gateway/build/artifact.txt
OUTPUT=$(bash /app/pipeline.sh test --fail-fast 2>&1)
# api-gateway passes (has artifact), but user-service fails (second in order, no artifact)
check_contains "fail-fast api-gateway passes" "TEST api-gateway PASS" "$OUTPUT"
check_contains "fail-fast stops at failure" "FAIL" "$OUTPUT"
# Should NOT reach notification-service or analytics-service
check_not_contains "fail-fast does not reach notification-service" "notification-service" "$OUTPUT"

# Test unknown service
OUTPUT=$(bash /app/pipeline.sh test --service nonexistent 2>&1)
check_starts_with "test unknown service error starts with ERROR" "ERROR:" "$OUTPUT"

# ==============================
# 5. Deploy command
# ==============================
echo ""
echo "=== Testing deploy ==="

rm -rf /app/services/*/build
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh deploy staging 2>&1)
check_contains "deploy staging - api-gateway OK" "DEPLOY api-gateway -> staging OK" "$OUTPUT"
check_contains "deploy staging - user-service OK" "DEPLOY user-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - order-service OK" "DEPLOY order-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - notification-service OK" "DEPLOY notification-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - analytics-service OK" "DEPLOY analytics-service -> staging OK" "$OUTPUT"

# Deploy order: api-gateway before user-service
DEPLOY_POS_API=$(echo "$OUTPUT" | grep -n "DEPLOY api-gateway" | cut -d: -f1)
DEPLOY_POS_USER=$(echo "$OUTPUT" | grep -n "DEPLOY user-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$DEPLOY_POS_API" ] && [ -n "$DEPLOY_POS_USER" ] && [ "$DEPLOY_POS_API" -lt "$DEPLOY_POS_USER" ]; then
    echo "PASS: deploy order: api-gateway before user-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: deploy order should respect dependencies"
    FAIL=$((FAIL + 1))
fi

# Deploy with --dry-run
OUTPUT=$(bash /app/pipeline.sh deploy production --dry-run 2>&1)
check_contains "dry-run header" "DRY-RUN" "$OUTPUT"
check_contains "dry-run mentions service" "Would deploy" "$OUTPUT"

# Deploy unknown environment
OUTPUT=$(bash /app/pipeline.sh deploy nonexistent 2>&1)
check_starts_with "deploy unknown env error starts with ERROR" "ERROR:" "$OUTPUT"

# Deploy fails without passing tests
bash /app/pipeline.sh build > /dev/null 2>&1
rm -rf /app/services/*/build
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh build > /dev/null 2>&1
# Now tests recorded fail for all, but builds exist
OUTPUT=$(bash /app/pipeline.sh deploy production 2>&1)
check_contains "deploy without passing tests fails" "FAIL" "$OUTPUT"

# Deploy single service with deps
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh deploy staging --service order-service 2>&1)
check_contains "deploy single - order-service OK" "DEPLOY order-service -> staging OK" "$OUTPUT"
check_contains "deploy single - api-gateway deployed (dep)" "DEPLOY api-gateway -> staging OK" "$OUTPUT"
check_contains "deploy single - user-service deployed (dep)" "DEPLOY user-service -> staging OK" "$OUTPUT"
check_not_contains "deploy single - notification-service not deployed" "notification-service" "$OUTPUT"

# ==============================
# 6. Status command
# ==============================
echo ""
echo "=== Testing status ==="

bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh deploy staging > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh status 2>&1)
check_contains "status overview shows staging" "staging:" "$OUTPUT"
check_contains "status overview shows service count" "5 services deployed" "$OUTPUT"
check_contains "status overview shows production line" "production: 0 services deployed" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status detail shows api-gateway" "api-gateway:" "$OUTPUT"
check_contains "status detail shows user-service" "user-service:" "$OUTPUT"
check_contains "status detail shows deployed at" "deployed at" "$OUTPUT"
check "status detail first service alphabetical" "analytics-service" "$(echo "$OUTPUT" | head -n1 | cut -d: -f1)"
check "status detail last service alphabetical" "user-service" "$(echo "$OUTPUT" | tail -n1 | cut -d: -f1)"

# Status detail should show ISO8601 timestamp
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'; then
    echo "PASS: status shows ISO8601 timestamp"
    PASS=$((PASS + 1))
else
    echo "FAIL: status should show ISO8601 timestamp"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# ==============================
# 7. Rollback command
# ==============================
echo ""
echo "=== Testing rollback ==="

OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check "rollback success" "ROLLBACK api-gateway from staging OK" "$OUTPUT"

# Verify via status that service was removed
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "after rollback, api-gateway removed from status" "api-gateway:" "$OUTPUT"
check_contains "after rollback, other services remain" "user-service:" "$OUTPUT"

# Rollback same service again (already removed)
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback already removed" "FAIL: not deployed" "$OUTPUT"

# Rollback from non-existent environment state
OUTPUT=$(bash /app/pipeline.sh rollback nonexistent api-gateway 2>&1)
check_contains "rollback nonexistent env" "FAIL: not deployed" "$OUTPUT"

# ==============================
# 8. Graph command
# ==============================
echo ""
echo "=== Testing graph ==="

OUTPUT=$(bash /app/pipeline.sh graph 2>&1)
EXPECTED_GRAPH=$(cat <<'EOF'
api-gateway
  order-service
    analytics-service
    notification-service
  user-service
    analytics-service
    order-service
      analytics-service
      notification-service
EOF
)
check "graph text matches sample manifest output" "$EXPECTED_GRAPH" "$OUTPUT"

# First line should be api-gateway (root, no deps)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check "graph text root is api-gateway" "api-gateway" "$FIRST_LINE"

# order-service should appear indented at depth 1 (direct dependent of api-gateway)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^  order-service$'; then
    echo "PASS: order-service at depth 1 under api-gateway"
    PASS=$((PASS + 1))
else
    echo "FAIL: order-service should appear indented 2 spaces under api-gateway"
    echo "  Output:"
    echo "$OUTPUT"
    FAIL=$((FAIL + 1))
fi

# user-service should appear at depth 1
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^  user-service$'; then
    echo "PASS: user-service at depth 1 under api-gateway"
    PASS=$((PASS + 1))
else
    echo "FAIL: user-service should appear indented 2 spaces under api-gateway"
    echo "  Output:"
    echo "$OUTPUT"
    FAIL=$((FAIL + 1))
fi

# notification-service should appear at depth 2 (under order-service)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^    notification-service$'; then
    echo "PASS: notification-service at depth 2"
    PASS=$((PASS + 1))
else
    echo "FAIL: notification-service should appear at depth 2 (4 spaces)"
    echo "  Output:"
    echo "$OUTPUT"
    FAIL=$((FAIL + 1))
fi

# analytics-service should appear multiple times (full tree expansion)
ANALYTICS_COUNT=$(echo "$OUTPUT" | grep -c "analytics-service" || true)
TOTAL=$((TOTAL + 1))
if [ "$ANALYTICS_COUNT" -ge 2 ]; then
    echo "PASS: analytics-service appears multiple times (full tree expansion)"
    PASS=$((PASS + 1))
else
    echo "FAIL: analytics-service should appear multiple times in full tree expansion, got $ANALYTICS_COUNT"
    echo "  Output:"
    echo "$OUTPUT"
    FAIL=$((FAIL + 1))
fi

OUTPUT=$(bash /app/pipeline.sh graph --format dot 2>&1)
check_contains "graph dot format has digraph" "digraph" "$OUTPUT"
check_contains "graph dot has edges" "->" "$OUTPUT"
check_contains "graph dot shows api-gateway edge" "api-gateway" "$OUTPUT"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '"?api-gateway"?[[:space:]]*->[[:space:]]*"?user-service"?'; then
    echo "PASS: graph dot edge direction dependency-to-dependent"
    PASS=$((PASS + 1))
else
    echo "FAIL: graph dot should contain dependency-to-dependent edge api-gateway -> user-service"
    echo "  Output:"
    echo "$OUTPUT"
    FAIL=$((FAIL + 1))
fi

# ==============================
# 9. Error handling
# ==============================
echo ""
echo "=== Testing error handling ==="

OUTPUT=$(bash /app/pipeline.sh 2>&1)
check_starts_with "no command shows error prefix" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh unknowncmd 2>&1)
check_starts_with "unknown command error prefix" "ERROR:" "$OUTPUT"

# ==============================
# Summary
# ==============================
echo ""
echo "================================"
echo "Results: $PASS/$TOTAL passed, $FAIL/$TOTAL failed"
echo "================================"

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
