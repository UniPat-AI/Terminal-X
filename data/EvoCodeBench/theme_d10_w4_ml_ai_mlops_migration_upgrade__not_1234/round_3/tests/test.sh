#!/bin/bash

# Round 3 test: Export/Import JSON format, clone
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

echo "=== Test 1: Export model to JSON ==="
rm -f /tmp/export_test.json
OUTPUT=$(mlpipe export linear_v1 --output /tmp/export_test.json 2>&1)
EXIT=$?
check_exit_code "export exits 0" "$EXIT" "0"
check "export reports success" "$OUTPUT" "exported"

TOTAL=$((TOTAL + 1))
if [ -f /tmp/export_test.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: export file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: export file not created"
fi

# Check JSON structure
OUTPUT=$(cat /tmp/export_test.json 2>&1)
check "export has name field" "$OUTPUT" "\"name\""
check "export has weights field" "$OUTPUT" "\"weights\""
check "export has bias field" "$OUTPUT" "\"bias\""
check "export has pipeline field" "$OUTPUT" "\"pipeline\""
check "export has format_version field" "$OUTPUT" "\"format_version\""
check "export has activation field" "$OUTPUT" "\"activation\""
check "export has type field" "$OUTPUT" "\"type\""
check "export has version field" "$OUTPUT" "\"version\""
check "export has features field" "$OUTPUT" "\"features\""
check "export has outputs field" "$OUTPUT" "\"outputs\""
check "export has normalize field" "$OUTPUT" "\"normalize\""
check "export has scale_range field" "$OUTPUT" "\"scale_range\""
check "export has missing_strategy field" "$OUTPUT" "\"missing_strategy\""
check "export has round_digits field" "$OUTPUT" "\"round_digits\""
check "export has clip_range field" "$OUTPUT" "\"clip_range\""

echo ""
echo "=== Test 2: Export auto-appends .json ==="
rm -f /tmp/export_auto.json
OUTPUT=$(mlpipe export linear_v1 --output /tmp/export_auto 2>&1)
EXIT=$?
check_exit_code "export auto-json exits 0" "$EXIT" "0"

TOTAL=$((TOTAL + 1))
if [ -f /tmp/export_auto.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: .json auto-appended"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: .json not auto-appended"
fi

echo ""
echo "=== Test 3: Export nonexistent model ==="
OUTPUT=$(mlpipe export nonexistent_model --output /tmp/nope.json 2>&1)
EXIT=$?
check_exit_code "export nonexistent exits 1" "$EXIT" "1"
check "export nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 4: Import from JSON ==="
OUTPUT=$(mlpipe import /tmp/export_test.json --name linear_imported 2>&1)
EXIT=$?
check_exit_code "import exits 0" "$EXIT" "0"
check "import reports success" "$OUTPUT" "imported"

# Verify model directory and registry entry were created
TOTAL=$((TOTAL + 1))
if [ -d /app/models/linear_imported ] && [ -f /app/models/linear_imported/weights.bin ] && [ -f /app/models/linear_imported/model.meta ] && [ -f /app/models/linear_imported/pipeline.cfg ]; then
    PASS=$((PASS + 1))
    echo "PASS: imported model files created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: imported model files missing"
fi
OUTPUT=$(cat /app/models/registry.idx 2>&1)
check "imported model registered" "$OUTPUT" "linear_imported|/app/models/linear_imported|"

echo ""
echo "=== Test 5: Import round-trip inference fidelity ==="
cat > /tmp/rt_test.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF

OUTPUT_ORIG=$(mlpipe run linear_v1 --input /tmp/rt_test.csv --format json 2>&1)
OUTPUT_IMPORTED=$(mlpipe run linear_imported --input /tmp/rt_test.csv --format json 2>&1)

# Extract numeric values and compare
ORIG_VALS=$(echo "$OUTPUT_ORIG" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | head -3)
IMPORT_VALS=$(echo "$OUTPUT_IMPORTED" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | head -3)

TOTAL=$((TOTAL + 1))
if [ "$ORIG_VALS" = "$IMPORT_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: round-trip inference fidelity"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: round-trip inference fidelity"
    echo "  Original:  $ORIG_VALS"
    echo "  Imported:  $IMPORT_VALS"
fi

# Re-export imported model to ensure format_version and activation round-trip too
rm -f /tmp/export_imported.json
OUTPUT=$(mlpipe export linear_imported --output /tmp/export_imported.json 2>&1)
EXIT=$?
check_exit_code "re-export imported model exits 0" "$EXIT" "0"
ORIG_FORMAT=$(grep -oE '"format_version"[[:space:]]*:[[:space:]]*[0-9]+' /tmp/export_test.json | head -1)
IMPORTED_FORMAT=$(grep -oE '"format_version"[[:space:]]*:[[:space:]]*[0-9]+' /tmp/export_imported.json | head -1)
TOTAL=$((TOTAL + 1))
if [ "$ORIG_FORMAT" = "$IMPORTED_FORMAT" ]; then
    PASS=$((PASS + 1))
    echo "PASS: imported model preserved format_version"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: imported model format_version changed"
    echo "  Original export: $ORIG_FORMAT"
    echo "  Imported export: $IMPORTED_FORMAT"
fi
ORIG_ACTIVATION=$(grep -oE '"activation"[[:space:]]*:[[:space:]]*"[^"]+"' /tmp/export_test.json | head -1)
IMPORTED_ACTIVATION=$(grep -oE '"activation"[[:space:]]*:[[:space:]]*"[^"]+"' /tmp/export_imported.json | head -1)
TOTAL=$((TOTAL + 1))
if [ "$ORIG_ACTIVATION" = "$IMPORTED_ACTIVATION" ]; then
    PASS=$((PASS + 1))
    echo "PASS: imported model preserved activation"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: imported model activation changed"
    echo "  Original export: $ORIG_ACTIVATION"
    echo "  Imported export: $IMPORTED_ACTIVATION"
fi

echo ""
echo "=== Test 6: Import duplicate name ==="
OUTPUT=$(mlpipe import /tmp/export_test.json --name linear_imported 2>&1)
EXIT=$?
check_exit_code "import duplicate exits 1" "$EXIT" "1"
check "import duplicate says already exists" "$OUTPUT" "already exists"

echo ""
echo "=== Test 7: Import nonexistent file ==="
OUTPUT=$(mlpipe import /tmp/does_not_exist.json 2>&1)
EXIT=$?
check_exit_code "import nonexistent exits 1" "$EXIT" "1"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -qiE "file not found|no such file"; then
    PASS=$((PASS + 1))
    echo "PASS: import nonexistent error message acceptable"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: import nonexistent error message unacceptable"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 8: Import invalid JSON ==="
echo "this is not json" > /tmp/bad.json
OUTPUT=$(mlpipe import /tmp/bad.json --name bad_model 2>&1)
EXIT=$?
check_exit_code "import invalid JSON exits 1" "$EXIT" "1"
check "import invalid JSON error" "$OUTPUT" "invalid"

echo ""
echo "=== Test 9: Clone model ==="
OUTPUT=$(mlpipe clone linear_v1 linear_clone 2>&1)
EXIT=$?
check_exit_code "clone exits 0" "$EXIT" "0"
check "clone reports success" "$OUTPUT" "cloned"

TOTAL=$((TOTAL + 1))
if [ -d /app/models/linear_clone ] && [ -f /app/models/linear_clone/weights.bin ] && [ -f /app/models/linear_clone/model.meta ] && [ -f /app/models/linear_clone/pipeline.cfg ]; then
    PASS=$((PASS + 1))
    echo "PASS: cloned model files created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: cloned model files missing"
fi
OUTPUT=$(cat /app/models/registry.idx 2>&1)
check "cloned model registered" "$OUTPUT" "linear_clone|/app/models/linear_clone|"
OUTPUT=$(cat /app/models/linear_clone/model.meta 2>&1)
check "clone model.meta updated name" "$OUTPUT" "name=linear_clone"

echo ""
echo "=== Test 10: Clone inference fidelity ==="
OUTPUT_CLONE=$(mlpipe run linear_clone --input /tmp/rt_test.csv --format json 2>&1)
CLONE_VALS=$(echo "$OUTPUT_CLONE" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | head -3)

TOTAL=$((TOTAL + 1))
if [ "$ORIG_VALS" = "$CLONE_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: clone inference fidelity"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: clone inference fidelity"
    echo "  Original: $ORIG_VALS"
    echo "  Clone:    $CLONE_VALS"
fi

echo ""
echo "=== Test 11: Clone independence (modifying clone doesn't affect original) ==="
# Change only the clone's pipeline so its outputs differ while the original stays unchanged.
cat > /app/models/linear_clone/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF

OUTPUT_AFTER_ORIG=$(mlpipe run linear_v1 --input /tmp/rt_test.csv --format json 2>&1)
AFTER_ORIG_VALS=$(echo "$OUTPUT_AFTER_ORIG" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | head -3)
OUTPUT_AFTER_CLONE=$(mlpipe run linear_clone --input /tmp/rt_test.csv --format json 2>&1)
AFTER_CLONE_VALS=$(echo "$OUTPUT_AFTER_CLONE" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | head -3)

TOTAL=$((TOTAL + 1))
if [ "$ORIG_VALS" = "$AFTER_ORIG_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: original model unaffected by clone changes"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: original model changed after clone modification"
    echo "  Before: $ORIG_VALS"
    echo "  After:  $AFTER_ORIG_VALS"
fi
TOTAL=$((TOTAL + 1))
if [ "$ORIG_VALS" != "$AFTER_CLONE_VALS" ]; then
    PASS=$((PASS + 1))
    echo "PASS: clone changed independently"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: clone modification had no effect"
    echo "  Original baseline: $ORIG_VALS"
    echo "  Clone after edit:  $AFTER_CLONE_VALS"
fi

echo ""
echo "=== Test 12: Clone source not found ==="
OUTPUT=$(mlpipe clone nonexistent_model my_clone 2>&1)
EXIT=$?
check_exit_code "clone nonexistent exits 1" "$EXIT" "1"
check "clone nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 13: Clone target already exists ==="
OUTPUT=$(mlpipe clone linear_v1 linear_clone 2>&1)
EXIT=$?
check_exit_code "clone duplicate exits 1" "$EXIT" "1"
check "clone duplicate says already exists" "$OUTPUT" "already exists"

echo ""
echo "=== Test 14: Import uses JSON name when --name not specified ==="
# Create a custom JSON with specific name
cat > /tmp/custom_model.json << 'EOF'
{
  "name": "custom_from_json",
  "type": "linear",
  "version": "1",
  "format_version": 2,
  "features": 4,
  "outputs": 1,
  "activation": "none",
  "weights": [[0.5, -0.3, 0.8, 0.2]],
  "bias": [0.1],
  "pipeline": {
    "normalize": false,
    "scale_range": [0, 1],
    "missing_strategy": "zero",
    "round_digits": 4,
    "clip_range": [-999, 999]
  }
}
EOF

OUTPUT=$(mlpipe import /tmp/custom_model.json 2>&1)
EXIT=$?
check_exit_code "import without --name exits 0" "$EXIT" "0"

OUTPUT=$(cat /app/models/registry.idx 2>&1)
check "imported with JSON name" "$OUTPUT" "custom_from_json|/app/models/custom_from_json|"

echo ""
echo "=== Test 15: Imported custom model inference ==="
cat > /tmp/custom_test.csv << 'EOF'
f1,f2,f3,f4
1.0,1.0,1.0,1.0
0.0,0.0,0.0,0.0
EOF

OUTPUT=$(mlpipe run custom_from_json --input /tmp/custom_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "custom model inference exits 0" "$EXIT" "0"
# weights: [0.5, -0.3, 0.8, 0.2], bias: [0.1], no normalization, activation=none
# Row 1: 0.5 + (-0.3) + 0.8 + 0.2 + 0.1 = 1.3
# Row 2: 0 + 0 + 0 + 0 + 0.1 = 0.1
check_numeric_approx "custom model row1 (1.3)" "$OUTPUT" "1.3" "0.001"
check_numeric_approx "custom model row2 (0.1)" "$OUTPUT" "0.1" "0.001"

echo ""
echo "=== Test 16: Export v2 model with activation ==="
# Import a v2+sigmoid JSON model, then export it back out.
cat > /tmp/custom_sigmoid.json << 'EOF'
{
  "name": "sigmoid_from_json",
  "type": "linear",
  "version": "1",
  "format_version": 2,
  "features": 4,
  "outputs": 1,
  "activation": "sigmoid",
  "weights": [[0.5, -0.3, 0.8, 0.2]],
  "bias": [0.1],
  "pipeline": {
    "normalize": false,
    "scale_range": [0, 1],
    "missing_strategy": "zero",
    "round_digits": 4,
    "clip_range": [-999, 999]
  }
}
EOF

OUTPUT=$(mlpipe import /tmp/custom_sigmoid.json 2>&1)
EXIT=$?
check_exit_code "import v2 sigmoid model exits 0" "$EXIT" "0"

rm -f /tmp/sigmoid_export.json
OUTPUT=$(mlpipe export sigmoid_from_json --output /tmp/sigmoid_export.json 2>&1)
EXIT=$?
check_exit_code "export v2 model exits 0" "$EXIT" "0"

OUTPUT=$(cat /tmp/sigmoid_export.json 2>&1)
check "v2 export has sigmoid activation" "$OUTPUT" "sigmoid"
check "v2 export has format_version field" "$OUTPUT" "\"format_version\": 2"

# Cleanup temp models
sed -i '/^linear_imported|/d' /app/models/registry.idx
sed -i '/^linear_clone|/d' /app/models/registry.idx
sed -i '/^custom_from_json|/d' /app/models/registry.idx
sed -i '/^sigmoid_from_json|/d' /app/models/registry.idx
rm -rf /app/models/linear_imported
rm -rf /app/models/linear_clone
rm -rf /app/models/custom_from_json
rm -rf /app/models/sigmoid_from_json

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
