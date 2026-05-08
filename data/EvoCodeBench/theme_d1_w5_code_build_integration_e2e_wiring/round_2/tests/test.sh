#!/bin/bash
# Test script for buildctl - Build Pipeline Orchestrator (Round 2)
# Cumulative: covers Round 1 (basic pipeline, DAG, cache, commands) + Round 2 (imports, variables)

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
# Round 1 Tests (regression)
# ========================================

# Test 1: Basic build with simple pipeline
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

# Test 2: Dependency ordering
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

TOTAL2=$(echo "$OUT2" | jq '.summary.total' 2>/dev/null)
BUILT2=$(echo "$OUT2" | jq '.summary.built' 2>/dev/null)
check_eq "3 total targets" "$TOTAL2" "3"
check_eq "3 built targets" "$BUILT2" "3"

rm -rf "$T2"

# Test 3: Cache hit on second build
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

# Test 4: Cache invalidation on input change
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

# Test 5: --no-cache flag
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

# Test 6: Cycle detection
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
check_contains "cycle path has arrows" "$ERR6" " -> "

rm -rf "$T6"

# Test 7: Missing dependency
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

# Test 8: Target failure and skip propagation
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

# Test 9: Graph command (DOT output)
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

# Test 10: Status command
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

# Test 11: Clean command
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

# Test 12: Timeout enforcement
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

# Test 13: Environment variables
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

# Test 14: Build specific targets with --targets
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
TOTAL14=$(echo "$OUT14" | jq '.summary.total' 2>/dev/null)
check_eq "selective build has 2 targets" "$TOTAL14" "2"

check "base.txt created (transitive dep)" test -f "$T14/base.txt"
check "a.txt created (requested target)" test -f "$T14/a.txt"
check "b.txt NOT created (not requested)" test ! -f "$T14/b.txt"

rm -rf "$T14"

# Test 15: Report file output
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

# Test 16: Diamond dependency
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

FIRST_LINE=$(head -1 "$T16/log.txt" 2>/dev/null)
LAST_LINE=$(tail -1 "$T16/log.txt" 2>/dev/null)
check_eq "base runs first in diamond" "$FIRST_LINE" "base"
check_eq "top runs last in diamond" "$LAST_LINE" "top"

rm -rf "$T16"

# Test 17: Invalid TOML config
echo ""
echo "=== Test 17: Invalid TOML ==="
T17=$(mktemp -d)
echo "this is not valid toml [[[" > "$T17/pipeline.toml"

ERR17=$($BUILDCTL build --config "$T17/pipeline.toml" 2>&1)
EXIT17=$?
check_exit "invalid toml exits 1" "$EXIT17" 1

rm -rf "$T17"

# Test 18: Cache key includes env vars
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
# Round 2 Tests: Pipeline Imports
# ========================================

# Test 19: Basic import - targets from imported file merge into main pipeline
echo ""
echo "=== Test 19: Basic import ==="
T19=$(mktemp -d)
mkdir -p "$T19/libs"

cat > "$T19/libs/common.toml" << 'TOMLEOF'
[pipeline]
name = "common-lib"

[[targets]]
name = "setup"
command = "echo setup-done > setup.txt"
inputs = []
outputs = ["setup.txt"]
dependencies = []
TOMLEOF

cat > "$T19/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "import-basic"
imports = ["libs/common.toml"]

[[targets]]
name = "app"
command = "cat setup.txt > app.txt && echo app-done >> app.txt"
inputs = ["setup.txt"]
outputs = ["app.txt"]
dependencies = ["setup"]
TOMLEOF

OUT19=$($BUILDCTL build --config "$T19/pipeline.toml" 2>/dev/null)
EXIT19=$?

check_exit "basic import build exits 0" "$EXIT19" 0
TOTAL19=$(echo "$OUT19" | jq '.summary.total' 2>/dev/null)
check_eq "imported pipeline has 2 targets" "$TOTAL19" "2"
BUILT19=$(echo "$OUT19" | jq '.summary.built' 2>/dev/null)
check_eq "both targets built" "$BUILT19" "2"
check_eq "setup output exists" "$(cat "$T19/setup.txt" 2>/dev/null)" "setup-done"
check_contains "app output has setup content" "$(cat "$T19/app.txt" 2>/dev/null)" "setup-done"
PIPELINE19=$(echo "$OUT19" | jq -r '.pipeline' 2>/dev/null)
check_eq "root pipeline name used" "$PIPELINE19" "import-basic"

rm -rf "$T19"

# Test 20: Transitive imports (A imports B imports C)
echo ""
echo "=== Test 20: Transitive imports ==="
T20=$(mktemp -d)
mkdir -p "$T20/level1" "$T20/level1/level2"

cat > "$T20/level1/level2/base.toml" << 'TOMLEOF'
[pipeline]
name = "base"

[[targets]]
name = "foundation"
command = "echo foundation >> build-order.txt"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T20/level1/mid.toml" << 'TOMLEOF'
[pipeline]
name = "mid"
imports = ["level2/base.toml"]

[[targets]]
name = "middle"
command = "echo middle >> build-order.txt"
inputs = []
outputs = []
dependencies = ["foundation"]
TOMLEOF

cat > "$T20/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "transitive-import"
imports = ["level1/mid.toml"]

[[targets]]
name = "top"
command = "echo top >> build-order.txt"
inputs = []
outputs = []
dependencies = ["middle"]
TOMLEOF

OUT20=$($BUILDCTL build --config "$T20/pipeline.toml" --parallel 1 2>/dev/null)
EXIT20=$?

check_exit "transitive import build exits 0" "$EXIT20" 0
TOTAL20=$(echo "$OUT20" | jq '.summary.total' 2>/dev/null)
check_eq "transitive import has 3 targets" "$TOTAL20" "3"
LINE20_1=$(sed -n '1p' "$T20/build-order.txt" 2>/dev/null)
LINE20_2=$(sed -n '2p' "$T20/build-order.txt" 2>/dev/null)
LINE20_3=$(sed -n '3p' "$T20/build-order.txt" 2>/dev/null)
check_eq "foundation runs first" "$LINE20_1" "foundation"
check_eq "middle runs second" "$LINE20_2" "middle"
check_eq "top runs third" "$LINE20_3" "top"

rm -rf "$T20"

# Test 21: Target name collision across imports
echo ""
echo "=== Test 21: Import target name collision ==="
T21=$(mktemp -d)
mkdir -p "$T21/lib"

cat > "$T21/lib/other.toml" << 'TOMLEOF'
[pipeline]
name = "other"

[[targets]]
name = "build"
command = "echo other"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T21/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "collision-test"
imports = ["lib/other.toml"]

[[targets]]
name = "build"
command = "echo main"
inputs = []
outputs = []
dependencies = []
TOMLEOF

ERR21=$($BUILDCTL build --config "$T21/pipeline.toml" 2>&1)
EXIT21=$?

check_exit "name collision exits 1" "$EXIT21" 1
check_contains "error mentions duplicate target" "$ERR21" "build"

rm -rf "$T21"

# Test 22: Circular import detection
echo ""
echo "=== Test 22: Circular import detection ==="
T22=$(mktemp -d)

cat > "$T22/a.toml" << 'TOMLEOF'
[pipeline]
name = "a"
imports = ["b.toml"]

[[targets]]
name = "ta"
command = "echo a"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T22/b.toml" << 'TOMLEOF'
[pipeline]
name = "b"
imports = ["a.toml"]

[[targets]]
name = "tb"
command = "echo b"
inputs = []
outputs = []
dependencies = []
TOMLEOF

ERR22=$($BUILDCTL build --config "$T22/a.toml" 2>&1)
EXIT22=$?

check_exit "circular import exits 1" "$EXIT22" 1
check_contains "error mentions circular" "$ERR22" "circular"

rm -rf "$T22"

# Test 23: Graph command respects imports
echo ""
echo "=== Test 23: Graph with imports ==="
T23=$(mktemp -d)
mkdir -p "$T23/lib"

cat > "$T23/lib/dep.toml" << 'TOMLEOF'
[pipeline]
name = "dep"

[[targets]]
name = "dep-target"
command = "echo dep"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T23/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "graph-import"
imports = ["lib/dep.toml"]

[[targets]]
name = "main-target"
command = "echo main"
inputs = []
outputs = []
dependencies = ["dep-target"]
TOMLEOF

OUT23=$($BUILDCTL graph --config "$T23/pipeline.toml" 2>/dev/null)
EXIT23=$?

check_exit "graph with imports exits 0" "$EXIT23" 0
check_contains "graph shows imported target" "$OUT23" '"dep-target"'
check_contains "graph shows main->dep edge" "$OUT23" '"main-target" -> "dep-target"'
check_contains "graph uses root pipeline name" "$OUT23" "graph-import"

rm -rf "$T23"

# ========================================
# Round 2 Tests: Variable Substitution
# ========================================

# Test 24: Basic variable substitution in command
echo ""
echo "=== Test 24: Variable substitution ==="
T24=$(mktemp -d)

cat > "$T24/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-test"

[variables]
GREETING = "hello-vars"

[[targets]]
name = "greet"
command = "echo ${GREETING} > greeting.txt"
inputs = []
outputs = ["greeting.txt"]
dependencies = []
TOMLEOF

OUT24=$($BUILDCTL build --config "$T24/pipeline.toml" 2>/dev/null)
EXIT24=$?

check_exit "var substitution build exits 0" "$EXIT24" 0
check_eq "var expanded in command" "$(cat "$T24/greeting.txt" 2>/dev/null | tr -d '\n')" "hello-vars"

rm -rf "$T24"

# Test 25: --var CLI override
echo ""
echo "=== Test 25: --var CLI override ==="
T25=$(mktemp -d)

cat > "$T25/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-override"

[variables]
MODE = "default-mode"

[[targets]]
name = "show-mode"
command = "echo ${MODE} > mode.txt"
inputs = []
outputs = ["mode.txt"]
dependencies = []
TOMLEOF

OUT25=$($BUILDCTL build --config "$T25/pipeline.toml" --var MODE=custom-mode 2>/dev/null)
EXIT25=$?

check_exit "var override build exits 0" "$EXIT25" 0
check_eq "CLI var overrides pipeline default" "$(cat "$T25/mode.txt" 2>/dev/null | tr -d '\n')" "custom-mode"

rm -rf "$T25"

# Test 26: Variable in inputs and outputs
echo ""
echo "=== Test 26: Variables in inputs/outputs ==="
T26=$(mktemp -d)
mkdir -p "$T26/data"
echo "source-data" > "$T26/data/input.txt"

cat > "$T26/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-io"

[variables]
DATA_DIR = "data"

[[targets]]
name = "copy"
command = "cat ${DATA_DIR}/input.txt > ${DATA_DIR}/output.txt"
inputs = ["${DATA_DIR}/input.txt"]
outputs = ["${DATA_DIR}/output.txt"]
dependencies = []
TOMLEOF

OUT26=$($BUILDCTL build --config "$T26/pipeline.toml" 2>/dev/null)
EXIT26=$?

check_exit "var in io build exits 0" "$EXIT26" 0
check_eq "output with expanded path" "$(cat "$T26/data/output.txt" 2>/dev/null)" "source-data"

# Second build should use cache since inputs and expanded paths match
OUT26b=$($BUILDCTL build --config "$T26/pipeline.toml" 2>/dev/null)
STATUS26b=$(echo "$OUT26b" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "var io cached on second build" "$STATUS26b" "cached"

rm -rf "$T26"

# Test 27: Unresolved variable is an error
echo ""
echo "=== Test 27: Unresolved variable ==="
T27=$(mktemp -d)

cat > "$T27/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "unresolved-var"

[[targets]]
name = "step"
command = "echo ${UNDEFINED_VAR}"
inputs = []
outputs = []
dependencies = []
TOMLEOF

ERR27=$($BUILDCTL build --config "$T27/pipeline.toml" 2>&1)
EXIT27=$?

check_exit "unresolved var exits 1" "$EXIT27" 1
check_contains "error mentions unresolved" "$ERR27" "UNDEFINED_VAR"

rm -rf "$T27"

# Test 28: Variable in import paths
echo ""
echo "=== Test 28: Variable in import path ==="
T28=$(mktemp -d)
mkdir -p "$T28/modules/core"

cat > "$T28/modules/core/tasks.toml" << 'TOMLEOF'
[pipeline]
name = "core-tasks"

[[targets]]
name = "core-build"
command = "echo core-built > core.txt"
inputs = []
outputs = ["core.txt"]
dependencies = []
TOMLEOF

cat > "$T28/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-import-path"
imports = ["${MODULE_DIR}/core/tasks.toml"]

[variables]
MODULE_DIR = "modules"

[[targets]]
name = "app-build"
command = "cat core.txt > final.txt"
inputs = ["core.txt"]
outputs = ["final.txt"]
dependencies = ["core-build"]
TOMLEOF

OUT28=$($BUILDCTL build --config "$T28/pipeline.toml" 2>/dev/null)
EXIT28=$?

check_exit "var import path build exits 0" "$EXIT28" 0
check_eq "core target ran" "$(cat "$T28/core.txt" 2>/dev/null)" "core-built"
TOTAL28=$(echo "$OUT28" | jq '.summary.total' 2>/dev/null)
check_eq "var import has 2 targets" "$TOTAL28" "2"

rm -rf "$T28"

# Test 29: Imported pipeline variables (root overrides imported)
echo ""
echo "=== Test 29: Variable precedence across imports ==="
T29=$(mktemp -d)
mkdir -p "$T29/lib"

cat > "$T29/lib/tools.toml" << 'TOMLEOF'
[pipeline]
name = "tools"

[variables]
COMPILER = "gcc"
OPT_LEVEL = "O0"

[[targets]]
name = "compile"
command = "echo ${COMPILER}-${OPT_LEVEL} > compiler.txt"
inputs = []
outputs = ["compiler.txt"]
dependencies = []
TOMLEOF

cat > "$T29/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-precedence"
imports = ["lib/tools.toml"]

[variables]
OPT_LEVEL = "O2"

[[targets]]
name = "link"
command = "cat compiler.txt > linked.txt"
inputs = ["compiler.txt"]
outputs = ["linked.txt"]
dependencies = ["compile"]
TOMLEOF

OUT29=$($BUILDCTL build --config "$T29/pipeline.toml" 2>/dev/null)
EXIT29=$?

check_exit "var precedence build exits 0" "$EXIT29" 0
# Root pipeline's OPT_LEVEL=O2 should override imported O0
# COMPILER=gcc should come through from imported
check_eq "root var overrides import" "$(cat "$T29/compiler.txt" 2>/dev/null | tr -d '\n')" "gcc-O2"

rm -rf "$T29"

# Test 30: --var overrides imported variables too
echo ""
echo "=== Test 30: CLI --var overrides imported vars ==="
T30=$(mktemp -d)
mkdir -p "$T30/lib"

cat > "$T30/lib/base.toml" << 'TOMLEOF'
[pipeline]
name = "base"

[variables]
TARGET_ARCH = "x86"

[[targets]]
name = "arch-step"
command = "echo ${TARGET_ARCH} > arch.txt"
inputs = []
outputs = ["arch.txt"]
dependencies = []
TOMLEOF

cat > "$T30/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cli-override-import"
imports = ["lib/base.toml"]
TOMLEOF

OUT30=$($BUILDCTL build --config "$T30/pipeline.toml" --var TARGET_ARCH=arm64 2>/dev/null)
EXIT30=$?

check_exit "cli override import build exits 0" "$EXIT30" 0
check_eq "CLI var overrides imported default" "$(cat "$T30/arch.txt" 2>/dev/null | tr -d '\n')" "arm64"

rm -rf "$T30"

# Test 31: Variable changes affect cache key
echo ""
echo "=== Test 31: Variable change invalidates cache ==="
T31=$(mktemp -d)

cat > "$T31/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "var-cache"

[variables]
VERSION = "1.0"

[[targets]]
name = "versioned"
command = "echo ${VERSION} > ver.txt"
inputs = []
outputs = ["ver.txt"]
dependencies = []
TOMLEOF

OUT31a=$($BUILDCTL build --config "$T31/pipeline.toml" 2>/dev/null)
KEY31a=$(echo "$OUT31a" | jq -r '.targets[0].cache_key' 2>/dev/null)
check_eq "first build v1.0" "$(cat "$T31/ver.txt" 2>/dev/null | tr -d '\n')" "1.0"

# Rebuild with different var via CLI
OUT31b=$($BUILDCTL build --config "$T31/pipeline.toml" --var VERSION=2.0 2>/dev/null)
KEY31b=$(echo "$OUT31b" | jq -r '.targets[0].cache_key' 2>/dev/null)
STATUS31b=$(echo "$OUT31b" | jq -r '.targets[0].status' 2>/dev/null)

check_eq "var change causes rebuild" "$STATUS31b" "built"
check_eq "output updated to v2.0" "$(cat "$T31/ver.txt" 2>/dev/null | tr -d '\n')" "2.0"

TOTAL=$((TOTAL + 1))
if [ "$KEY31a" != "$KEY31b" ] && [ -n "$KEY31a" ] && [ -n "$KEY31b" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache key changes when var changes"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache key changes when var changes (a=$KEY31a b=$KEY31b)"
fi

rm -rf "$T31"

# Test 32: Status and clean commands with imports
echo ""
echo "=== Test 32: Status/clean with imports ==="
T32=$(mktemp -d)
mkdir -p "$T32/lib"

cat > "$T32/lib/sub.toml" << 'TOMLEOF'
[pipeline]
name = "sub"

[[targets]]
name = "sub-step"
command = "echo sub"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T32/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cmd-imports"
imports = ["lib/sub.toml"]

[[targets]]
name = "main-step"
command = "echo main"
inputs = []
outputs = []
dependencies = ["sub-step"]
TOMLEOF

$BUILDCTL build --config "$T32/pipeline.toml" > /dev/null 2>&1

# Status should show both targets (imported + main)
OUT32=$($BUILDCTL status --config "$T32/pipeline.toml" 2>/dev/null)
EXIT32=$?
check_exit "status with imports exits 0" "$EXIT32" 0
COUNT32=$(echo "$OUT32" | jq '.targets | length' 2>/dev/null)
check_eq "status shows all targets including imported" "$COUNT32" "2"

# Clean should work
$BUILDCTL clean --config "$T32/pipeline.toml" 2>/dev/null
check "cache removed after clean with imports" test ! -d "$T32/.buildctl-cache"

rm -rf "$T32"

# Test 33: Multiple --var flags
echo ""
echo "=== Test 33: Multiple --var flags ==="
T33=$(mktemp -d)

cat > "$T33/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "multi-var"

[variables]
A = "default-a"
B = "default-b"

[[targets]]
name = "combined"
command = "echo ${A}-${B} > combined.txt"
inputs = []
outputs = ["combined.txt"]
dependencies = []
TOMLEOF

OUT33=$($BUILDCTL build --config "$T33/pipeline.toml" --var A=override-a --var B=override-b 2>/dev/null)
EXIT33=$?

check_exit "multi var build exits 0" "$EXIT33" 0
check_eq "both vars overridden" "$(cat "$T33/combined.txt" 2>/dev/null | tr -d '\n')" "override-a-override-b"

rm -rf "$T33"

# Test 34: Multiple imports
echo ""
echo "=== Test 34: Multiple imports ==="
T34=$(mktemp -d)
mkdir -p "$T34/libs"

cat > "$T34/libs/alpha.toml" << 'TOMLEOF'
[pipeline]
name = "alpha"

[[targets]]
name = "alpha-step"
command = "echo alpha >> order.txt"
inputs = []
outputs = []
dependencies = []
TOMLEOF

cat > "$T34/libs/beta.toml" << 'TOMLEOF'
[pipeline]
name = "beta"

[[targets]]
name = "beta-step"
command = "echo beta >> order.txt"
inputs = []
outputs = []
dependencies = ["alpha-step"]
TOMLEOF

cat > "$T34/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "multi-import"
imports = ["libs/alpha.toml", "libs/beta.toml"]

[[targets]]
name = "final"
command = "echo final >> order.txt"
inputs = []
outputs = []
dependencies = ["beta-step"]
TOMLEOF

OUT34=$($BUILDCTL build --config "$T34/pipeline.toml" --parallel 1 2>/dev/null)
EXIT34=$?

check_exit "multi import build exits 0" "$EXIT34" 0
TOTAL34=$(echo "$OUT34" | jq '.summary.total' 2>/dev/null)
check_eq "multi import has 3 targets" "$TOTAL34" "3"
LINE34_1=$(sed -n '1p' "$T34/order.txt" 2>/dev/null)
LINE34_3=$(sed -n '3p' "$T34/order.txt" 2>/dev/null)
check_eq "alpha runs first" "$LINE34_1" "alpha"
check_eq "final runs last" "$LINE34_3" "final"

rm -rf "$T34"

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
