#!/bin/bash

# Round 6 test: Stats non-numeric handling, batch error handling, profile command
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

echo "=== Test 1: Stats with mixed columns (numeric + text) ==="
cat > /tmp/mixed_stats.csv << 'EOF'
name,value,category
alice,10.0,A
bob,20.0,B
charlie,30.0,C
EOF

OUTPUT=$(mlpipe stats --input /tmp/mixed_stats.csv 2>&1)
EXIT=$?
check_exit_code "stats mixed exits 0" "$EXIT" "0"
check "stats warns about non-numeric" "$OUTPUT" "skipping non-numeric"
check "stats warns about name column" "$OUTPUT" "name"
check "stats warns about category column" "$OUTPUT" "category"
check "stats shows value column stats" "$OUTPUT" "value"
TOTAL=$((TOTAL + 1))
FIRST_LINE=$(echo "$OUTPUT" | head -1)
if echo "$FIRST_LINE" | grep -qi "skipping non-numeric columns:"; then
    PASS=$((PASS + 1))
    echo "PASS: stats non-numeric notice appears at the top"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: stats non-numeric notice does not appear at the top"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 2: Stats with all non-numeric columns ==="
cat > /tmp/all_text.csv << 'EOF'
name,city
alice,NYC
bob,LA
EOF

OUTPUT=$(mlpipe stats --input /tmp/all_text.csv 2>&1)
EXIT=$?
check_exit_code "stats all-text exits 1" "$EXIT" "1"
check "stats all-text error" "$OUTPUT" "no numeric columns"

echo ""
echo "=== Test 3: Stats still works with numeric-only ==="
cat > /tmp/numeric_only.csv << 'EOF'
a,b
1.0,4.0
2.0,5.0
3.0,6.0
EOF

OUTPUT=$(mlpipe stats --input /tmp/numeric_only.csv 2>&1)
EXIT=$?
check_exit_code "stats numeric-only exits 0" "$EXIT" "0"
check "stats shows mean" "$OUTPUT" "mean"
check_not_contains "stats no warning for numeric" "$OUTPUT" "skipping"

echo ""
echo "=== Test 4: Batch with invalid output directory ==="
rm -rf /tmp/batch_r6_in
mkdir -p /tmp/batch_r6_in
cat > /tmp/batch_r6_in/test.csv << 'EOF'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
EOF

OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/batch_r6_in --output-dir /proc/impossible_dir/output 2>&1)
EXIT=$?
check_exit_code "batch invalid dir exits 1" "$EXIT" "1"
check "batch invalid dir error" "$OUTPUT" "output directory"

echo ""
echo "=== Test 5: Profile command basic ==="
OUTPUT=$(mlpipe profile linear_v1 2>&1)
EXIT=$?
check_exit_code "profile exits 0" "$EXIT" "0"
check "profile shows name" "$OUTPUT" "Name:"
check "profile shows type" "$OUTPUT" "Type:"
check "profile shows format" "$OUTPUT" "Format:"
check "profile shows dimensions" "$OUTPUT" "Dimensions:"
check "profile shows parameters" "$OUTPUT" "Parameters:"
check "profile shows file size" "$OUTPUT" "File size:"
check "profile shows weight min" "$OUTPUT" "Weight min:"
check "profile shows weight max" "$OUTPUT" "Weight max:"
check "profile shows weight avg" "$OUTPUT" "Weight avg:"
check "profile shows bias" "$OUTPUT" "Bias:"
check "profile shows sparsity" "$OUTPUT" "Sparsity:"

echo ""
echo "=== Test 6: Profile dimensions correct ==="
# linear_v1 has 4 features, 1 output
check "profile shows 4 features" "$OUTPUT" "4 x 1"
# Parameters: 4*1 + 1 = 5
check "profile shows 5 parameters" "$OUTPUT" "5"

echo ""
echo "=== Test 7: Profile weight values correct ==="
# linear_v1 weights: [0.5, -0.3, 0.8, 0.2], bias [0.1]
check_numeric_approx "profile weight min (-0.3)" "$OUTPUT" "-0.3" "0.001"
check_numeric_approx "profile weight max (0.8)" "$OUTPUT" "0.8" "0.001"
# avg = (0.5 + (-0.3) + 0.8 + 0.2) / 4 = 1.2/4 = 0.3
check_numeric_approx "profile weight avg (0.3)" "$OUTPUT" "0.3" "0.001"
check "profile bias includes 0.1" "$OUTPUT" "0.1"

echo ""
echo "=== Test 8: Profile sparsity ==="
# No zero weights in linear_v1 (all non-zero), so sparsity = 0%
check "profile sparsity 0%" "$OUTPUT" "0.0%"

echo ""
echo "=== Test 9: Profile nonexistent model ==="
OUTPUT=$(mlpipe profile nonexistent_model 2>&1)
EXIT=$?
check_exit_code "profile nonexistent exits 1" "$EXIT" "1"
check "profile nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 10: Profile missing model directory ==="
mlpipe remove phantom_profile >/dev/null 2>&1 || true
rm -rf /app/models/phantom_profile
mkdir -p /app/models/phantom_profile
cat > /app/models/phantom_profile/model.meta << 'EOF'
name=phantom_profile
type=linear
version=1
created=2024-06-01
features=4
outputs=1
format_version=1
EOF
cat > /app/models/phantom_profile/pipeline.cfg << 'EOF'
normalize=true
scale_min=0.0
scale_max=10.0
EOF
cp /app/models/linear_v1/weights.bin /app/models/phantom_profile/weights.bin
REG_OUTPUT=$(mlpipe register phantom_profile /app/models/phantom_profile 2>&1)
REG_EXIT=$?
check_exit_code "profile missing dir setup register exits 0" "$REG_EXIT" "0"
rm -rf /app/models/phantom_profile
OUTPUT=$(mlpipe profile phantom_profile 2>&1)
EXIT=$?
check_exit_code "profile missing dir exits 1" "$EXIT" "1"
check "profile missing dir says not found" "$OUTPUT" "not found"
mlpipe remove phantom_profile >/dev/null 2>&1 || true

echo ""
echo "=== Test 11: Profile v2 model with activation ==="
mkdir -p /app/models/profile_v2_model
cat > /app/models/profile_v2_model/model.meta << 'EOF'
name=profile_v2_model
type=linear
version=1
created=2024-06-01
features=4
outputs=1
format_version=2
EOF
cat > /app/models/profile_v2_model/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cat > /tmp/create_profile_v2_weights.go << 'EOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/profile_v2_model/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(2))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(1))
	weights := []float64{0.5, -0.3, 0.8, 0.2}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(0.1))
}
EOF
cd /tmp && go run create_profile_v2_weights.go
cd /app
mlpipe remove profile_v2_model >/dev/null 2>&1 || true
REG_OUTPUT=$(mlpipe register profile_v2_model /app/models/profile_v2_model 2>&1)
REG_EXIT=$?
check_exit_code "profile v2 setup register exits 0" "$REG_EXIT" "0"

OUTPUT=$(mlpipe profile profile_v2_model 2>&1)
EXIT=$?
check_exit_code "profile v2 exits 0" "$EXIT" "0"
check "profile v2 shows activation" "$OUTPUT" "sigmoid"
check "profile v2 shows v2 format" "$OUTPUT" "v2"

echo ""
echo "=== Test 12: Batch can still create a valid output directory ==="
rm -rf /tmp/batch_r6_ok_out
OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/batch_r6_in --output-dir /tmp/batch_r6_ok_out 2>&1)
EXIT=$?
check_exit_code "batch valid dir exits 0" "$EXIT" "0"
TOTAL=$((TOTAL + 1))
if [ -f /tmp/batch_r6_ok_out/test.csv ]; then
    PASS=$((PASS + 1))
    echo "PASS: batch created output file in valid directory"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: batch did not create output file in valid directory"
fi

# Cleanup
mlpipe remove profile_v2_model >/dev/null 2>&1 || true
rm -rf /app/models/profile_v2_model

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

echo ""
echo "=== Cumulative: Round 5 checkpoint commands still work ==="
rm -rf /app/models/logistic_v1/.checkpoints/cum_cp
OUTPUT=$(mlpipe checkpoint logistic_v1 --name cum_cp 2>&1)
EXIT=$?
check_exit_code "cumulative checkpoint exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe checkpoints logistic_v1 2>&1)
EXIT=$?
check_exit_code "cumulative checkpoints exits 0" "$EXIT" "0"
check "cumulative checkpoint is listed" "$OUTPUT" "cum_cp"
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
