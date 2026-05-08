#!/bin/bash

# Round 1 test: Verify bug fixes, stats, diff, batch, validation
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
    fi
}

cd /app

# Rebuild if needed
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

echo "=== Test 1: Bug fix - weights loading (endianness) ==="
OUTPUT=$(mlpipe validate linear_v1 2>&1)
EXIT=$?
check_exit_code "validate linear_v1 exits 0" "$EXIT" "0"
check "validate linear_v1 reports valid" "$OUTPUT" "valid"

OUTPUT=$(mlpipe validate logistic_v1 2>&1)
EXIT=$?
check_exit_code "validate logistic_v1 exits 0" "$EXIT" "0"
check "validate logistic_v1 reports valid" "$OUTPUT" "valid"

echo ""
echo "=== Test 2: Bug fix - normalization respects scale lower bound ==="
cat > /tmp/test_norm_input.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF

# Create a temporary model whose normalization range has a non-zero lower bound.
mkdir -p /app/models/linear_shifted_scale
cp /app/models/linear_v1/model.meta /app/models/linear_shifted_scale/model.meta
cp /app/models/linear_v1/weights.bin /app/models/linear_shifted_scale/weights.bin
cat > /app/models/linear_shifted_scale/pipeline.cfg << 'EOF'
[preprocess]
normalize=true
scale_range=-1.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF
sed -i '/^linear_shifted_scale|/d' /app/models/registry.idx
echo "linear_shifted_scale|/app/models/linear_shifted_scale|linear|1|2024-01-02" >> /app/models/registry.idx

# With normalize=true and scale_range=-1.0,1.0:
# Linear model weights: [0.5, -0.3, 0.8, 0.2], bias: [0.1]
# Row 1 (all -1 after norm): prediction = -1.1
# Row 2 (all 1 after norm): prediction = 1.3
# Row 3 (all 0 after norm): prediction = 0.1

OUTPUT=$(mlpipe run linear_shifted_scale --input /tmp/test_norm_input.csv --format json 2>&1)
EXIT=$?
check_exit_code "run with normalization exits 0" "$EXIT" "0"
check_numeric_approx "normalization row1 correct (-1.1)" "$OUTPUT" "-1.1" "0.001"
check_numeric_approx "normalization row2 correct (1.3)" "$OUTPUT" "1.3" "0.001"
check_numeric_approx "normalization row3 correct (0.1)" "$OUTPUT" "0.1" "0.001"

echo ""
echo "=== Test 3: Stats command ==="
OUTPUT=$(mlpipe stats --input /app/testdata/input_basic.csv 2>&1)
EXIT=$?
check_exit_code "stats exits 0" "$EXIT" "0"
check "stats shows count" "$OUTPUT" "count"
check "stats shows missing" "$OUTPUT" "missing"
check "stats shows mean" "$OUTPUT" "mean"
check "stats shows stddev" "$OUTPUT" "stddev"
check "stats shows column name f1" "$OUTPUT" "f1"
check "stats shows correlation" "$OUTPUT" "correlation"

# Test stats with missing values
OUTPUT=$(mlpipe stats --input /app/testdata/input_missing.csv 2>&1)
EXIT=$?
check_exit_code "stats with missing values exits 0" "$EXIT" "0"
check "stats shows missing info" "$OUTPUT" "missing"

echo ""
echo "=== Test 4: Stats correctness ==="
cat > /tmp/test_stats.csv << 'EOF'
a,b
1.0,4.0
2.0,5.0
3.0,6.0
EOF

OUTPUT=$(mlpipe stats --input /tmp/test_stats.csv 2>&1)
# Column a: count=3, min=1, max=3, mean=2, stddev=0.8165
# Column b: count=3, min=4, max=6, mean=5, stddev=0.8165
check_numeric_approx "stats col a min" "$OUTPUT" "1.0" "0.01"
check_numeric_approx "stats col a max" "$OUTPUT" "3.0" "0.01"
check_numeric_approx "stats col a mean=2" "$OUTPUT" "2.0" "0.01"
check_numeric_approx "stats col b mean=5" "$OUTPUT" "5.0" "0.01"
# Correlation between a and b should be 1.0000 (perfectly correlated, rounded to 4 decimals)
check "stats correlation perfect" "$OUTPUT" "1.0000"

echo ""
echo "=== Test 5: Diff command ==="
mkdir -p /app/models/linear_v2
cat > /app/models/linear_v2/model.meta << 'EOF'
name=linear_v2
type=linear
version=2
created=2024-01-01
description=Modified linear model
features=4
outputs=1
EOF

cat > /app/models/linear_v2/pipeline.cfg << 'EOF'
[preprocess]
normalize=true
scale_range=0.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF

# Create weights for v2 with different values
cat > /tmp/create_weights.go << 'CREATEEOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/linear_v2/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(1))
	weights := []float64{0.3, -0.5, 1.0, 0.4}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(0.2))
}
CREATEEOF
cd /tmp && go run create_weights.go
cd /app

sed -i '/^linear_v2|/d' /app/models/registry.idx
echo "linear_v2|/app/models/linear_v2|linear|2|2024-01-01" >> /app/models/registry.idx

OUTPUT=$(mlpipe diff linear_v1 linear_v2 --input /tmp/test_norm_input.csv 2>&1)
EXIT=$?
check_exit_code "diff exits 0" "$EXIT" "0"
check "diff shows MAE" "$OUTPUT" "mae"
check "diff shows RMSE" "$OUTPUT" "rmse"
check "diff shows max error" "$OUTPUT" "max"
# Verify per-row differences are present (one line per row)
DIFFLINES=$(echo "$OUTPUT" | grep -ciE "row|0\.[0-9]")
TOTAL=$((TOTAL + 1))
if [ "$DIFFLINES" -ge 3 ]; then
    PASS=$((PASS + 1))
    echo "PASS: diff shows per-row differences"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: diff shows per-row differences (found $DIFFLINES relevant lines)"
fi

echo ""
echo "=== Test 6: Diff output dimension mismatch note ==="
mkdir -p /app/models/linear_v3_multiout
cat > /app/models/linear_v3_multiout/model.meta << 'EOF'
name=linear_v3_multiout
type=linear
version=3
created=2024-01-03
description=Linear model with two outputs
features=4
outputs=2
EOF

cat > /app/models/linear_v3_multiout/pipeline.cfg << 'EOF'
[preprocess]
normalize=true
scale_range=0.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF

cat > /tmp/create_multiout_weights.go << 'CREATEEOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/linear_v3_multiout/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(2))
	weights := []float64{
		0.5, -0.3, 0.8, 0.2,
		-0.1, 0.4, 0.6, -0.2,
	}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(0.1))
	binary.Write(f, binary.LittleEndian, float64(-0.2))
}
CREATEEOF
cd /tmp && go run create_multiout_weights.go
cd /app

sed -i '/^linear_v3_multiout|/d' /app/models/registry.idx
echo "linear_v3_multiout|/app/models/linear_v3_multiout|linear|3|2024-01-03" >> /app/models/registry.idx

OUTPUT=$(mlpipe diff linear_v1 linear_v3_multiout --input /tmp/test_norm_input.csv 2>&1)
EXIT=$?
check_exit_code "diff with output mismatch exits 0" "$EXIT" "0"
check "diff notes output dimension mismatch" "$OUTPUT" "mismatch"

echo ""
echo "=== Test 7: Diff feature mismatch error ==="
OUTPUT=$(mlpipe diff linear_v1 logistic_v1 --input /app/testdata/input_basic.csv 2>&1)
EXIT=$?
check_exit_code "diff with feature mismatch exits 1" "$EXIT" "1"
check "diff reports feature incompatibility" "$OUTPUT" "feature"

echo ""
echo "=== Test 8: Batch command ==="
rm -rf /tmp/batch_input /tmp/batch_output
mkdir -p /tmp/batch_input /tmp/batch_output
cp /tmp/test_norm_input.csv /tmp/batch_input/file1.csv
cp /app/testdata/input_basic.csv /tmp/batch_input/file2.csv

OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/batch_input --output-dir /tmp/batch_output --format csv 2>&1)
EXIT=$?
check_exit_code "batch exits 0" "$EXIT" "0"
# Check batch reports processing info
check "batch reports file count" "$OUTPUT" "2"

# Check output files were created
TOTAL=$((TOTAL + 1))
if [ -f /tmp/batch_output/file1.csv ] && [ -f /tmp/batch_output/file2.csv ]; then
    PASS=$((PASS + 1))
    echo "PASS: batch output files created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: batch output files not created"
fi

echo ""
echo "=== Test 9: Batch with bad input file ==="
rm -rf /tmp/batch_input2 /tmp/batch_output2
mkdir -p /tmp/batch_input2 /tmp/batch_output2
cat > /tmp/batch_input2/good.csv << 'GOODEOF'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
GOODEOF
cat > /tmp/batch_input2/bad.csv << 'BADEOF'
f1,f2
1.0,2.0
BADEOF

OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/batch_input2 --output-dir /tmp/batch_output2 2>&1)
# Check that failure is reported
check "batch reports failure" "$OUTPUT" "fail"
# Good file should still be processed
TOTAL=$((TOTAL + 1))
if [ -f /tmp/batch_output2/good.csv ]; then
    PASS=$((PASS + 1))
    echo "PASS: batch processed good file despite bad file"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: batch didn't process good file"
fi

echo ""
echo "=== Test 10: Feature count validation on run ==="
cat > /tmp/wrong_features.csv << 'EOF'
f1,f2
1.0,2.0
3.0,4.0
EOF

OUTPUT=$(mlpipe run linear_v1 --input /tmp/wrong_features.csv 2>&1)
EXIT=$?
check_exit_code "run with wrong feature count exits 1" "$EXIT" "1"
check "run shows expected count" "$OUTPUT" "4"
check "run shows actual count" "$OUTPUT" "2"

echo ""
echo "=== Test 11: Missing model directory handling ==="
echo "phantom_model|/app/models/does_not_exist|linear|1|2023-01-01" >> /app/models/registry.idx

OUTPUT=$(mlpipe info phantom_model 2>&1)
EXIT=$?
check_exit_code "info on missing dir exits 1" "$EXIT" "1"
check "info reports directory not found" "$OUTPUT" "not found"

OUTPUT=$(mlpipe run phantom_model --input /tmp/test_norm_input.csv 2>&1)
EXIT=$?
check_exit_code "run on missing dir exits 1" "$EXIT" "1"
check "run reports directory not found" "$OUTPUT" "not found"

OUTPUT=$(mlpipe validate phantom_model 2>&1)
EXIT=$?
check_exit_code "validate on missing dir exits 1" "$EXIT" "1"
check "validate reports directory not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 12: Missing model directory handling on export ==="
OUTPUT=$(mlpipe export phantom_model --output /tmp/export_test 2>&1)
EXIT=$?
check_exit_code "export on missing dir exits 1" "$EXIT" "1"
check "export reports directory not found" "$OUTPUT" "not found"

echo ""
# Clean up temporary registry entries
sed -i '/^phantom_model|/d' /app/models/registry.idx
sed -i '/^linear_shifted_scale|/d' /app/models/registry.idx
sed -i '/^linear_v2|/d' /app/models/registry.idx
sed -i '/^linear_v3_multiout|/d' /app/models/registry.idx

echo ""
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
