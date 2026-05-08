#!/bin/bash
# Test script for buildctl - Build Pipeline Orchestrator (Round 8)
# Cumulative: R1 + R2 + R3 + R4 + R5 + R6 + R7 + R8 (retry)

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

OUT8=$($BUILDCTL build --config "$T8/pipeline.toml" --parallel 1 --keep-going 2>/dev/null)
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

OUT32=$($BUILDCTL status --config "$T32/pipeline.toml" 2>/dev/null)
EXIT32=$?
check_exit "status with imports exits 0" "$EXIT32" 0
COUNT32=$(echo "$OUT32" | jq '.targets | length' 2>/dev/null)
check_eq "status shows all targets including imported" "$COUNT32" "2"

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
# Round 3 Tests: Build Hooks (chains, env forwarding, shared deadline)
# ========================================

# Test 35: Single pre_build hook success
echo ""
echo "=== Test 35: Pre-build hook success ==="
T35=$(mktemp -d)

cat > "$T35/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-pre"

[[targets]]
name = "hooked"
command = "echo main > main.txt"
pre_build = ["echo pre > pre.txt"]
inputs = []
outputs = ["main.txt"]
dependencies = []
TOMLEOF

OUT35=$($BUILDCTL build --config "$T35/pipeline.toml" 2>/dev/null)
EXIT35=$?

check_exit "pre hook build exits 0" "$EXIT35" 0
check "pre.txt created by pre_build" test -f "$T35/pre.txt"
check "main.txt created by command" test -f "$T35/main.txt"
STATUS35=$(echo "$OUT35" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target status built with pre hook" "$STATUS35" "built"

rm -rf "$T35"

# Test 36: Pre-build hook failure stops main command
echo ""
echo "=== Test 36: Pre-build hook failure stops main command ==="
T36=$(mktemp -d)

cat > "$T36/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-pre-fail"

[[targets]]
name = "hooked"
command = "echo should-not-run > blocked.txt"
pre_build = ["exit 1"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT36=$($BUILDCTL build --config "$T36/pipeline.toml" 2>/dev/null)
EXIT36=$?

check_exit "pre hook failure exits 1" "$EXIT36" 1
check "main command did not run" test ! -f "$T36/blocked.txt"
STATUS36=$(echo "$OUT36" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target failed on pre hook" "$STATUS36" "failed"

rm -rf "$T36"

# Test 37: Post-build hook success
echo ""
echo "=== Test 37: Post-build hook success ==="
T37=$(mktemp -d)

cat > "$T37/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-post"

[[targets]]
name = "hooked"
command = "echo main > main.txt"
post_build = ["echo post > post.txt"]
inputs = []
outputs = ["main.txt"]
dependencies = []
TOMLEOF

OUT37=$($BUILDCTL build --config "$T37/pipeline.toml" 2>/dev/null)
EXIT37=$?

check_exit "post hook build exits 0" "$EXIT37" 0
check "main.txt created" test -f "$T37/main.txt"
check "post.txt created by post_build" test -f "$T37/post.txt"
STATUS37=$(echo "$OUT37" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target built with post hook" "$STATUS37" "built"

rm -rf "$T37"

# Test 38: Post-build hook failure prevents caching
echo ""
echo "=== Test 38: Post-build hook failure prevents caching ==="
T38=$(mktemp -d)

cat > "$T38/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-post-fail"

[[targets]]
name = "hooked"
command = "echo main-ran > main.txt"
post_build = ["exit 1"]
inputs = []
outputs = ["main.txt"]
dependencies = []
TOMLEOF

OUT38=$($BUILDCTL build --config "$T38/pipeline.toml" 2>/dev/null)
EXIT38=$?

check_exit "post hook failure exits 1" "$EXIT38" 1
# Main command ran (main.txt should exist) but post hook failed
check "main command ran before post hook" test -f "$T38/main.txt"
STATUS38=$(echo "$OUT38" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "target failed on post hook" "$STATUS38" "failed"

# Second build should NOT be cached (post_build failure prevents cache storage)
rm -f "$T38/main.txt"
cat > "$T38/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-post-fail"

[[targets]]
name = "hooked"
command = "echo main-ran > main.txt"
post_build = ["echo ok"]
inputs = []
outputs = ["main.txt"]
dependencies = []
TOMLEOF

$BUILDCTL clean --config "$T38/pipeline.toml" 2>/dev/null
OUT38b=$($BUILDCTL build --config "$T38/pipeline.toml" 2>/dev/null)
STATUS38b=$(echo "$OUT38b" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "rebuilds after post hook fix" "$STATUS38b" "built"

rm -rf "$T38"

# Test 39: Hook chain - multiple pre_build hooks run in sequence
echo ""
echo "=== Test 39: Pre-build hook chain ==="
T39=$(mktemp -d)

cat > "$T39/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-chain"

[[targets]]
name = "chained"
command = "echo main >> order.txt"
pre_build = ["echo pre1 >> order.txt", "echo pre2 >> order.txt", "echo pre3 >> order.txt"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT39=$($BUILDCTL build --config "$T39/pipeline.toml" 2>/dev/null)
EXIT39=$?

check_exit "hook chain exits 0" "$EXIT39" 0
LINE39_1=$(sed -n '1p' "$T39/order.txt" 2>/dev/null)
LINE39_2=$(sed -n '2p' "$T39/order.txt" 2>/dev/null)
LINE39_3=$(sed -n '3p' "$T39/order.txt" 2>/dev/null)
LINE39_4=$(sed -n '4p' "$T39/order.txt" 2>/dev/null)
check_eq "pre1 first" "$LINE39_1" "pre1"
check_eq "pre2 second" "$LINE39_2" "pre2"
check_eq "pre3 third" "$LINE39_3" "pre3"
check_eq "main last" "$LINE39_4" "main"

rm -rf "$T39"

# Test 40: Hook chain failure mid-chain stops remaining hooks
echo ""
echo "=== Test 40: Hook chain mid-failure ==="
T40=$(mktemp -d)

cat > "$T40/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-chain-fail"

[[targets]]
name = "chained"
command = "echo should-not-run > main.txt"
pre_build = ["echo step1 > step1.txt", "exit 1", "echo step3 > step3.txt"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT40=$($BUILDCTL build --config "$T40/pipeline.toml" 2>/dev/null)
EXIT40=$?

check_exit "mid-chain failure exits 1" "$EXIT40" 1
check "step1 ran before failure" test -f "$T40/step1.txt"
check "step3 did not run after failure" test ! -f "$T40/step3.txt"
check "main did not run after hook failure" test ! -f "$T40/main.txt"

rm -rf "$T40"

# Test 41: Pre-build env forwarding via BUILDCTL_ENV
echo ""
echo "=== Test 41: Pre-build env forwarding ==="
T41=$(mktemp -d)

cat > "$T41/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "env-forward"

[[targets]]
name = "forwarded"
command = "echo $BUILD_VERSION > ver.txt"
pre_build = ["echo BUILDCTL_ENV:BUILD_VERSION=42"]
inputs = []
outputs = ["ver.txt"]
dependencies = []
TOMLEOF

OUT41=$($BUILDCTL build --config "$T41/pipeline.toml" 2>/dev/null)
EXIT41=$?

check_exit "env forwarding build exits 0" "$EXIT41" 0
check_eq "main command sees forwarded var" "$(cat "$T41/ver.txt" 2>/dev/null | tr -d '\n')" "42"

rm -rf "$T41"

# Test 42: Env forwarding chains across multiple pre_build hooks
echo ""
echo "=== Test 42: Chained env forwarding ==="
T42=$(mktemp -d)

cat > "$T42/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "chained-env"

[[targets]]
name = "chained"
command = "echo $STEP1_OUT-$STEP2_OUT > result.txt"
pre_build = ["echo BUILDCTL_ENV:STEP1_OUT=alpha", "echo BUILDCTL_ENV:STEP2_OUT=beta"]
inputs = []
outputs = ["result.txt"]
dependencies = []
TOMLEOF

OUT42=$($BUILDCTL build --config "$T42/pipeline.toml" 2>/dev/null)
EXIT42=$?

check_exit "chained env exits 0" "$EXIT42" 0
check_eq "both forwarded vars in main" "$(cat "$T42/result.txt" 2>/dev/null | tr -d '\n')" "alpha-beta"

rm -rf "$T42"

# Test 43: Pre_build exports visible to subsequent pre_build hooks
echo ""
echo "=== Test 43: Env forwarding between hooks ==="
T43=$(mktemp -d)

cat > "$T43/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-env-chain"

[[targets]]
name = "env-chained"
command = "echo done > cmd.txt"
pre_build = ["echo BUILDCTL_ENV:SEED=hello", "echo $SEED > hook2_saw.txt"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT43=$($BUILDCTL build --config "$T43/pipeline.toml" 2>/dev/null)
EXIT43=$?

check_exit "inter-hook env exits 0" "$EXIT43" 0
check_eq "second hook sees first hooks export" "$(cat "$T43/hook2_saw.txt" 2>/dev/null | tr -d '\n')" "hello"

rm -rf "$T43"

# Test 44: Pre_build exports do NOT carry into post_build
echo ""
echo "=== Test 44: Pre-build env isolated from post-build ==="
T44=$(mktemp -d)

cat > "$T44/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "env-isolation"

[[targets]]
name = "isolated"
command = "echo main"
pre_build = ["echo BUILDCTL_ENV:PRE_SECRET=leaked"]
post_build = ["echo marker_$PRE_SECRET > post_check.txt"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT44=$($BUILDCTL build --config "$T44/pipeline.toml" 2>/dev/null)
EXIT44=$?

check_exit "env isolation exits 0" "$EXIT44" 0
POST_VAL=$(cat "$T44/post_check.txt" 2>/dev/null | tr -d '\n')
# If pre_build exports are properly isolated, PRE_SECRET is not set in post_build
# so output is "marker_" (empty after underscore)
check_eq "post_build does not see pre_build export" "$POST_VAL" "marker_"

rm -rf "$T44"

# Test 45: Post-build hook chain with env forwarding between post hooks
echo ""
echo "=== Test 45: Post-build hook chain with env forwarding ==="
T45=$(mktemp -d)

cat > "$T45/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "post-chain-env"

[[targets]]
name = "post-chained"
command = "echo main > main.txt"
post_build = ["echo BUILDCTL_ENV:ARTIFACT=built.tar", "echo $ARTIFACT > artifact_check.txt"]
inputs = []
outputs = ["main.txt"]
dependencies = []
TOMLEOF

OUT45=$($BUILDCTL build --config "$T45/pipeline.toml" 2>/dev/null)
EXIT45=$?

check_exit "post chain env exits 0" "$EXIT45" 0
check_eq "post hook 2 sees post hook 1 export" "$(cat "$T45/artifact_check.txt" 2>/dev/null | tr -d '\n')" "built.tar"

rm -rf "$T45"

# Test 46: Hooks inherit target env
echo ""
echo "=== Test 46: Hooks inherit target env ==="
T46=$(mktemp -d)

cat > "$T46/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-env-inherit"

[[targets]]
name = "inherited"
command = "echo $BASE_VAR > cmd.txt"
pre_build = ["echo $BASE_VAR > pre_check.txt"]
post_build = ["echo $BASE_VAR > post_check.txt"]
inputs = []
outputs = []
dependencies = []

[targets.env]
BASE_VAR = "from-target"
TOMLEOF

OUT46=$($BUILDCTL build --config "$T46/pipeline.toml" 2>/dev/null)
EXIT46=$?

check_exit "hook env inherit exits 0" "$EXIT46" 0
check_eq "pre_build sees target env" "$(cat "$T46/pre_check.txt" 2>/dev/null | tr -d '\n')" "from-target"
check_eq "command sees target env" "$(cat "$T46/cmd.txt" 2>/dev/null | tr -d '\n')" "from-target"
check_eq "post_build sees target env" "$(cat "$T46/post_check.txt" 2>/dev/null | tr -d '\n')" "from-target"

rm -rf "$T46"

# Test 47: Shared timeout across hooks and command
echo ""
echo "=== Test 47: Shared timeout budget ==="
T47=$(mktemp -d)

cat > "$T47/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "shared-timeout"

[[targets]]
name = "slow-hooks"
command = "sleep 60"
pre_build = ["sleep 2"]
inputs = []
outputs = []
dependencies = []
timeout = 4
TOMLEOF

OUT47=$($BUILDCTL build --config "$T47/pipeline.toml" 2>/dev/null)
EXIT47=$?

check_exit "shared timeout exits 1" "$EXIT47" 1
STATUS47=$(echo "$OUT47" | jq -r '.targets[0].status' 2>/dev/null)
check_eq "shared timeout target failed" "$STATUS47" "failed"

rm -rf "$T47"

# Test 48: Hooks included in cache key
echo ""
echo "=== Test 48: Hook arrays in cache key ==="
T48=$(mktemp -d)

cat > "$T48/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-cache"

[[targets]]
name = "keyed"
command = "echo same"
pre_build = ["echo v1"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT48a=$($BUILDCTL build --config "$T48/pipeline.toml" 2>/dev/null)
KEY48a=$(echo "$OUT48a" | jq -r '.targets[0].cache_key' 2>/dev/null)

# Change pre_build hook
cat > "$T48/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-cache"

[[targets]]
name = "keyed"
command = "echo same"
pre_build = ["echo v2"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

$BUILDCTL clean --config "$T48/pipeline.toml" 2>/dev/null
OUT48b=$($BUILDCTL build --config "$T48/pipeline.toml" 2>/dev/null)
KEY48b=$(echo "$OUT48b" | jq -r '.targets[0].cache_key' 2>/dev/null)

TOTAL=$((TOTAL + 1))
if [ "$KEY48a" != "$KEY48b" ] && [ -n "$KEY48a" ] && [ -n "$KEY48b" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache keys differ when hooks change"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache keys differ when hooks change (a=$KEY48a b=$KEY48b)"
fi

rm -rf "$T48"

# Test 49: Cache key includes dependency names (correction)
echo ""
echo "=== Test 49: Cache key includes dependency names ==="
T49=$(mktemp -d)

cat > "$T49/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "dep-cache-key"

[[targets]]
name = "A"
command = "echo a"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "B"
command = "echo b"
inputs = []
outputs = []
dependencies = ["A"]
TOMLEOF

OUT49a=$($BUILDCTL build --config "$T49/pipeline.toml" 2>/dev/null)
KEY49a=$(echo "$OUT49a" | jq -r '.targets[] | select(.name=="B") | .cache_key' 2>/dev/null)

# Change B's dependencies to empty
cat > "$T49/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "dep-cache-key"

[[targets]]
name = "A"
command = "echo a"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "B"
command = "echo b"
inputs = []
outputs = []
dependencies = []
TOMLEOF

$BUILDCTL clean --config "$T49/pipeline.toml" 2>/dev/null
OUT49b=$($BUILDCTL build --config "$T49/pipeline.toml" 2>/dev/null)
KEY49b=$(echo "$OUT49b" | jq -r '.targets[] | select(.name=="B") | .cache_key' 2>/dev/null)

TOTAL=$((TOTAL + 1))
if [ "$KEY49a" != "$KEY49b" ] && [ -n "$KEY49a" ] && [ -n "$KEY49b" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache keys differ when dependencies change"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache keys differ when dependencies change (key_a=$KEY49a key_b=$KEY49b)"
fi

rm -rf "$T49"

# Test 50: Cache key includes output paths (correction)
echo ""
echo "=== Test 50: Cache key includes output paths ==="
T50=$(mktemp -d)

cat > "$T50/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "output-cache-key"

[[targets]]
name = "outkeyed"
command = "echo x"
inputs = []
outputs = ["out1.txt"]
dependencies = []
TOMLEOF

OUT50a=$($BUILDCTL build --config "$T50/pipeline.toml" 2>/dev/null)
KEY50a=$(echo "$OUT50a" | jq -r '.targets[0].cache_key' 2>/dev/null)

cat > "$T50/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "output-cache-key"

[[targets]]
name = "outkeyed"
command = "echo x"
inputs = []
outputs = ["out2.txt"]
dependencies = []
TOMLEOF

$BUILDCTL clean --config "$T50/pipeline.toml" 2>/dev/null
OUT50b=$($BUILDCTL build --config "$T50/pipeline.toml" 2>/dev/null)
KEY50b=$(echo "$OUT50b" | jq -r '.targets[0].cache_key' 2>/dev/null)

TOTAL=$((TOTAL + 1))
if [ "$KEY50a" != "$KEY50b" ] && [ -n "$KEY50a" ] && [ -n "$KEY50b" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache keys differ when output paths change"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache keys differ when output paths change (a=$KEY50a b=$KEY50b)"
fi

rm -rf "$T50"

# Test 51: Non-BUILDCTL_ENV stdout lines are ignored
echo ""
echo "=== Test 51: Non-export stdout lines ignored ==="
T51=$(mktemp -d)

cat > "$T51/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "noise-filter"

[[targets]]
name = "noisy"
command = "echo $GOT_IT > check.txt"
pre_build = ["echo noise_line_1 && echo BUILDCTL_ENV:GOT_IT=yes && echo noise_line_2"]
inputs = []
outputs = ["check.txt"]
dependencies = []
TOMLEOF

OUT51=$($BUILDCTL build --config "$T51/pipeline.toml" 2>/dev/null)
EXIT51=$?

check_exit "noise filter exits 0" "$EXIT51" 0
check_eq "env var extracted despite noise" "$(cat "$T51/check.txt" 2>/dev/null | tr -d '\n')" "yes"

rm -rf "$T51"

# Test 52: Hook chain with both pre and post arrays
echo ""
echo "=== Test 52: Combined pre and post hook chains ==="
T52=$(mktemp -d)

cat > "$T52/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "full-hooks"

[[targets]]
name = "full"
command = "echo main >> order.txt"
pre_build = ["echo pre1 >> order.txt", "echo pre2 >> order.txt"]
post_build = ["echo post1 >> order.txt", "echo post2 >> order.txt"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT52=$($BUILDCTL build --config "$T52/pipeline.toml" 2>/dev/null)
EXIT52=$?

check_exit "full hooks exits 0" "$EXIT52" 0
LINE52_1=$(sed -n '1p' "$T52/order.txt" 2>/dev/null)
LINE52_2=$(sed -n '2p' "$T52/order.txt" 2>/dev/null)
LINE52_3=$(sed -n '3p' "$T52/order.txt" 2>/dev/null)
LINE52_4=$(sed -n '4p' "$T52/order.txt" 2>/dev/null)
LINE52_5=$(sed -n '5p' "$T52/order.txt" 2>/dev/null)
check_eq "pre1 first" "$LINE52_1" "pre1"
check_eq "pre2 second" "$LINE52_2" "pre2"
check_eq "main third" "$LINE52_3" "main"
check_eq "post1 fourth" "$LINE52_4" "post1"
check_eq "post2 fifth" "$LINE52_5" "post2"

rm -rf "$T52"

# Test 53: Env export with '=' in value
echo ""
echo "=== Test 53: Env export with equals in value ==="
T53=$(mktemp -d)

cat > "$T53/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "env-equals"

[[targets]]
name = "equals"
command = "echo \"$CONN_STR\" > conn.txt"
pre_build = ["echo BUILDCTL_ENV:CONN_STR=host=db:port=5432"]
inputs = []
outputs = ["conn.txt"]
dependencies = []
TOMLEOF

OUT53=$($BUILDCTL build --config "$T53/pipeline.toml" 2>/dev/null)
EXIT53=$?

check_exit "env equals exits 0" "$EXIT53" 0
check_eq "value with equals preserved" "$(cat "$T53/conn.txt" 2>/dev/null | tr -d '\n')" "host=db:port=5432"

rm -rf "$T53"

# Test 54: Hook chain length affects cache key
echo ""
echo "=== Test 54: Hook chain length in cache key ==="
T54=$(mktemp -d)

cat > "$T54/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "chain-len-key"

[[targets]]
name = "len-test"
command = "echo same"
pre_build = ["echo a"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT54a=$($BUILDCTL build --config "$T54/pipeline.toml" 2>/dev/null)
KEY54a=$(echo "$OUT54a" | jq -r '.targets[0].cache_key' 2>/dev/null)

# Two hooks instead of one
cat > "$T54/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "chain-len-key"

[[targets]]
name = "len-test"
command = "echo same"
pre_build = ["echo a", "echo b"]
inputs = []
outputs = []
dependencies = []
TOMLEOF

$BUILDCTL clean --config "$T54/pipeline.toml" 2>/dev/null
OUT54b=$($BUILDCTL build --config "$T54/pipeline.toml" 2>/dev/null)
KEY54b=$(echo "$OUT54b" | jq -r '.targets[0].cache_key' 2>/dev/null)

TOTAL=$((TOTAL + 1))
if [ "$KEY54a" != "$KEY54b" ] && [ -n "$KEY54a" ] && [ -n "$KEY54b" ]; then
    PASS=$((PASS + 1))
    echo "  PASS: cache key changes with hook chain length"
else
    FAIL=$((FAIL + 1))
    echo "  FAIL: cache key changes with hook chain length (a=$KEY54a b=$KEY54b)"
fi

rm -rf "$T54"

# Test 55: Hooks with dependent target - failure propagates skip
echo ""
echo "=== Test 55: Hook failure propagates skip ==="
T55=$(mktemp -d)

cat > "$T55/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-skip-prop"

[[targets]]
name = "failing-hooks"
command = "echo should-not-run"
pre_build = ["exit 1"]
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "depends-on-hooked"
command = "echo should-also-not-run > dep.txt"
inputs = []
outputs = []
dependencies = ["failing-hooks"]
TOMLEOF

OUT55=$($BUILDCTL build --config "$T55/pipeline.toml" --parallel 1 2>/dev/null)
EXIT55=$?

check_exit "hook skip propagation exits 1" "$EXIT55" 1
STATUS55_FAIL=$(echo "$OUT55" | jq -r '.targets[] | select(.name=="failing-hooks") | .status' 2>/dev/null)
check_eq "hooked target failed" "$STATUS55_FAIL" "failed"
STATUS55_SKIP=$(echo "$OUT55" | jq -r '.targets[] | select(.name=="depends-on-hooked") | .status' 2>/dev/null)
check_eq "dependent target skipped" "$STATUS55_SKIP" "skipped"
check "dependent output not created" test ! -f "$T55/dep.txt"

rm -rf "$T55"

# Test 56: BUILDCTL_ENV key validation - invalid keys are silently ignored
echo ""
echo "=== Test 56: Env export key validation ==="
T56=$(mktemp -d)

cat > "$T56/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "key-validation"

[[targets]]
name = "key-check"
command = "echo $VALID_KEY > result.txt"
pre_build = ["echo BUILDCTL_ENV:VALID_KEY=accepted && echo BUILDCTL_ENV:2DIGIT=bad && echo BUILDCTL_ENV:HAS-DASH=bad && echo BUILDCTL_ENV:=empty_key && echo BUILDCTL_ENV:NOEQ"]
inputs = []
outputs = ["result.txt"]
dependencies = []
TOMLEOF

OUT56=$($BUILDCTL build --config "$T56/pipeline.toml" 2>/dev/null)
EXIT56=$?

check_exit "key validation exits 0" "$EXIT56" 0
RESULT56=$(cat "$T56/result.txt" 2>/dev/null | tr -d '\n')
check_eq "only valid identifier key accepted" "$RESULT56" "accepted"

rm -rf "$T56"

# Test 57: Pre_build export overrides same-named target env
echo ""
echo "=== Test 57: Pre-build export overrides target env ==="
T57=$(mktemp -d)

cat > "$T57/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "env-override"

[[targets]]
name = "override-target"
command = "echo $BUILD_MODE > result.txt"
pre_build = ["echo BUILDCTL_ENV:BUILD_MODE=from_hook"]
inputs = []
outputs = ["result.txt"]
dependencies = []

[targets.env]
BUILD_MODE = "from_target"
TOMLEOF

OUT57=$($BUILDCTL build --config "$T57/pipeline.toml" 2>/dev/null)
EXIT57=$?

check_exit "override exits 0" "$EXIT57" 0
RESULT57=$(cat "$T57/result.txt" 2>/dev/null | tr -d '\n')
check_eq "pre_build export overrides target env" "$RESULT57" "from_hook"

rm -rf "$T57"

# Test 58: Main command BUILDCTL_ENV stdout is NOT parsed for env forwarding
echo ""
echo "=== Test 58: Main command env output not parsed ==="
T58=$(mktemp -d)

cat > "$T58/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "main-no-parse"

[[targets]]
name = "check-main"
command = "echo BUILDCTL_ENV:FROM_MAIN=leaked && echo done > cmd.txt"
pre_build = ["echo BUILDCTL_ENV:PRE_MARKER=pre_ok"]
post_build = ["echo marker=$PRE_MARKER from_main=$FROM_MAIN > post.txt"]
inputs = []
outputs = ["cmd.txt"]
dependencies = []
TOMLEOF

OUT58=$($BUILDCTL build --config "$T58/pipeline.toml" 2>/dev/null)
EXIT58=$?

check_exit "main no-parse exits 0" "$EXIT58" 0
POST58=$(cat "$T58/post.txt" 2>/dev/null | tr -d '\n')
check_eq "post_build sees neither pre nor main exports" "$POST58" "marker= from_main="

rm -rf "$T58"

# Test 59: BUILDCTL_ENV with no equals sign is silently ignored
echo ""
echo "=== Test 59: Env export no equals ignored ==="
T59=$(mktemp -d)

cat > "$T59/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "no-equals"

[[targets]]
name = "noequals"
command = "echo val=$VALID > result.txt"
pre_build = ["echo BUILDCTL_ENV:NOEQUALS && echo BUILDCTL_ENV:VALID=ok"]
inputs = []
outputs = ["result.txt"]
dependencies = []
TOMLEOF

OUT59=$($BUILDCTL build --config "$T59/pipeline.toml" 2>/dev/null)
EXIT59=$?

check_exit "no-equals exits 0" "$EXIT59" 0
RESULT59=$(cat "$T59/result.txt" 2>/dev/null | tr -d '\n')
check_eq "no-equals line ignored, valid line accepted" "$RESULT59" "val=ok"

rm -rf "$T59"

# Test 60: BUILDCTL_ENV with empty value is accepted
echo ""
echo "=== Test 60: Env export empty value accepted ==="
T60=$(mktemp -d)

cat > "$T60/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "empty-value"

[[targets]]
name = "emptyval"
command = "echo marker_$EMPTY_VAL > result.txt"
pre_build = ["echo BUILDCTL_ENV:EMPTY_VAL="]
inputs = []
outputs = ["result.txt"]
dependencies = []
TOMLEOF

OUT60=$($BUILDCTL build --config "$T60/pipeline.toml" 2>/dev/null)
EXIT60=$?

check_exit "empty value exits 0" "$EXIT60" 0
RESULT60=$(cat "$T60/result.txt" 2>/dev/null | tr -d '\n')
check_eq "empty value accepted" "$RESULT60" "marker_"

rm -rf "$T60"

# ================================================================
# Round 4 Tests: deps command - dependency analysis
# ================================================================

# Test 61: deps command - direct and transitive deps
echo ""
echo "=== Test 61: deps - direct and transitive deps ==="
T61=$(mktemp -d)

cat > "$T61/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "deps-test"

[[targets]]
name = "a"
command = "echo a"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "b"
command = "echo b"
dependencies = ["a"]
inputs = []
outputs = []

[[targets]]
name = "c"
command = "echo c"
dependencies = ["b"]
inputs = []
outputs = []

[[targets]]
name = "d"
command = "echo d"
dependencies = ["a", "c"]
inputs = []
outputs = []
TOMLEOF

OUT61=$($BUILDCTL deps --config "$T61/pipeline.toml" c 2>/dev/null)
EXIT61=$?

check_exit "deps exits 0" "$EXIT61" 0
TARGET61=$(echo "$OUT61" | jq -r '.target' 2>/dev/null)
check_eq "deps target name" "$TARGET61" "c"
DIRECT61=$(echo "$OUT61" | jq -r '.direct_deps | join(",")' 2>/dev/null)
check_eq "deps direct deps" "$DIRECT61" "b"
TRANS61=$(echo "$OUT61" | jq -r '.transitive_deps | join(",")' 2>/dev/null)
check_eq "deps transitive deps" "$TRANS61" "a,b"

rm -rf "$T61"

# Test 62: deps command - reverse deps
echo ""
echo "=== Test 62: deps - reverse deps ==="
T62=$(mktemp -d)

cat > "$T62/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "rdeps-test"

[[targets]]
name = "lib"
command = "echo lib"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "app"
command = "echo app"
dependencies = ["lib"]
inputs = []
outputs = []

[[targets]]
name = "test"
command = "echo test"
dependencies = ["app"]
inputs = []
outputs = []

[[targets]]
name = "lint"
command = "echo lint"
dependencies = ["lib"]
inputs = []
outputs = []
TOMLEOF

OUT62=$($BUILDCTL deps --config "$T62/pipeline.toml" lib 2>/dev/null)
EXIT62=$?

check_exit "rdeps exits 0" "$EXIT62" 0
RDEPS62=$(echo "$OUT62" | jq -r '.reverse_deps | join(",")' 2>/dev/null)
check_eq "reverse deps sorted" "$RDEPS62" "app,lint,test"
DIRECT62=$(echo "$OUT62" | jq -r '.direct_deps | length' 2>/dev/null)
check_eq "lib has no deps" "$DIRECT62" "0"

rm -rf "$T62"

# Test 63: deps command - unknown target error
echo ""
echo "=== Test 63: deps - unknown target ==="
T63=$(mktemp -d)

cat > "$T63/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "unknown-test"

[[targets]]
name = "only"
command = "echo only"
dependencies = []
inputs = []
outputs = []
TOMLEOF

OUT63=$($BUILDCTL deps --config "$T63/pipeline.toml" nonexistent 2>/dev/null)
EXIT63=$?

check_exit "unknown target exits 1" "$EXIT63" 1
ERR63=$(echo "$OUT63" | jq -r '.error' 2>/dev/null)
check_contains "error mentions target" "$ERR63" "nonexistent"

rm -rf "$T63"

# Test 64: deps --why with direct dependency
echo ""
echo "=== Test 64: deps --why direct dep ==="
T64=$(mktemp -d)

cat > "$T64/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "why-direct"

[[targets]]
name = "base"
command = "echo base"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "top"
command = "echo top"
dependencies = ["base"]
inputs = []
outputs = []
TOMLEOF

OUT64=$($BUILDCTL deps --config "$T64/pipeline.toml" --why top base 2>/dev/null)
EXIT64=$?

check_exit "why direct exits 0" "$EXIT64" 0
PATHS64=$(echo "$OUT64" | jq -r '.paths | length' 2>/dev/null)
check_eq "one direct path" "$PATHS64" "1"
PATH64=$(echo "$OUT64" | jq -r '.paths[0] | join("->")' 2>/dev/null)
check_eq "direct path content" "$PATH64" "top->base"

rm -rf "$T64"

# Test 65: deps --why with diamond dependency (multiple paths)
echo ""
echo "=== Test 65: deps --why diamond ==="
T65=$(mktemp -d)

cat > "$T65/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "why-diamond"

[[targets]]
name = "root"
command = "echo root"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "left"
command = "echo left"
dependencies = ["root"]
inputs = []
outputs = []

[[targets]]
name = "right"
command = "echo right"
dependencies = ["root"]
inputs = []
outputs = []

[[targets]]
name = "top"
command = "echo top"
dependencies = ["left", "right"]
inputs = []
outputs = []
TOMLEOF

OUT65=$($BUILDCTL deps --config "$T65/pipeline.toml" --why top root 2>/dev/null)
EXIT65=$?

check_exit "why diamond exits 0" "$EXIT65" 0
PATHS65=$(echo "$OUT65" | jq -r '.paths | length' 2>/dev/null)
check_eq "two paths in diamond" "$PATHS65" "2"
P65_0=$(echo "$OUT65" | jq -r '.paths[0] | join("->")' 2>/dev/null)
P65_1=$(echo "$OUT65" | jq -r '.paths[1] | join("->")' 2>/dev/null)
check_eq "first path (shorter or lex)" "$P65_0" "top->left->root"
check_eq "second path" "$P65_1" "top->right->root"

rm -rf "$T65"

# Test 66: deps --why with no dependency (empty paths)
echo ""
echo "=== Test 66: deps --why no dep ==="
T66=$(mktemp -d)

cat > "$T66/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "why-nodep"

[[targets]]
name = "x"
command = "echo x"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "y"
command = "echo y"
dependencies = []
inputs = []
outputs = []
TOMLEOF

OUT66=$($BUILDCTL deps --config "$T66/pipeline.toml" --why x y 2>/dev/null)
EXIT66=$?

check_exit "why no-dep exits 0" "$EXIT66" 0
PATHS66=$(echo "$OUT66" | jq -r '.paths | length' 2>/dev/null)
check_eq "empty paths when no dep" "$PATHS66" "0"

rm -rf "$T66"

# Test 67: deps --why unknown target error
echo ""
echo "=== Test 67: deps --why unknown target ==="
T67=$(mktemp -d)

cat > "$T67/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "why-unknown"

[[targets]]
name = "only"
command = "echo only"
dependencies = []
inputs = []
outputs = []
TOMLEOF

OUT67=$($BUILDCTL deps --config "$T67/pipeline.toml" --why only ghost 2>/dev/null)
EXIT67=$?

check_exit "why unknown exits 1" "$EXIT67" 1
ERR67=$(echo "$OUT67" | jq -r '.error' 2>/dev/null)
check_contains "why error mentions ghost" "$ERR67" "ghost"

rm -rf "$T67"

# Test 68: deps with imported config
echo ""
echo "=== Test 68: deps with imports ==="
T68=$(mktemp -d)

cat > "$T68/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "deps-imports"
imports = ["sub.toml"]

[[targets]]
name = "main-target"
command = "echo main"
dependencies = ["imported-target"]
inputs = []
outputs = []
TOMLEOF

cat > "$T68/sub.toml" << 'TOMLEOF'
[pipeline]
name = "sub"

[[targets]]
name = "imported-target"
command = "echo imported"
dependencies = []
inputs = []
outputs = []
TOMLEOF

OUT68=$($BUILDCTL deps --config "$T68/pipeline.toml" main-target 2>/dev/null)
EXIT68=$?

check_exit "deps with imports exits 0" "$EXIT68" 0
TRANS68=$(echo "$OUT68" | jq -r '.transitive_deps | join(",")' 2>/dev/null)
check_eq "deps sees imported target" "$TRANS68" "imported-target"

rm -rf "$T68"

# Test 69: deps --why transitive chain (3 hops)
echo ""
echo "=== Test 69: deps --why transitive chain ==="
T69=$(mktemp -d)

cat > "$T69/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "chain"

[[targets]]
name = "a"
command = "echo a"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "b"
command = "echo b"
dependencies = ["a"]
inputs = []
outputs = []

[[targets]]
name = "c"
command = "echo c"
dependencies = ["b"]
inputs = []
outputs = []

[[targets]]
name = "d"
command = "echo d"
dependencies = ["c"]
inputs = []
outputs = []
TOMLEOF

OUT69=$($BUILDCTL deps --config "$T69/pipeline.toml" --why d a 2>/dev/null)
EXIT69=$?

check_exit "why chain exits 0" "$EXIT69" 0
PATHS69=$(echo "$OUT69" | jq -r '.paths | length' 2>/dev/null)
check_eq "one chain path" "$PATHS69" "1"
PATH69=$(echo "$OUT69" | jq -r '.paths[0] | join("->")' 2>/dev/null)
check_eq "chain path d->c->b->a" "$PATH69" "d->c->b->a"

rm -rf "$T69"

# Test 70: deps on leaf target (no deps, has reverse deps)
echo ""
echo "=== Test 70: deps on leaf target ==="
T70=$(mktemp -d)

cat > "$T70/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "leaf-test"

[[targets]]
name = "leaf"
command = "echo leaf"
dependencies = []
inputs = []
outputs = []

[[targets]]
name = "consumer"
command = "echo consumer"
dependencies = ["leaf"]
inputs = []
outputs = []
TOMLEOF

OUT70=$($BUILDCTL deps --config "$T70/pipeline.toml" leaf 2>/dev/null)
EXIT70=$?

check_exit "leaf deps exits 0" "$EXIT70" 0
DIRECT70=$(echo "$OUT70" | jq -r '.direct_deps | length' 2>/dev/null)
check_eq "leaf has 0 direct deps" "$DIRECT70" "0"
TRANS70=$(echo "$OUT70" | jq -r '.transitive_deps | length' 2>/dev/null)
check_eq "leaf has 0 transitive deps" "$TRANS70" "0"
RDEPS70=$(echo "$OUT70" | jq -r '.reverse_deps | join(",")' 2>/dev/null)
check_eq "leaf has reverse deps" "$RDEPS70" "consumer"

rm -rf "$T70"

# Test 71: affected - single file triggers direct + transitive rebuild
echo ""
echo "=== Test 71: affected - single file rebuild chain ==="
T71=$(mktemp -d)

cat > "$T71/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "affected-test"

[[targets]]
name = "lib"
command = "echo lib"
inputs = ["src/lib.go"]
outputs = ["lib.o"]
dependencies = []

[[targets]]
name = "app"
command = "echo app"
inputs = ["src/app.go"]
outputs = ["app.bin"]
dependencies = ["lib"]

[[targets]]
name = "deploy"
command = "echo deploy"
inputs = ["config/deploy.yaml"]
outputs = []
dependencies = ["app"]
TOMLEOF

OUT71=$($BUILDCTL deps --config "$T71/pipeline.toml" --affected src/lib.go 2>/dev/null)
EXIT71=$?

check_exit "affected exits 0" "$EXIT71" 0
# Topological order: lib (direct), app (transitive), deploy (transitive)
COUNT71=$(echo "$OUT71" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "affected has 3 targets" "$COUNT71" "3"
FIRST71=$(echo "$OUT71" | jq -r '.rebuild_order[0].target' 2>/dev/null)
check_eq "affected first is lib" "$FIRST71" "lib"
FIRST71_DIRECT=$(echo "$OUT71" | jq -r '.rebuild_order[0].direct' 2>/dev/null)
check_eq "lib is direct" "$FIRST71_DIRECT" "true"
SECOND71=$(echo "$OUT71" | jq -r '.rebuild_order[1].target' 2>/dev/null)
check_eq "affected second is app" "$SECOND71" "app"
SECOND71_DIRECT=$(echo "$OUT71" | jq -r '.rebuild_order[1].direct' 2>/dev/null)
check_eq "app is transitive" "$SECOND71_DIRECT" "false"
THIRD71=$(echo "$OUT71" | jq -r '.rebuild_order[2].target' 2>/dev/null)
check_eq "affected third is deploy" "$THIRD71" "deploy"

rm -rf "$T71"

# Test 72: affected - multiple files touching different targets
echo ""
echo "=== Test 72: affected - multiple files ==="
T72=$(mktemp -d)

cat > "$T72/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "multi-affected"

[[targets]]
name = "a"
command = "echo a"
inputs = ["file_a.txt"]
outputs = []
dependencies = []

[[targets]]
name = "b"
command = "echo b"
inputs = ["file_b.txt"]
outputs = []
dependencies = []

[[targets]]
name = "c"
command = "echo c"
inputs = ["file_c.txt"]
outputs = []
dependencies = ["a", "b"]
TOMLEOF

OUT72=$($BUILDCTL deps --config "$T72/pipeline.toml" --affected file_a.txt file_b.txt 2>/dev/null)
EXIT72=$?

check_exit "multi affected exits 0" "$EXIT72" 0
COUNT72=$(echo "$OUT72" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "multi affected has 3 targets" "$COUNT72" "3"
# a and b are both direct, c is transitive (depends on both)
NAMES72=$(echo "$OUT72" | jq -r '[.rebuild_order[].target] | join(",")' 2>/dev/null)
check_eq "multi affected topo order" "$NAMES72" "a,b,c"
C_DIRECT72=$(echo "$OUT72" | jq -r '.rebuild_order[2].direct' 2>/dev/null)
check_eq "c is transitive in multi" "$C_DIRECT72" "false"

rm -rf "$T72"

# Test 73: affected - no matching files
echo ""
echo "=== Test 73: affected - no match ==="
T73=$(mktemp -d)

cat > "$T73/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "no-match"

[[targets]]
name = "x"
command = "echo x"
inputs = ["real.txt"]
outputs = []
dependencies = []
TOMLEOF

OUT73=$($BUILDCTL deps --config "$T73/pipeline.toml" --affected nonexistent.txt 2>/dev/null)
EXIT73=$?

check_exit "no match exits 0" "$EXIT73" 0
COUNT73=$(echo "$OUT73" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "no match empty rebuild" "$COUNT73" "0"

rm -rf "$T73"

# Test 74: affected - diamond dependency deduplication
echo ""
echo "=== Test 74: affected - diamond dedup ==="
T74=$(mktemp -d)

cat > "$T74/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "diamond-affected"

[[targets]]
name = "base"
command = "echo base"
inputs = ["base.go"]
outputs = []
dependencies = []

[[targets]]
name = "left"
command = "echo left"
inputs = ["left.go"]
outputs = []
dependencies = ["base"]

[[targets]]
name = "right"
command = "echo right"
inputs = ["right.go"]
outputs = []
dependencies = ["base"]

[[targets]]
name = "top"
command = "echo top"
inputs = ["top.go"]
outputs = []
dependencies = ["left", "right"]
TOMLEOF

OUT74=$($BUILDCTL deps --config "$T74/pipeline.toml" --affected base.go 2>/dev/null)
EXIT74=$?

check_exit "diamond affected exits 0" "$EXIT74" 0
COUNT74=$(echo "$OUT74" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "diamond affected has 4 targets" "$COUNT74" "4"
# Topo order: base (direct), left, right, top (all transitive)
FIRST74=$(echo "$OUT74" | jq -r '.rebuild_order[0].target' 2>/dev/null)
check_eq "diamond first is base" "$FIRST74" "base"
LAST74=$(echo "$OUT74" | jq -r '.rebuild_order[3].target' 2>/dev/null)
check_eq "diamond last is top" "$LAST74" "top"
LAST74_DIRECT=$(echo "$OUT74" | jq -r '.rebuild_order[3].direct' 2>/dev/null)
check_eq "top is transitive" "$LAST74_DIRECT" "false"

rm -rf "$T74"

# Test 75: affected - target with affected file AND transitive dep on another affected target
echo ""
echo "=== Test 75: affected - direct AND transitive ==="
T75=$(mktemp -d)

cat > "$T75/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "both-affected"

[[targets]]
name = "dep"
command = "echo dep"
inputs = ["shared.go"]
outputs = []
dependencies = []

[[targets]]
name = "consumer"
command = "echo consumer"
inputs = ["shared.go", "extra.go"]
outputs = []
dependencies = ["dep"]
TOMLEOF

OUT75=$($BUILDCTL deps --config "$T75/pipeline.toml" --affected shared.go 2>/dev/null)
EXIT75=$?

check_exit "both affected exits 0" "$EXIT75" 0
COUNT75=$(echo "$OUT75" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "both affected has 2" "$COUNT75" "2"
# consumer has shared.go in its own inputs AND depends on dep which also has it
# consumer.direct should be true (its own inputs include an affected file)
CONSUMER_DIRECT75=$(echo "$OUT75" | jq -r '.rebuild_order[1].direct' 2>/dev/null)
check_eq "consumer is direct (own input)" "$CONSUMER_DIRECT75" "true"

rm -rf "$T75"

# Test 76: affected with imported config
echo ""
echo "=== Test 76: affected with imports ==="
T76=$(mktemp -d)
mkdir -p "$T76/sub"

cat > "$T76/sub/imported.toml" << 'TOMLEOF'
[[targets]]
name = "imported-lib"
command = "echo imported"
inputs = ["vendor/lib.c"]
outputs = []
dependencies = []
TOMLEOF

cat > "$T76/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "import-affected"
imports = ["sub/imported.toml"]

[[targets]]
name = "main-app"
command = "echo main"
inputs = ["src/main.go"]
outputs = []
dependencies = ["imported-lib"]
TOMLEOF

OUT76=$($BUILDCTL deps --config "$T76/pipeline.toml" --affected vendor/lib.c 2>/dev/null)
EXIT76=$?

check_exit "import affected exits 0" "$EXIT76" 0
COUNT76=$(echo "$OUT76" | jq '.rebuild_order | length' 2>/dev/null)
check_eq "import affected has 2" "$COUNT76" "2"
FIRST76=$(echo "$OUT76" | jq -r '.rebuild_order[0].target' 2>/dev/null)
check_eq "imported-lib first" "$FIRST76" "imported-lib"
FIRST76_D=$(echo "$OUT76" | jq -r '.rebuild_order[0].direct' 2>/dev/null)
check_eq "imported-lib is direct" "$FIRST76_D" "true"
SECOND76=$(echo "$OUT76" | jq -r '.rebuild_order[1].target' 2>/dev/null)
check_eq "main-app second" "$SECOND76" "main-app"

rm -rf "$T76"

# Test 77: affected --plan - linear chain produces one-per-layer
echo ""
echo "=== Test 77: affected --plan - linear chain ==="
T77=$(mktemp -d)

cat > "$T77/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "plan-chain"

[[targets]]
name = "base"
command = "echo base"
inputs = ["base.c"]
outputs = []
dependencies = []

[[targets]]
name = "mid"
command = "echo mid"
inputs = ["mid.c"]
outputs = []
dependencies = ["base"]

[[targets]]
name = "top"
command = "echo top"
inputs = ["top.c"]
outputs = []
dependencies = ["mid"]
TOMLEOF

OUT77=$($BUILDCTL deps --config "$T77/pipeline.toml" --affected --plan base.c 2>/dev/null)
EXIT77=$?

check_exit "plan chain exits 0" "$EXIT77" 0
LAYERS77=$(echo "$OUT77" | jq '.rebuild_plan | length' 2>/dev/null)
check_eq "plan chain has 3 layers" "$LAYERS77" "3"
L77_0=$(echo "$OUT77" | jq -r '.rebuild_plan[0][0].target' 2>/dev/null)
check_eq "plan layer 0 is base" "$L77_0" "base"
L77_0_D=$(echo "$OUT77" | jq -r '.rebuild_plan[0][0].direct' 2>/dev/null)
check_eq "plan layer 0 base is direct" "$L77_0_D" "true"
L77_1=$(echo "$OUT77" | jq -r '.rebuild_plan[1][0].target' 2>/dev/null)
check_eq "plan layer 1 is mid" "$L77_1" "mid"
L77_1_D=$(echo "$OUT77" | jq -r '.rebuild_plan[1][0].direct' 2>/dev/null)
check_eq "plan layer 1 mid is transitive" "$L77_1_D" "false"
L77_2=$(echo "$OUT77" | jq -r '.rebuild_plan[2][0].target' 2>/dev/null)
check_eq "plan layer 2 is top" "$L77_2" "top"

rm -rf "$T77"

# Test 78: affected --plan - diamond produces parallel middle layer
echo ""
echo "=== Test 78: affected --plan - diamond parallel ==="
T78=$(mktemp -d)

cat > "$T78/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "plan-diamond"

[[targets]]
name = "foundation"
command = "echo foundation"
inputs = ["foundation.go"]
outputs = []
dependencies = []

[[targets]]
name = "alpha"
command = "echo alpha"
inputs = ["alpha.go"]
outputs = []
dependencies = ["foundation"]

[[targets]]
name = "beta"
command = "echo beta"
inputs = ["beta.go"]
outputs = []
dependencies = ["foundation"]

[[targets]]
name = "final"
command = "echo final"
inputs = ["final.go"]
outputs = []
dependencies = ["alpha", "beta"]
TOMLEOF

OUT78=$($BUILDCTL deps --config "$T78/pipeline.toml" --affected --plan foundation.go 2>/dev/null)
EXIT78=$?

check_exit "plan diamond exits 0" "$EXIT78" 0
LAYERS78=$(echo "$OUT78" | jq '.rebuild_plan | length' 2>/dev/null)
check_eq "plan diamond has 3 layers" "$LAYERS78" "3"
# Layer 0: foundation (direct)
L78_0_COUNT=$(echo "$OUT78" | jq '.rebuild_plan[0] | length' 2>/dev/null)
check_eq "plan layer 0 has 1 target" "$L78_0_COUNT" "1"
L78_0_NAME=$(echo "$OUT78" | jq -r '.rebuild_plan[0][0].target' 2>/dev/null)
check_eq "plan layer 0 is foundation" "$L78_0_NAME" "foundation"
# Layer 1: alpha and beta (parallel, sorted alphabetically)
L78_1_COUNT=$(echo "$OUT78" | jq '.rebuild_plan[1] | length' 2>/dev/null)
check_eq "plan layer 1 has 2 targets" "$L78_1_COUNT" "2"
L78_1_NAMES=$(echo "$OUT78" | jq -r '[.rebuild_plan[1][].target] | join(",")' 2>/dev/null)
check_eq "plan layer 1 alpha,beta sorted" "$L78_1_NAMES" "alpha,beta"
# Layer 2: final
L78_2_COUNT=$(echo "$OUT78" | jq '.rebuild_plan[2] | length' 2>/dev/null)
check_eq "plan layer 2 has 1 target" "$L78_2_COUNT" "1"
L78_2_NAME=$(echo "$OUT78" | jq -r '.rebuild_plan[2][0].target' 2>/dev/null)
check_eq "plan layer 2 is final" "$L78_2_NAME" "final"

rm -rf "$T78"

# Test 79: affected --plan - no matching files (empty rebuild_plan)
echo ""
echo "=== Test 79: affected --plan - no match ==="
T79=$(mktemp -d)

cat > "$T79/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "plan-empty"

[[targets]]
name = "only"
command = "echo only"
inputs = ["real.txt"]
outputs = []
dependencies = []
TOMLEOF

OUT79=$($BUILDCTL deps --config "$T79/pipeline.toml" --affected --plan ghost.txt 2>/dev/null)
EXIT79=$?

check_exit "plan empty exits 0" "$EXIT79" 0
COUNT79=$(echo "$OUT79" | jq '.rebuild_plan | length' 2>/dev/null)
check_eq "plan empty rebuild_plan" "$COUNT79" "0"

rm -rf "$T79"

# Test 80: affected --plan - wide graph (many independent roots in layer 0)
echo ""
echo "=== Test 80: affected --plan - wide graph ==="
T80=$(mktemp -d)

cat > "$T80/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "plan-wide"

[[targets]]
name = "svc-auth"
command = "echo auth"
inputs = ["shared.proto"]
outputs = []
dependencies = []

[[targets]]
name = "svc-billing"
command = "echo billing"
inputs = ["shared.proto"]
outputs = []
dependencies = []

[[targets]]
name = "svc-gateway"
command = "echo gateway"
inputs = ["shared.proto"]
outputs = []
dependencies = []

[[targets]]
name = "integration-tests"
command = "echo tests"
inputs = ["test.go"]
outputs = []
dependencies = ["svc-auth", "svc-billing", "svc-gateway"]
TOMLEOF

OUT80=$($BUILDCTL deps --config "$T80/pipeline.toml" --affected --plan shared.proto 2>/dev/null)
EXIT80=$?

check_exit "plan wide exits 0" "$EXIT80" 0
LAYERS80=$(echo "$OUT80" | jq '.rebuild_plan | length' 2>/dev/null)
check_eq "plan wide has 2 layers" "$LAYERS80" "2"
# Layer 0: svc-auth, svc-billing, svc-gateway (all direct, sorted)
L80_0_COUNT=$(echo "$OUT80" | jq '.rebuild_plan[0] | length' 2>/dev/null)
check_eq "plan wide layer 0 has 3 targets" "$L80_0_COUNT" "3"
L80_0_NAMES=$(echo "$OUT80" | jq -r '[.rebuild_plan[0][].target] | join(",")' 2>/dev/null)
check_eq "plan wide layer 0 sorted" "$L80_0_NAMES" "svc-auth,svc-billing,svc-gateway"
# Layer 1: integration-tests (transitive)
L80_1_NAME=$(echo "$OUT80" | jq -r '.rebuild_plan[1][0].target' 2>/dev/null)
check_eq "plan wide layer 1 is integration-tests" "$L80_1_NAME" "integration-tests"
L80_1_D=$(echo "$OUT80" | jq -r '.rebuild_plan[1][0].direct' 2>/dev/null)
check_eq "integration-tests is transitive" "$L80_1_D" "false"

rm -rf "$T80"

# Test 81: affected --plan with imported config
echo ""
echo "=== Test 81: affected --plan with imports ==="
T81=$(mktemp -d)
mkdir -p "$T81/sub"

cat > "$T81/sub/libs.toml" << 'TOMLEOF'
[[targets]]
name = "core-lib"
command = "echo core"
inputs = ["core.c"]
outputs = []
dependencies = []
TOMLEOF

cat > "$T81/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "plan-imports"
imports = ["sub/libs.toml"]

[[targets]]
name = "feature-a"
command = "echo a"
inputs = []
outputs = []
dependencies = ["core-lib"]

[[targets]]
name = "feature-b"
command = "echo b"
inputs = []
outputs = []
dependencies = ["core-lib"]

[[targets]]
name = "bundle"
command = "echo bundle"
inputs = []
outputs = []
dependencies = ["feature-a", "feature-b"]
TOMLEOF

OUT81=$($BUILDCTL deps --config "$T81/pipeline.toml" --affected --plan core.c 2>/dev/null)
EXIT81=$?

check_exit "plan imports exits 0" "$EXIT81" 0
LAYERS81=$(echo "$OUT81" | jq '.rebuild_plan | length' 2>/dev/null)
check_eq "plan imports has 3 layers" "$LAYERS81" "3"
L81_0=$(echo "$OUT81" | jq -r '.rebuild_plan[0][0].target' 2>/dev/null)
check_eq "plan imports layer 0 is core-lib" "$L81_0" "core-lib"
L81_0_D=$(echo "$OUT81" | jq -r '.rebuild_plan[0][0].direct' 2>/dev/null)
check_eq "core-lib is direct" "$L81_0_D" "true"
L81_1_NAMES=$(echo "$OUT81" | jq -r '[.rebuild_plan[1][].target] | join(",")' 2>/dev/null)
check_eq "plan imports layer 1 parallel" "$L81_1_NAMES" "feature-a,feature-b"
L81_2=$(echo "$OUT81" | jq -r '.rebuild_plan[2][0].target' 2>/dev/null)
check_eq "plan imports layer 2 is bundle" "$L81_2" "bundle"

rm -rf "$T81"

# ================================================================
# Round 5 Tests: fail-fast default, --keep-going flag
# ================================================================

# Test 82: Fail-fast default - unstarted target is cancelled after dep completes
# Uses --parallel 2 so will-fail and slow-setup start concurrently.
# will-fail exits instantly → halted. slow-setup finishes (already running).
# eligible (dep on slow-setup) becomes ready but halted → cancelled.
echo ""
echo "=== Test 82: Fail-fast default ==="
T82=$(mktemp -d)

cat > "$T82/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "fail-fast-test"

[[targets]]
name = "will-fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "slow-setup"
command = "sleep 2"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "eligible"
command = "echo ok > eligible.txt"
inputs = []
outputs = ["eligible.txt"]
dependencies = ["slow-setup"]

[[targets]]
name = "depends-fail"
command = "echo nope > dep.txt"
inputs = []
outputs = []
dependencies = ["will-fail"]
TOMLEOF

OUT82=$($BUILDCTL build --config "$T82/pipeline.toml" --parallel 2 2>/dev/null)
EXIT82=$?

check_exit "fail-fast exits 1" "$EXIT82" 1
FAIL82=$(echo "$OUT82" | jq -r '.targets[] | select(.name=="will-fail") | .status' 2>/dev/null)
check_eq "will-fail is failed" "$FAIL82" "failed"
SLOW82=$(echo "$OUT82" | jq -r '.targets[] | select(.name=="slow-setup") | .status' 2>/dev/null)
check_eq "slow-setup is built (already running)" "$SLOW82" "built"
ELIGIBLE82=$(echo "$OUT82" | jq -r '.targets[] | select(.name=="eligible") | .status' 2>/dev/null)
check_eq "eligible is cancelled (fail-fast)" "$ELIGIBLE82" "cancelled"
DEP82=$(echo "$OUT82" | jq -r '.targets[] | select(.name=="depends-fail") | .status' 2>/dev/null)
check_eq "depends-fail is skipped (dep failed)" "$DEP82" "skipped"
check "eligible output not created" test ! -f "$T82/eligible.txt"
CANCEL82=$(echo "$OUT82" | jq '.summary.cancelled' 2>/dev/null)
check_eq "summary cancelled=1" "$CANCEL82" "1"
FAILED82=$(echo "$OUT82" | jq '.summary.failed' 2>/dev/null)
check_eq "summary failed=1" "$FAILED82" "1"
SKIPPED82=$(echo "$OUT82" | jq '.summary.skipped' 2>/dev/null)
check_eq "summary skipped=1" "$SKIPPED82" "1"

rm -rf "$T82"

# Test 83: --keep-going restores old behavior
echo ""
echo "=== Test 83: --keep-going ==="
T83=$(mktemp -d)

cat > "$T83/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "keep-going-test"

[[targets]]
name = "will-fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "eligible"
command = "echo ok > eligible.txt"
inputs = []
outputs = ["eligible.txt"]
dependencies = []

[[targets]]
name = "depends-fail"
command = "echo nope"
inputs = []
outputs = []
dependencies = ["will-fail"]
TOMLEOF

OUT83=$($BUILDCTL build --config "$T83/pipeline.toml" --parallel 1 --keep-going 2>/dev/null)
EXIT83=$?

check_exit "keep-going exits 1" "$EXIT83" 1
FAIL83=$(echo "$OUT83" | jq -r '.targets[] | select(.name=="will-fail") | .status' 2>/dev/null)
check_eq "will-fail is failed (keep-going)" "$FAIL83" "failed"
ELIGIBLE83=$(echo "$OUT83" | jq -r '.targets[] | select(.name=="eligible") | .status' 2>/dev/null)
check_eq "eligible is built (keep-going)" "$ELIGIBLE83" "built"
DEP83=$(echo "$OUT83" | jq -r '.targets[] | select(.name=="depends-fail") | .status' 2>/dev/null)
check_eq "depends-fail is skipped (keep-going)" "$DEP83" "skipped"
check_eq "eligible output created" "$(cat "$T83/eligible.txt" 2>/dev/null | tr -d '\n')" "ok"
BUILT83=$(echo "$OUT83" | jq '.summary.built' 2>/dev/null)
check_eq "summary built=1 (keep-going)" "$BUILT83" "1"
CANCEL83=$(echo "$OUT83" | jq '.summary.cancelled' 2>/dev/null)
check_eq "summary cancelled=0 (keep-going)" "$CANCEL83" "0"

rm -rf "$T83"

# Test 84: Successful build has cancelled=0 in summary
echo ""
echo "=== Test 84: Success has cancelled=0 ==="
T84=$(mktemp -d)

cat > "$T84/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "success-cancel"

[[targets]]
name = "ok"
command = "echo ok"
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT84=$($BUILDCTL build --config "$T84/pipeline.toml" 2>/dev/null)
EXIT84=$?

check_exit "success exits 0" "$EXIT84" 0
CANCEL84=$(echo "$OUT84" | jq '.summary.cancelled' 2>/dev/null)
check_eq "cancelled=0 on success" "$CANCEL84" "0"

rm -rf "$T84"

# Test 85: Fail-fast with dependency chain - cancelled propagates correctly
# Uses --parallel 2: root-fail and slow-setup start concurrently.
# root-fail fails instantly → halted. slow-setup completes (already running).
# child/grandchild are skipped (dep failed). bystander (dep on slow-setup) → cancelled.
echo ""
echo "=== Test 85: Fail-fast cascade ==="
T85=$(mktemp -d)

cat > "$T85/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "cascade-cancel"

[[targets]]
name = "root-fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "slow-setup"
command = "sleep 2"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "child"
command = "echo child"
inputs = []
outputs = []
dependencies = ["root-fail"]

[[targets]]
name = "grandchild"
command = "echo grandchild"
inputs = []
outputs = []
dependencies = ["child"]

[[targets]]
name = "bystander"
command = "echo bystander > bystander.txt"
inputs = []
outputs = []
dependencies = ["slow-setup"]
TOMLEOF

OUT85=$($BUILDCTL build --config "$T85/pipeline.toml" --parallel 2 2>/dev/null)
EXIT85=$?

check_exit "cascade exits 1" "$EXIT85" 1
ROOT85=$(echo "$OUT85" | jq -r '.targets[] | select(.name=="root-fail") | .status' 2>/dev/null)
check_eq "root-fail is failed" "$ROOT85" "failed"
SLOW85=$(echo "$OUT85" | jq -r '.targets[] | select(.name=="slow-setup") | .status' 2>/dev/null)
check_eq "slow-setup is built" "$SLOW85" "built"
CHILD85=$(echo "$OUT85" | jq -r '.targets[] | select(.name=="child") | .status' 2>/dev/null)
check_eq "child is skipped (dep failed)" "$CHILD85" "skipped"
GRAND85=$(echo "$OUT85" | jq -r '.targets[] | select(.name=="grandchild") | .status' 2>/dev/null)
check_eq "grandchild is skipped (dep skipped)" "$GRAND85" "skipped"
BYSTANDER85=$(echo "$OUT85" | jq -r '.targets[] | select(.name=="bystander") | .status' 2>/dev/null)
check_eq "bystander is cancelled (fail-fast)" "$BYSTANDER85" "cancelled"
check "bystander output not created" test ! -f "$T85/bystander.txt"

rm -rf "$T85"

# Test 86: Fail-fast with hook failure - hook failure cancels under fail-fast
# Uses --parallel 2: hook-fail and slow-setup start concurrently.
# hook-fail fails (pre_build exit 1) instantly → halted. slow-setup completes.
# after-hook (dep on slow-setup) becomes ready but halted → cancelled.
echo ""
echo "=== Test 86: Fail-fast with hook failure ==="
T86=$(mktemp -d)

cat > "$T86/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "hook-failfast"

[[targets]]
name = "hook-fail"
command = "echo should-not-run"
pre_build = ["exit 1"]
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "slow-setup"
command = "sleep 2"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "after-hook"
command = "echo after > after.txt"
inputs = []
outputs = []
dependencies = ["slow-setup"]
TOMLEOF

OUT86=$($BUILDCTL build --config "$T86/pipeline.toml" --parallel 2 2>/dev/null)
EXIT86=$?

check_exit "hook failfast exits 1" "$EXIT86" 1
HOOK86=$(echo "$OUT86" | jq -r '.targets[] | select(.name=="hook-fail") | .status' 2>/dev/null)
check_eq "hook-fail is failed" "$HOOK86" "failed"
AFTER86=$(echo "$OUT86" | jq -r '.targets[] | select(.name=="after-hook") | .status' 2>/dev/null)
check_eq "after-hook is cancelled" "$AFTER86" "cancelled"
check "after-hook output not created" test ! -f "$T86/after.txt"

# Same with --keep-going (use --no-cache to avoid stale cache from first run)
OUT86b=$($BUILDCTL build --config "$T86/pipeline.toml" --parallel 2 --keep-going --no-cache 2>/dev/null)
AFTER86b=$(echo "$OUT86b" | jq -r '.targets[] | select(.name=="after-hook") | .status' 2>/dev/null)
check_eq "after-hook built with keep-going" "$AFTER86b" "built"

rm -rf "$T86"

# ================================================================
# Round 6 Tests: --profile critical path analysis
# ================================================================

# Test 87: Profile with linear chain - longest chain wins by target count
echo ""
echo "=== Test 87: Profile critical path ==="
T87=$(mktemp -d)

cat > "$T87/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "profile-chain"

[[targets]]
name = "a"
command = "echo a"
inputs = []
outputs = []
dependencies = []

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

[[targets]]
name = "d"
command = "echo d"
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT87=$($BUILDCTL build --config "$T87/pipeline.toml" --profile --no-cache 2>/dev/null)
EXIT87=$?

check_exit "profile chain exits 0" "$EXIT87" 0
CPATH87=$(echo "$OUT87" | jq -r '.profile.critical_path | join(",")' 2>/dev/null)
check_eq "critical path is a,b,c" "$CPATH87" "a,b,c"
CPMS87=$(echo "$OUT87" | jq '.profile.critical_path_ms' 2>/dev/null)
check "critical_path_ms >= 0" test "$CPMS87" -ge 0
CPLEN87=$(echo "$OUT87" | jq '.profile.critical_path | length' 2>/dev/null)
check_eq "critical path has 3 targets" "$CPLEN87" "3"

rm -rf "$T87"

# Test 88: Profile prefers heavier (longer duration) path
echo ""
echo "=== Test 88: Profile heavy path ==="
T88=$(mktemp -d)

cat > "$T88/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "profile-heavy"

[[targets]]
name = "root"
command = "echo root"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "fast"
command = "echo fast"
inputs = []
outputs = []
dependencies = ["root"]

[[targets]]
name = "slow"
command = "sleep 0.5"
inputs = []
outputs = []
dependencies = ["root"]

[[targets]]
name = "join"
command = "echo join"
inputs = []
outputs = []
dependencies = ["fast", "slow"]
TOMLEOF

OUT88=$($BUILDCTL build --config "$T88/pipeline.toml" --profile --no-cache 2>/dev/null)
CPATH88=$(echo "$OUT88" | jq -r '.profile.critical_path | join(",")' 2>/dev/null)
check_eq "critical path goes through slow" "$CPATH88" "root,slow,join"
CPMS88=$(echo "$OUT88" | jq '.profile.critical_path_ms' 2>/dev/null)
check "critical_path_ms > 300" test "$CPMS88" -gt 300

rm -rf "$T88"

# Test 89: All-cached build has empty critical path
echo ""
echo "=== Test 89: Profile all-cached ==="
T89=$(mktemp -d)

cat > "$T89/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "profile-cached"

[[targets]]
name = "x"
command = "echo x"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "y"
command = "echo y"
inputs = []
outputs = []
dependencies = ["x"]
TOMLEOF

# First build populates cache
$BUILDCTL build --config "$T89/pipeline.toml" >/dev/null 2>/dev/null
# Second build is all cached
OUT89=$($BUILDCTL build --config "$T89/pipeline.toml" --profile 2>/dev/null)
CPATH89=$(echo "$OUT89" | jq -r '.profile.critical_path | join(",")' 2>/dev/null)
check_eq "all-cached path is empty" "$CPATH89" ""
CPMS89=$(echo "$OUT89" | jq '.profile.critical_path_ms' 2>/dev/null)
check_eq "all-cached ms is 0" "$CPMS89" "0"

rm -rf "$T89"

# Test 90: Profile with failure (--keep-going) - only successful targets in path
echo ""
echo "=== Test 90: Profile with failure ==="
T90=$(mktemp -d)

cat > "$T90/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "profile-fail"

[[targets]]
name = "good-a"
command = "echo a"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "dep-fail"
command = "echo dep"
inputs = []
outputs = []
dependencies = ["fail"]
TOMLEOF

OUT90=$($BUILDCTL build --config "$T90/pipeline.toml" --profile --keep-going --no-cache 2>/dev/null)
CPATH90=$(echo "$OUT90" | jq -r '.profile.critical_path | join(",")' 2>/dev/null)
check_eq "failure path has only good-a" "$CPATH90" "good-a"

rm -rf "$T90"

# Test 91: No --profile flag = no profile in output
echo ""
echo "=== Test 91: No --profile ==="
T91=$(mktemp -d)

cat > "$T91/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "no-profile"

[[targets]]
name = "ok"
command = "echo ok"
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT91=$($BUILDCTL build --config "$T91/pipeline.toml" --no-cache 2>/dev/null)
PROF91=$(echo "$OUT91" | jq '.profile' 2>/dev/null)
check_eq "no profile without flag" "$PROF91" "null"

rm -rf "$T91"

# ========================================
# Round 7 Tests: Matrix Expansion
# ========================================

# Test 92: Single-variable matrix expansion
echo ""
echo "=== Test 92: Single-variable matrix ==="
T92=$(mktemp -d)

cat > "$T92/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-single"

[[targets]]
name = "build-${os}"
command = "echo ${os} > build-${os}.txt"
inputs = []
outputs = ["build-${os}.txt"]
dependencies = []

[targets.matrix]
os = ["linux", "darwin"]
TOMLEOF

OUT92=$($BUILDCTL build --config "$T92/pipeline.toml" --no-cache 2>/dev/null)
EXIT92=$?

check_exit "single matrix exits 0" "$EXIT92" 0
BUILT92=$(echo "$OUT92" | jq '.summary.built' 2>/dev/null)
check_eq "single matrix builds 2 targets" "$BUILT92" "2"
check_eq "build-linux output" "$(cat "$T92/build-linux.txt" 2>/dev/null | tr -d '\n')" "linux"
check_eq "build-darwin output" "$(cat "$T92/build-darwin.txt" 2>/dev/null | tr -d '\n')" "darwin"

rm -rf "$T92"

# Test 93: Multi-variable cartesian product
echo ""
echo "=== Test 93: Multi-variable cartesian product ==="
T93=$(mktemp -d)

cat > "$T93/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-multi"

[[targets]]
name = "pkg-${arch}-${os}"
command = "echo ${arch}-${os}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
arch = ["amd64", "arm64"]
os = ["linux", "darwin"]
TOMLEOF

OUT93=$($BUILDCTL build --config "$T93/pipeline.toml" --no-cache 2>/dev/null)
EXIT93=$?

check_exit "multi matrix exits 0" "$EXIT93" 0
TOTAL93=$(echo "$OUT93" | jq '.summary.total' 2>/dev/null)
check_eq "cartesian product gives 4 targets" "$TOTAL93" "4"
NAMES93=$(echo "$OUT93" | jq -r '[.targets[].name] | sort | join(",")' 2>/dev/null)
check_eq "all 4 expanded names present" "$NAMES93" "pkg-amd64-darwin,pkg-amd64-linux,pkg-arm64-darwin,pkg-arm64-linux"

rm -rf "$T93"

# Test 94: Dependencies on matrix-expanded targets
echo ""
echo "=== Test 94: Depend on expanded targets ==="
T94=$(mktemp -d)

cat > "$T94/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-deps"

[[targets]]
name = "compile-${lang}"
command = "echo compiled-${lang} > compile-${lang}.txt"
inputs = []
outputs = ["compile-${lang}.txt"]
dependencies = []

[targets.matrix]
lang = ["go", "rust"]

[[targets]]
name = "package"
command = "cat compile-go.txt compile-rust.txt > pkg.txt"
inputs = ["compile-go.txt", "compile-rust.txt"]
outputs = ["pkg.txt"]
dependencies = ["compile-go", "compile-rust"]
TOMLEOF

OUT94=$($BUILDCTL build --config "$T94/pipeline.toml" --no-cache 2>/dev/null)
EXIT94=$?

check_exit "matrix deps exits 0" "$EXIT94" 0
BUILT94=$(echo "$OUT94" | jq '.summary.built' 2>/dev/null)
check_eq "matrix deps builds 3 targets" "$BUILT94" "3"
check_contains "package includes compiled-go" "$(cat "$T94/pkg.txt" 2>/dev/null)" "compiled-go"

rm -rf "$T94"

# Test 95: Name collision from matrix expansion
echo ""
echo "=== Test 95: Matrix name collision ==="
T95=$(mktemp -d)

cat > "$T95/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-collision"

[[targets]]
name = "build-${os}"
command = "echo ${os}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux", "darwin"]

[[targets]]
name = "build-linux"
command = "echo original"
inputs = []
outputs = []
dependencies = []
TOMLEOF

ERR95=$($BUILDCTL build --config "$T95/pipeline.toml" 2>&1)
EXIT95=$?

check_exit "matrix collision exits 1" "$EXIT95" 1
check_contains "collision error mentions target name" "$ERR95" "build-linux"

rm -rf "$T95"

# Test 96: Matrix vars and pipeline vars coexist
echo ""
echo "=== Test 96: Matrix + pipeline variables ==="
T96=$(mktemp -d)

cat > "$T96/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-vars"

[variables]
version = "3.0"

[[targets]]
name = "pkg-${arch}"
command = "echo ${arch}-${version} > pkg-${arch}.txt"
inputs = []
outputs = ["pkg-${arch}.txt"]
dependencies = []

[targets.matrix]
arch = ["amd64", "arm64"]
TOMLEOF

OUT96=$($BUILDCTL build --config "$T96/pipeline.toml" --no-cache 2>/dev/null)
EXIT96=$?

check_exit "matrix+vars exits 0" "$EXIT96" 0
check_eq "amd64 gets both substitutions" "$(cat "$T96/pkg-amd64.txt" 2>/dev/null | tr -d '\n')" "amd64-3.0"
check_eq "arm64 gets both substitutions" "$(cat "$T96/pkg-arm64.txt" 2>/dev/null | tr -d '\n')" "arm64-3.0"

rm -rf "$T96"

# Test 97: Matrix dependency substitution (${key} in dependencies)
echo ""
echo "=== Test 97: Matrix dependency substitution ==="
T97=$(mktemp -d)

cat > "$T97/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-dep-sub"

[[targets]]
name = "compile-${lang}"
command = "echo compiled-${lang} > compile-${lang}.txt"
inputs = []
outputs = ["compile-${lang}.txt"]
dependencies = []

[targets.matrix]
lang = ["go", "rust"]

[[targets]]
name = "test-${lang}"
command = "cat compile-${lang}.txt > test-${lang}.txt && echo tested-${lang} >> test-${lang}.txt"
inputs = ["compile-${lang}.txt"]
outputs = ["test-${lang}.txt"]
dependencies = ["compile-${lang}"]

[targets.matrix]
lang = ["go", "rust"]
TOMLEOF

OUT97=$($BUILDCTL build --config "$T97/pipeline.toml" --no-cache --parallel 1 2>/dev/null)
EXIT97=$?

check_exit "matrix dep sub exits 0" "$EXIT97" 0
BUILT97=$(echo "$OUT97" | jq '.summary.built' 2>/dev/null)
check_eq "matrix dep sub builds 4 targets" "$BUILT97" "4"
check_contains "test-go has compiled-go" "$(cat "$T97/test-go.txt" 2>/dev/null)" "compiled-go"
check_contains "test-rust has compiled-rust" "$(cat "$T97/test-rust.txt" 2>/dev/null)" "compiled-rust"

rm -rf "$T97"

# Test 98: Matrix exclude (drop specific combination)
echo ""
echo "=== Test 98: Matrix exclude ==="
T98=$(mktemp -d)

cat > "$T98/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-exclude"

[[targets]]
name = "build-${arch}-${os}"
command = "echo ${arch}-${os}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
arch = ["amd64", "arm64"]
os = ["linux", "darwin"]

[[targets.matrix_exclude]]
arch = "arm64"
os = "darwin"
TOMLEOF

OUT98=$($BUILDCTL build --config "$T98/pipeline.toml" --no-cache 2>/dev/null)
EXIT98=$?

check_exit "matrix exclude exits 0" "$EXIT98" 0
TOTAL98=$(echo "$OUT98" | jq '.summary.total' 2>/dev/null)
check_eq "exclude drops 1 combo, 3 remain" "$TOTAL98" "3"
NAMES98=$(echo "$OUT98" | jq -r '[.targets[].name] | sort | join(",")' 2>/dev/null)
check_eq "excluded combo absent" "$NAMES98" "build-amd64-darwin,build-amd64-linux,build-arm64-linux"

rm -rf "$T98"

# Test 99: Matrix exclude with partial key (exclude all of one key value)
echo ""
echo "=== Test 99: Partial exclude ==="
T99=$(mktemp -d)

cat > "$T99/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-partial-exclude"

[[targets]]
name = "deploy-${arch}-${os}"
command = "echo ${arch}-${os}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
arch = ["amd64", "arm64"]
os = ["linux", "darwin"]

[[targets.matrix_exclude]]
os = "darwin"
TOMLEOF

OUT99=$($BUILDCTL build --config "$T99/pipeline.toml" --no-cache 2>/dev/null)
EXIT99=$?

check_exit "partial exclude exits 0" "$EXIT99" 0
TOTAL99=$(echo "$OUT99" | jq '.summary.total' 2>/dev/null)
check_eq "partial exclude drops 2 combos, 2 remain" "$TOTAL99" "2"

rm -rf "$T99"

# Test 100: Matrix include — add combo beyond cartesian product
echo ""
echo "=== Test 100: Matrix include ==="
T100=$(mktemp -d)

cat > "$T100/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-include"

[[targets]]
name = "build-${os}-${arch}"
command = "echo ${os}-${arch}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux"]
arch = ["amd64"]

[[targets.matrix_include]]
os = "freebsd"
arch = "arm64"
TOMLEOF

OUT100=$($BUILDCTL build --config "$T100/pipeline.toml" --no-cache 2>/dev/null)
EXIT100=$?

check_exit "matrix include exits 0" "$EXIT100" 0
TOTAL100=$(echo "$OUT100" | jq '.summary.total' 2>/dev/null)
check_eq "include adds extra combo" "$TOTAL100" "2"
NAMES100=$(echo "$OUT100" | jq -r '[.targets[].name] | sort | join(",")' 2>/dev/null)
check_eq "both combos present" "$NAMES100" "build-freebsd-arm64,build-linux-amd64"

rm -rf "$T100"

# Test 101: Include dedup — include combo already in cartesian product
echo ""
echo "=== Test 101: Include dedup ==="
T101=$(mktemp -d)

cat > "$T101/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-include-dedup"

[[targets]]
name = "pkg-${os}-${arch}"
command = "echo ${os}-${arch}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux", "darwin"]
arch = ["amd64"]

[[targets.matrix_include]]
os = "linux"
arch = "amd64"

[[targets.matrix_include]]
os = "freebsd"
arch = "amd64"
TOMLEOF

OUT101=$($BUILDCTL build --config "$T101/pipeline.toml" --no-cache 2>/dev/null)
EXIT101=$?

check_exit "include dedup exits 0" "$EXIT101" 0
TOTAL101=$(echo "$OUT101" | jq '.summary.total' 2>/dev/null)
check_eq "dedup keeps 3 (not 4)" "$TOTAL101" "3"

rm -rf "$T101"

# Test 102: Include key validation — wrong keys exit 1
echo ""
echo "=== Test 102: Include key validation ==="
T102=$(mktemp -d)

cat > "$T102/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-bad-include"

[[targets]]
name = "build-${os}-${arch}"
command = "echo ${os}-${arch}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux"]
arch = ["amd64"]

[[targets.matrix_include]]
os = "freebsd"
TOMLEOF

ERR102=$($BUILDCTL build --config "$T102/pipeline.toml" 2>&1)
EXIT102=$?

check_exit "bad include keys exits 1" "$EXIT102" 1
check_contains "error mentions include" "$ERR102" "matrix_include"

rm -rf "$T102"

# Test 103: Include + exclude interaction — include then exclude
echo ""
echo "=== Test 103: Include then exclude ==="
T103=$(mktemp -d)

cat > "$T103/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-inc-exc"

[[targets]]
name = "run-${os}-${arch}"
command = "echo ${os}-${arch}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux"]
arch = ["amd64"]

[[targets.matrix_include]]
os = "freebsd"
arch = "amd64"

[[targets.matrix_include]]
os = "darwin"
arch = "arm64"

[[targets.matrix_exclude]]
os = "freebsd"
TOMLEOF

OUT103=$($BUILDCTL build --config "$T103/pipeline.toml" --no-cache 2>/dev/null)
EXIT103=$?

check_exit "inc+exc exits 0" "$EXIT103" 0
TOTAL103=$(echo "$OUT103" | jq '.summary.total' 2>/dev/null)
check_eq "freebsd excluded after include" "$TOTAL103" "2"
NAMES103=$(echo "$OUT103" | jq -r '[.targets[].name] | sort | join(",")' 2>/dev/null)
check_eq "only linux and darwin remain" "$NAMES103" "run-darwin-arm64,run-linux-amd64"

rm -rf "$T103"

# Test 104: Matrix in imported file
echo ""
echo "=== Test 104: Matrix in import ==="
T104=$(mktemp -d)
mkdir -p "$T104/libs"

cat > "$T104/libs/platforms.toml" << 'TOMLEOF'
[pipeline]
name = "platforms"

[[targets]]
name = "platform-${os}"
command = "echo ${os} > platform-${os}.txt"
inputs = []
outputs = ["platform-${os}.txt"]
dependencies = []

[targets.matrix]
os = ["linux", "darwin"]
TOMLEOF

cat > "$T104/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-import"
imports = ["libs/platforms.toml"]

[[targets]]
name = "bundle"
command = "cat platform-linux.txt platform-darwin.txt > bundle.txt"
inputs = ["platform-linux.txt", "platform-darwin.txt"]
outputs = ["bundle.txt"]
dependencies = ["platform-linux", "platform-darwin"]
TOMLEOF

OUT104=$($BUILDCTL build --config "$T104/pipeline.toml" --no-cache 2>/dev/null)
EXIT104=$?

check_exit "matrix import exits 0" "$EXIT104" 0
BUILT104=$(echo "$OUT104" | jq '.summary.built' 2>/dev/null)
check_eq "imported matrix + bundle = 3 built" "$BUILT104" "3"
check_contains "bundle has linux" "$(cat "$T104/bundle.txt" 2>/dev/null)" "linux"

rm -rf "$T104"

# Test 105: Include with EXTRA keys (not just fewer) must error
echo ""
echo "=== Test 105: Include extra keys ==="
T105=$(mktemp -d)

cat > "$T105/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-extra-keys"

[[targets]]
name = "build-${os}"
command = "echo ${os}"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
os = ["linux"]

[[targets.matrix_include]]
os = "darwin"
arch = "amd64"
TOMLEOF

ERR105=$($BUILDCTL build --config "$T105/pipeline.toml" 2>&1)
EXIT105=$?

check_exit "extra include keys exits 1" "$EXIT105" 1
check_contains "error mentions include" "$ERR105" "matrix_include"

rm -rf "$T105"

# Test 106: Matrix var shadows pipeline var — matrix wins
echo ""
echo "=== Test 106: Matrix shadows pipeline var ==="
T106=$(mktemp -d)

cat > "$T106/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-shadow"

[variables]
env = "from-pipeline"

[[targets]]
name = "deploy-${env}"
command = "echo ${env} > deploy-${env}.txt"
inputs = []
outputs = ["deploy-${env}.txt"]
dependencies = []

[targets.matrix]
env = ["staging", "prod"]
TOMLEOF

OUT106=$($BUILDCTL build --config "$T106/pipeline.toml" --no-cache 2>/dev/null)
EXIT106=$?

check_exit "shadow exits 0" "$EXIT106" 0
check_eq "staging target uses matrix val" "$(cat "$T106/deploy-staging.txt" 2>/dev/null | tr -d '\n')" "staging"
check_eq "prod target uses matrix val" "$(cat "$T106/deploy-prod.txt" 2>/dev/null | tr -d '\n')" "prod"

rm -rf "$T106"

# Test 107: Matrix dep resolves to nonexistent expanded name -> error
echo ""
echo "=== Test 107: Matrix dep to missing target ==="
T107=$(mktemp -d)

cat > "$T107/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "matrix-missing-dep"

[[targets]]
name = "compile-${lang}"
command = "echo compiled"
inputs = []
outputs = []
dependencies = []

[targets.matrix]
lang = ["go", "rust"]

[[targets]]
name = "test-${lang}"
command = "echo tested"
inputs = []
outputs = []
dependencies = ["compile-${lang}"]

[targets.matrix]
lang = ["go", "rust", "java"]
TOMLEOF

ERR107=$($BUILDCTL build --config "$T107/pipeline.toml" 2>&1)
EXIT107=$?

check_exit "missing matrix dep exits 1" "$EXIT107" 1
check_contains "error mentions missing dep" "$ERR107" "compile-java"

rm -rf "$T107"

# ========================================
# Round 8 Tests: Target Retry
# ========================================

# Test 108: Basic retry - succeeds on second attempt
echo ""
echo "=== Test 108: Basic retry succeeds on second attempt ==="
T108=$(mktemp -d)

cat > "$T108/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-basic"

[[targets]]
name = "flaky"
command = "cnt=$(cat /tmp/t108_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t108_cnt; if [ $cnt -lt 2 ]; then exit 1; fi; echo ok"
inputs = []
outputs = []
dependencies = []
retry = 2
TOMLEOF

rm -f /tmp/t108_cnt
OUT108=$($BUILDCTL build --config "$T108/pipeline.toml" --no-cache 2>/dev/null)
EXIT108=$?

ATTEMPTS108=$(echo "$OUT108" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky'][0]; print(t['attempts'])")
STATUS108=$(echo "$OUT108" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky'][0]; print(t['status'])")

check_exit "retry basic exits 0" "$EXIT108" 0
check_eq "retry basic status=built" "$STATUS108" "built"
check_eq "retry basic attempts=2" "$ATTEMPTS108" "2"

rm -rf "$T108" /tmp/t108_cnt

# Test 109: Retry exhausted - command always fails
echo ""
echo "=== Test 109: Retry exhausted ==="
T109=$(mktemp -d)

cat > "$T109/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-exhausted"

[[targets]]
name = "always-fail"
command = "exit 1"
inputs = []
outputs = []
dependencies = []
retry = 2
TOMLEOF

OUT109=$($BUILDCTL build --config "$T109/pipeline.toml" --no-cache 2>/dev/null)
EXIT109=$?

ATTEMPTS109=$(echo "$OUT109" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='always-fail'][0]; print(t['attempts'])")
STATUS109=$(echo "$OUT109" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='always-fail'][0]; print(t['status'])")

check_exit "retry exhausted exits 1" "$EXIT109" 1
check_eq "retry exhausted status=failed" "$STATUS109" "failed"
check_eq "retry exhausted attempts=3" "$ATTEMPTS109" "3"

rm -rf "$T109"

# Test 110: No retry field (default) - successful build has attempts=1
echo ""
echo "=== Test 110: No retry field default ==="
T110=$(mktemp -d)

cat > "$T110/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "no-retry"

[[targets]]
name = "simple"
command = "echo done"
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT110=$($BUILDCTL build --config "$T110/pipeline.toml" --no-cache 2>/dev/null)
EXIT110=$?

ATTEMPTS110=$(echo "$OUT110" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='simple'][0]; print(t['attempts'])")

check_exit "no retry exits 0" "$EXIT110" 0
check_eq "no retry attempts=1" "$ATTEMPTS110" "1"

rm -rf "$T110"

# Test 111: Cached target - attempts=1
echo ""
echo "=== Test 111: Cached target attempts ==="
T111=$(mktemp -d)

cat > "$T111/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-cached"

[[targets]]
name = "cacheable"
command = "echo cached"
inputs = []
outputs = []
dependencies = []
retry = 3
TOMLEOF

$BUILDCTL build --config "$T111/pipeline.toml" > /dev/null 2>/dev/null
OUT111=$($BUILDCTL build --config "$T111/pipeline.toml" 2>/dev/null)
EXIT111=$?

ATTEMPTS111=$(echo "$OUT111" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='cacheable'][0]; print(t['attempts'])")
STATUS111=$(echo "$OUT111" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='cacheable'][0]; print(t['status'])")

check_exit "cached retry exits 0" "$EXIT111" 0
check_eq "cached retry status=cached" "$STATUS111" "cached"
check_eq "cached retry attempts=1" "$ATTEMPTS111" "1"

rm -rf "$T111"

# Test 112: Retry + shared timeout across attempts
echo ""
echo "=== Test 112: Retry with shared timeout ==="
T112=$(mktemp -d)

cat > "$T112/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-timeout"

[[targets]]
name = "slow-fail"
command = "sleep 1; exit 1"
inputs = []
outputs = []
dependencies = []
retry = 10
timeout = 3
TOMLEOF

OUT112=$($BUILDCTL build --config "$T112/pipeline.toml" --no-cache 2>/dev/null)
EXIT112=$?

ATTEMPTS112=$(echo "$OUT112" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='slow-fail'][0]; print(t['attempts'])")
STATUS112=$(echo "$OUT112" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='slow-fail'][0]; print(t['status'])")

check_exit "retry timeout exits 1" "$EXIT112" 1
check_eq "retry timeout status=failed" "$STATUS112" "failed"

rm -rf "$T112"

# Test 113: Retry + pre_build hook failure triggers retry from beginning
echo ""
echo "=== Test 113: Pre-build hook failure retries from beginning ==="
T113=$(mktemp -d)

cat > "$T113/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-prebuild"

[[targets]]
name = "hook-retry"
command = "echo main"
inputs = []
outputs = []
dependencies = []
retry = 2
pre_build = ["cnt=$(cat /tmp/t113_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t113_cnt; if [ $cnt -lt 2 ]; then exit 1; fi"]
TOMLEOF

rm -f /tmp/t113_cnt
OUT113=$($BUILDCTL build --config "$T113/pipeline.toml" --no-cache 2>/dev/null)
EXIT113=$?

ATTEMPTS113=$(echo "$OUT113" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='hook-retry'][0]; print(t['attempts'])")
STATUS113=$(echo "$OUT113" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='hook-retry'][0]; print(t['status'])")

check_exit "prebuild retry exits 0" "$EXIT113" 0
check_eq "prebuild retry status=built" "$STATUS113" "built"
check_eq "prebuild retry attempts=2" "$ATTEMPTS113" "2"

rm -rf "$T113" /tmp/t113_cnt

# Test 114: Retry + post_build hook failure triggers retry from beginning
echo ""
echo "=== Test 114: Post-build hook failure retries from beginning ==="
T114=$(mktemp -d)

cat > "$T114/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-postbuild"

[[targets]]
name = "post-retry"
command = "echo main"
inputs = []
outputs = []
dependencies = []
retry = 2
post_build = ["cnt=$(cat /tmp/t114_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t114_cnt; if [ $cnt -lt 2 ]; then exit 1; fi"]
TOMLEOF

rm -f /tmp/t114_cnt
OUT114=$($BUILDCTL build --config "$T114/pipeline.toml" --no-cache 2>/dev/null)
EXIT114=$?

ATTEMPTS114=$(echo "$OUT114" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='post-retry'][0]; print(t['attempts'])")
STATUS114=$(echo "$OUT114" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='post-retry'][0]; print(t['status'])")

check_exit "postbuild retry exits 0" "$EXIT114" 0
check_eq "postbuild retry status=built" "$STATUS114" "built"
check_eq "postbuild retry attempts=2" "$ATTEMPTS114" "2"

rm -rf "$T114" /tmp/t114_cnt

# Test 115: Hook env isolation across attempts
echo ""
echo "=== Test 115: Hook env isolation between attempts ==="
T115=$(mktemp -d)

# Pre_build on attempt 1: export KEY=attempt1 then fail
# Pre_build on attempt 2: read KEY - it should NOT be "attempt1"
cat > "$T115/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-env-isolation"

[[targets]]
name = "env-check"
command = "echo done"
inputs = []
outputs = []
dependencies = []
retry = 1
pre_build = ["cnt=$(cat /tmp/t115_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t115_cnt; echo BUILDCTL_ENV:MARKER=attempt$cnt; if [ $cnt -lt 2 ]; then exit 1; fi", "echo BUILDCTL_ENV:SAW_MARKER=$MARKER"]
TOMLEOF

rm -f /tmp/t115_cnt
OUT115=$($BUILDCTL build --config "$T115/pipeline.toml" --no-cache 2>/dev/null)
EXIT115=$?

check_exit "env isolation exits 0" "$EXIT115" 0
# The second pre_build hook on attempt 2 should see MARKER=attempt2 (from attempt2's first hook)
# NOT MARKER=attempt1 (from attempt1's first hook which failed)

rm -rf "$T115" /tmp/t115_cnt

# Test 116: Skipped target - attempts=0
echo ""
echo "=== Test 116: Skipped target attempts ==="
T116=$(mktemp -d)

cat > "$T116/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-skip"

[[targets]]
name = "fail-dep"
command = "exit 1"
inputs = []
outputs = []
dependencies = []

[[targets]]
name = "dependent"
command = "echo never"
inputs = []
outputs = []
dependencies = ["fail-dep"]
retry = 3
TOMLEOF

OUT116=$($BUILDCTL build --config "$T116/pipeline.toml" --no-cache --keep-going 2>/dev/null)
EXIT116=$?

ATTEMPTS116=$(echo "$OUT116" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='dependent'][0]; print(t['attempts'])")
STATUS116=$(echo "$OUT116" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='dependent'][0]; print(t['status'])")

check_eq "skipped target status" "$STATUS116" "skipped"
check_eq "skipped target attempts=0" "$ATTEMPTS116" "0"

rm -rf "$T116"

# Test 117: Retry + dependency chain - dependent waits for retries
echo ""
echo "=== Test 117: Dependent waits for retry success ==="
T117=$(mktemp -d)

cat > "$T117/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-dep-chain"

[[targets]]
name = "flaky-base"
command = "cnt=$(cat /tmp/t117_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t117_cnt; if [ $cnt -lt 2 ]; then exit 1; fi; echo base-ok"
inputs = []
outputs = []
dependencies = []
retry = 2

[[targets]]
name = "uses-base"
command = "echo child-ok"
inputs = []
outputs = []
dependencies = ["flaky-base"]
TOMLEOF

rm -f /tmp/t117_cnt
OUT117=$($BUILDCTL build --config "$T117/pipeline.toml" --no-cache 2>/dev/null)
EXIT117=$?

STATUS_BASE=$(echo "$OUT117" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky-base'][0]; print(t['status'])")
STATUS_CHILD=$(echo "$OUT117" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='uses-base'][0]; print(t['status'])")
ATTEMPTS_BASE=$(echo "$OUT117" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky-base'][0]; print(t['attempts'])")
ATTEMPTS_CHILD=$(echo "$OUT117" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='uses-base'][0]; print(t['attempts'])")

check_exit "retry dep chain exits 0" "$EXIT117" 0
check_eq "flaky-base built" "$STATUS_BASE" "built"
check_eq "flaky-base attempts=2" "$ATTEMPTS_BASE" "2"
check_eq "uses-base built" "$STATUS_CHILD" "built"
check_eq "uses-base attempts=1" "$ATTEMPTS_CHILD" "1"

rm -rf "$T117" /tmp/t117_cnt

# Test 119: Retry + cache key unchanged
echo ""
echo "=== Test 119: Cache key not affected by retry count ==="
T119=$(mktemp -d)

cat > "$T119/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-cache-key"

[[targets]]
name = "stable"
command = "echo stable"
inputs = []
outputs = []
dependencies = []
retry = 0
TOMLEOF

# Build with retry=0
OUT119A=$($BUILDCTL build --config "$T119/pipeline.toml" 2>/dev/null)
KEY119A=$(echo "$OUT119A" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='stable'][0]; print(t['cache_key'])")

# Change retry to 5
cat > "$T119/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-cache-key"

[[targets]]
name = "stable"
command = "echo stable"
inputs = []
outputs = []
dependencies = []
retry = 5
TOMLEOF

# Build again - should be cached since cache key hasn't changed
OUT119B=$($BUILDCTL build --config "$T119/pipeline.toml" 2>/dev/null)
STATUS119B=$(echo "$OUT119B" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='stable'][0]; print(t['status'])")
ATTEMPTS119B=$(echo "$OUT119B" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='stable'][0]; print(t['attempts'])")

check_eq "cache key unchanged - cached" "$STATUS119B" "cached"
check_eq "cache key unchanged - attempts=1" "$ATTEMPTS119B" "1"

rm -rf "$T119"

# Test 120: retry=0 explicit - same as no retry field
echo ""
echo "=== Test 120: Explicit retry=0 ==="
T120=$(mktemp -d)

cat > "$T120/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-zero"

[[targets]]
name = "no-retry"
command = "exit 1"
inputs = []
outputs = []
dependencies = []
retry = 0
TOMLEOF

OUT120=$($BUILDCTL build --config "$T120/pipeline.toml" --no-cache 2>/dev/null)
EXIT120=$?

ATTEMPTS120=$(echo "$OUT120" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='no-retry'][0]; print(t['attempts'])")
STATUS120=$(echo "$OUT120" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='no-retry'][0]; print(t['status'])")

check_exit "retry=0 exits 1" "$EXIT120" 1
check_eq "retry=0 status=failed" "$STATUS120" "failed"
check_eq "retry=0 attempts=1" "$ATTEMPTS120" "1"

rm -rf "$T120"

# Test 121: Retry + matrix expansion preserves retry
echo ""
echo "=== Test 121: Matrix preserves retry ==="
T121=$(mktemp -d)

cat > "$T121/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-matrix"

[[targets]]
name = "build-${os}"
command = "cnt=$(cat /tmp/t121_${os}_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t121_${os}_cnt; if [ $cnt -lt 2 ]; then exit 1; fi; echo ok"
inputs = []
outputs = []
dependencies = []
retry = 2

[targets.matrix]
os = ["linux", "darwin"]
TOMLEOF

rm -f /tmp/t121_linux_cnt /tmp/t121_darwin_cnt
OUT121=$($BUILDCTL build --config "$T121/pipeline.toml" --no-cache 2>/dev/null)
EXIT121=$?

STATUS_LINUX=$(echo "$OUT121" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='build-linux'][0]; print(t['status'])")
STATUS_DARWIN=$(echo "$OUT121" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='build-darwin'][0]; print(t['status'])")
ATTEMPTS_LINUX=$(echo "$OUT121" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='build-linux'][0]; print(t['attempts'])")
ATTEMPTS_DARWIN=$(echo "$OUT121" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='build-darwin'][0]; print(t['attempts'])")

check_exit "matrix retry exits 0" "$EXIT121" 0
check_eq "matrix linux built" "$STATUS_LINUX" "built"
check_eq "matrix linux attempts=2" "$ATTEMPTS_LINUX" "2"
check_eq "matrix darwin built" "$STATUS_DARWIN" "built"
check_eq "matrix darwin attempts=2" "$ATTEMPTS_DARWIN" "2"

rm -rf "$T121" /tmp/t121_linux_cnt /tmp/t121_darwin_cnt

# Test 122: Retry + profile - duration includes all attempts
echo ""
echo "=== Test 122: Retry + profile critical path ==="
T122=$(mktemp -d)

cat > "$T122/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-profile"

[[targets]]
name = "retry-target"
command = "cnt=$(cat /tmp/t122_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t122_cnt; if [ $cnt -lt 2 ]; then exit 1; fi; echo ok"
inputs = []
outputs = []
dependencies = []
retry = 2
TOMLEOF

rm -f /tmp/t122_cnt
OUT122=$($BUILDCTL build --config "$T122/pipeline.toml" --no-cache --profile 2>/dev/null)
EXIT122=$?

HAS_PROFILE=$(echo "$OUT122" | python3 -c "import sys,json; d=json.load(sys.stdin); print('yes' if 'profile' in d else 'no')")
CP_TARGET=$(echo "$OUT122" | python3 -c "import sys,json; d=json.load(sys.stdin); print('yes' if 'retry-target' in d.get('profile',{}).get('critical_path',[]) else 'no')")

check_exit "retry profile exits 0" "$EXIT122" 0
check_eq "retry profile has profile" "$HAS_PROFILE" "yes"
check_eq "retry target on critical path" "$CP_TARGET" "yes"

rm -rf "$T122" /tmp/t122_cnt

# Test 123: Failed target (no retry) has attempts=1
echo ""
echo "=== Test 123: Failed no-retry target attempts ==="
T123=$(mktemp -d)

cat > "$T123/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "fail-no-retry"

[[targets]]
name = "fail-once"
command = "exit 1"
inputs = []
outputs = []
dependencies = []
TOMLEOF

OUT123=$($BUILDCTL build --config "$T123/pipeline.toml" --no-cache 2>/dev/null)
EXIT123=$?

ATTEMPTS123=$(echo "$OUT123" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='fail-once'][0]; print(t['attempts'])")

check_exit "fail no-retry exits 1" "$EXIT123" 1
check_eq "fail no-retry attempts=1" "$ATTEMPTS123" "1"

rm -rf "$T123"

# Test 124: Retry + import - imported target with retry
echo ""
echo "=== Test 124: Retry in imported pipeline ==="
T124=$(mktemp -d)
mkdir -p "$T124/sub"

cat > "$T124/sub/lib.toml" << 'TOMLEOF'
[pipeline]
name = "lib"

[[targets]]
name = "flaky-lib"
command = "cnt=$(cat /tmp/t124_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t124_cnt; if [ $cnt -lt 2 ]; then exit 1; fi; echo lib-ok"
inputs = []
outputs = []
dependencies = []
retry = 1
TOMLEOF

cat > "$T124/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-import"
imports = ["sub/lib.toml"]

[[targets]]
name = "app"
command = "echo app-ok"
inputs = []
outputs = []
dependencies = ["flaky-lib"]
TOMLEOF

rm -f /tmp/t124_cnt
OUT124=$($BUILDCTL build --config "$T124/pipeline.toml" --no-cache 2>/dev/null)
EXIT124=$?

STATUS_LIB=$(echo "$OUT124" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky-lib'][0]; print(t['status'])")
STATUS_APP=$(echo "$OUT124" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='app'][0]; print(t['status'])")
ATTEMPTS_LIB=$(echo "$OUT124" | python3 -c "import sys,json; d=json.load(sys.stdin); t=[x for x in d['targets'] if x['name']=='flaky-lib'][0]; print(t['attempts'])")

check_exit "imported retry exits 0" "$EXIT124" 0
check_eq "imported flaky-lib built" "$STATUS_LIB" "built"
check_eq "imported flaky-lib attempts=2" "$ATTEMPTS_LIB" "2"
check_eq "imported app built" "$STATUS_APP" "built"

rm -rf "$T124" /tmp/t124_cnt

# Test 125: Retry + hook env carry within successful attempt
echo ""
echo "=== Test 125: Hook env works on successful retry attempt ==="
T125=$(mktemp -d)

cat > "$T125/pipeline.toml" << 'TOMLEOF'
[pipeline]
name = "retry-hook-env"

[[targets]]
name = "env-retry"
command = "echo $HOOK_VAR > /tmp/t125_result.txt"
inputs = []
outputs = []
dependencies = []
retry = 1
pre_build = ["cnt=$(cat /tmp/t125_cnt 2>/dev/null || echo 0); cnt=$((cnt+1)); echo $cnt > /tmp/t125_cnt; echo BUILDCTL_ENV:HOOK_VAR=from_attempt_$cnt; if [ $cnt -lt 2 ]; then exit 1; fi"]
TOMLEOF

rm -f /tmp/t125_cnt /tmp/t125_result.txt
OUT125=$($BUILDCTL build --config "$T125/pipeline.toml" --no-cache 2>/dev/null)
EXIT125=$?

RESULT125=$(cat /tmp/t125_result.txt 2>/dev/null | tr -d '\n')

check_exit "hook env retry exits 0" "$EXIT125" 0
check_eq "hook env from attempt 2" "$RESULT125" "from_attempt_2"

rm -rf "$T125" /tmp/t125_cnt /tmp/t125_result.txt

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
