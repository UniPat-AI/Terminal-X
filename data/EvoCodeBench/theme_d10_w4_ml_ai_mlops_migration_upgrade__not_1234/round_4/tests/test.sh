#!/bin/bash

# Round 4 test: Registry JSON migration, tagging, search
PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    local expected="$3"

    if echo "$result" | grep -iqF "$expected"; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Expected to contain (case-insensitive): $expected"
        echo "  Got: $result"
    fi
}

check_not_contains() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    local unexpected="$3"

    if echo "$result" | grep -iqF "$unexpected"; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Should NOT contain: $unexpected"
        echo "  Got: $result"
    else
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    fi
}

check_exit_code() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local actual="$2"
    local expected="$3"

    if [ "$actual" -eq "$expected" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Expected exit code: $expected"
        echo "  Got: $actual"
    fi
}

check_numeric_approx() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local output="$2"
    local target="$3"
    local tolerance="$4"

    local found
    found=$(echo "$output" | grep -oE "[-]?[0-9]+\.[0-9]+" | while read val; do
        local diff
        diff=$(echo "$val $target $tolerance" | awk '{d=$1-$2; if(d<0)d=-d; if(d<=$3) print "yes"}')
        if [ "$diff" = "yes" ]; then
            echo "yes"
            break
        fi
    done)
    if [ "$found" = "yes" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc (target=$target, tolerance=$tolerance)"
        echo "  Got: $output"
    fi
}

cd /app

# Rebuild if needed
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

echo "=== Test 1: Auto-migration triggers - list still works ==="
OUTPUT=$(mlpipe list 2>&1)
EXIT=$?
check_exit_code "list exits 0 after migration" "$EXIT" "0"
check "list shows linear_v1" "$OUTPUT" "linear_v1"
check "list shows logistic_v1" "$OUTPUT" "logistic_v1"

echo ""
echo "=== Test 2: Registry JSON file created ==="
TOTAL=$((TOTAL + 1))
if [ -f /app/models/registry.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: registry.json exists"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: registry.json not created"
fi

# Verify it's valid JSON
OUTPUT=$(cat /app/models/registry.json 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | jq . >/dev/null 2>&1; then
    PASS=$((PASS + 1))
    echo "PASS: registry.json is valid JSON"
else
    # Try without jq (might not be installed)
    if echo "$OUTPUT" | grep -q '"name"'; then
        PASS=$((PASS + 1))
        echo "PASS: registry.json looks like JSON"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: registry.json is not valid JSON"
    fi
fi
check "registry.json entries include tags field" "$OUTPUT" "\"tags\""

echo ""
echo "=== Test 3: Old registry.idx preserved ==="
TOTAL=$((TOTAL + 1))
if [ -f /app/models/registry.idx ]; then
    PASS=$((PASS + 1))
    echo "PASS: old registry.idx preserved"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: old registry.idx was deleted"
fi

echo ""
echo "=== Test 4: Tag a model ==="
OUTPUT=$(mlpipe tag linear_v1 production 2>&1)
EXIT=$?
check_exit_code "tag exits 0" "$EXIT" "0"
check "tag reports success" "$OUTPUT" "tagged"
OUTPUT=$(cat /app/models/registry.json 2>&1)
check "tag persisted to registry.json" "$OUTPUT" "\"production\""
OUTPUT=$(mlpipe list 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qiE '^linear_v1.*\(.*production.*\)'; then
    PASS=$((PASS + 1))
    echo "PASS: list shows tagged model with parentheses"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: list does not show tag parentheses for linear_v1"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 5: Tag is idempotent ==="
OUTPUT=$(mlpipe tag linear_v1 production 2>&1)
EXIT=$?
check_exit_code "duplicate tag exits 0" "$EXIT" "0"
OUTPUT=$(grep -o '"production"' /app/models/registry.json 2>/dev/null)
TOTAL=$((TOTAL + 1))
if [ "$(echo "$OUTPUT" | wc -l | tr -d ' ')" -eq 1 ]; then
    PASS=$((PASS + 1))
    echo "PASS: duplicate tag not duplicated in registry"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: duplicate tag was duplicated in registry"
fi

echo ""
echo "=== Test 6: Multiple tags ==="
mlpipe tag linear_v1 tested 2>/dev/null
OUTPUT=$(mlpipe list 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qiE '^linear_v1.*\(.*production.*tested.*\)' || echo "$OUTPUT" | grep -qiE '^linear_v1.*\(.*tested.*production.*\)'; then
    PASS=$((PASS + 1))
    echo "PASS: list shows both tags on the model line"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: list does not show both tags on the model line"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 7: Tag nonexistent model ==="
OUTPUT=$(mlpipe tag nonexistent_model sometag 2>&1)
EXIT=$?
check_exit_code "tag nonexistent exits 1" "$EXIT" "1"
check "tag nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 8: Untag a model ==="
OUTPUT=$(mlpipe untag linear_v1 tested 2>&1)
EXIT=$?
check_exit_code "untag exits 0" "$EXIT" "0"
check "untag reports removal" "$OUTPUT" "removed"

echo ""
echo "=== Test 9: Untag nonexistent tag ==="
OUTPUT=$(mlpipe untag linear_v1 nonexistent_tag 2>&1)
EXIT=$?
check_exit_code "untag missing tag exits 1" "$EXIT" "1"
check "untag missing says tag not found" "$OUTPUT" "tag not found"

echo ""
echo "=== Test 10: Untag nonexistent model ==="
OUTPUT=$(mlpipe untag nonexistent_model sometag 2>&1)
EXIT=$?
check_exit_code "untag nonexistent model exits 1" "$EXIT" "1"
check "untag nonexistent model says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 11: Search by tag ==="
mlpipe tag logistic_v1 experimental 2>/dev/null
OUTPUT=$(mlpipe search --tag production 2>&1)
EXIT=$?
check_exit_code "search by tag exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q '^linear_v1$'; then
    PASS=$((PASS + 1))
    echo "PASS: search by tag prints one model name per line"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: search by tag output format is wrong"
    echo "  Got: $OUTPUT"
fi
check_not_contains "search by tag excludes logistic_v1" "$OUTPUT" "logistic_v1"
check_not_contains "search by tag output omits tag decorations" "$OUTPUT" "production"

echo ""
echo "=== Test 12: Search by name ==="
OUTPUT=$(mlpipe search --name linear 2>&1)
EXIT=$?
check_exit_code "search by name exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q '^linear_v1$'; then
    PASS=$((PASS + 1))
    echo "PASS: search by name prints exact model name line"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: search by name output format is wrong"
    echo "  Got: $OUTPUT"
fi
check_not_contains "search by name excludes logistic" "$OUTPUT" "logistic_v1"

echo ""
echo "=== Test 13: Search combined tag + name ==="
OUTPUT=$(mlpipe search --tag production --name linear 2>&1)
EXIT=$?
check_exit_code "combined search exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q '^linear_v1$'; then
    PASS=$((PASS + 1))
    echo "PASS: combined search finds exact model name"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: combined search output is wrong"
    echo "  Got: $OUTPUT"
fi

OUTPUT=$(mlpipe search --tag experimental --name linear 2>&1)
TOTAL=$((TOTAL + 1))
if [ -z "$(echo "$OUTPUT" | grep -i 'linear_v1')" ]; then
    PASS=$((PASS + 1))
    echo "PASS: combined search correctly filters (no match)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: combined search should not match"
fi

echo ""
echo "=== Test 14: Search with no flags lists all ==="
OUTPUT=$(mlpipe search 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q '^linear_v1$' && echo "$OUTPUT" | grep -q '^logistic_v1$'; then
    PASS=$((PASS + 1))
    echo "PASS: search with no flags lists exact model names"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: search with no flags output format is wrong"
    echo "  Got: $OUTPUT"
fi
check_not_contains "search with no flags omits tag decorations" "$OUTPUT" "("

echo ""
echo "=== Test 15: Search output is sorted ==="
OUTPUT=$(mlpipe search 2>&1)
TOTAL=$((TOTAL + 1))
LINEAR_LINE=$(echo "$OUTPUT" | grep -n '^linear_v1$' | head -1 | cut -d: -f1)
LOGISTIC_LINE=$(echo "$OUTPUT" | grep -n '^logistic_v1$' | head -1 | cut -d: -f1)
if [ -n "$LINEAR_LINE" ] && [ -n "$LOGISTIC_LINE" ] && [ "$LINEAR_LINE" -lt "$LOGISTIC_LINE" ]; then
    PASS=$((PASS + 1))
    echo "PASS: search output sorted alphabetically"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: search output not sorted alphabetically"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 16: Inference still works after registry migration ==="
cat > /tmp/test_r4.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF

OUTPUT=$(mlpipe run linear_v1 --input /tmp/test_r4.csv --format json 2>&1)
EXIT=$?
check_exit_code "run exits 0 after migration" "$EXIT" "0"
check_numeric_approx "inference row1 still correct (0.1)" "$OUTPUT" "0.1" "0.001"
check_numeric_approx "inference row3 still correct (0.7)" "$OUTPUT" "0.7" "0.001"

echo ""
echo "=== Test 17: Register new model still works ==="
mkdir -p /tmp/test_r4_model
cat > /tmp/test_r4_model/model.meta << 'EOF'
name=test_r4
type=linear
version=1
created=2024-06-01
features=4
outputs=1
EOF
cat > /tmp/test_r4_model/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cp /app/models/linear_v1/weights.bin /tmp/test_r4_model/weights.bin 2>/dev/null || cp /app/models/linear_v1/weights.bin.v1bak /tmp/test_r4_model/weights.bin 2>/dev/null

OUTPUT=$(mlpipe register test_r4 /tmp/test_r4_model 2>&1)
EXIT=$?
check_exit_code "register exits 0" "$EXIT" "0"

OUTPUT=$(mlpipe list 2>&1)
check "registered model in list" "$OUTPUT" "test_r4"
OUTPUT=$(cat /app/models/registry.json 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '"name"[[:space:]]*:[[:space:]]*"test_r4"'; then
    PASS=$((PASS + 1))
    echo "PASS: registered model written to registry.json"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: registered model missing from registry.json"
    echo "  Got: $OUTPUT"
fi
OUTPUT=$(cat /app/models/registry.idx 2>&1)
check_not_contains "registered model not written back to registry.idx" "$OUTPUT" "test_r4"

echo ""
echo "=== Test 18: Remove still works ==="
OUTPUT=$(mlpipe remove test_r4 2>&1)
EXIT=$?
check_exit_code "remove exits 0" "$EXIT" "0"

OUTPUT=$(mlpipe list 2>&1)
check_not_contains "removed model gone from list" "$OUTPUT" "test_r4"
OUTPUT=$(cat /app/models/registry.json 2>&1)
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '"name"[[:space:]]*:[[:space:]]*"test_r4"'; then
    FAIL=$((FAIL + 1))
    echo "FAIL: removed model still present in registry.json"
    echo "  Got: $OUTPUT"
else
    PASS=$((PASS + 1))
    echo "PASS: removed model gone from registry.json"
fi

echo ""
echo "=== Test 19: Export still works after migration ==="
rm -f /tmp/export_r4.json
OUTPUT=$(mlpipe export linear_v1 --output /tmp/export_r4.json 2>&1)
EXIT=$?
check_exit_code "export exits 0" "$EXIT" "0"

TOTAL=$((TOTAL + 1))
if [ -f /tmp/export_r4.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: export file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: export file not created"
fi

echo ""
echo "=== Test 20: Clone still works ==="
OUTPUT=$(mlpipe clone linear_v1 linear_r4_clone 2>&1)
EXIT=$?
check_exit_code "clone exits 0" "$EXIT" "0"
check "clone success" "$OUTPUT" "cloned"

# Tag the clone
mlpipe tag linear_r4_clone staging 2>/dev/null
OUTPUT=$(mlpipe search --tag staging 2>&1)
check "clone can be tagged and searched" "$OUTPUT" "linear_r4_clone"

# Cleanup
mlpipe remove linear_r4_clone 2>/dev/null
mlpipe untag logistic_v1 experimental 2>/dev/null

echo ""

echo ""
echo "=== Cumulative: Round 1 capabilities still work ==="
cat > /tmp/cum_r1_input.csv << 'CUMEOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
5.0,5.0,5.0,5.0
CUMEOF
OUTPUT=$(mlpipe stats --input /app/testdata/input_basic.csv 2>&1)
EXIT=$?
check_exit_code "cumulative stats exits 0" "$EXIT" "0"
check "cumulative stats shows mean" "$OUTPUT" "mean"
OUTPUT=$(mlpipe diff linear_v1 linear_v1 --input /tmp/cum_r1_input.csv 2>&1)
EXIT=$?
check_exit_code "cumulative diff exits 0" "$EXIT" "0"
check "cumulative diff shows MAE" "$OUTPUT" "MAE"
mkdir -p /tmp/cum_batch_in /tmp/cum_batch_out
cp /tmp/cum_r1_input.csv /tmp/cum_batch_in/input.csv
OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/cum_batch_in --output-dir /tmp/cum_batch_out 2>&1)
EXIT=$?
check_exit_code "cumulative batch exits 0" "$EXIT" "0"
if [ -f /tmp/cum_batch_out/input.csv ]; then
    TOTAL=$((TOTAL + 1)); PASS=$((PASS + 1)); echo "PASS: cumulative batch output exists"
else
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1)); echo "FAIL: cumulative batch output exists"
fi

echo ""
echo "=== Cumulative: Round 2 compatibility commands still work ==="
OUTPUT=$(mlpipe compat --all 2>&1)
EXIT=$?
check_exit_code "cumulative compat exits 0" "$EXIT" "0"
check "cumulative compat includes model status" "$OUTPUT" "linear_v1"
OUTPUT=$(mlpipe info linear_v1 2>&1)
EXIT=$?
check_exit_code "cumulative info exits 0" "$EXIT" "0"
check "cumulative info shows format" "$OUTPUT" "Format"

echo ""
echo "=== Cumulative: Round 3 portability commands still work ==="
OUTPUT=$(mlpipe export linear_v1 --output /tmp/cum_export.json 2>&1)
EXIT=$?
check_exit_code "cumulative export exits 0" "$EXIT" "0"
check "cumulative export creates JSON" "$(cat /tmp/cum_export.json 2>/dev/null)" "\"name\""
rm -rf /app/models/cum_clone
OUTPUT=$(mlpipe clone linear_v1 cum_clone 2>&1)
EXIT=$?
check_exit_code "cumulative clone exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe run cum_clone --input /tmp/cum_r1_input.csv --format json 2>&1)
EXIT=$?
check_exit_code "cumulative cloned model runs" "$EXIT" "0"
mlpipe remove cum_clone 2>/dev/null || true
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="

# Write reward
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
