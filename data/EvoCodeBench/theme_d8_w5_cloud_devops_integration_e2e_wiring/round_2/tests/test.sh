#!/usr/bin/env bash
# Round 2 cumulative test: all round 1 tests + promote, diff, history, event logging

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

cat > /app/pipeline.yaml <<'EOF'
services:
  broken: [unterminated
EOF
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_starts_with "validate YAML syntax error starts with ERROR" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_backup.yaml /app/pipeline.yaml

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

FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check "order first service is api-gateway" "api-gateway" "$FIRST_LINE"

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

LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "order outputs 5 services" "5" "$LINE_COUNT"

# ==============================
# 3. Build command
# ==============================
echo ""
echo "=== Testing build ==="

OUTPUT=$(bash /app/pipeline.sh build 2>&1)
check_contains "build all - api-gateway OK" "BUILD api-gateway OK" "$OUTPUT"
check_contains "build all - user-service OK" "BUILD user-service OK" "$OUTPUT"
check_contains "build all - order-service OK" "BUILD order-service OK" "$OUTPUT"
check_contains "build all - notification-service OK" "BUILD notification-service OK" "$OUTPUT"
check_contains "build all - analytics-service OK" "BUILD analytics-service OK" "$OUTPUT"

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

rm -rf /app/services/*/build
OUTPUT=$(bash /app/pipeline.sh build --service order-service 2>&1)
check_contains "build single - order-service OK" "BUILD order-service OK" "$OUTPUT"
check_contains "build single - api-gateway built (dep)" "BUILD api-gateway OK" "$OUTPUT"
check_contains "build single - user-service built (dep)" "BUILD user-service OK" "$OUTPUT"
check_not_contains "build single - notification-service not built" "BUILD notification-service" "$OUTPUT"
check_not_contains "build single - analytics-service not built" "BUILD analytics-service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh build --parallel 2>&1)
FIRST_WAVE=$(echo "$OUTPUT" | head -n1)
check "parallel first wave is api-gateway" "api-gateway" "$FIRST_WAVE"

WAVE_COUNT=$(echo "$OUTPUT" | wc -l)
TOTAL=$((TOTAL + 1))
if [ "$WAVE_COUNT" -ge 3 ]; then
    echo "PASS: parallel build has >= 3 waves ($WAVE_COUNT)"
    PASS=$((PASS + 1))
else
    echo "FAIL: parallel build should have >= 3 waves, got $WAVE_COUNT"
    FAIL=$((FAIL + 1))
fi

SECOND_WAVE=$(echo "$OUTPUT" | sed -n '2p')
check_contains "parallel second wave has user-service" "user-service" "$SECOND_WAVE"

OUTPUT=$(bash /app/pipeline.sh build --service order-service --parallel 2>&1)
check "parallel restricted wave 1" "api-gateway" "$(echo "$OUTPUT" | sed -n '1p')"
check "parallel restricted wave 2" "user-service" "$(echo "$OUTPUT" | sed -n '2p')"
check "parallel restricted wave 3" "order-service" "$(echo "$OUTPUT" | sed -n '3p')"
check "parallel restricted outputs 3 waves" "3" "$(echo "$OUTPUT" | wc -l)"

OUTPUT=$(bash /app/pipeline.sh build --service nonexistent 2>&1)
check_starts_with "build unknown service error starts with ERROR" "ERROR:" "$OUTPUT"

# ==============================
# 4. Test command
# ==============================
echo ""
echo "=== Testing test command ==="

rm -rf /app/services/*/build
OUTPUT=$(bash /app/pipeline.sh test --service api-gateway 2>&1)
check_contains "test without build fails" "FAIL" "$OUTPUT"

bash /app/pipeline.sh build > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh test 2>&1)
check_contains "test all after build - api-gateway PASS" "TEST api-gateway PASS" "$OUTPUT"
check_contains "test all after build - user-service PASS" "TEST user-service PASS" "$OUTPUT"
check_contains "test all after build - order-service PASS" "TEST order-service PASS" "$OUTPUT"
check_contains "test all after build - notification-service PASS" "TEST notification-service PASS" "$OUTPUT"
check_contains "test all after build - analytics-service PASS" "TEST analytics-service PASS" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh test --service order-service 2>&1)
check_contains "test single service" "TEST order-service PASS" "$OUTPUT"
LINE_COUNT=$(echo "$OUTPUT" | grep -c "TEST ")
check "test single outputs 1 result" "1" "$LINE_COUNT"

rm -rf /app/services/*/build
mkdir -p /app/services/api-gateway/build
echo "api-gateway:$(date +%s):built" > /app/services/api-gateway/build/artifact.txt
OUTPUT=$(bash /app/pipeline.sh test --fail-fast 2>&1)
check_contains "fail-fast api-gateway passes" "TEST api-gateway PASS" "$OUTPUT"
check_contains "fail-fast stops at failure" "FAIL" "$OUTPUT"
check_not_contains "fail-fast does not reach notification-service" "notification-service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh test --service nonexistent 2>&1)
check_starts_with "test unknown service error starts with ERROR" "ERROR:" "$OUTPUT"

# ==============================
# 5. Deploy command
# ==============================
echo ""
echo "=== Testing deploy ==="

rm -rf /app/services/*/build
rm -rf /app/.pipeline
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh deploy staging 2>&1)
check_contains "deploy staging - api-gateway OK" "DEPLOY api-gateway -> staging OK" "$OUTPUT"
check_contains "deploy staging - user-service OK" "DEPLOY user-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - order-service OK" "DEPLOY order-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - notification-service OK" "DEPLOY notification-service -> staging OK" "$OUTPUT"
check_contains "deploy staging - analytics-service OK" "DEPLOY analytics-service -> staging OK" "$OUTPUT"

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

OUTPUT=$(bash /app/pipeline.sh deploy production --dry-run 2>&1)
check_contains "dry-run header" "DRY-RUN" "$OUTPUT"
check_contains "dry-run mentions service" "Would deploy" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh deploy nonexistent 2>&1)
check_starts_with "deploy unknown env error starts with ERROR" "ERROR:" "$OUTPUT"

bash /app/pipeline.sh build > /dev/null 2>&1
rm -rf /app/services/*/build
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh build > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh deploy production 2>&1)
check_contains "deploy without passing tests fails" "FAIL" "$OUTPUT"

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

rm -rf /app/.pipeline
rm -rf /app/services/*/build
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

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "after rollback, api-gateway removed from status" "api-gateway:" "$OUTPUT"
check_contains "after rollback, other services remain" "user-service:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback already removed" "FAIL: not deployed" "$OUTPUT"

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

FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check "graph text root is api-gateway" "api-gateway" "$FIRST_LINE"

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

# ==========================================================================
# ROUND 2 TESTS: promote, diff, history, event logging
# ==========================================================================
echo ""
echo "================================================================"
echo "=== Round 2: promote, diff, history, event logging ==="
echo "================================================================"

# Explicit round 2 requirement: output nothing if neither environment has any deployments.
rm -rf /app/.pipeline
OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check "diff empty envs outputs nothing" "" "$OUTPUT"

# Setup: build fresh, deploy to staging to establish known state
rm -rf /app/services/*/build
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh deploy staging > /dev/null 2>&1

# Ensure production is empty by rolling back all services
for svc in api-gateway user-service order-service notification-service analytics-service; do
    bash /app/pipeline.sh rollback production "$svc" > /dev/null 2>&1
done

# ==============================
# 10. Deploy event logging
# ==============================
echo ""
echo "=== Testing deploy event logging ==="

OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway --limit 1 2>&1)
check_contains "history: deploy event api-gateway" "DEPLOY api-gateway" "$OUTPUT"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z DEPLOY api-gateway api-gateway:[0-9]+:built$'; then
    echo "PASS: history deploy event line format"
    PASS=$((PASS + 1))
else
    echo "FAIL: history deploy event should include full version string"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

OUTPUT=$(bash /app/pipeline.sh history staging --service order-service --limit 1 2>&1)
check_contains "history: deploy event order-service" "DEPLOY order-service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history staging --limit 1 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'; then
    echo "PASS: history ISO8601 timestamp format"
    PASS=$((PASS + 1))
else
    echo "FAIL: history should show ISO8601 timestamp format"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# ==============================
# 11. Diff - staging populated, production empty
# ==============================
echo ""
echo "=== Testing diff (one populated) ==="

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "diff: api-gateway only in staging" "ONLY_IN staging: api-gateway" "$OUTPUT"
ONLY_IN_COUNT=$(echo "$OUTPUT" | grep -c "ONLY_IN staging:" || true)
check "diff: all 5 only in staging" "5" "$ONLY_IN_COUNT"

# ==============================
# 12. Promote staging -> production
# ==============================
echo ""
echo "=== Testing promote (all) ==="

OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
check_contains "promote all: api-gateway OK" "PROMOTE api-gateway -> production OK" "$OUTPUT"
check_contains "promote all: user-service OK" "PROMOTE user-service -> production OK" "$OUTPUT"
check_contains "promote all: order-service OK" "PROMOTE order-service -> production OK" "$OUTPUT"
check_contains "promote all: notification-service OK" "PROMOTE notification-service -> production OK" "$OUTPUT"
check_contains "promote all: analytics-service OK" "PROMOTE analytics-service -> production OK" "$OUTPUT"

# Verify promote summary line
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote all: summary line" "Promoted 5, skipped 0" "$LAST_LINE"

# Verify promote respects dependency order: api-gateway must come before user-service
PROMOTE_POS_API=$(echo "$OUTPUT" | grep -n "PROMOTE api-gateway" | cut -d: -f1)
PROMOTE_POS_USER=$(echo "$OUTPUT" | grep -n "PROMOTE user-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$PROMOTE_POS_API" ] && [ -n "$PROMOTE_POS_USER" ] && [ "$PROMOTE_POS_API" -lt "$PROMOTE_POS_USER" ]; then
    echo "PASS: promote order: api-gateway before user-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: promote should respect dependency order (api-gateway before user-service)"
    echo "  api-gateway pos: $PROMOTE_POS_API, user-service pos: $PROMOTE_POS_USER"
    FAIL=$((FAIL + 1))
fi

# user-service must come before order-service (order-service depends on user-service)
PROMOTE_POS_ORDER=$(echo "$OUTPUT" | grep -n "PROMOTE order-service" | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ -n "$PROMOTE_POS_USER" ] && [ -n "$PROMOTE_POS_ORDER" ] && [ "$PROMOTE_POS_USER" -lt "$PROMOTE_POS_ORDER" ]; then
    echo "PASS: promote order: user-service before order-service"
    PASS=$((PASS + 1))
else
    echo "FAIL: promote should respect dependency order (user-service before order-service)"
    echo "  user-service pos: $PROMOTE_POS_USER, order-service pos: $PROMOTE_POS_ORDER"
    FAIL=$((FAIL + 1))
fi

# ==============================
# 13. Diff after promote - all SAME
# ==============================
echo ""
echo "=== Testing diff (after promote) ==="

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
SAME_COUNT=$(echo "$OUTPUT" | grep -c "SAME:" || true)
check "diff after promote: all 5 same" "5" "$SAME_COUNT"
check_contains "diff: api-gateway same" "SAME: api-gateway" "$OUTPUT"

# Verify diff output is sorted alphabetically (analytics-service comes first)
DIFF_FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "diff alphabetical: first line is analytics-service" "SAME: analytics-service" "$DIFF_FIRST_LINE"

# Verify diff output has exactly 5 lines (one per service)
DIFF_LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "diff: exactly 5 output lines" "5" "$DIFF_LINE_COUNT"

# ==============================
# 14. History production - PROMOTE events
# ==============================
echo ""
echo "=== Testing history (production promotes) ==="

OUTPUT=$(bash /app/pipeline.sh history production --service api-gateway --limit 1 2>&1)
check_contains "history prod: promote api-gateway" "PROMOTE api-gateway" "$OUTPUT"
check_contains "history prod: promote source env" "from staging" "$OUTPUT"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z PROMOTE api-gateway api-gateway:[0-9]+:built from staging$'; then
    echo "PASS: history promote event line format"
    PASS=$((PASS + 1))
else
    echo "FAIL: history promote event should include version and source env"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

OUTPUT=$(bash /app/pipeline.sh history production --service order-service --limit 1 2>&1)
check_contains "history prod: promote order-service" "PROMOTE order-service" "$OUTPUT"
check_contains "history prod: promote order-service source env" "from staging" "$OUTPUT"

# ==============================
# 15. Promote again - all SKIP
# ==============================
echo ""
echo "=== Testing promote (skip same version) ==="

OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
check_contains "promote skip: has SKIP" "SKIP (same version)" "$OUTPUT"
SKIP_COUNT=$(echo "$OUTPUT" | grep -c "SKIP" || true)
check "promote skip: all 5 skipped" "5" "$SKIP_COUNT"

# Verify skip summary line
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote skip: summary line" "Promoted 0, skipped 5" "$LAST_LINE"
PROMOTE_EVENT_COUNT=$(bash /app/pipeline.sh history production --service order-service --limit 20 2>&1 | grep -c "PROMOTE order-service" || true)
check "promote skip: no extra promote event recorded" "1" "$PROMOTE_EVENT_COUNT"

# ==============================
# 16. Rollback + event logging
# ==============================
echo ""
echo "=== Testing rollback event logging ==="

bash /app/pipeline.sh rollback staging api-gateway > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging --limit 1 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "history: rollback is most recent" "ROLLBACK api-gateway" "$FIRST_LINE"
check_contains "history: rollback version is dash" "ROLLBACK api-gateway -" "$FIRST_LINE"

# ==============================
# 17. History --service filter
# ==============================
echo ""
echo "=== Testing history --service filter ==="

OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway 2>&1)
check_contains "history filter: has api-gateway" "api-gateway" "$OUTPUT"
check_not_contains "history filter: no user-service" "user-service" "$OUTPUT"

# ==============================
# 18. Diff after rollback
# ==============================
echo ""
echo "=== Testing diff (after rollback) ==="

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "diff after rollback: api-gateway only in production" "ONLY_IN production: api-gateway" "$OUTPUT"
check_contains "diff after rollback: user-service same" "SAME: user-service" "$OUTPUT"

# ==============================
# 19. Rebuild + redeploy for DIFFERS test
# ==============================
echo ""
echo "=== Testing diff DIFFERS ==="

sleep 1
rm -rf /app/services/api-gateway/build
bash /app/pipeline.sh build --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh test --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway --limit 2 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | sed -n '1p')
SECOND_LINE=$(echo "$OUTPUT" | sed -n '2p')
check_contains "history reverse chronological first is latest deploy" "DEPLOY api-gateway" "$FIRST_LINE"
check_contains "history reverse chronological second is prior rollback" "ROLLBACK api-gateway" "$SECOND_LINE"

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "diff: api-gateway differs" "DIFFERS: api-gateway" "$OUTPUT"
check_contains "diff: user-service still same" "SAME: user-service" "$OUTPUT"

# Verify diff DIFFERS shows newer indicator (staging was rebuilt more recently)
check_contains "diff: api-gateway newer indicator" "(staging newer)" "$OUTPUT"

# Verify diff with reversed arguments still shows correct newer indicator
OUTPUT=$(bash /app/pipeline.sh diff production staging 2>&1)
check_contains "diff reverse: api-gateway differs" "DIFFERS: api-gateway" "$OUTPUT"
check_contains "diff reverse: newer indicator still staging" "(staging newer)" "$OUTPUT"

# ==============================
# 20. History --limit
# ==============================
echo ""
echo "=== Testing history --limit ==="

OUTPUT=$(bash /app/pipeline.sh history staging --limit 2 2>&1)
LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "history limit: 2 events" "2" "$LINE_COUNT"

# ==============================
# 21. Promote --dry-run
# ==============================
echo ""
echo "=== Testing promote --dry-run ==="

OUTPUT=$(bash /app/pipeline.sh promote staging production --dry-run 2>&1)
check_contains "promote dry-run: header" "DRY-RUN promote from staging to production" "$OUTPUT"
check_contains "promote dry-run: would promote api-gateway" "Would promote api-gateway" "$OUTPUT"
check_not_contains "promote dry-run: not user-service (same ver)" "Would promote user-service" "$OUTPUT"

# Verify dry-run did NOT actually promote (state unchanged)
OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "dry-run no mutation: api-gateway still differs" "DIFFERS: api-gateway" "$OUTPUT"

# ==============================
# 22. Promote --service (single with deps)
# ==============================
echo ""
echo "=== Testing promote --service ==="

# Clear production via rollback to ensure clean state
for svc in api-gateway user-service order-service notification-service analytics-service; do
    bash /app/pipeline.sh rollback production "$svc" > /dev/null 2>&1
done

OUTPUT=$(bash /app/pipeline.sh promote staging production --service order-service 2>&1)
check_contains "promote single: order-service OK" "PROMOTE order-service -> production OK" "$OUTPUT"
check_contains "promote single: api-gateway (dep) OK" "PROMOTE api-gateway -> production OK" "$OUTPUT"
check_contains "promote single: user-service (dep) OK" "PROMOTE user-service -> production OK" "$OUTPUT"
check_not_contains "promote single: no notification-service" "notification-service" "$OUTPUT"
check_not_contains "promote single: no analytics-service" "analytics-service" "$OUTPUT"

# Verify promote --service summary
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote single: summary line" "Promoted 3, skipped 0" "$LAST_LINE"

# ==============================
# 22b. Promote --service when a dep is not deployed in source
# ==============================
echo ""
echo "=== Testing promote with non-deployed dependency ==="

# Rollback api-gateway from staging so it's no longer deployed there
bash /app/pipeline.sh rollback staging api-gateway > /dev/null 2>&1

# Promote --service user-service: user-service depends on api-gateway,
# but api-gateway is not deployed in source (staging). It should be silently skipped.
# Only user-service itself (if it differs) should appear in output.
OUTPUT=$(bash /app/pipeline.sh promote staging production --service user-service 2>&1)
check_not_contains "promote partial dep: api-gateway not in output" "api-gateway" "$OUTPUT"

# Re-deploy api-gateway to staging to restore state for subsequent tests
sleep 1
rm -rf /app/services/api-gateway/build
bash /app/pipeline.sh build --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh test --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

# ==============================
# 22c. Diff alphabetical sorting with mixed states
# ==============================
echo ""
echo "=== Testing diff alphabetical with mixed states ==="

# Current state: staging has all 5 (api-gateway is new version), production has 3 from promote single
# Diff should show: DIFFERS for api-gateway, some SAME, some ONLY_IN
OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
DIFF_FIRST_LINE=$(echo "$OUTPUT" | head -n1)
# Alphabetically first service is analytics-service
check_contains "diff mixed: first line is analytics-service" "analytics-service" "$DIFF_FIRST_LINE"

# ==============================
# 22d. Promote with mixed promoted/skipped and summary
# ==============================
echo ""
echo "=== Testing promote mixed summary ==="

# Current state: staging has 5 (api-gateway is newest version), production has 3 (from promote single)
# api-gateway: staging has newer version (rebuilt in 22b) -> PROMOTE
# user-service: same version -> SKIP
# order-service: same version -> SKIP
# notification-service: in staging, not in production -> PROMOTE
# analytics-service: in staging, not in production -> PROMOTE
OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote mixed: summary line" "Promoted 3, skipped 2" "$LAST_LINE"
check_contains "promote mixed: api-gateway promoted" "PROMOTE api-gateway -> production OK" "$OUTPUT"
check_contains "promote mixed: notification-service promoted" "PROMOTE notification-service -> production OK" "$OUTPUT"
check_contains "promote mixed: user-service skipped" "user-service -> production: SKIP" "$OUTPUT"

# Verify promote events for the mixed promote include source env
OUTPUT=$(bash /app/pipeline.sh history production --service notification-service --limit 1 2>&1)
check_contains "history: mixed promote has source env" "from staging" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history production 2>&1)
check "history default limit is 10" "10" "$(echo "$OUTPUT" | wc -l)"

# ==============================
# 23. Error cases for new commands
# ==============================
echo ""
echo "=== Testing error cases (round 2) ==="

OUTPUT=$(bash /app/pipeline.sh promote nonexistent production 2>&1)
check_starts_with "promote unknown source env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh promote staging nonexistent 2>&1)
check_starts_with "promote unknown target env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh diff staging nonexistent 2>&1)
check_starts_with "diff unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history nonexistent 2>&1)
check_starts_with "history unknown env" "ERROR:" "$OUTPUT"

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
