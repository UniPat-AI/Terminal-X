#!/bin/bash

# Round 5 test: Checkpoints, rollback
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

mlpipe remove linear_cp_test 2>/dev/null || true
rm -rf /app/models/linear_v1/.checkpoints /app/models/linear_cp_test

echo "=== Test 1: Create checkpoint ==="
OUTPUT=$(mlpipe checkpoint linear_v1 --name before_experiment 2>&1)
EXIT=$?
check_exit_code "checkpoint exits 0" "$EXIT" "0"
check "checkpoint reports creation" "$OUTPUT" "checkpoint"
check "checkpoint shows name" "$OUTPUT" "before_experiment"

echo ""
echo "=== Test 2: Checkpoint directory created ==="
TOTAL=$((TOTAL + 1))
if [ -d /app/models/linear_v1/.checkpoints/before_experiment ]; then
    PASS=$((PASS + 1))
    echo "PASS: checkpoint directory exists"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: checkpoint directory not created"
fi

TOTAL=$((TOTAL + 1))
if [ -f /app/models/linear_v1/.checkpoints/before_experiment/weights.bin ]; then
    PASS=$((PASS + 1))
    echo "PASS: checkpoint has weights.bin"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: checkpoint missing weights.bin"
fi

TOTAL=$((TOTAL + 1))
if [ -f /app/models/linear_v1/.checkpoints/before_experiment/model.meta ]; then
    PASS=$((PASS + 1))
    echo "PASS: checkpoint has model.meta"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: checkpoint missing model.meta"
fi

TOTAL=$((TOTAL + 1))
if [ -f /app/models/linear_v1/.checkpoints/before_experiment/pipeline.cfg ]; then
    PASS=$((PASS + 1))
    echo "PASS: checkpoint has pipeline.cfg"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: checkpoint missing pipeline.cfg"
fi

echo ""
echo "=== Test 3: Duplicate checkpoint name ==="
OUTPUT=$(mlpipe checkpoint linear_v1 --name before_experiment 2>&1)
EXIT=$?
check_exit_code "duplicate checkpoint exits 1" "$EXIT" "1"
check "duplicate checkpoint error" "$OUTPUT" "already exists"

echo ""
echo "=== Test 4: List checkpoints ==="
sleep 1
mlpipe checkpoint linear_v1 --name second_cp 2>/dev/null
OUTPUT=$(mlpipe checkpoints linear_v1 2>&1)
EXIT=$?
check_exit_code "checkpoints list exits 0" "$EXIT" "0"
check "checkpoints shows before_experiment" "$OUTPUT" "before_experiment"
check "checkpoints shows second_cp" "$OUTPUT" "second_cp"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE '^before_experiment  [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'; then
    PASS=$((PASS + 1))
    echo "PASS: checkpoints output timestamp format is correct"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: checkpoints output timestamp format is wrong"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 5: Checkpoints sorted by time ==="
# before_experiment was created first, should appear first
FIRST_LINE=$(echo "$OUTPUT" | head -1)
check "oldest checkpoint first" "$FIRST_LINE" "before_experiment"

echo ""
echo "=== Test 6: Auto-generated checkpoint name ==="
OUTPUT=$(mlpipe checkpoint linear_v1 2>&1)
EXIT=$?
check_exit_code "auto-name checkpoint exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qE "checkpoint 'cp-[0-9]{8}-[0-9]{6}' created for 'linear_v1'"; then
    PASS=$((PASS + 1))
    echo "PASS: auto-generated checkpoint name format is correct"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: auto-generated checkpoint name format is wrong"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 7: Checkpoint nonexistent model ==="
OUTPUT=$(mlpipe checkpoint nonexistent_model --name test 2>&1)
EXIT=$?
check_exit_code "checkpoint nonexistent exits 1" "$EXIT" "1"
check "checkpoint nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 8: Rollback test ==="
# Save current inference output
cat > /tmp/cp_test.csv << 'EOF'
f1,f2,f3,f4
5.0,5.0,5.0,5.0
EOF

OUTPUT_BEFORE=$(mlpipe run linear_v1 --input /tmp/cp_test.csv --format json 2>&1)
BEFORE_VALS=$(echo "$OUTPUT_BEFORE" | grep -oE "[-]?[0-9]+\.[0-9]+" | head -1)

# Change current model state so rollback has something real to restore.
cat > /app/models/linear_v1/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF

OUTPUT_MUTATED=$(mlpipe run linear_v1 --input /tmp/cp_test.csv --format json 2>&1)
MUTATED_VALS=$(echo "$OUTPUT_MUTATED" | grep -oE "[-]?[0-9]+\.[0-9]+" | head -1)
TOTAL=$((TOTAL + 1))
if [ "$BEFORE_VALS" != "$MUTATED_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: model state changed before rollback"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: model state did not change before rollback"
    echo "  Before:  $BEFORE_VALS"
    echo "  Mutated: $MUTATED_VALS"
fi

OUTPUT=$(mlpipe rollback linear_v1 --to before_experiment 2>&1)
EXIT=$?
check_exit_code "rollback exits 0" "$EXIT" "0"
check "rollback reports success" "$OUTPUT" "rolled back"

# Verify inference matches the checkpoint state
OUTPUT_AFTER=$(mlpipe run linear_v1 --input /tmp/cp_test.csv --format json 2>&1)
AFTER_VALS=$(echo "$OUTPUT_AFTER" | grep -oE "[-]?[0-9]+\.[0-9]+" | head -1)

TOTAL=$((TOTAL + 1))
if [ "$BEFORE_VALS" = "$AFTER_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: rollback restores original inference"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: rollback didn't restore inference"
    echo "  Before: $BEFORE_VALS"
    echo "  After:  $AFTER_VALS"
fi

echo ""
echo "=== Test 9: Rollback nonexistent checkpoint ==="
OUTPUT=$(mlpipe rollback linear_v1 --to nonexistent_cp 2>&1)
EXIT=$?
check_exit_code "rollback nonexistent exits 1" "$EXIT" "1"
check "rollback nonexistent says checkpoint not found" "$OUTPUT" "checkpoint not found"

echo ""
echo "=== Test 10: Rollback nonexistent model ==="
OUTPUT=$(mlpipe rollback nonexistent_model --to something 2>&1)
EXIT=$?
check_exit_code "rollback nonexistent model exits 1" "$EXIT" "1"
check "rollback nonexistent model says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 11: Checkpoints nonexistent model ==="
OUTPUT=$(mlpipe checkpoints nonexistent_model 2>&1)
EXIT=$?
check_exit_code "checkpoints nonexistent exits 1" "$EXIT" "1"
check "checkpoints nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 12: Model with no checkpoints ==="
rm -rf /app/models/logistic_v1/.checkpoints
OUTPUT=$(mlpipe checkpoints logistic_v1 2>&1)
check "no checkpoints message" "$OUTPUT" "no checkpoints"

echo ""
echo "=== Test 13: Info shows checkpoint count ==="
OUTPUT=$(mlpipe info linear_v1 2>&1)
EXIT=$?
check_exit_code "info exits 0" "$EXIT" "0"
check "info shows checkpoints field" "$OUTPUT" "Checkpoints:"
check "info shows correct checkpoint count" "$OUTPUT" "Checkpoints: 3"

echo ""
echo "=== Test 14: Clone does NOT copy checkpoints ==="
mlpipe remove linear_cp_test 2>/dev/null || true
rm -rf /app/models/linear_cp_test
mlpipe clone linear_v1 linear_cp_test 2>/dev/null
OUTPUT=$(mlpipe checkpoints linear_cp_test 2>&1)
check "clone has no checkpoints" "$OUTPUT" "no checkpoints"
TOTAL=$((TOTAL + 1))
if [ ! -d /app/models/linear_cp_test/.checkpoints ]; then
    PASS=$((PASS + 1))
    echo "PASS: clone has no checkpoint directory"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: clone copied checkpoint directory"
fi

echo ""
echo "=== Test 15: Rollback preserves checkpoint (reusable) ==="
# Rollback again to same checkpoint
OUTPUT=$(mlpipe rollback linear_v1 --to before_experiment 2>&1)
EXIT=$?
check_exit_code "second rollback exits 0" "$EXIT" "0"
check "second rollback success" "$OUTPUT" "rolled back"

echo ""
echo "=== Test 16: Regression - inference correctness ==="
cat > /tmp/cp_norm_test.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
EOF

OUTPUT=$(mlpipe run linear_v1 --input /tmp/cp_norm_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "inference exits 0" "$EXIT" "0"
check_numeric_approx "inference row1 (0.1)" "$OUTPUT" "0.1" "0.001"

echo ""
echo "=== Test 17: Export excludes checkpoints ==="
rm -f /tmp/cp_export.json
OUTPUT=$(mlpipe export linear_v1 --output /tmp/cp_export.json 2>&1)
EXIT=$?
check_exit_code "export exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if [ -f /tmp/cp_export.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: export file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: export file not created"
fi
OUTPUT=$(cat /tmp/cp_export.json 2>&1)
check_not_contains "export output omits checkpoint name" "$OUTPUT" "before_experiment"
check_not_contains "export output omits checkpoints key" "$OUTPUT" "\"checkpoints\""

# Cleanup
mlpipe remove linear_cp_test 2>/dev/null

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
rm -rf /tmp/cum_batch_in /tmp/cum_batch_out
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

echo ""
echo "=== Cumulative: Round 4 registry search commands still work ==="
mlpipe tag linear_v1 cumulative 2>/dev/null || true
OUTPUT=$(mlpipe search --tag cumulative 2>&1)
EXIT=$?
check_exit_code "cumulative search by tag exits 0" "$EXIT" "0"
check "cumulative search finds tagged model" "$OUTPUT" "linear_v1"
OUTPUT=$(mlpipe list 2>&1)
EXIT=$?
check_exit_code "cumulative list exits 0" "$EXIT" "0"
check "cumulative list shows tag" "$OUTPUT" "cumulative"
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
