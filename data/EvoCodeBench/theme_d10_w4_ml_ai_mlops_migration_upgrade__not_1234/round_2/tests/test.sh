#!/bin/bash

# Round 2 test: Weight format v2, migration, compat, activation inference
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
        echo "  Expected to not contain (case-insensitive): $unexpected"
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
    found=$(echo "$output" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | while read val; do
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

echo "=== Setup ==="
cat > /tmp/test_norm_input.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF

echo ""
echo "=== Test 1: Compat command before migration ==="
OUTPUT=$(mlpipe compat 2>&1)
EXIT=$?
check_exit_code "compat exits 0" "$EXIT" "0"
check "compat shows linear_v1 line" "$OUTPUT" "linear_v1 v1 needs_migration"
check "compat shows logistic_v1 line" "$OUTPUT" "logistic_v1 v1 needs_migration"

OUTPUT=$(mlpipe compat --all 2>&1)
check "compat --all shows linear_v1 line" "$OUTPUT" "linear_v1 v1 needs_migration"
check "compat --all shows logistic_v1 line" "$OUTPUT" "logistic_v1 v1 needs_migration"

echo ""
echo "=== Test 2: Migrate linear_v1 to v2 ==="
OUTPUT=$(mlpipe migrate linear_v1 2>&1)
EXIT=$?
check_exit_code "migrate exits 0" "$EXIT" "0"
check "migrate reports success" "$OUTPUT" "migrated"

# Verify backup was created
TOTAL=$((TOTAL + 1))
if [ -f /app/models/linear_v1/weights.bin.v1bak ]; then
    PASS=$((PASS + 1))
    echo "PASS: backup file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: backup file not created"
fi

# Verify model.meta updated
OUTPUT=$(cat /app/models/linear_v1/model.meta 2>&1)
check "model.meta has format_version=2" "$OUTPUT" "format_version=2"

echo ""
echo "=== Test 3: Migrate already-migrated model ==="
OUTPUT=$(mlpipe migrate linear_v1 2>&1)
EXIT=$?
check_exit_code "re-migrate exits 0" "$EXIT" "0"
check "re-migrate says already migrated" "$OUTPUT" "already"

echo ""
echo "=== Test 4: Compat after migration ==="
OUTPUT=$(mlpipe compat 2>&1)
check "compat after migration shows logistic_v1 line" "$OUTPUT" "logistic_v1 v1 needs_migration"
check_not_contains "compat after migration omits current v2 model" "$OUTPUT" "linear_v1"

OUTPUT=$(mlpipe compat --all 2>&1)
check "compat --all shows linear_v1 current line" "$OUTPUT" "linear_v1 v2 current"
check "compat --all still shows logistic_v1 needs migration" "$OUTPUT" "logistic_v1 v1 needs_migration"

echo ""
echo "=== Test 5: Info shows format version ==="
OUTPUT=$(mlpipe info linear_v1 2>&1)
EXIT=$?
check_exit_code "info exits 0" "$EXIT" "0"
check "info shows format version" "$OUTPUT" "2"
check "info shows activation none" "$OUTPUT" "none"

echo ""
echo "=== Test 6: V1 model inference still works (backward compat) ==="
cat > /tmp/test_v1_compat.csv << 'EOF'
f1,f2,f3,f4,f5,f6
1.0,0.5,0.0,0.5,1.0,0.0
EOF

OUTPUT=$(mlpipe run logistic_v1 --input /tmp/test_v1_compat.csv --format json 2>&1)
EXIT=$?
check_exit_code "v1 model inference exits 0" "$EXIT" "0"
check "v1 model produces output" "$OUTPUT" "output"

echo ""
echo "=== Test 7: V2 model inference unchanged with activation=none ==="
# linear_v1 was migrated with default activation=none, should produce same results
OUTPUT=$(mlpipe run linear_v1 --input /tmp/test_norm_input.csv --format json 2>&1)
EXIT=$?
check_exit_code "v2 none activation exits 0" "$EXIT" "0"
check_numeric_approx "v2 none: row1 still correct (0.1)" "$OUTPUT" "0.1" "0.001"
check_numeric_approx "v2 none: row3 still correct (0.7)" "$OUTPUT" "0.7" "0.001"

echo ""
echo "=== Test 8: Migrate with sigmoid activation ==="
# Migrate logistic_v1 with sigmoid
OUTPUT=$(mlpipe migrate logistic_v1 --activation sigmoid 2>&1)
EXIT=$?
check_exit_code "migrate with sigmoid exits 0" "$EXIT" "0"
check "migrate sigmoid success" "$OUTPUT" "migrated"

# Info should show activation
OUTPUT=$(mlpipe info logistic_v1 2>&1)
check "info shows sigmoid activation" "$OUTPUT" "sigmoid"

echo ""
echo "=== Test 9: Sigmoid activation correctness ==="
# Create a simple test: with sigmoid, output should be between 0 and 1
cat > /tmp/test_sigmoid.csv << 'EOF'
f1,f2,f3,f4,f5,f6
1.0,0.0,0.0,0.0,0.0,0.0
0.0,0.0,0.0,0.0,0.0,0.0
EOF

OUTPUT=$(mlpipe run logistic_v1 --input /tmp/test_sigmoid.csv --format json 2>&1)
EXIT=$?
check_exit_code "sigmoid inference exits 0" "$EXIT" "0"
# logistic_v1 weights: [1.2, -0.8, 0.5, -1.1, 0.9, 0.3], bias: [-0.5]
# Row 1: raw = 1.2*1 + 0 + 0 + 0 + 0 + 0 + (-0.5) = 0.7, sigmoid(0.7) = 0.6682
# Row 2: raw = 0 + 0 + 0 + 0 + 0 + 0 + (-0.5) = -0.5, sigmoid(-0.5) = 0.3775
check_numeric_approx "sigmoid row1 correct (0.6682)" "$OUTPUT" "0.6682" "0.001"
check_numeric_approx "sigmoid row2 correct (0.3775)" "$OUTPUT" "0.3775" "0.001"

echo ""
echo "=== Test 10: Invalid activation error ==="
# Create a temp registered v1 model and try invalid activation
mkdir -p /tmp/test_model_r2
cat > /tmp/test_model_r2/model.meta << 'EOF'
name=test_r2
type=linear
version=1
created=2024-06-01
features=4
outputs=1
EOF
cat > /tmp/test_model_r2/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cp /app/models/linear_v1/weights.bin.v1bak /tmp/test_model_r2/weights.bin 2>/dev/null || cp /app/models/linear_v1/weights.bin /tmp/test_model_r2/weights.bin

sed -i '/^test_r2|/d' /app/models/registry.idx
echo "test_r2|/tmp/test_model_r2|linear|1|2024-06-01" >> /app/models/registry.idx

OUTPUT=$(mlpipe migrate test_r2 --activation badvalue 2>&1)
EXIT=$?
check_exit_code "invalid activation exits 1" "$EXIT" "1"
check "invalid activation error message" "$OUTPUT" "invalid activation"

echo ""
echo "=== Test 11: Migrate nonexistent model ==="
OUTPUT=$(mlpipe migrate nonexistent_model 2>&1)
EXIT=$?
check_exit_code "migrate nonexistent exits 1" "$EXIT" "1"
check "migrate nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 12: Migrate missing model directory ==="
sed -i '/^phantom_model|/d' /app/models/registry.idx
echo "phantom_model|/app/models/does_not_exist|linear|1|2024-06-01" >> /app/models/registry.idx

OUTPUT=$(mlpipe migrate phantom_model 2>&1)
EXIT=$?
check_exit_code "migrate missing directory exits 1" "$EXIT" "1"
check "migrate missing directory says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 13: ReLU activation ==="
# Migrate test_r2 with relu
mlpipe migrate test_r2 --activation relu 2>/dev/null
cat > /tmp/test_relu.csv << 'EOF'
f1,f2,f3,f4
1.0,1.0,1.0,1.0
0.0,0.0,0.0,0.0
EOF

OUTPUT=$(mlpipe run test_r2 --input /tmp/test_relu.csv --format json 2>&1)
EXIT=$?
check_exit_code "relu inference exits 0" "$EXIT" "0"
# test_r2 uses original linear_v1 weights: [0.5, -0.3, 0.8, 0.2], bias [0.1], no normalization
# Row 1: raw = 0.5 + (-0.3) + 0.8 + 0.2 + 0.1 = 1.3, relu(1.3) = 1.3
# Row 2: raw = 0 + 0 + 0 + 0 + 0.1 = 0.1, relu(0.1) = 0.1
check_numeric_approx "relu row1 correct (1.3)" "$OUTPUT" "1.3" "0.001"
check_numeric_approx "relu row2 correct (0.1)" "$OUTPUT" "0.1" "0.001"

echo ""
echo "=== Test 14: Tanh activation ==="
# Create another registered v1 model for tanh
mkdir -p /tmp/test_tanh_model
cat > /tmp/test_tanh_model/model.meta << 'EOF'
name=test_tanh
type=linear
version=1
created=2024-06-01
features=4
outputs=1
EOF
cat > /tmp/test_tanh_model/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cp /app/models/linear_v1/weights.bin.v1bak /tmp/test_tanh_model/weights.bin 2>/dev/null || cp /app/models/linear_v1/weights.bin /tmp/test_tanh_model/weights.bin

sed -i '/^test_tanh|/d' /app/models/registry.idx
echo "test_tanh|/tmp/test_tanh_model|linear|1|2024-06-01" >> /app/models/registry.idx
mlpipe migrate test_tanh --activation tanh 2>/dev/null

OUTPUT=$(mlpipe run test_tanh --input /tmp/test_relu.csv --format json 2>&1)
EXIT=$?
check_exit_code "tanh inference exits 0" "$EXIT" "0"
# Row 1: raw = 1.3, tanh(1.3) = 0.8617
# Row 2: raw = 0.1, tanh(0.1) = 0.0997
check_numeric_approx "tanh row1 correct (0.8617)" "$OUTPUT" "0.8617" "0.001"
check_numeric_approx "tanh row2 correct (0.0997)" "$OUTPUT" "0.0997" "0.001"

# Cleanup temp models
sed -i '/^phantom_model|/d' /app/models/registry.idx
sed -i '/^test_r2|/d' /app/models/registry.idx
sed -i '/^test_tanh|/d' /app/models/registry.idx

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
