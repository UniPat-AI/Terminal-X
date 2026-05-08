#!/usr/bin/env bash
# Round 5 cumulative test: all round 1-4 tests + round 5 lock features
# Round 5 changes:
#   - lock/unlock commands
#   - lock enforcement on deploy, promote, rollback, restore
#   - lock status in status detail view
#   - snapshot command (create, list)
#   - restore command (restore from snapshot, RESTORE history events)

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

status_version() {
    local env="$1"
    local service="$2"
    bash /app/pipeline.sh status "$env" 2>&1 | awk -F': ' -v svc="$service" '$1 == svc { sub(/ \(deployed at .*/, "", $2); print $2; exit }'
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

# Round 3: artifact format is now name:semver+build.timestamp
TOTAL=$((TOTAL + 1))
if [ -f "/app/services/api-gateway/build/artifact.txt" ]; then
    ARTIFACT_CONTENT=$(cat /app/services/api-gateway/build/artifact.txt)
    if echo "$ARTIFACT_CONTENT" | grep -qE '^api-gateway:[0-9]+\.[0-9]+\.[0-9]+\+build\.[0-9]+$'; then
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
    if echo "$ARTIFACT_CONTENT" | grep -qE '^order-service:[0-9]+\.[0-9]+\.[0-9]+\+build\.[0-9]+$'; then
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

OUTPUT=$(bash /app/pipeline.sh build --service nonexistent 2>&1)
check_contains "build unknown service error" "ERROR:" "$OUTPUT"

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

# Round 3: manual artifact uses new format
rm -rf /app/services/*/build
mkdir -p /app/services/api-gateway/build
echo "api-gateway:2.1.0+build.$(date +%s)" > /app/services/api-gateway/build/artifact.txt
OUTPUT=$(bash /app/pipeline.sh test --fail-fast 2>&1)
check_contains "fail-fast api-gateway passes" "TEST api-gateway PASS" "$OUTPUT"
check_contains "fail-fast stops at failure" "FAIL" "$OUTPUT"
check_not_contains "fail-fast does not reach notification-service" "notification-service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh test --service nonexistent 2>&1)
check_contains "test unknown service error" "ERROR:" "$OUTPUT"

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
check_contains "deploy unknown env error" "ERROR:" "$OUTPUT"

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

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status detail shows api-gateway" "api-gateway:" "$OUTPUT"
check_contains "status detail shows user-service" "user-service:" "$OUTPUT"
check_contains "status detail shows deployed at" "deployed at" "$OUTPUT"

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
# 7. Rollback command (Round 4 corrected: first deploy -> removes entirely)
# ==============================
echo ""
echo "=== Testing rollback ==="

# api-gateway was deployed once (section 6 setup). Only 1 non-rollback event -> removes entirely.
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback first deploy: shows (removed)" "-> (removed)" "$OUTPUT"
check_contains "rollback first deploy: shows service name" "ROLLBACK api-gateway from staging" "$OUTPUT"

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

# ==============================
# 9. Error handling
# ==============================
echo ""
echo "=== Testing error handling ==="

OUTPUT=$(bash /app/pipeline.sh 2>&1)
check_contains "no command shows error" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh unknowncmd 2>&1)
check_contains "unknown command error" "ERROR:" "$OUTPUT"

# ==========================================================================
# ROUND 2 TESTS: promote, diff, history, event logging
# ==========================================================================
echo ""
echo "================================================================"
echo "=== Round 2: promote, diff, history, event logging ==="
echo "================================================================"

# Setup: clean slate, build fresh, deploy to staging to establish known state
rm -rf /app/.pipeline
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

# Round 3: summary now includes conflicts count
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote all: summary line" "Promoted 5, skipped 0, conflicts 0" "$LAST_LINE"

# Verify promote respects dependency order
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

DIFF_FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "diff alphabetical: first line is analytics-service" "SAME: analytics-service" "$DIFF_FIRST_LINE"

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

LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote skip: summary line" "Promoted 0, skipped 5, conflicts 0" "$LAST_LINE"

# ==============================
# 16. Rollback + event logging (Round 4 corrected)
# ==============================
echo ""
echo "=== Testing rollback event logging ==="

# After round 2 setup (which cleared .pipeline), staging api-gateway has only 1 DEPLOY event.
# Rolling back with only 1 non-rollback event -> removes entirely.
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

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "diff: api-gateway differs" "DIFFERS: api-gateway" "$OUTPUT"
check_contains "diff: user-service still same" "SAME: user-service" "$OUTPUT"

# Round 3: newer indicator uses semver-first comparison
# Same semver (2.1.0) but staging has newer build timestamp
check_contains "diff: api-gateway newer indicator" "(staging newer)" "$OUTPUT"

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

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_contains "dry-run no mutation: api-gateway still differs" "DIFFERS: api-gateway" "$OUTPUT"

# ==============================
# 22. Promote --service (single with deps)
# ==============================
echo ""
echo "=== Testing promote --service ==="

for svc in api-gateway user-service order-service notification-service analytics-service; do
    bash /app/pipeline.sh rollback production "$svc" > /dev/null 2>&1
done

OUTPUT=$(bash /app/pipeline.sh promote staging production --service order-service 2>&1)
check_contains "promote single: order-service OK" "PROMOTE order-service -> production OK" "$OUTPUT"
check_contains "promote single: api-gateway (dep) OK" "PROMOTE api-gateway -> production OK" "$OUTPUT"
check_contains "promote single: user-service (dep) OK" "PROMOTE user-service -> production OK" "$OUTPUT"
check_not_contains "promote single: no notification-service" "notification-service" "$OUTPUT"
check_not_contains "promote single: no analytics-service" "analytics-service" "$OUTPUT"

LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote single: summary line" "Promoted 3, skipped 0, conflicts 0" "$LAST_LINE"

# ==============================
# 22b. Promote --service when a dep was rolled back (Round 4 corrected)
# ==============================
echo ""
echo "=== Testing promote with rolled-back dependency ==="

# Staging api-gateway events: DEPLOY (round2 setup), ROLLBACK (sec 16), DEPLOY (sec 19)
# That's 2 non-rollback events. Rolling back will RESTORE to the first DEPLOY version.
# api-gateway remains deployed in staging (restored to prior version).
bash /app/pipeline.sh rollback staging api-gateway > /dev/null 2>&1

# api-gateway is still in staging (restored), so promote --service user-service
# will include api-gateway as a dependency. It should appear in output.
OUTPUT=$(bash /app/pipeline.sh promote staging production --service user-service 2>&1)
check_contains "promote with restored dep: api-gateway in output" "api-gateway" "$OUTPUT"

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

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
DIFF_FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "diff mixed: first line is analytics-service" "analytics-service" "$DIFF_FIRST_LINE"

# ==============================
# 22d. Promote with mixed promoted/skipped and summary
# ==============================
echo ""
echo "=== Testing promote mixed summary ==="

OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
# api-gateway: freshly redeployed (different build) -> PROMOTE
# user-service: already promoted in 22b -> SKIP
# order-service: already promoted in 22 -> SKIP
# notification-service: not in production -> PROMOTE
# analytics-service: not in production -> PROMOTE
check "promote mixed: summary line" "Promoted 3, skipped 2, conflicts 0" "$LAST_LINE"
check_contains "promote mixed: api-gateway promoted" "PROMOTE api-gateway -> production OK" "$OUTPUT"
check_contains "promote mixed: notification-service promoted" "PROMOTE notification-service -> production OK" "$OUTPUT"
check_contains "promote mixed: user-service skipped" "user-service -> production: SKIP" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history production --service notification-service --limit 1 2>&1)
check_contains "history: mixed promote has source env" "from staging" "$OUTPUT"

# ==============================
# 23. Error cases for new commands
# ==============================
echo ""
echo "=== Testing error cases (round 2) ==="

OUTPUT=$(bash /app/pipeline.sh promote nonexistent production 2>&1)
check_contains "promote unknown source env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh promote staging nonexistent 2>&1)
check_contains "promote unknown target env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh diff staging nonexistent 2>&1)
check_contains "diff unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history nonexistent 2>&1)
check_contains "history unknown env" "ERROR:" "$OUTPUT"

# ==========================================================================
# ROUND 3 TESTS: semver migration, bump, conflict detection
# ==========================================================================
echo ""
echo "================================================================"
echo "=== Round 3: semver migration, bump, conflict detection ==="
echo "================================================================"

# Backup manifest for round 3 tests
cp /app/pipeline.yaml /tmp/pipeline_r3_backup.yaml

# ==============================
# 30. Validate version field
# ==============================
echo ""
echo "=== Testing validate version field ==="

python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
del data['services']['api-gateway']['version']
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate version missing" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_r3_backup.yaml /app/pipeline.yaml

python3 -c "
import yaml
with open('/app/pipeline.yaml') as f:
    data = yaml.safe_load(f)
data['services']['api-gateway']['version'] = 'not-a-version'
with open('/app/pipeline.yaml','w') as f:
    yaml.dump(data, f)
"
OUTPUT=$(bash /app/pipeline.sh validate 2>&1)
check_contains "validate version invalid format" "ERROR:" "$OUTPUT"
cp /tmp/pipeline_r3_backup.yaml /app/pipeline.yaml

# ==============================
# 31. Bump command
# ==============================
echo ""
echo "=== Testing bump command ==="

OUTPUT=$(bash /app/pipeline.sh bump order-service minor 2>&1)
check "bump minor" "BUMP order-service 1.0.0 -> 1.1.0" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh bump order-service major 2>&1)
check "bump major (resets)" "BUMP order-service 1.1.0 -> 2.0.0" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh bump order-service patch 2>&1)
check "bump patch" "BUMP order-service 2.0.0 -> 2.0.1" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh bump nonexistent major 2>&1)
check_contains "bump unknown service error" "ERROR:" "$OUTPUT"

# ==============================
# 32. Build after bump uses new version
# ==============================
echo ""
echo "=== Testing build after bump ==="

rm -rf /app/services/order-service/build
bash /app/pipeline.sh build --service order-service > /dev/null 2>&1
ARTIFACT=$(cat /app/services/order-service/build/artifact.txt)
check_contains "build after bump uses new version" "order-service:2.0.1+build." "$ARTIFACT"

# Restore manifest to original versions
cp /tmp/pipeline_r3_backup.yaml /app/pipeline.yaml

# ==============================
# 33. Setup for diff/promote conflict tests
# ==============================
echo ""
echo "=== Setting up conflict test scenario ==="

# Deploy original versions to production
rm -rf /app/.pipeline /app/services/*/build
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh deploy production > /dev/null 2>&1

# Bump analytics-service (1.9.0 -> 1.10.0) and user-service (1.3.0 -> 1.4.0)
bash /app/pipeline.sh bump analytics-service minor > /dev/null 2>&1
bash /app/pipeline.sh bump user-service minor > /dev/null 2>&1

sleep 1
rm -rf /app/services/*/build
bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh deploy staging > /dev/null 2>&1

# State now:
# production: api-gateway 2.1.0, user-service 1.3.0, order-service 1.0.0, notification 0.8.0, analytics 1.9.0
# staging:    api-gateway 2.1.0, user-service 1.4.0, order-service 1.0.0, notification 0.8.0, analytics 1.10.0
# (staging has newer build timestamps for all services)

# ==============================
# 34. Diff semver comparison
# ==============================
echo ""
echo "=== Testing diff semver comparison ==="

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)

# analytics-service: staging 1.10.0 vs production 1.9.0 (semver comparison, not lexicographic)
ANALYTICS_LINE=$(echo "$OUTPUT" | grep "analytics-service")
check_contains "diff: analytics 1.10 vs 1.9 non-lexicographic" "(staging newer)" "$ANALYTICS_LINE"

# user-service: staging 1.4.0 vs production 1.3.0
USER_LINE=$(echo "$OUTPUT" | grep "user-service")
check_contains "diff: user-service staging newer" "(staging newer)" "$USER_LINE"

# api-gateway: same semver (2.1.0), staging has newer build timestamp
API_LINE=$(echo "$OUTPUT" | grep "api-gateway")
check_contains "diff: same semver newer timestamp" "(staging newer)" "$API_LINE"

# ==============================
# 35. Promote dry-run with conflicts
# ==============================
echo ""
echo "=== Testing promote dry-run with conflicts ==="

# Promote production -> staging: user-service and analytics have higher semver in staging (target)
OUTPUT=$(bash /app/pipeline.sh promote production staging --dry-run 2>&1)
check_contains "promote dry-run: header" "DRY-RUN promote from production to staging" "$OUTPUT"
check_contains "promote dry-run: would promote api-gateway" "Would promote api-gateway" "$OUTPUT"
check_contains "promote dry-run: would conflict analytics" "Would conflict analytics-service" "$OUTPUT"
check_contains "promote dry-run: conflict shows downgrade" "downgrade" "$OUTPUT"
check_contains "promote dry-run: would conflict user" "Would conflict user-service" "$OUTPUT"

# ==============================
# 36. Promote with conflicts (no --force)
# ==============================
echo ""
echo "=== Testing promote conflict detection ==="

OUTPUT=$(bash /app/pipeline.sh promote production staging 2>&1)

# api-gateway: different build timestamp, same semver -> normal promote
check_contains "promote conflict: api-gateway OK" "PROMOTE api-gateway -> staging OK" "$OUTPUT"

# user-service: staging has 1.4.0 > production 1.3.0 -> CONFLICT
check_contains "promote conflict: user-service conflict" "CONFLICT: user-service" "$OUTPUT"
check_contains "promote conflict: shows downgrade" "downgrade" "$OUTPUT"

# analytics-service: staging has 1.10.0 > production 1.9.0 -> CONFLICT
check_contains "promote conflict: analytics conflict" "CONFLICT: analytics-service" "$OUTPUT"

# Summary: 3 promoted (api-gateway, order-service, notification-service), 0 skipped, 2 conflicts
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote conflict: summary" "Promoted 3, skipped 0, conflicts 2" "$LAST_LINE"

# ==============================
# 37. Conflict NOT in event log
# ==============================
echo ""
echo "=== Testing conflict not in history ==="

OUTPUT=$(bash /app/pipeline.sh history staging --service analytics-service --limit 1 2>&1)
check_contains "conflict not in history: has DEPLOY" "DEPLOY analytics-service" "$OUTPUT"
check_not_contains "conflict not in history: no PROMOTE" "PROMOTE" "$OUTPUT"

# ==============================
# 38. Promote with --force
# ==============================
echo ""
echo "=== Testing promote --force ==="

# After step 36: api-gateway and order-service were promoted (now same as production)
# user-service and analytics-service still have conflicts
OUTPUT=$(bash /app/pipeline.sh promote production staging --force 2>&1)

# api-gateway: now same version -> SKIP
check_contains "promote force: api-gateway skip" "api-gateway -> staging: SKIP" "$OUTPUT"

# user-service: forced through conflict
check_contains "promote force: user-service forced" "PROMOTE user-service -> staging OK (forced)" "$OUTPUT"

# analytics-service: forced through conflict
check_contains "promote force: analytics forced" "PROMOTE analytics-service -> staging OK (forced)" "$OUTPUT"

# Summary: 2 forced promotes, 3 skips (api-gateway, order-service, notification-service), 0 conflicts
LAST_LINE=$(echo "$OUTPUT" | tail -n1)
check "promote force: summary" "Promoted 2, skipped 3, conflicts 0" "$LAST_LINE"

# ==============================
# 39. History forced promote
# ==============================
echo ""
echo "=== Testing history forced promote ==="

OUTPUT=$(bash /app/pipeline.sh history staging --service user-service --limit 1 2>&1)
check_contains "history: forced promote user-service" "PROMOTE user-service" "$OUTPUT"
check_contains "history: forced suffix" "(forced)" "$OUTPUT"
check_contains "history: forced from source" "from production" "$OUTPUT"

# Normal (non-forced) promote should NOT have (forced) suffix
OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway --limit 2 2>&1)
# Most recent api-gateway event should be the PROMOTE from step 36 (normal)
FIRST_EVENT=$(echo "$OUTPUT" | head -n1)
check_contains "history: normal promote api-gateway" "PROMOTE api-gateway" "$FIRST_EVENT"
check_not_contains "history: normal promote not forced" "(forced)" "$FIRST_EVENT"

# ==============================
# 40. Error cases (round 3)
# ==============================
echo ""
echo "=== Testing error cases (round 3) ==="

OUTPUT=$(bash /app/pipeline.sh bump nonexistent minor 2>&1)
check_contains "bump unknown service" "ERROR:" "$OUTPUT"

# ==========================================================================
# ROUND 4 TESTS: rollback version restoration, --to-version, snapshot, restore
# ==========================================================================
echo ""
echo "================================================================"
echo "=== Round 4: rollback restoration, snapshot, restore ==="
echo "================================================================"

# ==============================
# 50. Rollback with version restoration
# ==============================
echo ""
echo "=== Testing rollback with version restoration ==="

# Setup: clean state, deploy twice to staging with different builds
rm -rf /app/.pipeline /app/services/*/build
cp /tmp/pipeline_r3_backup.yaml /app/pipeline.yaml

bash /app/pipeline.sh build > /dev/null 2>&1
bash /app/pipeline.sh test > /dev/null 2>&1
bash /app/pipeline.sh deploy staging > /dev/null 2>&1

# Save the first deploy version of api-gateway through the public status output.
FIRST_VERSION=$(status_version staging api-gateway)

sleep 1
rm -rf /app/services/api-gateway/build
bash /app/pipeline.sh build --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh test --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

# Save the second deploy version of api-gateway through the public status output.
SECOND_VERSION=$(status_version staging api-gateway)

# Verify versions are different (different build timestamps)
TOTAL=$((TOTAL + 1))
if [ "$FIRST_VERSION" != "$SECOND_VERSION" ]; then
    echo "PASS: two deploys have different versions"
    PASS=$((PASS + 1))
else
    echo "FAIL: two deploys should have different versions"
    echo "  First: $FIRST_VERSION, Second: $SECOND_VERSION"
    FAIL=$((FAIL + 1))
fi

# Now rollback: 2 non-rollback events -> restores to previous version
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback restore: shows arrow" "->" "$OUTPUT"
check_contains "rollback restore: shows previous version" "$FIRST_VERSION" "$OUTPUT"
check_not_contains "rollback restore: not removed" "(removed)" "$OUTPUT"
check_contains "rollback restore: shows ROLLBACK" "ROLLBACK api-gateway from staging" "$OUTPUT"

# Verify api-gateway is still deployed (restored to first version)
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "after restore rollback: api-gateway still in status" "api-gateway:" "$OUTPUT"

# Verify the observable deployed version matches the first deploy version.
CURRENT_VERSION=$(status_version staging api-gateway)
check "after restore rollback: version is first deploy version" "$FIRST_VERSION" "$CURRENT_VERSION"

# Rolling back again: still 2 non-rollback DEPLOY events -> restores to first again
# (ROLLBACK events are filtered out, so svc_events[-2] is still the first DEPLOY)
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback restore again: still restores" "->" "$OUTPUT"
check_not_contains "rollback restore again: not removed" "(removed)" "$OUTPUT"

# Rollback event in history records the restored version
OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway --limit 1 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "history: rollback event shows restored version" "ROLLBACK api-gateway" "$FIRST_LINE"
check_contains "history: rollback event has first version" "$FIRST_VERSION" "$FIRST_LINE"

# ==============================
# 51. Rollback --to-version
# ==============================
echo ""
echo "=== Testing rollback --to-version ==="

# Redeploy api-gateway with new build so it differs from restored version
sleep 1
rm -rf /app/services/api-gateway/build
bash /app/pipeline.sh build --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh test --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

# Now rollback to the specific second version (which is in event history)
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway --to-version "$SECOND_VERSION" 2>&1)
check_contains "rollback --to-version: shows target version" "$SECOND_VERSION" "$OUTPUT"
check_contains "rollback --to-version: shows ROLLBACK" "ROLLBACK api-gateway from staging" "$OUTPUT"
check_contains "rollback --to-version: shows arrow" "->" "$OUTPUT"

# Verify the observable deployed version is the target version.
CURRENT_VERSION=$(status_version staging api-gateway)
check "rollback --to-version: status has target version" "$SECOND_VERSION" "$CURRENT_VERSION"

# Error: rollback to a version not in history
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway --to-version "nonexistent:99.99.99+build.0" 2>&1)
check_contains "rollback --to-version: not found error" "ERROR: version not found in history" "$OUTPUT"

# Error: rollback --to-version when not deployed
OUTPUT=$(bash /app/pipeline.sh rollback staging nonexistent-svc --to-version "foo" 2>&1)
check_contains "rollback --to-version: not deployed" "FAIL: not deployed" "$OUTPUT"

# ==============================
# 52. Snapshot create and list
# ==============================
echo ""
echo "=== Testing snapshot ==="

# Create a snapshot of staging (has 5 services)
OUTPUT=$(bash /app/pipeline.sh snapshot staging 2>&1)
check_contains "snapshot create: shows SNAPSHOT" "SNAPSHOT staging" "$OUTPUT"
check_contains "snapshot create: shows id #1" "#1" "$OUTPUT"
check_contains "snapshot create: shows 5 services" "5 services" "$OUTPUT"

# Create a second snapshot
sleep 1
OUTPUT=$(bash /app/pipeline.sh snapshot staging 2>&1)
check_contains "snapshot create second: shows #2" "#2" "$OUTPUT"

# List snapshots
OUTPUT=$(bash /app/pipeline.sh snapshot --list staging 2>&1)
check_contains "snapshot list: shows #1" "#1" "$OUTPUT"
check_contains "snapshot list: shows #2" "#2" "$OUTPUT"
check_contains "snapshot list: shows services count" "5 services" "$OUTPUT"

# Verify ISO timestamp in list
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '#[0-9]+ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'; then
    echo "PASS: snapshot list has ISO8601 timestamp"
    PASS=$((PASS + 1))
else
    echo "FAIL: snapshot list should have ISO8601 timestamp"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "snapshot list: exactly 2 lines" "2" "$LINE_COUNT"

# Error: snapshot unknown environment
OUTPUT=$(bash /app/pipeline.sh snapshot nonexistent 2>&1)
check_contains "snapshot unknown env error" "ERROR:" "$OUTPUT"

# ==============================
# 53. Restore from snapshot
# ==============================
echo ""
echo "=== Testing restore ==="

# First, modify staging state: rollback a service to change state
# user-service has only 1 non-rollback DEPLOY event in staging -> removes entirely
# Wait, let me check: we did deploy staging (all 5) then deployed api-gateway again.
# For user-service: only 1 DEPLOY event -> rollback removes.
bash /app/pipeline.sh rollback staging user-service > /dev/null 2>&1

# Verify user-service is removed
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "before restore: user-service removed" "user-service:" "$OUTPUT"

# Restore from snapshot #1 (which had all 5 services)
OUTPUT=$(bash /app/pipeline.sh restore staging 1 2>&1)
check_contains "restore: api-gateway line" "RESTORE api-gateway -> staging" "$OUTPUT"
check_contains "restore: user-service line" "RESTORE user-service -> staging" "$OUTPUT"
check_contains "restore: order-service line" "RESTORE order-service -> staging" "$OUTPUT"
check_contains "restore: notification-service line" "RESTORE notification-service -> staging" "$OUTPUT"
check_contains "restore: analytics-service line" "RESTORE analytics-service -> staging" "$OUTPUT"
check_contains "restore: summary line" "Restored 5 services from snapshot #1" "$OUTPUT"

# Verify all services are back in status
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "after restore: user-service back" "user-service:" "$OUTPUT"
check_contains "after restore: api-gateway present" "api-gateway:" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh status 2>&1)
check_contains "after restore: 5 services deployed" "5 services deployed" "$OUTPUT"

# Error: restore from nonexistent snapshot
OUTPUT=$(bash /app/pipeline.sh restore staging 999 2>&1)
check_contains "restore nonexistent snapshot error" "ERROR:" "$OUTPUT"

# Error: restore unknown environment
OUTPUT=$(bash /app/pipeline.sh restore nonexistent 1 2>&1)
check_contains "restore unknown env error" "ERROR:" "$OUTPUT"

# ==============================
# 54. History shows RESTORE events
# ==============================
echo ""
echo "=== Testing history RESTORE events ==="

OUTPUT=$(bash /app/pipeline.sh history staging --service user-service --limit 1 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "history: RESTORE event for user-service" "RESTORE user-service" "$FIRST_LINE"
check_contains "history: RESTORE from snapshot" "from snapshot #1" "$FIRST_LINE"

OUTPUT=$(bash /app/pipeline.sh history staging --service api-gateway --limit 1 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | head -n1)
check_contains "history: RESTORE event for api-gateway" "RESTORE api-gateway" "$FIRST_LINE"
check_contains "history: RESTORE has snapshot id" "snapshot #1" "$FIRST_LINE"

# Verify RESTORE events have ISO timestamp
TOTAL=$((TOTAL + 1))
if echo "$FIRST_LINE" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'; then
    echo "PASS: RESTORE event has ISO8601 timestamp"
    PASS=$((PASS + 1))
else
    echo "FAIL: RESTORE event should have ISO8601 timestamp"
    echo "  Output: $FIRST_LINE"
    FAIL=$((FAIL + 1))
fi

# ==============================
# 55. Error cases for snapshot/restore
# ==============================
echo ""
echo "=== Testing error cases (round 4) ==="

OUTPUT=$(bash /app/pipeline.sh snapshot nonexistent 2>&1)
check_contains "snapshot unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh snapshot --list nonexistent 2>&1)
check_contains "snapshot list unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh restore nonexistent 1 2>&1)
check_contains "restore unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh restore staging 999 2>&1)
check_contains "restore nonexistent snapshot id" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway --to-version "fake:0.0.0+build.0" 2>&1)
check_contains "rollback --to-version not found" "ERROR: version not found in history" "$OUTPUT"


# ================================================================
# === Round 5: Environment locking ===
# ================================================================
echo ""
echo "================================================================"
echo "=== Round 5: Environment locking ==="
echo "================================================================"

# === Testing lock command ===
echo ""
echo "=== Testing lock command ==="

# Clean up any leftover locks
rm -rf /app/.pipeline/locks

OUTPUT=$(bash /app/pipeline.sh lock staging 2>&1)
check_contains "lock staging default reason" "LOCKED staging:" "$OUTPUT"
check_contains "lock staging has manual lock" "manual lock" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh lock production --reason "deploy freeze for release" 2>&1)
check_contains "lock production with reason" "LOCKED production:" "$OUTPUT"
check_contains "lock production reason text" "deploy freeze for release" "$OUTPUT"

# Idempotent lock (update reason)
OUTPUT=$(bash /app/pipeline.sh lock staging --reason "maintenance window" 2>&1)
check_contains "lock staging update reason" "LOCKED staging:" "$OUTPUT"
check_contains "lock staging new reason" "maintenance window" "$OUTPUT"

# === Testing lock --list ===
echo ""
echo "=== Testing lock --list ==="

OUTPUT=$(bash /app/pipeline.sh lock --list 2>&1)
check_contains "lock list: production" "production:" "$OUTPUT"
check_contains "lock list: staging" "staging:" "$OUTPUT"
check_contains "lock list: has reason" "maintenance window" "$OUTPUT"
check_contains "lock list: has locked since" "locked since" "$OUTPUT"
check "lock list alphabetical first is production" "production" "$(echo "$OUTPUT" | sed -n '1p' | cut -d: -f1)"
check "lock list alphabetical second is staging" "staging" "$(echo "$OUTPUT" | sed -n '2p' | cut -d: -f1)"

# Verify ISO8601 timestamp in lock list
LOCK_TS=$(echo "$OUTPUT" | grep -oP '\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z' | head -1)
TOTAL=$((TOTAL + 1))
if [ -n "$LOCK_TS" ]; then
    echo "PASS: lock list has ISO8601 timestamp"
    PASS=$((PASS + 1))
else
    echo "FAIL: lock list has ISO8601 timestamp"
    echo "  Expected ISO8601 timestamp in: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# === Testing lock enforcement on deploy ===
echo ""
echo "=== Testing lock enforcement ==="

LOCKED_VERSION_BEFORE=$(status_version staging api-gateway)
OUTPUT=$(bash /app/pipeline.sh deploy staging 2>&1)
check "deploy blocked by full lock error" "ERROR: staging is locked (maintenance window)" "$OUTPUT"
# Ensure no state change when blocked by lock
LOCKED_VERSION_AFTER=$(status_version staging api-gateway)
check "deploy blocked by lock makes no state change" "$LOCKED_VERSION_BEFORE" "$LOCKED_VERSION_AFTER"

# === Testing lock enforcement on rollback ===
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check "rollback blocked by full lock error" "ERROR: staging is locked (maintenance window)" "$OUTPUT"
# Ensure rollback did not mutate deployment state
LOCKED_VERSION_AFTER_ROLLBACK=$(status_version staging api-gateway)
check "rollback blocked by lock makes no state change" "$LOCKED_VERSION_BEFORE" "$LOCKED_VERSION_AFTER_ROLLBACK"

# === Testing lock enforcement on restore ===
OUTPUT=$(bash /app/pipeline.sh restore staging 1 2>&1)
check "restore blocked by full lock error" "ERROR: staging is locked (maintenance window)" "$OUTPUT"
# Ensure restore did not mutate deployment state
LOCKED_VERSION_AFTER_RESTORE=$(status_version staging api-gateway)
check "restore blocked by lock makes no state change" "$LOCKED_VERSION_BEFORE" "$LOCKED_VERSION_AFTER_RESTORE"

# === Testing lock enforcement on promote (target locked) ===
# Unlock staging first, lock production, then try to promote staging->production
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
check "promote to locked target blocked by full error" "ERROR: production is locked (deploy freeze for release)" "$OUTPUT"

# === Testing source lock is OK for promote ===
bash /app/pipeline.sh lock staging --reason "source locked" > /dev/null 2>&1
bash /app/pipeline.sh unlock production > /dev/null 2>&1
# Deploy something to staging first (need to unlock staging for that)
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh lock staging --reason "source lock test" > /dev/null 2>&1
# Now promote FROM locked staging TO unlocked production should work
OUTPUT=$(bash /app/pipeline.sh promote staging production --service api-gateway 2>&1)
check_not_contains "promote from locked source OK" "ERROR:" "$OUTPUT"

# === Testing read-only commands work when locked ===
echo ""
echo "=== Testing read-only commands on locked env ==="

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "status on locked env works" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_not_contains "history on locked env works" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh snapshot staging 2>&1)
check_not_contains "snapshot on locked env works" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh diff staging production 2>&1)
check_not_contains "diff on locked env works" "ERROR:" "$OUTPUT"

# === Testing status shows lock info ===
echo ""
echo "=== Testing status lock display ==="

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status detail shows lock" "[LOCKED:" "$OUTPUT"
check_contains "status detail shows lock reason" "source lock test" "$OUTPUT"
check "status lock line is first" "[LOCKED: source lock test]" "$(echo "$OUTPUT" | sed -n '1p')"

# Unlock and verify lock info disappears
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "status detail no lock after unlock" "[LOCKED:" "$OUTPUT"

# === Testing unlock command ===
echo ""
echo "=== Testing unlock command ==="

bash /app/pipeline.sh lock staging --reason "to unlock" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh unlock staging 2>&1)
check_contains "unlock staging" "UNLOCKED staging" "$OUTPUT"

# Idempotent unlock
OUTPUT=$(bash /app/pipeline.sh unlock staging 2>&1)
check_contains "unlock already unlocked" "UNLOCKED staging" "$OUTPUT"

# === Testing lock --list when empty ===
bash /app/pipeline.sh unlock production > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh lock --list 2>&1)
TOTAL=$((TOTAL + 1))
if [ -z "$OUTPUT" ]; then
    echo "PASS: lock list empty when no locks"
    PASS=$((PASS + 1))
else
    echo "FAIL: lock list empty when no locks"
    echo "  Expected empty output, got: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# === Testing deploy works after unlock ===
echo ""
echo "=== Testing operations after unlock ==="

OUTPUT=$(bash /app/pipeline.sh deploy staging --service api-gateway 2>&1)
check_not_contains "deploy after unlock works" "ERROR:" "$OUTPUT"
check_contains "deploy after unlock: deploys" "DEPLOY" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_not_contains "rollback after unlock works" "ERROR:" "$OUTPUT"
check_contains "rollback after unlock: rolls back" "ROLLBACK" "$OUTPUT"

# === Testing error cases (round 5) ===
echo ""
echo "=== Testing error cases (round 5) ==="

OUTPUT=$(bash /app/pipeline.sh lock nonexistent 2>&1)
check_starts_with "lock unknown env" "ERROR: unknown environment nonexistent" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh unlock nonexistent 2>&1)
check_starts_with "unlock unknown env" "ERROR: unknown environment nonexistent" "$OUTPUT"

# === Testing lock/unlock history events ===
echo ""
echo "=== Testing lock/unlock history events ==="

# Clear any locks and deploy something fresh for a clean history test
rm -rf /app/.pipeline/locks
rm -f /app/.pipeline/events/staging.jsonl

# Deploy to get a baseline event
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

# Lock staging
bash /app/pipeline.sh lock staging --reason "freeze for release" > /dev/null 2>&1

# Check history shows the LOCK event
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows LOCK event" "LOCK" "$OUTPUT"
check_contains "history LOCK has reason" "freeze for release" "$OUTPUT"

# Check LOCK event format: <timestamp> LOCK <reason>
LOCK_LINE=$(echo "$OUTPUT" | grep "LOCK")
TOTAL=$((TOTAL + 1))
if echo "$LOCK_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z LOCK freeze for release$'; then
    echo "PASS: LOCK event format correct"
    PASS=$((PASS + 1))
else
    echo "FAIL: LOCK event format correct"
    echo "  Expected format: <ISO8601> LOCK freeze for release"
    echo "  Actual: $LOCK_LINE"
    FAIL=$((FAIL + 1))
fi

# Unlock staging
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# Check history shows UNLOCK event
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows UNLOCK event" "UNLOCK" "$OUTPUT"

# Check UNLOCK event format: <timestamp> UNLOCK
UNLOCK_LINE=$(echo "$OUTPUT" | grep "UNLOCK")
TOTAL=$((TOTAL + 1))
if echo "$UNLOCK_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z UNLOCK$'; then
    echo "PASS: UNLOCK event format correct"
    PASS=$((PASS + 1))
else
    echo "FAIL: UNLOCK event format correct"
    echo "  Expected format: <ISO8601> UNLOCK"
    echo "  Actual: $UNLOCK_LINE"
    FAIL=$((FAIL + 1))
fi

# Verify reverse-chronological order: UNLOCK, LOCK, DEPLOY (newest first)
DEPLOY_LINE_NUM=$(echo "$OUTPUT" | grep -n "DEPLOY" | head -1 | cut -d: -f1)
LOCK_LINE_NUM=$(echo "$OUTPUT" | grep -n "LOCK" | grep -v "UNLOCK" | head -1 | cut -d: -f1)
UNLOCK_LINE_NUM=$(echo "$OUTPUT" | grep -n "UNLOCK" | head -1 | cut -d: -f1)
TOTAL=$((TOTAL + 1))
if [ "$UNLOCK_LINE_NUM" -lt "$LOCK_LINE_NUM" ] && [ "$LOCK_LINE_NUM" -lt "$DEPLOY_LINE_NUM" ]; then
    echo "PASS: history reverse-chronological order UNLOCK < LOCK < DEPLOY"
    PASS=$((PASS + 1))
else
    echo "FAIL: history reverse-chronological order UNLOCK < LOCK < DEPLOY"
    echo "  Line numbers: UNLOCK=$UNLOCK_LINE_NUM, LOCK=$LOCK_LINE_NUM, DEPLOY=$DEPLOY_LINE_NUM"
    FAIL=$((FAIL + 1))
fi

# Test multiple lock/unlock cycles appear in history
bash /app/pipeline.sh lock staging --reason "second freeze" > /dev/null 2>&1
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
LOCK_COUNT=$(echo "$OUTPUT" | grep -c "LOCK" | grep -v "UNLOCK" || true)
LOCK_COUNT=$(echo "$OUTPUT" | grep "LOCK" | grep -v "UNLOCK" | wc -l)
TOTAL=$((TOTAL + 1))
if [ "$LOCK_COUNT" -ge 2 ]; then
    echo "PASS: multiple LOCK events in history"
    PASS=$((PASS + 1))
else
    echo "FAIL: multiple LOCK events in history"
    echo "  Expected >= 2 LOCK lines, got: $LOCK_COUNT"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# Test that LOCK events do NOT show service/version like DEPLOY does
LOCK_LINE=$(echo "$OUTPUT" | grep "LOCK" | grep -v "UNLOCK" | head -1)
TOTAL=$((TOTAL + 1))
if ! echo "$LOCK_LINE" | grep -q "api-gateway\|user-service\|order-service"; then
    echo "PASS: LOCK event does not include service name"
    PASS=$((PASS + 1))
else
    echo "FAIL: LOCK event does not include service name"
    echo "  Line: $LOCK_LINE"
    FAIL=$((FAIL + 1))
fi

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
