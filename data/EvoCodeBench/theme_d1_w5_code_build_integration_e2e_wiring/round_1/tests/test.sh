#!/bin/bash
# Test script for buildctl - Build Pipeline Orchestrator (Round 1)

PASS=0
FAIL=0
TOTAL=0

BUILDCTL="/app/buildctl"

check() {
    local test_name="$1"
    shift
    TOTAL=$((TOTAL + 1))
    if "$@" > /dev/null 2>&1; then
        PASS=$((PASS + 1))
        echo "  PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL: $test_name"
    fi
}

check_eq() {
    local test_name="$1"
    local actual="$2"
    local expected="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$actual" = "$expected" ]; then
        PASS=$((PASS + 1))
        echo "  PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL: $test_name (expected='$expected', got='$actual')"
    fi
}

check_contains() {
    local test_name="$1"
    local haystack="$2"
    local needle="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$haystack" | grep -qF "$needle"; then
        PASS=$((PASS + 1))
        echo "  PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL: $test_name (output does not contain '$needle')"
    fi
}

check_exit() {
    local test_name="$1"
    local actual="$2"
    local expected="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$actual" -eq "$expected" ]; then
        PASS=$((PASS + 1))
        echo "  PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL: $test_name (expected exit=$expected, got exit=$actual)"
    fi
}

mkdir -p /logs/verifier

# ========================================
# Build the binary first
# ========================================
echo "=== Building buildctl ==="
cd /app
BUILD_OUTPUT=$(go build -o buildctl . 2>&1)
BUILD_EXIT=$?
if [ $BUILD_EXIT -ne 0 ]; then
    echo "FATAL: Failed to build buildctl"
    echo "$BUILD_OUTPUT"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi
echo "Build successful."

# ========================================
# Test 1: Basic build with simple pipeline
# ========================================
echo ""
echo "=== Test 1: Basic build ==="
T1=$(mktemp -d)
mkdir -p "$T1/src"
echo "hello world" > "$T1/src/input.txt"

cat > "$T1/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "basic-test"

[[targets]]
name = "process"
command = "cat src/input.txt | tr 'a-z' 'A-Z' > output.txt"
inputs = ["src/input.txt"]
outputs = ["output.txt"]
dependencies = []
TOMLEOF

OUT1=$($BUILDCTL build --config "$T1/pipeline.toml" 2>/dev/null)
EXIT1=$?

check_exit "basic build exits 0" "$EXIT1" 0
PIPELINE_NAME=$(echo "$OUT1" | jq -r '.pipeline' 2>/dev/null)
check_eq "pipeline name is basic-test" "$PIPELINE_NAME" "basic-test"
TARGET_COUNT=$(echo "$OUT1" | jq '.targets | length' 2>/dev/null)
check_eq "one target in report" "$TARGET_COUNT" "1"
TARGET_STATUS=$(echo "$OUT1" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target status is built" "$TARGET_STATUS" "built"
SUMMARY_TOTAL=$(echo "$OUT1" | jq '.summary.total' 2>/dev/null)
check_eq "summary total=1" "$SUMMARY_TOTAL" "1"
SUMMARY_BUILT=$(echo "$OUT1" | jq '.summary.built' 2>/dev/null)
check_eq "summary built=1" "$SUMMARY_BUILT" "1"
check_eq "output file content correct" "$(cat "$T1/output.txt" 2>/dev/null)" "HELLO WORLD"
CACHE_KEY=$(echo "$OUT1" | jq -r '.targets[0].cache_key' 2>/dev/null)
check "cache key is non-empty hex" test -n "$CACHE_KEY"

rm -rf "$T1"

# ========================================
# Test 2: Dependency ordering
# ========================================
echo ""
echo "=== Test 2: Dependency ordering ==="
T2=$(mktemp -d)

cat > "$T2/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "dep-order"

[[targets]]
name = "step1"
command = "echo step1 >> build.log"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "step2"
command = "echo step2 >> build.log"
inputs = []
outputs = []
dependencies = ["step1"]

[[targets]]
name = "step3"
command = "echo step3 >> build.log"
inputs = []
outputs = []
dependencies = ["step2"]
TOMLEOF

OUT2=$($BUILDCTL build --config "$T2/pipeline.toml" --parallel 1 2>/dev/null)
EXIT2=$?

check_exit "dep order build exits 0" "$EXIT2" 0
LINE1=$(sed -n '1p' "$T2/build.log" 2>/dev/null)
LINE2=$(sed -n '2p' "$T2/build.log" 2>/dev/null)
LINE3=$(sed -n '3p' "$T2/build.log" 2>/dev/null)
check_eq "step1 runs first" "$LINE1" "step1"
check_eq "step2 runs second" "$LINE2" "step2"
check_eq "step3 runs third" "$LINE3" "step3"

# Verify report has 3 targets all built
TOTAL2=$(echo "$OUT2" | jq '.summary.total' 2>/dev/null)
BUILT2=$(echo "$OUT2" | jq '.summary.built' 2>/dev/null)
check_eq "3 total targets" "$TOTAL2" "3"
check_eq "3 built targets" "$BUILT2" "3"

rm -rf "$T2"

# ========================================
# Test 3: Cache hit on second build
# ========================================
echo ""
echo "=== Test 3: Cache hit ==="
T3=$(mktemp -d)
mkdir -p "$T3/src"
echo "data" > "$T3/src/input.txt"

cat > "$T3/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cache-test"

[[targets]]
name = "compile"
command = "cat src/input.txt > output.bin"
inputs = ["src/input.txt"]
outputs = ["output.bin"]
dependencies = []
TOMLEOF

$BUILDCTL build --config "$T3/pipeline.toml" > /dev/null 2>&1
OUT3=$($BUILDCTL build --config "$T3/pipeline.toml" 2>/dev/null)
EXIT3=$?

check_exit "cached build exits 0" "$EXIT3" 0
CACHED_STATUS=$(echo "$OUT3" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target status is cached" "$CACHED_STATUS" "cached"
CACHED_FLAG=$(echo "$OUT3" | jq '.targets[0].cached' 2>/dev/null)
check_eq "cached flag is true" "$CACHED_FLAG" "true"
CACHED_SUM=$(echo "$OUT3" | jq '.summary.cached' 2>/dev/null)
check_eq "summary cached=1" "$CACHED_SUM" "1"

rm -rf "$T3"

# ========================================
# Test 4: Cache invalidation on input change
# ========================================
echo ""
echo "=== Test 4: Cache invalidation ==="
T4=$(mktemp -d)
mkdir -p "$T4/src"
echo "v1" > "$T4/src/input.txt"

cat > "$T4/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cache-invalidate"

[[targets]]
name = "process"
command = "cat src/input.txt > out.txt"
inputs = ["src/input.txt"]
outputs = ["out.txt"]
dependencies = []
TOMLEOF

$BUILDCTL build --config "$T4/pipeline.toml" > /dev/null 2>&1
check_eq "first build output" "$(cat "$T4/out.txt" 2>/dev/null)" "v1"

echo "v2" > "$T4/src/input.txt"
OUT4=$($BUILDCTL build --config "$T4/pipeline.toml" 2>/dev/null)
EXIT4=$?

check_exit "invalidated build exits 0" "$EXIT4" 0
STATUS4=$(echo "$OUT4" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target rebuilt after input change" "$STATUS4" "built"
check_eq "output updated to v2" "$(cat "$T4/out.txt" 2>/dev/null)" "v2"

rm -rf "$T4"

# ========================================
# Test 5: --no-cache flag
# ========================================
echo ""
echo "=== Test 5: --no-cache flag ==="
T5=$(mktemp -d)
echo "data" > "$T5/input.txt"

cat > "$T5/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "no-cache-test"

[[targets]]
name = "step"
command = "echo done > result.txt"
inputs = ["input.txt"]
outputs = ["result.txt"]
dependencies = []
TOMLEOF

$BUILDCTL build --config "$T5/pipeline.toml" > /dev/null 2>&1
OUT5=$($BUILDCTL build --config "$T5/pipeline.toml" --no-cache 2>/dev/null)
EXIT5=$?

check_exit "no-cache build exits 0" "$EXIT5" 0
STATUS5=$(echo "$OUT5" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target rebuilt with --no-cache" "$STATUS5" "built"

rm -rf "$T5"

# ========================================
# Test 6: Cycle detection
# ========================================
echo ""
echo "=== Test 6: Cycle detection ==="
T6=$(mktemp -d)

cat > "$T6/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cycle-test"

[[targets]]
name = "a"
command = "echo a"
inputs = []
outputs = []
dependencies = ["c"]

[[targets]]
name = "b"
command = "echo b"
inputs = []
outputs = []
dependencies = ["a"]

[[targets]]
name = "c"
command = "echo c"
inputs = []
outputs = []
dependencies = ["b"]
TOMLEOF

ERR6=$($BUILDCTL build --config "$T6/pipeline.toml" 2>&1)
EXIT6=$?

check_exit "cycle detection exits 1" "$EXIT6" 1
check_contains "error mentions cycle" "$ERR6" "cycle detected"
# Verify the cycle path contains arrow notation
check_contains "cycle path has arrows" "$ERR6" " -> "

rm -rf "$T6"

# ========================================
# Test 7: Missing dependency
# ========================================
echo ""
echo "=== Test 7: Missing dependency ==="
T7=$(mktemp -d)

cat > "$T7/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "missing-dep"

[[targets]]
name = "build"
command = "echo build"
inputs = []
outputs = []
dependencies = ["nonexistent"]
TOMLEOF

ERR7=$($BUILDCTL build --config "$T7/pipeline.toml" 2>&1)
EXIT7=$?

check_exit "missing dep exits 1" "$EXIT7" 1
check_contains "error mentions missing target" "$ERR7" "nonexistent"

rm -rf "$T7"

# ========================================
# Test 8: Target failure and skip propagation
# ========================================
echo ""
echo "=== Test 8: Failure propagation ==="
T8=$(mktemp -d)

cat > "$T8/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "fail-test"

[[targets]]
name = "independent"
command = "echo ok > ind.txt"
inputs = []
outputs = ["ind.txt"]
dependencies = []

[[targets]]
name = "will-fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "depends-on-fail"
command = "echo should-not-run > dep.txt"
inputs = []
outputs = []
dependencies = ["will-fail"]
TOMLEOF

OUT8=$($BUILDCTL build --config "$T8/pipeline.toml" --parallel 1 2>/dev/null)
EXIT8=$?

check_exit "failed build exits 1" "$EXIT8" 1

# Check that the independent target still ran
IND_STATUS=$(echo "$OUT8" | jq -r '.targets[] | select(.name=="independent") | .status' 2>/dev/null)
check_eq "independent target succeeded" "$IND_STATUS" "built"

FAIL_STATUS=$(echo "$OUT8" | jq -r '.targets[] | select(.name=="will-fail") | .status' 2>/dev/null)
check_eq "failing target marked failed" "$FAIL_STATUS" "failed"

SKIP_STATUS=$(echo "$OUT8" | jq -r '.targets[] | select(.name=="depends-on-fail") | .status' 2>/dev/null)
check_eq "dependent target skipped" "$SKIP_STATUS" "skipped"

FAIL_COUNT=$(echo "$OUT8" | jq '.summary.failed' 2>/dev/null)
check_eq "summary failed=1" "$FAIL_COUNT" "1"
SKIP_COUNT=$(echo "$OUT8" | jq '.summary.skipped' 2>/dev/null)
check_eq "summary skipped=1" "$SKIP_COUNT" "1"

check_eq "independent output exists" "$(cat "$T8/ind.txt" 2>/dev/null)" "ok"
check "dependent output not created" test ! -f "$T8/dep.txt"

rm -rf "$T8"

# ========================================
# Test 9: Graph command (DOT output)
# ========================================
echo ""
echo "=== Test 9: Graph command ==="
T9=$(mktemp -d)

cat > "$T9/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "graph-test"

[[targets]]
name = "leaf"
command = "echo leaf"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "mid"
command = "echo mid"
inputs = []
outputs = []
dependencies = ["leaf"]

[[targets]]
name = "root"
command = "echo root"
inputs = []
outputs = []
dependencies = ["mid"]
TOMLEOF

OUT9=$($BUILDCTL graph --config "$T9/pipeline.toml" 2>/dev/null)
EXIT9=$?

check_exit "graph exits 0" "$EXIT9" 0
check_contains "graph has digraph header" "$OUT9" 'digraph'
check_contains "graph has graph-test name" "$OUT9" 'graph-test'
check_contains "graph shows root->mid edge" "$OUT9" '"root" -> "mid"'
check_contains "graph shows mid->leaf edge" "$OUT9" '"mid" -> "leaf"'
check_contains "graph shows leaf as standalone" "$OUT9" '"leaf"'

rm -rf "$T9"

# ========================================
# Test 10: Status command
# ========================================
echo ""
echo "=== Test 10: Status command ==="
T10=$(mktemp -d)
echo "x" > "$T10/input.txt"

cat > "$T10/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "status-test"

[[targets]]
name = "cached-target"
command = "echo cached"
inputs = ["input.txt"]
outputs = []
dependencies = []

[[targets]]
name = "uncached-target"
command = "echo uncached"
inputs = []
outputs = []
dependencies = ["cached-target"]
TOMLEOF

# Build only the first target
$BUILDCTL build --config "$T10/pipeline.toml" --targets cached-target > /dev/null 2>&1

OUT10=$($BUILDCTL status --config "$T10/pipeline.toml" 2>/dev/null)
EXIT10=$?

check_exit "status exits 0" "$EXIT10" 0
CACHED10=$(echo "$OUT10" | jq -r '.targets[] | select(.name=="cached-target") | .cached' 2>/dev/null)
check_eq "cached-target shows cached=true" "$CACHED10" "true"
HAS_KEY=$(echo "$OUT10" | jq -r '.targets[] | select(.name=="cached-target") | .cache_key' 2>/dev/null)
check "cached target has cache_key" test -n "$HAS_KEY"
UNCACHED10=$(echo "$OUT10" | jq -r '.targets[] | select(.name=="uncached-target") | .cached' 2>/dev/null)
check_eq "uncached-target shows cached=false" "$UNCACHED10" "false"

rm -rf "$T10"

# ========================================
# Test 11: Clean command
# ========================================
echo ""
echo "=== Test 11: Clean command ==="
T11=$(mktemp -d)

cat > "$T11/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "clean-test"

[[targets]]
name = "step"
command = "echo ok"
inputs = []
outputs = []
dependencies = []
TOMLEOF

$BUILDCTL build --config "$T11/pipeline.toml" > /dev/null 2>&1
check "cache dir exists after build" test -d "$T11/.buildctl-cache"

$BUILDCTL clean --config "$T11/pipeline.toml" 2>/dev/null
EXIT11=$?

check_exit "clean exits 0" "$EXIT11" 0
check "cache dir removed after clean" test ! -d "$T11/.buildctl-cache"

rm -rf "$T11"

# ========================================
# Test 12: Timeout enforcement
# ========================================
echo ""
echo "=== Test 12: Timeout ==="
T12=$(mktemp -d)

cat > "$T12/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "timeout-test"

[[targets]]
name = "slow"
command = "sleep 60"
inputs = []
outputs = []
dependencies = []
timeout = 2
TOMLEOF

OUT12=$($BUILDCTL build --config "$T12/pipeline.toml" 2>/dev/null)
EXIT12=$?

check_exit "timeout build exits 1" "$EXIT12" 1
STATUS12=$(echo "$OUT12" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "timed out target is failed" "$STATUS12" "failed"

rm -rf "$T12"

# ========================================
# Test 13: Environment variables
# ========================================
echo ""
echo "=== Test 13: Environment variables ==="
T13=$(mktemp -d)

cat > "$T13/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "env-test"

[[targets]]
name = "env-step"
command = "echo $MY_VAR > env_out.txt"
inputs = []
outputs = ["env_out.txt"]
dependencies = []

[targets.env]
MY_VAR = "hello-from-env"
TOMLEOF

OUT13=$($BUILDCTL build --config "$T13/pipeline.toml" 2>/dev/null)
EXIT13=$?

check_exit "env build exits 0" "$EXIT13" 0
check_eq "env var passed to command" "$(cat "$T13/env_out.txt" 2>/dev/null | tr -d '\n')" "hello-from-env"

rm -rf "$T13"

# ========================================
# Test 14: Build specific targets with --targets
# ========================================
echo ""
echo "=== Test 14: Build specific targets ==="
T14=$(mktemp -d)

cat > "$T14/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "selective-test"

[[targets]]
name = "base"
command = "echo base > base.txt"
inputs = []
outputs = ["base.txt"]
dependencies = []

[[targets]]
name = "feature-a"
command = "echo feature-a > a.txt"
inputs = []
outputs = ["a.txt"]
dependencies = ["base"]

[[targets]]
name = "feature-b"
command = "echo feature-b > b.txt"
inputs = []
outputs = ["b.txt"]
dependencies = ["base"]
TOMLEOF

OUT14=$($BUILDCTL build --config "$T14/pipeline.toml" --targets feature-a 2>/dev/null)
EXIT14=$?

check_exit "selective build exits 0" "$EXIT14" 0
# Should build base (transitive dep) and feature-a, but NOT feature-b
TOTAL14=$(echo "$OUT14" | jq '.summary.total' 2>/dev/null)
check_eq "selective build has 2 targets" "$TOTAL14" "2"

check "base.txt created (transitive dep)" test -f "$T14/base.txt"
check "a.txt created (requested target)" test -f "$T14/a.txt"
check "b.txt NOT created (not requested)" test ! -f "$T14/b.txt"

rm -rf "$T14"

# ========================================
# Test 15: Report file output
# ========================================
echo ""
echo "=== Test 15: Report file ==="
T15=$(mktemp -d)

cat > "$T15/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "report-test"

[[targets]]
name = "step"
command = "echo done"
inputs = []
outputs = []
dependencies = []
TOMLEOF

$BUILDCTL build --config "$T15/pipeline.toml" --report "$T15/report.json" > /dev/null 2>&1
EXIT15=$?

check_exit "report build exits 0" "$EXIT15" 0
check "report file exists" test -f "$T15/report.json"
REPORT_PIPELINE=$(jq -r '.pipeline' "$T15/report.json" 2>/dev/null)
check_eq "report file has correct pipeline" "$REPORT_PIPELINE" "report-test"

rm -rf "$T15"

# ========================================
# Test 16: Diamond dependency (shared transitive deps)
# ========================================
echo ""
echo "=== Test 16: Diamond dependency ==="
T16=$(mktemp -d)

cat > "$T16/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "diamond-test"

[[targets]]
name = "base"
command = "echo base >> log.txt"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "left"
command = "echo left >> log.txt"
inputs = []
outputs = []
dependencies = ["base"]

[[targets]]
name = "right"
command = "echo right >> log.txt"
inputs = []
outputs = []
dependencies = ["base"]

[[targets]]
name = "top"
command = "echo top >> log.txt"
inputs = []
outputs = []
dependencies = ["left", "right"]
TOMLEOF

OUT16=$($BUILDCTL build --config "$T16/pipeline.toml" --parallel 1 2>/dev/null)
EXIT16=$?

check_exit "diamond build exits 0" "$EXIT16" 0
TOTAL16=$(echo "$OUT16" | jq '.summary.total' 2>/dev/null)
check_eq "diamond has 4 targets" "$TOTAL16" "4"
BUILT16=$(echo "$OUT16" | jq '.summary.built' 2>/dev/null)
check_eq "all 4 targets built" "$BUILT16" "4"

# base should appear before left and right, which should appear before top
FIRST_LINE=$(head -1 "$T16/log.txt" 2>/dev/null)
LAST_LINE=$(tail -1 "$T16/log.txt" 2>/dev/null)
check_eq "base runs first in diamond" "$FIRST_LINE" "base"
check_eq "top runs last in diamond" "$LAST_LINE" "top"

rm -rf "$T16"

# ========================================
# Test 17: Invalid TOML config
# ========================================
echo ""
echo "=== Test 17: Invalid TOML ==="
T17=$(mktemp -d)
echo "this is not valid toml [[[" > "$T17/pipeline.toml"

ERR17=$($BUILDCTL build --config "$T17/pipeline.toml" 2>&1)
EXIT17=$?
check_exit "invalid toml exits 1" "$EXIT17" 1

rm -rf "$T17"

# ========================================
# Test 18: Cache key includes env vars
# ========================================
echo ""
echo "=== Test 18: Cache key changes with env ==="
T18=$(mktemp -d)

cat > "$T18/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cache-env-test"

[[targets]]
name = "step"
command = "echo $MODE > out.txt"
inputs = []
outputs = ["out.txt"]
dependencies = []

[targets.env]
MODE = "dev"
TOMLEOF

OUT18a=$($BUILDCTL build --config "$T18/pipeline.toml" 2>/dev/null)
KEY_A=$(echo "$OUT18a" | jq -r '.targets[0].cache_key' 2>/dev/null)

# Change env var value
cat > "$T18/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cache-env-test"

[[targets]]
name = "step"
command = "echo $MODE > out.txt"
inputs = []
outputs = ["out.txt"]
dependencies = []

[targets.env]
MODE = "prod"
TOMLEOF

# Clean to reset, then rebuild
$BUILDCTL clean --config "$T18/pipeline.toml" 2>/dev/null
OUT18b=$($BUILDCTL build --config "$T18/pipeline.toml" 2>/dev/null)
KEY_B=$(echo "$OUT18b" | jq -r '.targets[0].cache_key' 2>/dev/null)

TOTAL=$((TOTAL + 1))
if [ "$KEY_A" != "$KEY_B" ] && [ -n "$KEY_A" ] && [ -n "$KEY_B" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache keys differ when env changes"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache keys differ when env changes (key_a=$KEY_A key_b=$KEY_B)"
fi

rm -rf "$T18"

# ========================================
# Summary
# ========================================
echo ""
echo "========================================"
echo "Results: $PASS passed / $TOTAL total ($FAIL failed)"
echo "========================================"

if [ "$FAIL" -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
