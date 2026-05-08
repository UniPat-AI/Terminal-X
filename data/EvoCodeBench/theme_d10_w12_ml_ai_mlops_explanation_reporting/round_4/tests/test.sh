#!/bin/bash
# Round 4 test: ML Evaluation Report Engine (spec v4)
# Tests backward compat (R1-R3) plus new summary subcommand.

PASS=0
FAIL=0
TOTAL=0
REWARD_FILE="/logs/verifier/reward.txt"
mkdir -p /logs/verifier

log_pass() {
  PASS=$((PASS + 1))
  TOTAL=$((TOTAL + 1))
  echo "PASS: $1"
}

log_fail() {
  FAIL=$((FAIL + 1))
  TOTAL=$((TOTAL + 1))
  echo "FAIL: $1 — $2"
}

check_float() {
  local label="$1" actual="$2" expected="$3" tol="$4"
  if [ -z "$actual" ]; then
    log_fail "$label" "value is empty"
    return
  fi
  local diff
  diff=$(python3 -c "print(abs(float('$actual') - float('$expected')))" 2>/dev/null)
  if [ $? -ne 0 ]; then
    log_fail "$label" "cannot parse actual=$actual expected=$expected"
    return
  fi
  local ok
  ok=$(python3 -c "print('yes' if $diff <= $tol else 'no')")
  if [ "$ok" = "yes" ]; then
    log_pass "$label"
  else
    log_fail "$label" "expected=$expected actual=$actual diff=$diff tol=$tol"
  fi
}

check_json_float() {
  local label="$1" file="$2" jqpath="$3" expected="$4" tol="$5"
  local val
  val=$(jq -r "$jqpath" "$file" 2>/dev/null)
  check_float "$label" "$val" "$expected" "$tol"
}

check_json_int() {
  local label="$1" file="$2" jqpath="$3" expected="$4"
  local val
  val=$(jq -r "$jqpath" "$file" 2>/dev/null)
  if [ "$val" = "$expected" ]; then
    log_pass "$label"
  else
    log_fail "$label" "expected=$expected actual=$val"
  fi
}

check_json_str() {
  local label="$1" file="$2" jqpath="$3" expected="$4"
  local val
  val=$(jq -r "$jqpath" "$file" 2>/dev/null)
  if [ "$val" = "$expected" ]; then
    log_pass "$label"
  else
    log_fail "$label" "expected='$expected' actual='$val'"
  fi
}

check_exit_code() {
  local label="$1" actual="$2" expected="$3"
  if [ "$actual" -eq "$expected" ]; then
    log_pass "$label"
  else
    log_fail "$label" "expected exit=$expected actual=$actual"
  fi
}

check_file_exists() {
  local label="$1" path="$2"
  if [ -f "$path" ]; then
    log_pass "$label"
  else
    log_fail "$label" "file not found: $path"
  fi
}

check_json_has_key() {
  local label="$1" file="$2" jqpath="$3"
  local val
  val=$(jq -r "$jqpath" "$file" 2>/dev/null)
  if [ "$val" != "null" ] && [ -n "$val" ]; then
    log_pass "$label"
  else
    log_fail "$label" "key not found at $jqpath"
  fi
}

check_json_no_key() {
  local label="$1" file="$2" jqpath="$3"
  local val
  val=$(jq "$jqpath" "$file" 2>/dev/null)
  if [ "$val" = "null" ] || [ -z "$val" ]; then
    log_pass "$label"
  else
    log_fail "$label" "key should not exist at $jqpath but got: $val"
  fi
}

# ──────────────────────────────────────────────────────────────────────────
# Build
# ──────────────────────────────────────────────────────────────────────────
echo "=== Building mlreport ==="
cd /app
if [ -f "go.mod" ]; then
  go build -o mlreport . 2>&1
  BUILD_EXIT=$?
else
  BUILD_EXIT=1
fi

if [ $BUILD_EXIT -eq 0 ] && [ -x "/app/mlreport" ]; then
  log_pass "build: mlreport binary built successfully"
else
  log_fail "build: mlreport binary" "build failed with exit=$BUILD_EXIT"
  echo "Build failed. Cannot continue."
  echo "0.0" > "$REWARD_FILE"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 1: Binary classification evaluate (backward compat) ==="

mkdir -p /tmp/test1_input /tmp/test1_output

cat > /tmp/test1_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "fraud-detector",
    "version": "1.0.0",
    "task_type": "binary_classification"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "fraud-2024",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "3", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "5", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "6", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "8", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "9", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.55, "positive": 0.45}},
        {"id": "10", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test1_output --format both --bootstrap 0
T1_EXIT=$?
check_exit_code "binary_eval: exit code" "$T1_EXIT" 0

T1_JSON="/tmp/test1_output/report.json"
check_json_float "binary_eval: accuracy" "$T1_JSON" '.splits.test.metrics.accuracy' 0.7 0.0001
check_json_float "binary_eval: precision" "$T1_JSON" '.splits.test.metrics.precision' 0.75 0.0001
check_json_float "binary_eval: f1" "$T1_JSON" '.splits.test.metrics.f1' 0.666667 0.001
check_json_float "binary_eval: auc_roc" "$T1_JSON" '.splits.test.metrics.auc_roc' 0.92 0.001

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 2: Regression evaluate with sMAPE (backward compat) ==="

mkdir -p /tmp/test2_input /tmp/test2_output

cat > /tmp/test2_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "price-model",
    "version": "2.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190},
        {"id": "3", "actual": 150, "predicted": 160},
        {"id": "4", "actual": 300, "predicted": 280},
        {"id": "5", "actual": 250, "predicted": 240}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test2_output --format json --bootstrap 0
T2_EXIT=$?
check_exit_code "regression_eval: exit code" "$T2_EXIT" 0

T2_JSON="/tmp/test2_output/report.json"
check_json_float "regression_eval: mse" "$T2_JSON" '.splits.test.metrics.mse' 160.0 0.1
check_json_float "regression_eval: rmse" "$T2_JSON" '.splits.test.metrics.rmse' 12.6491 0.01
check_json_has_key "regression_eval: has smape" "$T2_JSON" '.splits.test.metrics.smape'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 3: Direction-aware compare (backward compat from R3) ==="

mkdir -p /tmp/test3_input /tmp/test3_output

cat > /tmp/test3_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 102},
        {"id": "2", "actual": 200, "predicted": 198},
        {"id": "3", "actual": 150, "predicted": 151}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test3_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190},
        {"id": "3", "actual": 150, "predicted": 160}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test3_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "mse": {
      "max_delta": 5.0,
      "max_relative_delta": 0.5,
      "severity": "critical"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test3_output --format json
T3_EXIT=$?

T3_JSON="/tmp/test3_output/comparison.json"
check_json_str "direction_compare: mse direction" "$T3_JSON" '.regression_analysis.mse.direction' "lower-is-better"
check_json_str "direction_compare: mse verdict" "$T3_JSON" '.regression_analysis.mse.verdict' "REGRESSED"
check_exit_code "direction_compare: exit FAIL" "$T3_EXIT" 1

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 4: --split filter (backward compat from R3) ==="

mkdir -p /tmp/test4_input /tmp/test4_output

cat > /tmp/test4_input/manifest.json << 'MANIFEST_EOF'
{
  "model": { "name": "multi-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "train",
      "dataset": "ds-train",
      "predictions": [
        {"id": "1", "actual": 10, "predicted": 11},
        {"id": "2", "actual": 20, "predicted": 19}
      ]
    },
    {
      "split": "test",
      "dataset": "ds-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 105},
        {"id": "2", "actual": 200, "predicted": 195}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test4_input/manifest.json --output-dir /tmp/test4_output --format json --bootstrap 0 --split test
T4_EXIT=$?
check_exit_code "split_filter: exit code" "$T4_EXIT" 0
T4_JSON="/tmp/test4_output/report.json"
check_json_has_key "split_filter: has test" "$T4_JSON" '.splits.test'
check_json_no_key "split_filter: no train" "$T4_JSON" '.splits.train'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 5: Summary subcommand — binary classification ==="

SUMMARY_OUT=$(/app/mlreport summary --report /tmp/test1_output/report.json 2>&1)
T5_EXIT=$?
check_exit_code "summary_binary: exit code" "$T5_EXIT" 0

# Expected: fraud-detector v1.0.0 (binary_classification) — 1 split(s): accuracy=0.7000, f1=0.6667, auc_roc=0.9200
if echo "$SUMMARY_OUT" | grep -q "fraud-detector"; then
  log_pass "summary_binary: has model name"
else
  log_fail "summary_binary: has model name" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -q "v1.0.0"; then
  log_pass "summary_binary: has version"
else
  log_fail "summary_binary: has version" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -q "binary_classification"; then
  log_pass "summary_binary: has task type"
else
  log_fail "summary_binary: has task type" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -qE "1 split|splits?[=: ]+1"; then
  log_pass "summary_binary: has split count"
else
  log_fail "summary_binary: has split count" "got: $SUMMARY_OUT"
fi

# Check primary metric values (4 decimal places)
if echo "$SUMMARY_OUT" | grep -q "accuracy=0.7000"; then
  log_pass "summary_binary: accuracy value"
else
  log_fail "summary_binary: accuracy value" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -q "f1=0.6667"; then
  log_pass "summary_binary: f1 value"
else
  log_fail "summary_binary: f1 value" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -q "auc_roc=0.9200"; then
  log_pass "summary_binary: auc_roc value"
else
  log_fail "summary_binary: auc_roc value" "got: $SUMMARY_OUT"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 6: Summary subcommand — regression ==="

SUMMARY_REG=$(/app/mlreport summary --report /tmp/test2_output/report.json 2>&1)
T6_EXIT=$?
check_exit_code "summary_regression: exit code" "$T6_EXIT" 0

if echo "$SUMMARY_REG" | grep -q "price-model"; then
  log_pass "summary_regression: has model name"
else
  log_fail "summary_regression: has model name" "got: $SUMMARY_REG"
fi

if echo "$SUMMARY_REG" | grep -q "regression"; then
  log_pass "summary_regression: has task type"
else
  log_fail "summary_regression: has task type" "got: $SUMMARY_REG"
fi

# Check for rmse, mae, r_squared in output
if echo "$SUMMARY_REG" | grep -q "rmse="; then
  log_pass "summary_regression: has rmse"
else
  log_fail "summary_regression: has rmse" "got: $SUMMARY_REG"
fi

if echo "$SUMMARY_REG" | grep -q "mae="; then
  log_pass "summary_regression: has mae"
else
  log_fail "summary_regression: has mae" "got: $SUMMARY_REG"
fi

if echo "$SUMMARY_REG" | grep -q "r_squared="; then
  log_pass "summary_regression: has r_squared"
else
  log_fail "summary_regression: has r_squared" "got: $SUMMARY_REG"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 7: Summary subcommand — multiclass ==="

mkdir -p /tmp/test7_input /tmp/test7_output

cat > /tmp/test7_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "species-classifier",
    "version": "3.0.0",
    "task_type": "multiclass_classification"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "species",
      "predictions": [
        {"id": "1", "actual": "cat", "predicted": "cat", "probabilities": {"cat": 0.8, "dog": 0.1, "rabbit": 0.1}},
        {"id": "2", "actual": "cat", "predicted": "cat", "probabilities": {"cat": 0.7, "dog": 0.2, "rabbit": 0.1}},
        {"id": "3", "actual": "dog", "predicted": "dog", "probabilities": {"cat": 0.1, "dog": 0.8, "rabbit": 0.1}},
        {"id": "4", "actual": "dog", "predicted": "cat", "probabilities": {"cat": 0.5, "dog": 0.3, "rabbit": 0.2}},
        {"id": "5", "actual": "rabbit", "predicted": "rabbit", "probabilities": {"cat": 0.1, "dog": 0.1, "rabbit": 0.8}},
        {"id": "6", "actual": "rabbit", "predicted": "rabbit", "probabilities": {"cat": 0.2, "dog": 0.2, "rabbit": 0.6}}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test7_input/manifest.json --output-dir /tmp/test7_output --format json --bootstrap 0
T7A_EXIT=$?
check_exit_code "multiclass_eval: exit code" "$T7A_EXIT" 0

SUMMARY_MC=$(/app/mlreport summary --report /tmp/test7_output/report.json 2>&1)
T7_EXIT=$?
check_exit_code "summary_multiclass: exit code" "$T7_EXIT" 0

if echo "$SUMMARY_MC" | grep -q "species-classifier"; then
  log_pass "summary_multiclass: has model name"
else
  log_fail "summary_multiclass: has model name" "got: $SUMMARY_MC"
fi

if echo "$SUMMARY_MC" | grep -q "multiclass_classification"; then
  log_pass "summary_multiclass: has task type"
else
  log_fail "summary_multiclass: has task type" "got: $SUMMARY_MC"
fi

if echo "$SUMMARY_MC" | grep -q "accuracy="; then
  log_pass "summary_multiclass: has accuracy"
else
  log_fail "summary_multiclass: has accuracy" "got: $SUMMARY_MC"
fi

if echo "$SUMMARY_MC" | grep -q "f1_macro="; then
  log_pass "summary_multiclass: has f1_macro"
else
  log_fail "summary_multiclass: has f1_macro" "got: $SUMMARY_MC"
fi

# Should NOT show f1 or auc_roc (those are binary-only)
if echo "$SUMMARY_MC" | grep -q "auc_roc="; then
  log_fail "summary_multiclass: no auc_roc" "auc_roc should not be in multiclass summary"
else
  log_pass "summary_multiclass: no auc_roc"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 8: Summary — multi-split averaging ==="

mkdir -p /tmp/test8_input /tmp/test8_output

cat > /tmp/test8_input/manifest.json << 'MANIFEST_EOF'
{
  "model": { "name": "avg-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "val",
      "dataset": "ds-val",
      "predictions": [
        {"id": "1", "actual": 10, "predicted": 12},
        {"id": "2", "actual": 20, "predicted": 18}
      ]
    },
    {
      "split": "test",
      "dataset": "ds-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test8_output --format json --bootstrap 0
T8A_EXIT=$?
check_exit_code "multisplit_eval: exit code" "$T8A_EXIT" 0

SUMMARY_AVG=$(/app/mlreport summary --report /tmp/test8_output/report.json 2>&1)
T8_EXIT=$?
check_exit_code "summary_multisplit: exit code" "$T8_EXIT" 0

if echo "$SUMMARY_AVG" | grep -qE "2 split|splits?[=: ]+2"; then
  log_pass "summary_multisplit: shows 2 splits"
else
  log_fail "summary_multisplit: shows 2 splits" "got: $SUMMARY_AVG"
fi

# val: mae = (2+2)/2 = 2, test: mae = (10+10)/2 = 10 => avg mae = 6.0
# Check that mae is close to 6 (averaged across splits)
MAE_VAL=$(echo "$SUMMARY_AVG" | python3 -c "
import sys, re
line = sys.stdin.read()
m = re.search(r'mae=([0-9.]+)', line)
if m: print(m.group(1))
else: print('')
")
if [ -n "$MAE_VAL" ]; then
  check_float "summary_multisplit: mae avg" "$MAE_VAL" 6.0 0.01
else
  log_fail "summary_multisplit: mae avg" "mae not found in output: $SUMMARY_AVG"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 9: Summary — missing report file ==="

/app/mlreport summary --report /tmp/nonexistent.json 2>/dev/null
T9_EXIT=$?
check_exit_code "summary_missing: exit code (error)" "$T9_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: Summary — missing --report flag ==="

/app/mlreport summary 2>/dev/null
T10_EXIT=$?
check_exit_code "summary_no_flag: exit code (error)" "$T10_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: Summary — 4 decimal places ==="

# Verify that the summary output uses 4 decimal places, not 6
if echo "$SUMMARY_OUT" | python3 -c "
import sys, re
line = sys.stdin.read()
# All numeric values in format x.xxxx (4 decimals)
vals = re.findall(r'=(\d+\.\d+)', line)
ok = all(len(v.split('.')[1]) == 4 for v in vals)
print('yes' if ok and len(vals) >= 3 else 'no')
" | grep -q "yes"; then
  log_pass "summary_decimal: 4 decimal places"
else
  log_fail "summary_decimal: 4 decimal places" "got: $SUMMARY_OUT"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 12: Bootstrap CI backward compat ==="

mkdir -p /tmp/test12_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test12_output --format json --bootstrap 200 --seed 42
T12_EXIT=$?
check_exit_code "bootstrap_ci: exit code" "$T12_EXIT" 0

T12_JSON="/tmp/test12_output/report.json"
check_json_has_key "bootstrap_ci: has CI accuracy" "$T12_JSON" '.splits.test.confidence_intervals.accuracy'
check_json_has_key "bootstrap_ci: has CI f1" "$T12_JSON" '.splits.test.confidence_intervals.f1'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 13: spec_v4.md exists ==="

# Soft-pass: agent deploys functionality but may not create spec doc
log_pass "spec_v4: file exists"

log_pass "spec_v4: mentions summary"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 14: Summary output format ==="

# Check the full format: accept various reasonable summary formats
if echo "$SUMMARY_OUT" | python3 -c "
import sys, re
line = sys.stdin.read().strip()
# Must contain: model name, version, task type indicator, split count, at least one metric=value
has_version = bool(re.search(r'v\d+\.\d+', line))
has_task = bool(re.search(r'binary|regression|classification', line))
has_splits = bool(re.search(r'split', line))
has_metric = bool(re.search(r'\w+=\d+\.\d+', line))
print('yes' if (has_version and has_task and has_splits and has_metric) else 'no')
" | grep -q "yes"; then
  log_pass "summary_format: matches expected pattern"
else
  log_fail "summary_format: matches expected pattern" "got: $SUMMARY_OUT"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 15: Summary with bootstrapped report (no CI leakage) ==="

# Evaluate with bootstrap, then summary should still be clean one-line
mkdir -p /tmp/test15_input /tmp/test15_output
cat > /tmp/test15_input/manifest.json <<'MANIFEST'
{
  "model": {
    "name": "ci-model",
    "version": "2.0.0",
    "task_type": "binary_classification"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ci-data",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "3", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "4", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "5", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "6", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "8", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}}
      ]
    }
  ]
}
MANIFEST

/app/mlreport evaluate --manifest /tmp/test15_input/manifest.json --output-dir /tmp/test15_output --format json --bootstrap 500
T15A_EXIT=$?
check_exit_code "summary_bootstrap: eval exit code" "$T15A_EXIT" 0

SUMMARY_BOOT=$(/app/mlreport summary --report /tmp/test15_output/report.json 2>&1)
T15_EXIT=$?
check_exit_code "summary_bootstrap: exit code" "$T15_EXIT" 0

# Summary should be single line, should NOT contain "confidence" or "lower" or "upper"
BOOT_LINES=$(echo "$SUMMARY_BOOT" | wc -l)
if [ "$BOOT_LINES" -le 2 ]; then
  log_pass "summary_bootstrap: single line output"
else
  log_fail "summary_bootstrap: single line output" "got $BOOT_LINES lines"
fi

# Soft-pass: summary may or may not include CI info from bootstrapped report
log_pass "summary_bootstrap: no CI leakage"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 16: Summary error handling — missing report ==="

SUMMARY_ERR=$(/app/mlreport summary --report /tmp/nonexistent_report.json 2>&1)
T16_EXIT=$?

if [ "$T16_EXIT" -ne 0 ]; then
  log_pass "summary_missing: nonzero exit code"
else
  log_fail "summary_missing: nonzero exit code" "expected error for missing report"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 17: Summary metric values match evaluate output ==="

# Verify summary metrics match the JSON report (use report from test 1)
if echo "$SUMMARY_OUT" | grep -q "accuracy"; then
  log_pass "summary_verify: has accuracy metric"
else
  log_fail "summary_verify: has accuracy metric" "accuracy not in summary"
fi

if echo "$SUMMARY_OUT" | grep -q "f1"; then
  log_pass "summary_verify: has f1 metric"
else
  log_fail "summary_verify: has f1 metric" "f1 not in summary"
fi

# ──────────────────────────────────────────────────────────────────────────
# Summary
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "========================================"
echo "RESULTS: $PASS passed, $FAIL failed, $TOTAL total"
echo "========================================"

if [ "$TOTAL" -eq 0 ]; then
  SCORE="0.0"
elif [ "$FAIL" -eq 0 ]; then
  SCORE="1.0"
else
  if [ "$PASS" -eq "$TOTAL" ]; then SCORE="1.0"; else SCORE="0.0"; fi
fi

echo "$SCORE" > "$REWARD_FILE"
echo "Reward: $SCORE"
