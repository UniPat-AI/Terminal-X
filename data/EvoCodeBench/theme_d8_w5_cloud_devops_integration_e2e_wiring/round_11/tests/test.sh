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
        echo "  Expected prefix: $prefix"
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

OUTPUT=$(bash /app/pipeline.sh deploy staging 2>&1)
check_contains "deploy blocked by lock" "ERROR:" "$OUTPUT"
check_contains "deploy locked message" "is locked" "$OUTPUT"
check_contains "deploy lock reason shown" "maintenance window" "$OUTPUT"

# === Testing lock enforcement on rollback ===
OUTPUT=$(bash /app/pipeline.sh rollback staging api-gateway 2>&1)
check_contains "rollback blocked by lock" "ERROR:" "$OUTPUT"
check_contains "rollback locked message" "is locked" "$OUTPUT"

# === Testing lock enforcement on restore ===
OUTPUT=$(bash /app/pipeline.sh restore staging 1 2>&1)
check_contains "restore blocked by lock" "ERROR:" "$OUTPUT"
check_contains "restore locked message" "is locked" "$OUTPUT"

# === Testing lock enforcement on promote (target locked) ===
# Unlock staging first, lock production, then try to promote staging->production
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production 2>&1)
check_contains "promote to locked target blocked" "ERROR:" "$OUTPUT"
check_contains "promote locked message" "is locked" "$OUTPUT"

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
check_contains "lock unknown env" "ERROR:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh unlock nonexistent 2>&1)
check_contains "unlock unknown env" "ERROR:" "$OUTPUT"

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

# ================================================================
# === Round 6: Environment config management ===
# ================================================================
echo ""
echo "================================================================"
echo "=== Round 6: Environment config management ==="
echo "================================================================"

# === Testing config set ===
echo ""
echo "=== Testing config set ==="

# Clean up any leftover config
rm -rf /app/.pipeline/config

OUTPUT=$(bash /app/pipeline.sh config set staging DB_HOST "db.staging.internal" 2>&1)
check_contains "config set staging DB_HOST" "CONFIG staging:" "$OUTPUT"
check_contains "config set value shown" "DB_HOST=db.staging.internal" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config set staging DB_PORT "5432" 2>&1)
check_contains "config set staging DB_PORT" "CONFIG staging:" "$OUTPUT"
check_contains "config set DB_PORT value" "DB_PORT=5432" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config set production DB_HOST "db.prod.internal" 2>&1)
check_contains "config set production DB_HOST" "CONFIG production:" "$OUTPUT"

# Idempotent update
OUTPUT=$(bash /app/pipeline.sh config set staging DB_HOST "db2.staging.internal" 2>&1)
check_contains "config set update existing" "CONFIG staging:" "$OUTPUT"
check_contains "config set updated value" "DB_HOST=db2.staging.internal" "$OUTPUT"

# === Testing config get ===
echo ""
echo "=== Testing config get ==="

OUTPUT=$(bash /app/pipeline.sh config get staging DB_HOST 2>&1)
check "config get DB_HOST" "db2.staging.internal" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config get staging DB_PORT 2>&1)
check "config get DB_PORT" "5432" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config get staging NONEXISTENT 2>&1)
check_contains "config get missing key" "ERROR:" "$OUTPUT"
check_contains "config get missing key name" "NONEXISTENT" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config get nonexistent DB_HOST 2>&1)
check_contains "config get unknown env" "ERROR:" "$OUTPUT"

# === Testing config list ===
echo ""
echo "=== Testing config list ==="

OUTPUT=$(bash /app/pipeline.sh config list staging 2>&1)
check_contains "config list has DB_HOST" "DB_HOST=db2.staging.internal" "$OUTPUT"
check_contains "config list has DB_PORT" "DB_PORT=5432" "$OUTPUT"

# Verify alphabetical order
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check "config list alphabetical order" "DB_HOST=db2.staging.internal" "$FIRST_LINE"

# Config list on env with no config
OUTPUT=$(bash /app/pipeline.sh config list production 2>&1)
check_contains "config list production has DB_HOST" "DB_HOST=db.prod.internal" "$OUTPUT"

# Add more to production for diff test
bash /app/pipeline.sh config set production DB_PORT "5432" > /dev/null 2>&1
bash /app/pipeline.sh config set production CACHE_TTL "3600" > /dev/null 2>&1

# === Testing config diff ===
echo ""
echo "=== Testing config diff ==="

OUTPUT=$(bash /app/pipeline.sh config diff staging production 2>&1)
# DB_HOST differs between staging and production
check_contains "config diff shows difference" "~" "$OUTPUT"
check_contains "config diff DB_HOST differs" "DB_HOST" "$OUTPUT"
# CACHE_TTL only in production
check_contains "config diff only in production" "- CACHE_TTL=3600 (only in production)" "$OUTPUT"
# DB_PORT same in both - should NOT appear
check_not_contains "config diff same key hidden" "DB_PORT" "$OUTPUT"

# Diff with unknown env
OUTPUT=$(bash /app/pipeline.sh config diff staging nonexistent 2>&1)
check_contains "config diff unknown env" "ERROR:" "$OUTPUT"

# === Testing config set blocked by lock ===
echo ""
echo "=== Testing config lock enforcement ==="

rm -rf /app/.pipeline/locks
bash /app/pipeline.sh lock staging --reason "config freeze" > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh config set staging NEW_KEY "value" 2>&1)
check_contains "config set blocked by lock" "ERROR:" "$OUTPUT"
check_contains "config set lock message" "is locked" "$OUTPUT"
check_contains "config set lock reason" "config freeze" "$OUTPUT"

# Read-only config commands work on locked env
OUTPUT=$(bash /app/pipeline.sh config get staging DB_HOST 2>&1)
check "config get on locked env" "db2.staging.internal" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config list staging 2>&1)
check_contains "config list on locked env" "DB_HOST=" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config diff staging production 2>&1)
check_not_contains "config diff on locked env works" "is locked" "$OUTPUT"

bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing config history events ===
echo ""
echo "=== Testing config history events ==="

# Clear events and set a config to get a clean history entry
rm -f /app/.pipeline/events/staging.jsonl
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh config set staging LOG_LEVEL "debug" > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows CONFIG_SET" "CONFIG_SET" "$OUTPUT"
check_contains "history CONFIG_SET has key=value" "LOG_LEVEL=debug" "$OUTPUT"

# Check CONFIG_SET event format
CONFIG_LINE=$(echo "$OUTPUT" | grep "CONFIG_SET")
TOTAL=$((TOTAL + 1))
if echo "$CONFIG_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z CONFIG_SET LOG_LEVEL=debug$'; then
    echo "PASS: CONFIG_SET event format correct"
    PASS=$((PASS + 1))
else
    echo "FAIL: CONFIG_SET event format correct"
    echo "  Expected format: <ISO8601> CONFIG_SET LOG_LEVEL=debug"
    echo "  Actual: $CONFIG_LINE"
    FAIL=$((FAIL + 1))
fi

# === Testing status shows config count ===
echo ""
echo "=== Testing status config display ==="

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status shows config count" "Config:" "$OUTPUT"
check_contains "status config variable count" "variables" "$OUTPUT"

# Remove all config and verify status doesn't show config line
rm -f /app/.pipeline/config/staging.json
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "status no config line when empty" "Config:" "$OUTPUT"

# Restore config for subsequent tests
bash /app/pipeline.sh config set staging DB_HOST "db2.staging.internal" > /dev/null 2>&1
bash /app/pipeline.sh config set staging DB_PORT "5432" > /dev/null 2>&1

# === Testing config delete ===
echo ""
echo "=== Testing config delete ==="

# Set a key to delete
bash /app/pipeline.sh config set staging TEMP_KEY "tempval" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh config delete staging TEMP_KEY 2>&1)
check_contains "config delete output" "CONFIG staging: deleted TEMP_KEY" "$OUTPUT"

# Verify key is actually gone
OUTPUT=$(bash /app/pipeline.sh config get staging TEMP_KEY 2>&1)
check_contains "config delete key removed" "ERROR:" "$OUTPUT"
check_contains "config delete key not found" "TEMP_KEY" "$OUTPUT"

# Delete non-existent key
OUTPUT=$(bash /app/pipeline.sh config delete staging NONEXISTENT_KEY 2>&1)
check_contains "config delete missing key" "ERROR:" "$OUTPUT"
check_contains "config delete missing key name" "NONEXISTENT_KEY" "$OUTPUT"

# Delete from unknown environment
OUTPUT=$(bash /app/pipeline.sh config delete nonexistent SOME_KEY 2>&1)
check_contains "config delete unknown env" "ERROR:" "$OUTPUT"

# Config delete blocked by lock
bash /app/pipeline.sh lock staging --reason "delete freeze" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh config delete staging DB_HOST 2>&1)
check_contains "config delete blocked by lock" "ERROR:" "$OUTPUT"
check_contains "config delete lock message" "is locked" "$OUTPUT"
check_contains "config delete lock reason" "delete freeze" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# Config delete reduces count in status
bash /app/pipeline.sh config set staging EXTRA_KEY "extra" > /dev/null 2>&1
OUTPUT_BEFORE=$(bash /app/pipeline.sh status staging 2>&1)
bash /app/pipeline.sh config delete staging EXTRA_KEY > /dev/null 2>&1
OUTPUT_AFTER=$(bash /app/pipeline.sh status staging 2>&1)
# Verify count changed (before had more variables than after)
COUNT_BEFORE=$(echo "$OUTPUT_BEFORE" | grep -oP 'Config: \K\d+')
COUNT_AFTER=$(echo "$OUTPUT_AFTER" | grep -oP 'Config: \K\d+')
TOTAL=$((TOTAL + 1))
if [ -n "$COUNT_BEFORE" ] && [ -n "$COUNT_AFTER" ] && [ "$COUNT_BEFORE" -gt "$COUNT_AFTER" ]; then
    echo "PASS: config delete reduces status config count"
    PASS=$((PASS + 1))
else
    echo "FAIL: config delete reduces status config count"
    echo "  Before: $COUNT_BEFORE, After: $COUNT_AFTER"
    FAIL=$((FAIL + 1))
fi

# === Testing key validation ===
echo ""
echo "=== Testing key validation ==="

# Invalid keys for config set
OUTPUT=$(bash /app/pipeline.sh config set staging "123BAD" "value" 2>&1)
check_contains "key validation rejects leading digit" "ERROR: invalid key" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config set staging "BAD-KEY" "value" 2>&1)
check_contains "key validation rejects hyphen" "ERROR: invalid key" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config set staging "BAD.KEY" "value" 2>&1)
check_contains "key validation rejects dot" "ERROR: invalid key" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config set staging "BAD KEY" "value" 2>&1)
check_contains "key validation rejects space" "ERROR: invalid key" "$OUTPUT"

# Valid keys
OUTPUT=$(bash /app/pipeline.sh config set staging "_UNDERSCORE_START" "ok" 2>&1)
check_contains "key validation accepts underscore start" "CONFIG staging:" "$OUTPUT"
bash /app/pipeline.sh config delete staging _UNDERSCORE_START > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh config set staging "A" "ok" 2>&1)
check_contains "key validation accepts single letter" "CONFIG staging:" "$OUTPUT"
bash /app/pipeline.sh config delete staging A > /dev/null 2>&1

# Invalid keys for config delete
OUTPUT=$(bash /app/pipeline.sh config delete staging "123BAD" 2>&1)
check_contains "key validation on delete rejects leading digit" "ERROR: invalid key" "$OUTPUT"

# Key validation happens before lock check
bash /app/pipeline.sh lock staging --reason "key val test" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh config set staging "123BAD" "value" 2>&1)
check_contains "key validation before lock check" "ERROR: invalid key" "$OUTPUT"
check_not_contains "key validation not lock error" "is locked" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing CONFIG_DELETE history events ===
echo ""
echo "=== Testing CONFIG_DELETE history events ==="

rm -f /app/.pipeline/events/staging.jsonl
bash /app/pipeline.sh config set staging HIST_KEY "histval" > /dev/null 2>&1
bash /app/pipeline.sh config delete staging HIST_KEY > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows CONFIG_DELETE" "CONFIG_DELETE" "$OUTPUT"
check_contains "history CONFIG_DELETE has key" "HIST_KEY" "$OUTPUT"

# Check CONFIG_DELETE event format
DELETE_LINE=$(echo "$OUTPUT" | grep "CONFIG_DELETE")
TOTAL=$((TOTAL + 1))
if echo "$DELETE_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z CONFIG_DELETE HIST_KEY$'; then
    echo "PASS: CONFIG_DELETE event format correct"
    PASS=$((PASS + 1))
else
    echo "FAIL: CONFIG_DELETE event format correct"
    echo "  Expected format: <ISO8601> CONFIG_DELETE HIST_KEY"
    echo "  Actual: $DELETE_LINE"
    FAIL=$((FAIL + 1))
fi

# Verify CONFIG_SET and CONFIG_DELETE both in history
check_contains "history has both CONFIG_SET" "CONFIG_SET" "$OUTPUT"
check_contains "history has both CONFIG_DELETE" "CONFIG_DELETE" "$OUTPUT"

# === Testing config export ===
echo ""
echo "=== Testing config export ==="

# Reset config state for export tests
rm -rf /app/.pipeline/config
bash /app/pipeline.sh config set staging DB_HOST "db.staging.internal" > /dev/null 2>&1
bash /app/pipeline.sh config set staging DB_PORT "5432" > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh config export staging 2>&1)
# Should be valid JSON
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | python3 -c "import sys,json; json.load(sys.stdin)" 2>/dev/null; then
    echo "PASS: config export produces valid JSON"
    PASS=$((PASS + 1))
else
    echo "FAIL: config export produces valid JSON"
    echo "  Actual: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

check_contains "config export has DB_HOST" "DB_HOST" "$OUTPUT"
check_contains "config export has DB_PORT" "DB_PORT" "$OUTPUT"

# Verify keys are sorted in export output
TOTAL=$((TOTAL + 1))
EXPECTED='{"DB_HOST": "db.staging.internal", "DB_PORT": "5432"}'
# Normalize by parsing and re-dumping both
NORM_ACTUAL=$(echo "$OUTPUT" | python3 -c "import sys,json; d=json.load(sys.stdin); print(json.dumps(dict(sorted(d.items()))))")
NORM_EXPECTED=$(echo "$EXPECTED" | python3 -c "import sys,json; d=json.load(sys.stdin); print(json.dumps(dict(sorted(d.items()))))")
if [ "$NORM_ACTUAL" = "$NORM_EXPECTED" ]; then
    echo "PASS: config export keys sorted alphabetically"
    PASS=$((PASS + 1))
else
    echo "FAIL: config export keys sorted alphabetically"
    echo "  Expected: $NORM_EXPECTED"
    echo "  Actual:   $NORM_ACTUAL"
    FAIL=$((FAIL + 1))
fi

# Export empty config
rm -f /app/.pipeline/config/production.json
OUTPUT=$(bash /app/pipeline.sh config export production 2>&1)
check "config export empty config" "{}" "$OUTPUT"

# Export unknown env
OUTPUT=$(bash /app/pipeline.sh config export nonexistent 2>&1)
check_contains "config export unknown env" "ERROR:" "$OUTPUT"

# Export on locked env (read-only, should work)
bash /app/pipeline.sh lock staging --reason "export test" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh config export staging 2>&1)
check_not_contains "config export on locked env works" "is locked" "$OUTPUT"
check_contains "config export locked env has data" "DB_HOST" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing config import ===
echo ""
echo "=== Testing config import ==="

# Import new keys
rm -f /app/.pipeline/events/staging.jsonl
OUTPUT=$(echo '{"CACHE_TTL": "3600", "LOG_LEVEL": "info"}' | bash /app/pipeline.sh config import staging 2>&1)
check_contains "config import CACHE_TTL" "CONFIG staging: CACHE_TTL=3600" "$OUTPUT"
check_contains "config import LOG_LEVEL" "CONFIG staging: LOG_LEVEL=info" "$OUTPUT"

# Verify imported keys exist
OUTPUT=$(bash /app/pipeline.sh config get staging CACHE_TTL 2>&1)
check "config import get CACHE_TTL" "3600" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config get staging LOG_LEVEL 2>&1)
check "config import get LOG_LEVEL" "info" "$OUTPUT"

# Import overwrites existing keys
OUTPUT=$(echo '{"DB_HOST": "new.host.internal"}' | bash /app/pipeline.sh config import staging 2>&1)
check_contains "config import overwrite" "CONFIG staging: DB_HOST=new.host.internal" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh config get staging DB_HOST 2>&1)
check "config import overwrote value" "new.host.internal" "$OUTPUT"

# Import with invalid key rejects entire batch
OUTPUT=$(echo '{"GOOD_KEY": "ok", "123BAD": "fail"}' | bash /app/pipeline.sh config import staging 2>&1)
check_contains "config import invalid key rejects" "ERROR: invalid key" "$OUTPUT"
check_contains "config import invalid key name" "123BAD" "$OUTPUT"
# Verify GOOD_KEY was NOT imported (atomic reject)
OUTPUT=$(bash /app/pipeline.sh config get staging GOOD_KEY 2>&1)
check_contains "config import atomic reject" "ERROR:" "$OUTPUT"

# Import blocked by lock
bash /app/pipeline.sh lock staging --reason "import freeze" > /dev/null 2>&1
OUTPUT=$(echo '{"NEW_KEY": "val"}' | bash /app/pipeline.sh config import staging 2>&1)
check_contains "config import blocked by lock" "ERROR:" "$OUTPUT"
check_contains "config import lock message" "is locked" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# Import generates CONFIG_SET events in history
rm -f /app/.pipeline/events/staging.jsonl
echo '{"HIST_A": "val_a", "HIST_B": "val_b"}' | bash /app/pipeline.sh config import staging > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "config import history HIST_A" "CONFIG_SET HIST_A=val_a" "$OUTPUT"
check_contains "config import history HIST_B" "CONFIG_SET HIST_B=val_b" "$OUTPUT"

# Import unknown env
OUTPUT=$(echo '{"KEY": "val"}' | bash /app/pipeline.sh config import nonexistent 2>&1)
check_contains "config import unknown env" "ERROR:" "$OUTPUT"

# Import output is sorted alphabetically
OUTPUT=$(echo '{"Z_KEY": "z", "A_KEY": "a", "M_KEY": "m"}' | bash /app/pipeline.sh config import staging 2>&1)
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check_contains "config import output sorted" "A_KEY" "$FIRST_LINE"

# === Clean up locks for next tests ===
rm -rf /app/.pipeline/locks

# ================================================================
# === Round 7: Service replica scaling ===
# ================================================================
echo ""
echo "================================================================"
echo "=== Round 7: Service replica scaling ==="
echo "================================================================"

# Clean up replicas state
rm -rf /app/.pipeline/replicas

# Ensure we have a deployed service to scale
rm -rf /app/.pipeline/state /app/.pipeline/deploys /app/.pipeline/events
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service user-service > /dev/null 2>&1

# === Testing scale set ===
echo ""
echo "=== Testing scale set ==="

OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale set output" "SCALED staging/api-gateway to 2 replicas" "$OUTPUT"
check_contains "scale set shows previous" "(was 1)" "$OUTPUT"

# Verify scale is persistent
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "scale get after set" "api-gateway: 2 replicas" "$OUTPUT"

# Scale back down to 1 — previous should be 2
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 1 2>&1)
check_contains "scale set to 1" "SCALED staging/api-gateway to 1 replicas" "$OUTPUT"
check_contains "scale set to 1 previous" "(was 2)" "$OUTPUT"

# Scale to max_replicas (staging max is 2)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale to max_replicas" "SCALED" "$OUTPUT"

# Scale exceeds max_replicas
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 3 2>&1)
check_contains "scale exceeds max_replicas" "ERROR:" "$OUTPUT"
check_contains "scale exceeds max message" "exceeds max_replicas" "$OUTPUT"
check_contains "scale exceeds max value" "2" "$OUTPUT"

# Scale with invalid count
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 0 2>&1)
check_contains "scale invalid count zero" "ERROR: invalid replica count" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway -1 2>&1)
check_contains "scale invalid count negative" "ERROR: invalid replica count" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway abc 2>&1)
check_contains "scale invalid count string" "ERROR: invalid replica count" "$OUTPUT"

# Scale unknown service
OUTPUT=$(bash /app/pipeline.sh scale staging nonexistent 2 2>&1)
check_contains "scale unknown service" "ERROR: unknown service" "$OUTPUT"

# Scale unknown environment
OUTPUT=$(bash /app/pipeline.sh scale nonexistent api-gateway 2 2>&1)
check_contains "scale unknown env" "ERROR: unknown environment" "$OUTPUT"

# Scale undeployed service
OUTPUT=$(bash /app/pipeline.sh scale staging order-service 2 2>&1)
check_contains "scale undeployed service" "ERROR:" "$OUTPUT"
check_contains "scale undeployed message" "is not deployed" "$OUTPUT"

# === Testing scale get ===
echo ""
echo "=== Testing scale get ==="

# Default replicas (never scaled) should be 1
OUTPUT=$(bash /app/pipeline.sh scale staging user-service 2>&1)
check "scale get default replicas" "user-service: 1 replicas" "$OUTPUT"

# Get for scaled service
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "scale get after set" "api-gateway: 2 replicas" "$OUTPUT"

# Get for undeployed service
OUTPUT=$(bash /app/pipeline.sh scale staging order-service 2>&1)
check_contains "scale get undeployed" "ERROR:" "$OUTPUT"
check_contains "scale get undeployed msg" "is not deployed" "$OUTPUT"

# === Testing scale list ===
echo ""
echo "=== Testing scale list ==="

OUTPUT=$(bash /app/pipeline.sh scale staging 2>&1)
check_contains "scale list has api-gateway" "api-gateway: 2 replicas" "$OUTPUT"
check_contains "scale list has user-service" "user-service: 1 replicas" "$OUTPUT"

# Verify alphabetical order
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check_contains "scale list alphabetical" "api-gateway" "$FIRST_LINE"

# Unknown environment for list
OUTPUT=$(bash /app/pipeline.sh scale nonexistent 2>&1)
check_contains "scale list unknown env" "ERROR:" "$OUTPUT"

# === Testing scale --all ===
echo ""
echo "=== Testing scale --all ==="

# Deploy more services first
bash /app/pipeline.sh deploy staging --service order-service > /dev/null 2>&1

# Reset replicas state for clean --all test
rm -rf /app/.pipeline/replicas

OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all api-gateway" "SCALED staging/api-gateway to 2 replicas (was 1)" "$OUTPUT"
check_contains "scale --all user-service" "SCALED staging/user-service to 2 replicas (was 1)" "$OUTPUT"
check_contains "scale --all order-service" "SCALED staging/order-service to 2 replicas (was 1)" "$OUTPUT"
check_contains "scale --all summary" "Scaled 3 services to 2 replicas" "$OUTPUT"

# Verify alphabetical order in --all output (first non-summary line should be api-gateway)
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check_contains "scale --all alphabetical" "api-gateway" "$FIRST_LINE"

# Verify all services actually scaled
OUTPUT=$(bash /app/pipeline.sh scale staging 2>&1)
check_contains "scale --all verify api-gateway" "api-gateway: 2 replicas" "$OUTPUT"
check_contains "scale --all verify user-service" "user-service: 2 replicas" "$OUTPUT"
check_contains "scale --all verify order-service" "order-service: 2 replicas" "$OUTPUT"

# Scale --all exceeds max_replicas (staging max is 2)
OUTPUT=$(bash /app/pipeline.sh scale staging --all 3 2>&1)
check_contains "scale --all exceeds max" "ERROR:" "$OUTPUT"
check_contains "scale --all exceeds max msg" "exceeds max_replicas" "$OUTPUT"

# Scale --all with invalid count
OUTPUT=$(bash /app/pipeline.sh scale staging --all 0 2>&1)
check_contains "scale --all invalid count" "ERROR: invalid replica count" "$OUTPUT"

# Scale --all with previous showing correct values
OUTPUT=$(bash /app/pipeline.sh scale staging --all 1 2>&1)
check_contains "scale --all previous shows 2" "(was 2)" "$OUTPUT"
check_contains "scale --all back to 1 summary" "Scaled 3 services to 1 replicas" "$OUTPUT"

# Scale --all blocked by lock
bash /app/pipeline.sh lock staging --reason "all freeze" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all blocked by lock" "ERROR:" "$OUTPUT"
check_contains "scale --all lock message" "is locked" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# Scale --all when no services deployed
rm -rf /app/.pipeline/state/production.json /app/.pipeline/replicas
OUTPUT=$(bash /app/pipeline.sh scale production --all 2 2>&1)
check_contains "scale --all no services" "ERROR: no services deployed" "$OUTPUT"

# === Testing scale lock enforcement ===
echo ""
echo "=== Testing scale lock enforcement ==="

bash /app/pipeline.sh lock staging --reason "scale freeze" > /dev/null 2>&1

# Scale set blocked
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 1 2>&1)
check_contains "scale set blocked by lock" "ERROR:" "$OUTPUT"
check_contains "scale set lock message" "is locked" "$OUTPUT"
check_contains "scale set lock reason" "scale freeze" "$OUTPUT"

# Scale get works on locked (read-only)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "scale get on locked env" "api-gateway: 1 replicas" "$OUTPUT"

# Scale list works on locked (read-only)
OUTPUT=$(bash /app/pipeline.sh scale staging 2>&1)
check_contains "scale list on locked env" "api-gateway:" "$OUTPUT"

bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing scale history events ===
echo ""
echo "=== Testing scale history events ==="

rm -f /app/.pipeline/events/staging.jsonl
rm -rf /app/.pipeline/replicas
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows SCALE" "SCALE" "$OUTPUT"
check_contains "history SCALE has service" "api-gateway" "$OUTPUT"
check_contains "history SCALE has from/to" "from 1 to 2 replicas" "$OUTPUT"

# Check SCALE event format with previous count
SCALE_LINE=$(echo "$OUTPUT" | grep "SCALE")
TOTAL=$((TOTAL + 1))
if echo "$SCALE_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z SCALE api-gateway from 1 to 2 replicas$'; then
    echo "PASS: SCALE event format correct (with from/to)"
    PASS=$((PASS + 1))
else
    echo "FAIL: SCALE event format correct (with from/to)"
    echo "  Expected format: <ISO8601> SCALE api-gateway from 1 to 2 replicas"
    echo "  Actual: $SCALE_LINE"
    FAIL=$((FAIL + 1))
fi

# Test --all generates history events for each service
rm -f /app/.pipeline/events/staging.jsonl
bash /app/pipeline.sh scale staging --all 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
SCALE_COUNT=$(echo "$OUTPUT" | grep -c "SCALE" || true)
TOTAL=$((TOTAL + 1))
if [ "$SCALE_COUNT" -ge 3 ]; then
    echo "PASS: scale --all writes event per service ($SCALE_COUNT events)"
    PASS=$((PASS + 1))
else
    echo "FAIL: scale --all should write event per service, got $SCALE_COUNT"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# === Testing status shows replica count ===
echo ""
echo "=== Testing status replica display ==="

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status shows replicas" "replicas]" "$OUTPUT"
check_contains "status api-gateway replicas" "[2 replicas]" "$OUTPUT"
check_contains "status user-service replicas" "[2 replicas]" "$OUTPUT"

# Reset one service and verify status shows 1
bash /app/pipeline.sh scale staging user-service 1 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status user-service 1 replica" "[1 replicas]" "$OUTPUT"

# === Testing deploy resets replicas ===
echo ""
echo "=== Testing deploy resets replicas ==="

bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "pre-deploy replicas" "api-gateway: 2 replicas" "$OUTPUT"

sleep 1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "deploy resets replicas to 1" "api-gateway: 1 replicas" "$OUTPUT"

# === Testing rollback resets replicas ===
echo ""
echo "=== Testing rollback resets replicas ==="

# Deploy twice to have rollback history
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "pre-rollback replicas" "api-gateway: 2 replicas" "$OUTPUT"

sleep 1
bash /app/pipeline.sh rollback staging api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "rollback resets replicas to 1" "api-gateway: 1 replicas" "$OUTPUT"

# === Testing promote does not transfer replicas ===
echo ""
echo "=== Testing promote replica behavior ==="

bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1

sleep 1
bash /app/pipeline.sh promote staging production --service api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale production api-gateway 2>&1)
check "promote gives target 1 replica" "api-gateway: 1 replicas" "$OUTPUT"

# Verify source retains its count
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "source replicas unchanged after promote" "api-gateway: 2 replicas" "$OUTPUT"

# Production max_replicas is 4, verify we can scale higher there
OUTPUT=$(bash /app/pipeline.sh scale production api-gateway 4 2>&1)
check_contains "production scale to 4" "SCALED production/api-gateway to 4 replicas" "$OUTPUT"
check_contains "production scale to 4 previous" "(was 1)" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh scale production api-gateway 5 2>&1)
check_contains "production scale exceeds max" "ERROR:" "$OUTPUT"
check_contains "production max message" "exceeds max_replicas (4)" "$OUTPUT"

# === Testing autoscaling bounds ===
echo ""
echo "=== Testing autoscaling bounds ==="

# Reset state for bounds tests
rm -rf /app/.pipeline/bounds /app/.pipeline/replicas
bash /app/pipeline.sh scale staging api-gateway 1 > /dev/null 2>&1

# --- Bounds set (basic) ---
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 2>&1)
check_contains "bounds set output" "BOUNDS staging/api-gateway set to [1..2]" "$OUTPUT"

# Verify bounds are stored (get them back)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2>&1)
check "bounds get after set" "api-gateway: bounds [1..2]" "$OUTPUT"

# --- Bounds get with no bounds set ---
OUTPUT=$(bash /app/pipeline.sh scale staging user-service --bounds 2>&1)
check "bounds get no bounds" "user-service: no bounds set" "$OUTPUT"

# --- Bounds set validation errors ---
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 0 2 2>&1)
check_contains "bounds set min < 1" "ERROR: invalid bounds: min must be >= 1" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2 1 2>&1)
check_contains "bounds set max < min" "ERROR: invalid bounds: max must be >= min" "$OUTPUT"

# staging max_replicas is 2, so max=3 should fail
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 1 3 2>&1)
check_contains "bounds set max exceeds env max" "ERROR: invalid bounds: max (3) exceeds max_replicas" "$OUTPUT"
check_contains "bounds set max exceeds env msg" "for staging" "$OUTPUT"

# --- Bounds auto-adjustment: current count below new min ---
bash /app/pipeline.sh scale staging api-gateway 1 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2 2 2>&1)
check_contains "bounds set auto-adjust up output" "BOUNDS staging/api-gateway set to [2..2]" "$OUTPUT"
check_contains "bounds set auto-adjust up scaled" "SCALED staging/api-gateway to 2 replicas (was 1)" "$OUTPUT"

# Verify count was actually adjusted
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "bounds auto-adjust up count" "api-gateway: 2 replicas" "$OUTPUT"

# --- Bounds auto-adjustment: current count above new max ---
# First remove bounds, scale up to 2, then set bounds [1..1]
bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 > /dev/null 2>&1
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 1 1 2>&1)
check_contains "bounds set auto-adjust down output" "BOUNDS staging/api-gateway set to [1..1]" "$OUTPUT"
check_contains "bounds set auto-adjust down scaled" "SCALED staging/api-gateway to 1 replicas (was 2)" "$OUTPUT"

# Verify count was adjusted down
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "bounds auto-adjust down count" "api-gateway: 1 replicas" "$OUTPUT"

# --- Bounds set no auto-adjust when within bounds ---
bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 > /dev/null 2>&1
bash /app/pipeline.sh scale staging api-gateway 1 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 2>&1)
check "bounds set no auto-adjust" "BOUNDS staging/api-gateway set to [1..2]" "$OUTPUT"
# Should NOT contain SCALED line when count is within bounds
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q "SCALED"; then
    echo "FAIL: bounds set within range should not auto-adjust"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
else
    echo "PASS: bounds set within range does not auto-adjust"
    PASS=$((PASS + 1))
fi

# --- Bounds interaction with scale set ---
# Set bounds [1..2] on api-gateway (staging max is 2)
bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 > /dev/null 2>&1

# Scale within bounds should succeed
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale within bounds ok" "SCALED staging/api-gateway to 2 replicas" "$OUTPUT"

# Scale violating bounds (count=0 is already caught by invalid count check; bounds check is for valid ints outside range)
# Set tighter bounds: [2..2] then try to set count=1 which violates min
bash /app/pipeline.sh scale staging api-gateway --bounds 2 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 1 2>&1)
check_contains "scale violates bounds min" "ERROR:" "$OUTPUT"
check_contains "scale violates bounds msg" "violates bounds [2..2] for api-gateway in staging" "$OUTPUT"

# Reset bounds for --all test
bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 > /dev/null 2>&1

# --- Bounds interaction with --all ---
# Set bounds on one service that will conflict with --all
bash /app/pipeline.sh scale staging user-service --bounds 1 1 > /dev/null 2>&1

# --all 2 should fail because user-service bounds are [1..1]
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all violates bounds" "ERROR:" "$OUTPUT"
check_contains "scale --all bounds msg" "violates bounds [1..1] for user-service in staging" "$OUTPUT"

# Verify atomicity: api-gateway should NOT have been scaled
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
# api-gateway was at 2 from bounds auto-adjust test, should still be there
check_contains "scale --all atomic no partial apply" "api-gateway:" "$OUTPUT"

# Remove the conflicting bound and verify --all works
bash /app/pipeline.sh scale staging user-service --bounds 1 2 > /dev/null 2>&1
rm -rf /app/.pipeline/replicas
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all with compatible bounds ok" "Scaled" "$OUTPUT"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q "ERROR"; then
    echo "FAIL: scale --all with compatible bounds should succeed"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
else
    echo "PASS: scale --all with compatible bounds succeeds"
    PASS=$((PASS + 1))
fi

# --- Bounds persist through deploy ---
bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 > /dev/null 2>&1
OUTPUT_BEFORE=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2>&1)
check "bounds before deploy" "api-gateway: bounds [1..2]" "$OUTPUT_BEFORE"

sleep 1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

OUTPUT_AFTER=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2>&1)
check "bounds persist after deploy" "api-gateway: bounds [1..2]" "$OUTPUT_AFTER"

# Replica count resets to 1 after deploy (existing behavior)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2>&1)
check "deploy resets replica count (bounds still set)" "api-gateway: 1 replicas" "$OUTPUT"

# --- Bounds lock enforcement ---
bash /app/pipeline.sh lock staging --reason "bounds freeze" > /dev/null 2>&1

# Bounds set is blocked
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 1 2 2>&1)
check_contains "bounds set blocked by lock" "ERROR:" "$OUTPUT"
check_contains "bounds set lock message" "is locked" "$OUTPUT"

# Bounds get works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway --bounds 2>&1)
check "bounds get on locked env" "api-gateway: bounds [1..2]" "$OUTPUT"

bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Clean up ===
rm -rf /app/.pipeline/locks /app/.pipeline/replicas /app/.pipeline/bounds

# ================================================================
# === Round 8: Service health tracking ===
# ================================================================
echo ""
echo "================================================================"
echo "=== Round 8: Service health tracking ==="
echo "================================================================"

# Clean up health state
rm -rf /app/.pipeline/health

# Ensure we have deployed services
rm -rf /app/.pipeline/state /app/.pipeline/deploys /app/.pipeline/events /app/.pipeline/replicas
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service user-service > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service order-service > /dev/null 2>&1

# === Testing health set ===
echo ""
echo "=== Testing health set ==="

OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set unhealthy 2>&1)
check_contains "health set output" "HEALTH staging/api-gateway set to unhealthy" "$OUTPUT"
check_contains "health set shows previous" "(was healthy)" "$OUTPUT"

# Set again — previous should be unhealthy
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set degraded 2>&1)
check_contains "health set degraded" "HEALTH staging/api-gateway set to degraded" "$OUTPUT"
check_contains "health set degraded previous" "(was unhealthy)" "$OUTPUT"

# Set back to healthy
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set healthy 2>&1)
check_contains "health set healthy" "set to healthy" "$OUTPUT"
check_contains "health set healthy previous" "(was degraded)" "$OUTPUT"

# === Testing health set validation ===
echo ""
echo "=== Testing health set validation ==="

OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set invalid 2>&1)
check_contains "health set invalid state" "ERROR: invalid health state" "$OUTPUT"
check_contains "health set invalid state msg" "must be healthy, unhealthy, or degraded" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh health nonexistent api-gateway set unhealthy 2>&1)
check_contains "health set unknown env" "ERROR: unknown environment" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh health staging nonexistent set unhealthy 2>&1)
check_contains "health set unknown service" "ERROR: unknown service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh health staging analytics-service set unhealthy 2>&1)
check_contains "health set undeployed" "ERROR:" "$OUTPUT"
check_contains "health set undeployed msg" "is not deployed" "$OUTPUT"

# === Testing health get ===
echo ""
echo "=== Testing health get ==="

# Default health (never set) should be healthy
OUTPUT=$(bash /app/pipeline.sh health staging user-service 2>&1)
check "health get default" "user-service: healthy" "$OUTPUT"

# After setting to unhealthy
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "health get after set" "api-gateway: unhealthy" "$OUTPUT"

# Get for undeployed service
OUTPUT=$(bash /app/pipeline.sh health staging analytics-service 2>&1)
check_contains "health get undeployed" "ERROR:" "$OUTPUT"
check_contains "health get undeployed msg" "is not deployed" "$OUTPUT"

# Get for unknown env
OUTPUT=$(bash /app/pipeline.sh health nonexistent api-gateway 2>&1)
check_contains "health get unknown env" "ERROR: unknown environment" "$OUTPUT"

# === Testing health list ===
echo ""
echo "=== Testing health list ==="

OUTPUT=$(bash /app/pipeline.sh health staging 2>&1)
check_contains "health list has api-gateway" "api-gateway: unhealthy" "$OUTPUT"
check_contains "health list has user-service" "user-service: healthy" "$OUTPUT"
check_contains "health list has order-service" "order-service: healthy" "$OUTPUT"

# Verify alphabetical order
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check_contains "health list alphabetical" "api-gateway" "$FIRST_LINE"

# Unknown environment for list
OUTPUT=$(bash /app/pipeline.sh health nonexistent 2>&1)
check_contains "health list unknown env" "ERROR: unknown environment" "$OUTPUT"

# === Testing health filter ===
echo ""
echo "=== Testing health filter ==="

OUTPUT=$(bash /app/pipeline.sh health staging --filter unhealthy 2>&1)
check_contains "health filter unhealthy" "api-gateway: unhealthy" "$OUTPUT"
check_not_contains "health filter excludes healthy" "user-service" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh health staging --filter healthy 2>&1)
check_contains "health filter healthy has user-service" "user-service: healthy" "$OUTPUT"
check_contains "health filter healthy has order-service" "order-service: healthy" "$OUTPUT"
check_not_contains "health filter healthy excludes unhealthy" "api-gateway" "$OUTPUT"

# Filter with no matches
bash /app/pipeline.sh health staging api-gateway set healthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging --filter degraded 2>&1)
check "health filter no matches" "" "$OUTPUT"

# Filter invalid state
OUTPUT=$(bash /app/pipeline.sh health staging --filter invalid 2>&1)
check_contains "health filter invalid state" "ERROR: invalid health state" "$OUTPUT"

# Filter unknown env
OUTPUT=$(bash /app/pipeline.sh health nonexistent --filter healthy 2>&1)
check_contains "health filter unknown env" "ERROR: unknown environment" "$OUTPUT"

# === Testing health history events ===
echo ""
echo "=== Testing health history events ==="

rm -f /app/.pipeline/events/staging.jsonl
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history shows HEALTH" "HEALTH" "$OUTPUT"
check_contains "history HEALTH has service" "api-gateway" "$OUTPUT"
check_contains "history HEALTH has transition" "healthy -> unhealthy" "$OUTPUT"

# Check HEALTH event format
HEALTH_LINE=$(echo "$OUTPUT" | grep "HEALTH")
TOTAL=$((TOTAL + 1))
if echo "$HEALTH_LINE" | grep -qP '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z HEALTH api-gateway healthy -> unhealthy$'; then
    echo "PASS: HEALTH event format correct"
    PASS=$((PASS + 1))
else
    echo "FAIL: HEALTH event format correct"
    echo "  Expected format: <ISO8601> HEALTH api-gateway healthy -> unhealthy"
    echo "  Actual: $HEALTH_LINE"
    FAIL=$((FAIL + 1))
fi

# Second transition
bash /app/pipeline.sh health staging api-gateway set degraded > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history HEALTH second transition" "unhealthy -> degraded" "$OUTPUT"

# === Testing status shows health state ===
echo ""
echo "=== Testing status shows health state ==="

bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status shows UNHEALTHY" "[UNHEALTHY]" "$OUTPUT"
check_contains "status shows HEALTHY" "[HEALTHY]" "$OUTPUT"

# Verify health appears after replicas
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q "replicas\] \[UNHEALTHY\]"; then
    echo "PASS: status health after replicas"
    PASS=$((PASS + 1))
else
    echo "FAIL: status health after replicas"
    echo "  Expected: ...replicas] [UNHEALTHY]"
    echo "  Actual: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

# === Testing deploy resets health ===
echo ""
echo "=== Testing deploy resets health ==="

bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "pre-deploy health" "api-gateway: unhealthy" "$OUTPUT"

sleep 1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "deploy resets health to healthy" "api-gateway: healthy" "$OUTPUT"

# === Testing rollback resets health ===
echo ""
echo "=== Testing rollback resets health ==="

bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "pre-rollback health" "api-gateway: unhealthy" "$OUTPUT"

sleep 1
bash /app/pipeline.sh rollback staging api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "rollback resets health to healthy" "api-gateway: healthy" "$OUTPUT"

# === Testing scale-up blocked on unhealthy ===
echo ""
echo "=== Testing scale-up blocked on unhealthy ==="

# Reset state
rm -rf /app/.pipeline/replicas /app/.pipeline/health
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1

bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

# Scale up should fail
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale up unhealthy blocked" "ERROR: cannot scale up unhealthy service" "$OUTPUT"
check_contains "scale up unhealthy msg" "api-gateway" "$OUTPUT"

# Scale to same count (1) should succeed
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 1 2>&1)
check_contains "scale same on unhealthy ok" "SCALED staging/api-gateway to 1 replicas" "$OUTPUT"

# Scale down from 2 to 1 on unhealthy should work
bash /app/pipeline.sh health staging api-gateway set healthy > /dev/null 2>&1
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 1 2>&1)
check_contains "scale down on unhealthy ok" "SCALED staging/api-gateway to 1 replicas" "$OUTPUT"

# Scale up on degraded should work (only unhealthy blocks)
bash /app/pipeline.sh health staging api-gateway set degraded > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale up on degraded ok" "SCALED staging/api-gateway to 2 replicas" "$OUTPUT"

# === Testing scale --all with unhealthy ===
echo ""
echo "=== Testing scale --all with unhealthy ==="

rm -rf /app/.pipeline/replicas /app/.pipeline/health
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

# --all should fail because api-gateway is unhealthy and would scale up
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all unhealthy blocked" "ERROR: cannot scale up unhealthy service" "$OUTPUT"
check_contains "scale --all unhealthy msg" "api-gateway" "$OUTPUT"

# Verify atomic: other services should not have been scaled
OUTPUT=$(bash /app/pipeline.sh scale staging user-service 2>&1)
check "scale --all atomic no partial" "user-service: 1 replicas" "$OUTPUT"

# --all to same count should work (no scale-up)
OUTPUT=$(bash /app/pipeline.sh scale staging --all 1 2>&1)
check_contains "scale --all same count ok" "Scaled" "$OUTPUT"

# Fix health and scale --all should work
bash /app/pipeline.sh health staging api-gateway set healthy > /dev/null 2>&1
rm -rf /app/.pipeline/replicas
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all after health fix" "Scaled 3 services to 2 replicas" "$OUTPUT"

# === Testing promote blocked on unhealthy source ===
echo ""
echo "=== Testing promote blocked on unhealthy ==="

rm -rf /app/.pipeline/health
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

sleep 1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service api-gateway 2>&1)
check_contains "promote unhealthy blocked" "ERROR: cannot promote unhealthy service" "$OUTPUT"
check_contains "promote unhealthy msg" "api-gateway" "$OUTPUT"
check_contains "promote unhealthy source" "from staging" "$OUTPUT"

# Promote degraded should work
bash /app/pipeline.sh health staging api-gateway set degraded > /dev/null 2>&1
sleep 1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service api-gateway --force 2>&1)
check_contains "promote degraded ok" "PROMOTE" "$OUTPUT"
check_not_contains "promote degraded no error" "ERROR: cannot promote" "$OUTPUT"

# After promote, target health should be healthy
OUTPUT=$(bash /app/pipeline.sh health production api-gateway 2>&1)
check "promote target health is healthy" "api-gateway: healthy" "$OUTPUT"

# Source health unchanged
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "promote source health unchanged" "api-gateway: degraded" "$OUTPUT"

# === Testing health lock enforcement ===
echo ""
echo "=== Testing health lock enforcement ==="

bash /app/pipeline.sh lock staging --reason "health freeze" > /dev/null 2>&1

# Health set blocked
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set healthy 2>&1)
check_contains "health set blocked by lock" "ERROR:" "$OUTPUT"
check_contains "health set lock message" "is locked" "$OUTPUT"

# Health get works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "health get on locked env" "api-gateway: degraded" "$OUTPUT"

# Health list works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh health staging 2>&1)
check_contains "health list on locked env" "api-gateway:" "$OUTPUT"

# Health filter works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh health staging --filter degraded 2>&1)
check_contains "health filter on locked env" "api-gateway: degraded" "$OUTPUT"

bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing health persists ===
echo ""
echo "=== Testing health persists ==="

rm -rf /app/.pipeline/health
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

# Verify it persists after other operations
bash /app/pipeline.sh scale staging user-service 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "health persists after scale" "api-gateway: unhealthy" "$OUTPUT"

# === Testing health state_snapshot reset on deploy ===
echo ""
echo "=== Testing health state_snapshot interactions ==="

rm -rf /app/.pipeline/health /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/locks

# Ensure all services deployed
bash /app/pipeline.sh deploy staging > /dev/null 2>&1
sleep 1

# Set health to unhealthy
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "pre-deploy health is unhealthy" "api-gateway: unhealthy" "$OUTPUT"

# Redeploy same service — state changes, health should reset to healthy
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway 2>&1)
check "deploy resets health to healthy" "api-gateway: healthy" "$OUTPUT"

# Health set to same value - still records (was <same>)
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh health staging api-gateway set unhealthy 2>&1)
check_contains "health set same state" "was unhealthy" "$OUTPUT"

# === Testing health with scale --all mixed states ===
echo ""
echo "=== Testing health scale --all edge cases ==="

rm -rf /app/.pipeline/health /app/.pipeline/replicas /app/.pipeline/bounds

# Deploy all services fresh
bash /app/pipeline.sh deploy staging > /dev/null 2>&1

# Scale api-gateway to 2 first (while healthy), then set unhealthy
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1

# Scale --all to 2 (api-gateway already at 2, so not scaling up — should be OK)
OUTPUT=$(bash /app/pipeline.sh scale staging --all 2 2>&1)
check_contains "scale --all same count unhealthy ok" "SCALE" "$OUTPUT"
check_not_contains "scale --all same count no error" "ERROR: cannot scale" "$OUTPUT"

# Scale --all down to 1 (api-gateway going down from 2 to 1 — should be OK even unhealthy)
OUTPUT=$(bash /app/pipeline.sh scale staging --all 1 2>&1)
check_contains "scale --all down unhealthy ok" "SCALE" "$OUTPUT"
check_not_contains "scale --all down no error" "ERROR: cannot scale" "$OUTPUT"

# === Testing promote health: multiple services ===
echo ""
echo "=== Testing promote health edge cases ==="

rm -rf /app/.pipeline/health /app/.pipeline/replicas

# Deploy all to both envs
bash /app/pipeline.sh deploy staging > /dev/null 2>&1
bash /app/pipeline.sh deploy production > /dev/null 2>&1

# Set one service degraded in source — promote should succeed
bash /app/pipeline.sh health staging order-service set degraded > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service order-service --force 2>&1)
check_contains "promote degraded source ok" "PROMOTE" "$OUTPUT"
check_not_contains "promote degraded source no error" "ERROR: cannot promote" "$OUTPUT"

# Set service unhealthy in source — promote should fail
bash /app/pipeline.sh health staging user-service set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service user-service --force 2>&1)
check_contains "promote unhealthy source blocked" "ERROR: cannot promote unhealthy" "$OUTPUT"
check_contains "promote unhealthy source svc name" "user-service" "$OUTPUT"

# Fix health, promote should work
bash /app/pipeline.sh health staging user-service set healthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service user-service --force 2>&1)
check_contains "promote after health fix" "PROMOTE" "$OUTPUT"

# Target health state doesn't affect promote
bash /app/pipeline.sh health production order-service set unhealthy > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh promote staging production --service order-service --force 2>&1)
check_contains "promote despite unhealthy target" "PROMOTE" "$OUTPUT"
check_not_contains "promote unhealthy target no error" "ERROR: cannot promote" "$OUTPUT"

# === Testing health history: multiple transitions ===
echo ""
echo "=== Testing health history transitions ==="

rm -rf /app/.pipeline/events /app/.pipeline/health

bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh health staging api-gateway set degraded > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh health staging api-gateway set healthy > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
# History shows in reverse chronological — most recent first
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check_contains "history first is latest transition" "healthy" "$FIRST_LINE"

# Count HEALTH events (should be 3)
HEALTH_COUNT=$(echo "$OUTPUT" | grep -c "HEALTH")
if [ "$HEALTH_COUNT" -eq 3 ]; then
    echo "PASS: history has 3 health events"
    PASS=$((PASS + 1))
else
    echo "FAIL: history has 3 health events"
    echo "  Expected: 3"
    echo "  Actual:   $HEALTH_COUNT"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))

# === Testing health filter: exact matches only ===
echo ""
echo "=== Testing health filter exact match ==="

rm -rf /app/.pipeline/health
bash /app/pipeline.sh deploy staging > /dev/null 2>&1
bash /app/pipeline.sh health staging api-gateway set unhealthy > /dev/null 2>&1
bash /app/pipeline.sh health staging user-service set degraded > /dev/null 2>&1
bash /app/pipeline.sh health staging order-service set unhealthy > /dev/null 2>&1

# Filter for unhealthy — should show api-gateway and order-service but NOT user-service
OUTPUT=$(bash /app/pipeline.sh health staging --filter unhealthy 2>&1)
check_contains "filter unhealthy has api-gateway" "api-gateway: unhealthy" "$OUTPUT"
check_contains "filter unhealthy has order-service" "order-service: unhealthy" "$OUTPUT"
check_not_contains "filter unhealthy excludes degraded" "user-service" "$OUTPUT"

# Filter for degraded — should show only user-service
OUTPUT=$(bash /app/pipeline.sh health staging --filter degraded 2>&1)
check_contains "filter degraded has user-service" "user-service: degraded" "$OUTPUT"
check_not_contains "filter degraded excludes unhealthy" "api-gateway" "$OUTPUT"

# Filter for healthy — should show notification-service and analytics-service
OUTPUT=$(bash /app/pipeline.sh health staging --filter healthy 2>&1)
check_contains "filter healthy has notification-service" "notification-service: healthy" "$OUTPUT"
check_contains "filter healthy has analytics-service" "analytics-service: healthy" "$OUTPUT"
check_not_contains "filter healthy excludes unhealthy" "api-gateway" "$OUTPUT"
check_not_contains "filter healthy excludes degraded" "user-service" "$OUTPUT"

# === Clean up ===
rm -rf /app/.pipeline/locks /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health

# ================================================================
# === Round 9: Resource quotas ===
# ================================================================
echo ""
echo "================================================================"
echo "=== Round 9: Resource quotas ==="
echo "================================================================"

# Full clean state for quota testing
rm -rf /app/.pipeline/quotas /app/.pipeline/state /app/.pipeline/replicas /app/.pipeline/events /app/.pipeline/locks /app/.pipeline/health /app/.pipeline/bounds

# Deploy exactly 2 services to staging for controlled testing
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service user-service > /dev/null 2>&1

# === Testing quota set ===
echo ""
echo "=== Testing quota set ==="

OUTPUT=$(bash /app/pipeline.sh quota staging set max_services 5 2>&1)
check "quota set max_services" "QUOTA staging: max_services=5" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh quota staging set max_total_replicas 10 2>&1)
check "quota set max_total_replicas" "QUOTA staging: max_total_replicas=10" "$OUTPUT"

# Overwrite existing quota
OUTPUT=$(bash /app/pipeline.sh quota staging set max_services 3 2>&1)
check "quota set overwrite" "QUOTA staging: max_services=3" "$OUTPUT"

# === Testing quota set validation ===
echo ""
echo "=== Testing quota set validation ==="

# Unknown environment
OUTPUT=$(bash /app/pipeline.sh quota nonexistent set max_services 5 2>&1)
check "quota set unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# Unknown resource
OUTPUT=$(bash /app/pipeline.sh quota staging set bad_resource 5 2>&1)
check_contains "quota set unknown resource" "ERROR: unknown quota resource 'bad_resource'" "$OUTPUT"

# Invalid limit (zero)
OUTPUT=$(bash /app/pipeline.sh quota staging set max_services 0 2>&1)
check "quota set invalid limit zero" "ERROR: invalid quota limit '0'" "$OUTPUT"

# Invalid limit (negative)
OUTPUT=$(bash /app/pipeline.sh quota staging set max_services -1 2>&1)
check "quota set invalid limit negative" "ERROR: invalid quota limit '-1'" "$OUTPUT"

# Invalid limit (non-numeric)
OUTPUT=$(bash /app/pipeline.sh quota staging set max_services abc 2>&1)
check "quota set invalid limit non-numeric" "ERROR: invalid quota limit 'abc'" "$OUTPUT"

# === Testing quota get ===
echo ""
echo "=== Testing quota get ==="

OUTPUT=$(bash /app/pipeline.sh quota staging get max_services 2>&1)
check_contains "quota get max_services limit" "max_services: 3" "$OUTPUT"
check_contains "quota get max_services current" "(current:" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh quota staging get max_total_replicas 2>&1)
check_contains "quota get max_total_replicas limit" "max_total_replicas: 10" "$OUTPUT"
check_contains "quota get max_total_replicas current" "(current:" "$OUTPUT"

# Get unset quota
rm -rf /app/.pipeline/quotas
OUTPUT=$(bash /app/pipeline.sh quota staging get max_services 2>&1)
check_contains "quota get not set" "not set" "$OUTPUT"
check_contains "quota get not set current" "(current:" "$OUTPUT"

# Restore quotas
bash /app/pipeline.sh quota staging set max_services 3 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1

# Unknown env
OUTPUT=$(bash /app/pipeline.sh quota nonexistent get max_services 2>&1)
check "quota get unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# Unknown resource
OUTPUT=$(bash /app/pipeline.sh quota staging get bad_resource 2>&1)
check_contains "quota get unknown resource" "ERROR: unknown quota resource 'bad_resource'" "$OUTPUT"

# === Testing quota list ===
echo ""
echo "=== Testing quota list ==="

OUTPUT=$(bash /app/pipeline.sh quota staging list 2>&1)
check_contains "quota list has max_services" "max_services:" "$OUTPUT"
check_contains "quota list has max_total_replicas" "max_total_replicas:" "$OUTPUT"

# List with no quotas
rm -rf /app/.pipeline/quotas
OUTPUT=$(bash /app/pipeline.sh quota staging list 2>&1)
check "quota list empty" "" "$OUTPUT"

# Restore
bash /app/pipeline.sh quota staging set max_services 3 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1

# Unknown env
OUTPUT=$(bash /app/pipeline.sh quota nonexistent list 2>&1)
check "quota list unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# === Testing quota remove ===
echo ""
echo "=== Testing quota remove ==="

OUTPUT=$(bash /app/pipeline.sh quota staging remove max_total_replicas 2>&1)
check "quota remove" "QUOTA staging: removed max_total_replicas" "$OUTPUT"

# Verify removed
OUTPUT=$(bash /app/pipeline.sh quota staging get max_total_replicas 2>&1)
check_contains "quota get after remove" "not set" "$OUTPUT"

# Remove already removed
OUTPUT=$(bash /app/pipeline.sh quota staging remove max_total_replicas 2>&1)
check "quota remove not set" "ERROR: quota 'max_total_replicas' not set in staging" "$OUTPUT"

# Unknown env
OUTPUT=$(bash /app/pipeline.sh quota nonexistent remove max_services 2>&1)
check "quota remove unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# Unknown resource
OUTPUT=$(bash /app/pipeline.sh quota staging remove bad_resource 2>&1)
check_contains "quota remove unknown resource" "ERROR: unknown quota resource 'bad_resource'" "$OUTPUT"

# Restore
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1

# === Testing quota --check ===
echo ""
echo "=== Testing quota --check ==="

OUTPUT=$(bash /app/pipeline.sh quota staging --check 2>&1)
check_contains "quota check all ok" "All quotas OK" "$OUTPUT"
check_contains "quota check max_services ok" "max_services: OK" "$OUTPUT"

# Set quota to exactly current usage (should be OK)
# We have exactly 2 services deployed (api-gateway, user-service)
bash /app/pipeline.sh quota staging set max_services 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh quota staging --check 2>&1)
check_contains "quota check at limit ok" "max_services: OK" "$OUTPUT"

# Set quota below current
bash /app/pipeline.sh quota staging set max_services 1 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh quota staging --check 2>&1)
check_contains "quota check exceeded" "max_services: EXCEEDED" "$OUTPUT"
check_contains "quota check exceeded count" "1 quota(s) exceeded" "$OUTPUT"

# Restore
bash /app/pipeline.sh quota staging set max_services 3 > /dev/null 2>&1

# No quotas set
rm -rf /app/.pipeline/quotas
OUTPUT=$(bash /app/pipeline.sh quota staging --check 2>&1)
check "quota check no quotas" "All quotas OK" "$OUTPUT"

# Restore quotas
bash /app/pipeline.sh quota staging set max_services 3 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1

# Unknown env
OUTPUT=$(bash /app/pipeline.sh quota nonexistent --check 2>&1)
check "quota check unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# === Testing deploy enforcement (max_services) ===
echo ""
echo "=== Testing deploy enforcement (max_services) ==="

# Currently 2 services deployed (api-gateway, user-service), quota is 3
# Deploy a 3rd service — should work (3 <= 3)
OUTPUT=$(bash /app/pipeline.sh deploy staging --service order-service 2>&1)
check_contains "deploy within quota" "DEPLOY" "$OUTPUT"
check_not_contains "deploy within quota no error" "would exceed max_services" "$OUTPUT"

# Now 3 services, quota is 3 — deploying a 4th should fail
OUTPUT=$(bash /app/pipeline.sh deploy staging --service notification-service 2>&1)
check_contains "deploy exceeds max_services" "ERROR: deploying notification-service would exceed max_services quota" "$OUTPUT"
check_contains "deploy exceeds max_services counts" "4/3" "$OUTPUT"

# Redeploying existing service should work (not a new service)
OUTPUT=$(bash /app/pipeline.sh deploy staging --service api-gateway 2>&1)
check_contains "redeploy existing within quota" "DEPLOY" "$OUTPUT"
check_not_contains "redeploy no quota error" "ERROR: deploying" "$OUTPUT"

# Increase quota and deploy should work
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh deploy staging --service notification-service 2>&1)
check_contains "deploy after quota increase" "DEPLOY" "$OUTPUT"

# === Testing scale enforcement (max_total_replicas) ===
echo ""
echo "=== Testing scale enforcement (max_total_replicas) ==="

# Use production for scale quota tests (max_replicas: 4 allows higher scale)
rm -rf /app/.pipeline/state/production.json /app/.pipeline/replicas/production.json /app/.pipeline/quotas
bash /app/pipeline.sh deploy production > /dev/null 2>&1

# 5 services in production, each at 1 replica = 5 total
bash /app/pipeline.sh quota production set max_total_replicas 8 > /dev/null 2>&1

# Scale one service to 4 (projected: 4 others * 1 + 4 = 8, within quota)
OUTPUT=$(bash /app/pipeline.sh scale production api-gateway 4 2>&1)
check_contains "scale within quota" "SCALE" "$OUTPUT"
check_not_contains "scale within quota no error" "ERROR: scaling" "$OUTPUT"

# Scale another to 4 (projected: 4 + remaining 3*1 + 4 = 11, exceeds 8)
OUTPUT=$(bash /app/pipeline.sh scale production user-service 4 2>&1)
check_contains "scale exceeds max_total_replicas" "ERROR: scaling user-service to 4 would exceed max_total_replicas quota" "$OUTPUT"

# Scale down should always work
OUTPUT=$(bash /app/pipeline.sh scale production api-gateway 1 2>&1)
check_contains "scale down within quota" "SCALE" "$OUTPUT"
check_not_contains "scale down no error" "ERROR:" "$OUTPUT"

# === Testing scale --all enforcement ===
echo ""
echo "=== Testing scale --all enforcement ==="

# Reset replicas for production
rm -rf /app/.pipeline/replicas/production.json

# 5 services in production, quota 8. Scale all to 2 => 5*2=10 > 8
OUTPUT=$(bash /app/pipeline.sh scale production --all 2 2>&1)
check_contains "scale all exceeds quota" "ERROR: scaling all to 2 would exceed max_total_replicas quota" "$OUTPUT"
check_contains "scale all exceeds quota counts" "10/8" "$OUTPUT"

# Scale all to 1 => 5*1=5 <= 8
OUTPUT=$(bash /app/pipeline.sh scale production --all 1 2>&1)
check_contains "scale all within quota" "SCALE" "$OUTPUT"
check_not_contains "scale all within quota no error" "ERROR: scaling" "$OUTPUT"

# Increase quota and try scale all to 2
bash /app/pipeline.sh quota production set max_total_replicas 10 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh scale production --all 2 2>&1)
check_contains "scale all after quota increase" "SCALE" "$OUTPUT"
check_not_contains "scale all after quota increase no error" "ERROR: scaling" "$OUTPUT"

# === Testing quota history events ===
echo ""
echo "=== Testing quota history events ==="

# Clear events and set fresh quotas
rm -rf /app/.pipeline/events /app/.pipeline/quotas
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh quota staging remove max_total_replicas > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check_contains "history has QUOTA_SET" "QUOTA_SET" "$OUTPUT"
check_contains "history has QUOTA_REMOVE" "QUOTA_REMOVE" "$OUTPUT"

# Check QUOTA_SET format: <timestamp> QUOTA_SET <resource>=<limit>
QUOTA_SET_LINE=$(echo "$OUTPUT" | grep "QUOTA_SET max_services" | head -1)
if [[ "$QUOTA_SET_LINE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\ QUOTA_SET\ max_services=5$ ]]; then
    echo "PASS: quota set history format"
    PASS=$((PASS + 1))
else
    echo "FAIL: quota set history format"
    echo "  Expected: <ISO8601> QUOTA_SET max_services=5"
    echo "  Actual:   $QUOTA_SET_LINE"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))

# Check QUOTA_REMOVE format: <timestamp> QUOTA_REMOVE <resource>
QUOTA_RM_LINE=$(echo "$OUTPUT" | grep "QUOTA_REMOVE" | head -1)
if [[ "$QUOTA_RM_LINE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\ QUOTA_REMOVE\ max_total_replicas$ ]]; then
    echo "PASS: quota remove history format"
    PASS=$((PASS + 1))
else
    echo "FAIL: quota remove history format"
    echo "  Expected: <ISO8601> QUOTA_REMOVE max_total_replicas"
    echo "  Actual:   $QUOTA_RM_LINE"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))

# === Testing status shows quotas ===
echo ""
echo "=== Testing status shows quotas ==="

rm -rf /app/.pipeline/quotas
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1

OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_contains "status shows quotas" "Quotas:" "$OUTPUT"
check_contains "status shows max_services quota" "max_services=5" "$OUTPUT"
check_contains "status shows max_total_replicas quota" "max_total_replicas=10" "$OUTPUT"

# Status without quotas
rm -rf /app/.pipeline/quotas
OUTPUT=$(bash /app/pipeline.sh status staging 2>&1)
check_not_contains "status no quotas line" "Quotas:" "$OUTPUT"

# === Testing quota lock enforcement ===
echo ""
echo "=== Testing quota lock enforcement ==="

bash /app/pipeline.sh lock staging --reason "quota freeze" > /dev/null 2>&1

# Quota set blocked on locked env
OUTPUT=$(bash /app/pipeline.sh quota staging set max_services 5 2>&1)
check_contains "quota set blocked by lock" "ERROR:" "$OUTPUT"
check_contains "quota set lock message" "is locked" "$OUTPUT"

# Quota remove blocked on locked env
bash /app/pipeline.sh unlock staging > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1
bash /app/pipeline.sh lock staging --reason "quota freeze" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh quota staging remove max_services 2>&1)
check_contains "quota remove blocked by lock" "ERROR:" "$OUTPUT"
check_contains "quota remove lock message" "is locked" "$OUTPUT"

# Quota get works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh quota staging get max_services 2>&1)
check_contains "quota get on locked env" "max_services:" "$OUTPUT"
check_not_contains "quota get on locked not blocked" "is locked" "$OUTPUT"

# Quota list works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh quota staging list 2>&1)
check_contains "quota list on locked env" "max_services:" "$OUTPUT"

# Quota --check works on locked env (read-only)
OUTPUT=$(bash /app/pipeline.sh quota staging --check 2>&1)
check_contains "quota check on locked env" "OK" "$OUTPUT"

bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Testing deploy enforcement without max_services quota ===
echo ""
echo "=== Testing deploy enforcement without quota ==="

rm -rf /app/.pipeline/quotas
# Redeploy an existing service without any quota — should work fine
OUTPUT=$(bash /app/pipeline.sh deploy staging --service api-gateway 2>&1)
check_contains "deploy without quota" "DEPLOY" "$OUTPUT"
check_not_contains "deploy without quota no error" "ERROR: deploying" "$OUTPUT"

# === Testing scale enforcement without max_total_replicas quota ===
echo ""
echo "=== Testing scale enforcement without quota ==="

rm -rf /app/.pipeline/quotas /app/.pipeline/replicas
# Scale within env max_replicas (staging max is 2)
OUTPUT=$(bash /app/pipeline.sh scale staging api-gateway 2 2>&1)
check_contains "scale without quota" "SCALE" "$OUTPUT"
check_not_contains "scale without quota no error" "ERROR: scaling" "$OUTPUT"

# === Clean up round 9 ===
rm -rf /app/.pipeline/locks /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health /app/.pipeline/quotas

# ==============================
# Round 10: Environment Cloning
# ==============================
echo ""
echo "=== Round 10: Environment Cloning ==="

# Full clean state for clone testing
rm -rf /app/.pipeline/state /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health /app/.pipeline/config /app/.pipeline/quotas /app/.pipeline/locks /app/.pipeline/events /app/.pipeline/snapshots

# Restore pipeline.yaml to just staging + production (in case previous tests modified it)
python3 << 'RESET_YAML'
import yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
envs = data.get("environments", {})
data["environments"] = {k: v for k, v in envs.items() if k in ("staging", "production")}
with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False)
RESET_YAML

# Deploy some services to staging and set up state
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service user-service > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service order-service > /dev/null 2>&1

# Set some replicas
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1

# Set some config
bash /app/pipeline.sh config set staging DB_HOST localhost > /dev/null 2>&1
bash /app/pipeline.sh config set staging API_KEY secret123 > /dev/null 2>&1

# Set some bounds
bash /app/pipeline.sh scale staging user-service --bounds 1 1 > /dev/null 2>&1

# Set a health state
sleep 1
bash /app/pipeline.sh health staging api-gateway set degraded > /dev/null 2>&1

# Set a quota
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1

# Create a source snapshot; clone must NOT copy snapshots
bash /app/pipeline.sh snapshot staging > /dev/null 2>&1

SOURCE_HISTORY_BEFORE=$(bash /app/pipeline.sh history staging 2>&1)

# === Basic clone ===
echo ""
echo "=== Testing basic clone ==="

OUTPUT=$(bash /app/pipeline.sh clone staging test-env 2>&1)
check_contains "clone basic output" "CLONE staging -> test-env" "$OUTPUT"
check_contains "clone service count" "3 services" "$OUTPUT"

# === Verify cloned state ===
echo ""
echo "=== Testing cloned state ==="

OUTPUT=$(bash /app/pipeline.sh status test-env 2>&1)
check_contains "clone has api-gateway" "api-gateway" "$OUTPUT"
check_contains "clone has user-service" "user-service" "$OUTPUT"
check_contains "clone has order-service" "order-service" "$OUTPUT"
check_contains "clone status copied config count" "Config: 2 variables" "$OUTPUT"
check_contains "clone status copied quota line" "Quotas: max_services=5 (3/5)" "$OUTPUT"

# === Verify cloned replicas ===
OUTPUT=$(bash /app/pipeline.sh scale test-env api-gateway 2>&1)
check_contains "clone copied replicas" "2" "$OUTPUT"

# === Verify cloned bounds ===
OUTPUT=$(bash /app/pipeline.sh scale test-env user-service --bounds 2>&1)
check "clone copied bounds" "user-service: bounds [1..1]" "$OUTPUT"

# === Verify cloned health ===
OUTPUT=$(bash /app/pipeline.sh health test-env api-gateway 2>&1)
check_contains "clone copied health" "degraded" "$OUTPUT"

# === Verify cloned config ===
OUTPUT=$(bash /app/pipeline.sh config get test-env DB_HOST 2>&1)
check_contains "clone copied config DB_HOST" "localhost" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh config get test-env API_KEY 2>&1)
check_contains "clone copied config API_KEY" "secret123" "$OUTPUT"

# === Verify cloned quotas ===
OUTPUT=$(bash /app/pipeline.sh quota test-env get max_services 2>&1)
check_contains "clone copied quota" "max_services: 5" "$OUTPUT"

# === Verify NOT copied: locks ===
OUTPUT=$(bash /app/pipeline.sh status test-env 2>&1)
check_not_contains "clone not locked" "LOCKED" "$OUTPUT"

# === Verify NOT copied: events (fresh history) ===
OUTPUT=$(bash /app/pipeline.sh history test-env 2>&1)
check_contains "clone history has CLONE event" "CLONE from staging" "$OUTPUT"
check_not_contains "clone history no DEPLOY" "DEPLOY" "$OUTPUT"
LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "clone history only one event" "1" "$LINE_COUNT"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z CLONE from staging$'; then
    echo "PASS: clone history format"
    PASS=$((PASS + 1))
else
    echo "FAIL: clone history format"
    echo "  Expected: <ISO8601> CLONE from staging"
    echo "  Actual: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

OUTPUT=$(bash /app/pipeline.sh history staging 2>&1)
check "clone does not modify source history" "$SOURCE_HISTORY_BEFORE" "$OUTPUT"

# === Verify NOT copied: snapshots ===
OUTPUT=$(bash /app/pipeline.sh snapshot --list test-env 2>&1)
check "clone does not copy snapshots" "" "$OUTPUT"

# === Verify status overview includes cloned env ===
OUTPUT=$(bash /app/pipeline.sh status 2>&1)
check_contains "status overview shows test-env" "test-env" "$OUTPUT"

# === Verify manifest update ===
TOTAL=$((TOTAL + 1))
python3 - << 'PYEOF'
import sys, yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
env = data["environments"]["test-env"]
src = data["environments"]["staging"]
ok = (
    env["deploy_target"] == "/deployments/test-env"
    and env["health_check_port"] == src["health_check_port"]
    and env["max_replicas"] == src["max_replicas"]
)
sys.exit(0 if ok else 1)
PYEOF
if [ $? -eq 0 ]; then
    echo "PASS: clone manifest default entry"
    PASS=$((PASS + 1))
else
    echo "FAIL: clone manifest default entry"
    python3 - << 'PYEOF'
import yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
print(data["environments"]["test-env"])
print(data["environments"]["staging"])
PYEOF
    FAIL=$((FAIL + 1))
fi

# === Clone with --max-replicas ===
echo ""
echo "=== Testing clone with --max-replicas ==="

OUTPUT=$(bash /app/pipeline.sh clone staging custom-env --max-replicas 6 2>&1)
check_contains "clone with max-replicas" "CLONE staging -> custom-env" "$OUTPUT"
check_contains "clone with max-replicas count" "3 services" "$OUTPUT"

# Verify max_replicas is 6 by trying to scale to 6
OUTPUT=$(bash /app/pipeline.sh scale custom-env api-gateway 6 2>&1)
check_contains "clone custom max-replicas scale" "SCALE" "$OUTPUT"
check_not_contains "clone custom max-replicas no error" "ERROR:" "$OUTPUT"

TOTAL=$((TOTAL + 1))
python3 - << 'PYEOF'
import sys, yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
env = data["environments"]["custom-env"]
src = data["environments"]["staging"]
ok = (
    env["deploy_target"] == "/deployments/custom-env"
    and env["health_check_port"] == src["health_check_port"]
    and env["max_replicas"] == 6
)
sys.exit(0 if ok else 1)
PYEOF
if [ $? -eq 0 ]; then
    echo "PASS: clone manifest custom entry"
    PASS=$((PASS + 1))
else
    echo "FAIL: clone manifest custom entry"
    python3 - << 'PYEOF'
import yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
print(data["environments"]["custom-env"])
print(data["environments"]["staging"])
PYEOF
    FAIL=$((FAIL + 1))
fi

# === Clone without --max-replicas (uses source) ===
# staging has max_replicas=2, so cloned env should also have 2
OUTPUT=$(bash /app/pipeline.sh scale test-env api-gateway 2 2>&1)
check_contains "clone default max-replicas within" "SCALE" "$OUTPUT"

# === Error: source doesn't exist ===
echo ""
echo "=== Testing clone errors ==="

OUTPUT=$(bash /app/pipeline.sh clone nonexistent target-env 2>&1)
check_contains "clone unknown source" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

# === Error: target already exists ===
OUTPUT=$(bash /app/pipeline.sh clone staging production 2>&1)
check_contains "clone target exists" "ERROR: environment 'production' already exists" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh clone staging test-env 2>&1)
check_contains "clone target exists (cloned)" "ERROR: environment 'test-env' already exists" "$OUTPUT"

# === Error: source locked ===
bash /app/pipeline.sh lock staging --reason "maintenance" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh clone staging another-env 2>&1)
check_contains "clone source locked" "ERROR:" "$OUTPUT"
check_contains "clone source locked reason" "is locked" "$OUTPUT"
check_contains "clone source locked reason text" "maintenance" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Error: invalid --max-replicas ===
OUTPUT=$(bash /app/pipeline.sh clone staging bad-env --max-replicas 0 2>&1)
check_contains "clone invalid max-replicas 0" "ERROR: invalid max-replicas" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh clone staging bad-env --max-replicas -5 2>&1)
check_contains "clone invalid max-replicas negative" "ERROR: invalid max-replicas" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh clone staging bad-env --max-replicas abc 2>&1)
check_contains "clone invalid max-replicas non-int" "ERROR: invalid max-replicas" "$OUTPUT"

# === Validation order ===
OUTPUT=$(bash /app/pipeline.sh clone nonexistent also-nonexistent 2>&1)
check_starts_with "validation order: source first" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh clone staging production 2>&1)
check_starts_with "validation order: target second" "ERROR: environment 'production' already exists" "$OUTPUT"

bash /app/pipeline.sh lock staging --reason "validation freeze" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh clone staging validation-env --max-replicas 0 2>&1)
check_starts_with "validation order: lock before max-replicas" "ERROR: staging is locked (validation freeze)" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

# === Clone env with 0 services ===
echo ""
echo "=== Testing clone with empty env ==="

rm -rf /app/.pipeline/state/production.json
OUTPUT=$(bash /app/pipeline.sh clone production empty-clone 2>&1)
check_contains "clone empty env" "CLONE production -> empty-clone" "$OUTPUT"
check_contains "clone empty 0 services" "0 services" "$OUTPUT"

# === Cloned env is fully operational ===
echo ""
echo "=== Testing cloned env operations ==="

OUTPUT=$(bash /app/pipeline.sh deploy test-env --service notification-service 2>&1)
check_contains "deploy to cloned env" "DEPLOY" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh lock test-env --reason "test lock" 2>&1)
check_contains "lock cloned env" "LOCKED" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh unlock test-env 2>&1)
check_contains "unlock cloned env" "UNLOCKED" "$OUTPUT"

OUTPUT=$(bash /app/pipeline.sh snapshot test-env 2>&1)
check_contains "snapshot cloned env" "SNAPSHOT" "$OUTPUT"

# === Clean up round 10 ===
rm -rf /app/.pipeline/locks /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health /app/.pipeline/quotas /app/.pipeline/events /app/.pipeline/snapshots /app/.pipeline/state /app/.pipeline/config

python3 << 'RESET_YAML2'
import yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
data["environments"] = {k: v for k, v in data.get("environments", {}).items() if k in ("staging", "production")}
with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False)
RESET_YAML2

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
        echo "  Expected prefix: $prefix"
        echo "  Actual: $actual"
        FAIL=$((FAIL + 1))
    fi
}

# Round 11: Audit Report
# ==============================
echo ""
echo "=== Round 11: Audit Report ==="

rm -rf /app/.pipeline/state /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health /app/.pipeline/config /app/.pipeline/quotas /app/.pipeline/locks /app/.pipeline/events /app/.pipeline/snapshots
bash /app/pipeline.sh deploy staging --service api-gateway > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service user-service > /dev/null 2>&1
bash /app/pipeline.sh deploy staging --service order-service > /dev/null 2>&1
bash /app/pipeline.sh scale staging api-gateway 2 > /dev/null 2>&1
sleep 1
bash /app/pipeline.sh health staging user-service set degraded > /dev/null 2>&1
bash /app/pipeline.sh config set staging DB_HOST db.staging.internal > /dev/null 2>&1
bash /app/pipeline.sh config set staging API_KEY secret123 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_services 5 > /dev/null 2>&1
bash /app/pipeline.sh quota staging set max_total_replicas 10 > /dev/null 2>&1
bash /app/pipeline.sh config set staging AUDIT_TEMP keep > /dev/null 2>&1
bash /app/pipeline.sh config delete staging AUDIT_TEMP > /dev/null 2>&1
bash /app/pipeline.sh health staging api-gateway set healthy > /dev/null 2>&1

echo ""
echo "=== Testing full audit report ==="
STATUS_BEFORE=$(bash /app/pipeline.sh status staging 2>&1)
HISTORY_BEFORE=$(bash /app/pipeline.sh history staging 2>&1)
OUTPUT=$(bash /app/pipeline.sh audit staging 2>&1)
check_contains "audit header" "=== Audit Report: staging ===" "$OUTPUT"
check_contains "audit footer" "=== End Audit Report ===" "$OUTPUT"
SECTION_HEADERS=$(echo "$OUTPUT" | grep '^--- ')
EXPECTED_SECTION_HEADERS=$'--- Deployment Summary ---\n--- Replica Summary ---\n--- Health Summary ---\n--- Quota Status ---\n--- Config Variables ---\n--- Lock Status ---\n--- Recent Activity ---'
check "audit section order" "$EXPECTED_SECTION_HEADERS" "$SECTION_HEADERS"
DEPLOYMENT_LINES=$(echo "$OUTPUT" | awk '/^--- Deployment Summary ---/{flag=1;next}/^--- /{flag=0}flag')
REPLICA_LINES=$(echo "$OUTPUT" | awk '/^--- Replica Summary ---/{flag=1;next}/^--- /{flag=0}flag')
HEALTH_LINES=$(echo "$OUTPUT" | awk '/^--- Health Summary ---/{flag=1;next}/^--- /{flag=0}flag')
QUOTA_LINES=$(echo "$OUTPUT" | awk '/^--- Quota Status ---/{flag=1;next}/^--- /{flag=0}flag')
CONFIG_LINES=$(echo "$OUTPUT" | awk '/^--- Config Variables ---/{flag=1;next}/^--- /{flag=0}flag')
LOCK_LINES=$(echo "$OUTPUT" | awk '/^--- Lock Status ---/{flag=1;next}/^--- /{flag=0}flag')
ACTIVITY_LINES=$(echo "$OUTPUT" | awk '/^--- Recent Activity ---/{flag=1;next}/^=== End Audit Report ===$/{flag=0}flag')
check_starts_with "audit deployment first" "  api-gateway:" "$(echo "$DEPLOYMENT_LINES" | sed -n '1p')"
check_starts_with "audit deployment second" "  order-service:" "$(echo "$DEPLOYMENT_LINES" | sed -n '2p')"
check_starts_with "audit deployment third" "  user-service:" "$(echo "$DEPLOYMENT_LINES" | sed -n '3p')"
check "audit replica first" "  api-gateway: 2 replicas" "$(echo "$REPLICA_LINES" | sed -n '1p')"
check "audit replica second" "  order-service: 1 replicas" "$(echo "$REPLICA_LINES" | sed -n '2p')"
check "audit replica third" "  user-service: 1 replicas" "$(echo "$REPLICA_LINES" | sed -n '3p')"
check "audit health first" "  api-gateway: healthy" "$(echo "$HEALTH_LINES" | sed -n '1p')"
check "audit health second" "  order-service: healthy" "$(echo "$HEALTH_LINES" | sed -n '2p')"
check "audit health third" "  user-service: degraded" "$(echo "$HEALTH_LINES" | sed -n '3p')"
check "audit quota first" "  max_services: 5 (current: 3) [OK]" "$(echo "$QUOTA_LINES" | sed -n '1p')"
check "audit quota second" "  max_total_replicas: 10 (current: 4) [OK]" "$(echo "$QUOTA_LINES" | sed -n '2p')"
check "audit config first" "  API_KEY" "$(echo "$CONFIG_LINES" | sed -n '1p')"
check "audit config second" "  DB_HOST" "$(echo "$CONFIG_LINES" | sed -n '2p')"
check "audit lock line" "  Unlocked" "$(echo "$LOCK_LINES" | sed -n '1p')"
EXPECTED_ACTIVITY_LINES=$(bash /app/pipeline.sh history staging --limit 10 2>&1 | sed 's/^/  /')
check "audit activity matches history last 10" "$EXPECTED_ACTIVITY_LINES" "$ACTIVITY_LINES"
ACTIVITY_COUNT=$(echo "$ACTIVITY_LINES" | wc -l)
check "audit activity limited to 10" "10" "$ACTIVITY_COUNT"
STATUS_AFTER=$(bash /app/pipeline.sh status staging 2>&1)
HISTORY_AFTER=$(bash /app/pipeline.sh history staging 2>&1)
check "audit does not change status output" "$STATUS_BEFORE" "$STATUS_AFTER"
check "audit does not write events" "$HISTORY_BEFORE" "$HISTORY_AFTER"

echo ""
echo "=== Testing audit on locked env ==="
bash /app/pipeline.sh lock staging --reason "audit test" > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh audit staging 2>&1)
check_contains "audit locked env works" "=== Audit Report: staging ===" "$OUTPUT"
check_contains "audit shows locked" "  Locked: audit test" "$OUTPUT"
bash /app/pipeline.sh unlock staging > /dev/null 2>&1

echo ""
echo "=== Testing audit --section ==="
OUTPUT=$(bash /app/pipeline.sh audit staging --section deployment 2>&1)
check_contains "section deployment header" "=== Audit Report: staging ===" "$OUTPUT"
check_contains "section deployment title" "--- Deployment Summary ---" "$OUTPUT"
check_contains "section deployment content" "api-gateway:" "$OUTPUT"
check_contains "section deployment footer" "=== End Audit Report ===" "$OUTPUT"
check_not_contains "section deployment no replicas" "--- Replica Summary ---" "$OUTPUT"
check_not_contains "section deployment no health" "--- Health Summary ---" "$OUTPUT"
SECTION_LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "section deployment line count" "6" "$SECTION_LINE_COUNT"
OUTPUT=$(bash /app/pipeline.sh audit staging --section lock 2>&1)
check_contains "section lock shows unlocked" "  Unlocked" "$OUTPUT"
check_not_contains "section lock no deployment" "--- Deployment Summary ---" "$OUTPUT"
SECTION_LINE_COUNT=$(echo "$OUTPUT" | wc -l)
check "section lock line count" "4" "$SECTION_LINE_COUNT"
OUTPUT=$(bash /app/pipeline.sh audit staging --section quotas 2>&1)
check_contains "section quotas first" "  max_services: 5 (current: 3) [OK]" "$OUTPUT"
check_contains "section quotas second" "  max_total_replicas: 10 (current: 4) [OK]" "$OUTPUT"

echo ""
echo "=== Testing audit --json ==="
OUTPUT=$(bash /app/pipeline.sh audit staging --json 2>&1)
echo "$OUTPUT" | python3 -c "import json,sys; json.load(sys.stdin)" 2>/dev/null
JSON_VALID=$?
TOTAL=$((TOTAL + 1))
if [ "$JSON_VALID" -eq 0 ]; then
    echo "PASS: audit json valid"
    PASS=$((PASS + 1))
else
    echo "FAIL: audit json valid"
    echo "  Expected valid JSON"
    echo "  Actual: $OUTPUT"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))
JSON_HISTORY_EXPECTED=$(bash /app/pipeline.sh history staging --limit 10 2>&1)
if JSON_OUTPUT="$OUTPUT" JSON_HISTORY_EXPECTED="$JSON_HISTORY_EXPECTED" python3 - << 'PYEOF'
import json, os
obj = json.loads(os.environ["JSON_OUTPUT"])
history_lines = [line for line in os.environ["JSON_HISTORY_EXPECTED"].splitlines() if line]
assert obj["environment"] == "staging"
assert list(obj["deployment"].keys()) == ["api-gateway", "order-service", "user-service"]
assert list(obj["replicas"].keys()) == ["api-gateway", "order-service", "user-service"]
assert list(obj["health"].keys()) == ["api-gateway", "order-service", "user-service"]
assert list(obj["quotas"].keys()) == ["max_services", "max_total_replicas"]
assert obj["replicas"] == {"api-gateway": 2, "order-service": 1, "user-service": 1}
assert obj["health"] == {"api-gateway": "healthy", "order-service": "healthy", "user-service": "degraded"}
assert obj["quotas"]["max_services"] == {"limit": 5, "current": 3, "status": "OK"}
assert obj["quotas"]["max_total_replicas"] == {"limit": 10, "current": 4, "status": "OK"}
assert obj["config"] == ["API_KEY", "DB_HOST"]
assert obj["lock"] == {"locked": False, "reason": None}
assert len(obj["activity"]) == 10
parsed_history = []
for line in history_lines:
    parts = line.split(" ", 2)
    parsed_history.append({"timestamp": parts[0], "action": parts[1], "details": parts[2] if len(parts) > 2 else ""})
assert obj["activity"] == parsed_history
PYEOF
then
    echo "PASS: audit json structure and values"
    PASS=$((PASS + 1))
else
    echo "FAIL: audit json structure and values"
    echo "  Output: $OUTPUT"
    FAIL=$((FAIL + 1))
fi

echo ""
echo "=== Testing audit errors ==="
OUTPUT=$(bash /app/pipeline.sh audit nonexistent 2>&1)
check_contains "audit unknown env" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh audit staging --section badname 2>&1)
check_contains "audit unknown section" "ERROR: unknown section 'badname'" "$OUTPUT"
check_contains "audit unknown section valid list" "valid: deployment, replicas, health, quotas, config, lock, activity" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh audit staging --json --section deployment 2>&1)
check_contains "audit json+section error" "ERROR: --json and --section cannot be combined" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh audit nonexistent --section badname 2>&1)
check_starts_with "validation order env before section" "ERROR: unknown environment 'nonexistent'" "$OUTPUT"
OUTPUT=$(bash /app/pipeline.sh audit staging --section badname --json 2>&1)
check_starts_with "validation order section before combined" "ERROR: unknown section 'badname'" "$OUTPUT"

echo ""
echo "=== Testing audit empty env ==="
rm -rf /app/.pipeline/state/production.json /app/.pipeline/replicas/production.json /app/.pipeline/health/production.json /app/.pipeline/config/production.json /app/.pipeline/quotas/production.json /app/.pipeline/events/production.jsonl
OUTPUT=$(bash /app/pipeline.sh audit production 2>&1)
check_contains "audit empty deployment" "  (no services deployed)" "$OUTPUT"
check_contains "audit empty replicas" "  (no services deployed)" "$OUTPUT"
check_contains "audit empty health" "  (no services deployed)" "$OUTPUT"
check_contains "audit empty quotas" "  (no quotas set)" "$OUTPUT"
check_contains "audit empty config" "  (no config variables)" "$OUTPUT"
check_contains "audit empty lock" "  Unlocked" "$OUTPUT"
check_contains "audit empty activity" "  (no events)" "$OUTPUT"

echo ""
echo "=== Testing audit quota exceeded ==="
bash /app/pipeline.sh quota staging set max_services 2 > /dev/null 2>&1
OUTPUT=$(bash /app/pipeline.sh audit staging --section quotas 2>&1)
check_contains "audit quota exceeded" "  max_services: 2 (current: 3) [EXCEEDED]" "$OUTPUT"

rm -rf /app/.pipeline/locks /app/.pipeline/replicas /app/.pipeline/bounds /app/.pipeline/health /app/.pipeline/quotas /app/.pipeline/events /app/.pipeline/snapshots /app/.pipeline/state /app/.pipeline/config
python3 << 'RESET_YAML3'
import yaml
with open("/app/pipeline.yaml") as f:
    data = yaml.safe_load(f)
data["environments"] = {k: v for k, v in data.get("environments", {}).items() if k in ("staging", "production")}
with open("/app/pipeline.yaml", "w") as f:
    yaml.dump(data, f, default_flow_style=False)
RESET_YAML3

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
