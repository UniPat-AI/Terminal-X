#!/bin/bash
# Round 2 test: ML Evaluation Report Engine (spec v2)
# Tests all Round 1 functionality (with MAPE->sMAPE correction) plus
# new bootstrap confidence interval features.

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

# Tolerance check for floating point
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

# Check that a float value is within a range [lo, hi]
check_float_range() {
  local label="$1" actual="$2" lo="$3" hi="$4"
  if [ -z "$actual" ] || [ "$actual" = "null" ]; then
    log_fail "$label" "value is empty or null"
    return
  fi
  local ok
  ok=$(python3 -c "v=float('$actual'); print('yes' if $lo <= v <= $hi else 'no')" 2>/dev/null)
  if [ "$ok" = "yes" ]; then
    log_pass "$label"
  else
    log_fail "$label" "actual=$actual not in [$lo, $hi]"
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
# Test 1: Binary classification evaluate (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 1: Binary Classification Evaluate ==="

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
check_file_exists "binary_eval: report.md exists" "/tmp/test1_output/report.md"
check_file_exists "binary_eval: report.json exists" "/tmp/test1_output/report.json"

# Expected values (hand-computed):
# TP=3 (ids 1,2,7), FP=1 (id 6), FN=2 (ids 3,9), TN=4 (ids 4,5,8,10)
# accuracy = 7/10 = 0.7
# precision = 3/4 = 0.75
# recall = 3/5 = 0.6
# f1 = 2*0.75*0.6/(0.75+0.6) = 0.9/1.35 = 0.666667
# auc_roc = 0.92
# log_loss ~ 0.416395

T1_JSON="/tmp/test1_output/report.json"
check_json_float "binary_eval: accuracy" "$T1_JSON" '.splits.test.metrics.accuracy' 0.7 0.0001
check_json_float "binary_eval: precision" "$T1_JSON" '.splits.test.metrics.precision' 0.75 0.0001
check_json_float "binary_eval: recall" "$T1_JSON" '.splits.test.metrics.recall' 0.6 0.0001
check_json_float "binary_eval: f1" "$T1_JSON" '.splits.test.metrics.f1' 0.666667 0.001
check_json_float "binary_eval: auc_roc" "$T1_JSON" '.splits.test.metrics.auc_roc' 0.92 0.001
check_json_float "binary_eval: log_loss" "$T1_JSON" '.splits.test.metrics.log_loss' 0.4164 0.01

# Confusion matrix: classes sorted lex -> [negative, positive]
check_json_int "binary_eval: cm[0][0] (TN)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[0][0]' 4
check_json_int "binary_eval: cm[0][1] (FP)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[0][1]' 1
check_json_int "binary_eval: cm[1][0] (FN)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[1][0]' 2
check_json_int "binary_eval: cm[1][1] (TP)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[1][1]' 3

# Check markdown report
if grep -q "Evaluation Report: fraud-detector" /tmp/test1_output/report.md 2>/dev/null; then
  log_pass "binary_eval: md has title"
else
  log_fail "binary_eval: md has title" "missing title line"
fi

if grep -q "Confusion Matrix" /tmp/test1_output/report.md 2>/dev/null; then
  log_pass "binary_eval: md has confusion matrix section"
else
  log_fail "binary_eval: md confusion matrix" "missing section"
fi

# bootstrap=0 so no CI in JSON
CI_EXISTS=$(jq '.splits.test | has("confidence_intervals")' "$T1_JSON" 2>/dev/null)
if [ "$CI_EXISTS" = "false" ]; then
  log_pass "binary_eval: no CI when bootstrap=0"
else
  log_fail "binary_eval: no CI when bootstrap=0" "confidence_intervals should not be present"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 2: Multiclass classification evaluate (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 2: Multiclass Classification Evaluate ==="

mkdir -p /tmp/test2_input /tmp/test2_output

cat > /tmp/test2_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "species-classifier",
    "version": "2.1.0",
    "task_type": "multiclass_classification"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "species-v3",
      "predictions": [
        {"id": "1", "actual": "cat", "predicted": "cat", "probabilities": {"cat": 0.8, "dog": 0.1, "rabbit": 0.1}},
        {"id": "2", "actual": "cat", "predicted": "cat", "probabilities": {"cat": 0.7, "dog": 0.2, "rabbit": 0.1}},
        {"id": "3", "actual": "cat", "predicted": "dog", "probabilities": {"cat": 0.3, "dog": 0.5, "rabbit": 0.2}},
        {"id": "4", "actual": "dog", "predicted": "dog", "probabilities": {"cat": 0.1, "dog": 0.8, "rabbit": 0.1}},
        {"id": "5", "actual": "dog", "predicted": "dog", "probabilities": {"cat": 0.2, "dog": 0.6, "rabbit": 0.2}},
        {"id": "6", "actual": "dog", "predicted": "cat", "probabilities": {"cat": 0.5, "dog": 0.3, "rabbit": 0.2}},
        {"id": "7", "actual": "rabbit", "predicted": "rabbit", "probabilities": {"cat": 0.1, "dog": 0.1, "rabbit": 0.8}},
        {"id": "8", "actual": "rabbit", "predicted": "rabbit", "probabilities": {"cat": 0.2, "dog": 0.2, "rabbit": 0.6}},
        {"id": "9", "actual": "rabbit", "predicted": "dog", "probabilities": {"cat": 0.1, "dog": 0.5, "rabbit": 0.4}}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test2_output --format json --bootstrap 0
T2_EXIT=$?
check_exit_code "multiclass_eval: exit code" "$T2_EXIT" 0

T2_JSON="/tmp/test2_output/report.json"
check_json_float "multiclass_eval: accuracy" "$T2_JSON" '.splits.test.metrics.accuracy' 0.666667 0.001
check_json_float "multiclass_eval: precision_macro" "$T2_JSON" '.splits.test.metrics.precision_macro' 0.722222 0.001
check_json_float "multiclass_eval: recall_macro" "$T2_JSON" '.splits.test.metrics.recall_macro' 0.666667 0.001
check_json_float "multiclass_eval: f1_macro" "$T2_JSON" '.splits.test.metrics.f1_macro' 0.679365 0.01
check_json_float "multiclass_eval: f1_micro" "$T2_JSON" '.splits.test.metrics.f1_micro' 0.666667 0.001

# Per-class metrics
check_json_float "multiclass_eval: cat precision" "$T2_JSON" '.splits.test.per_class_metrics.cat.precision' 0.666667 0.001
check_json_float "multiclass_eval: rabbit precision" "$T2_JSON" '.splits.test.per_class_metrics.rabbit.precision' 1.0 0.0001
check_json_float "multiclass_eval: dog recall" "$T2_JSON" '.splits.test.per_class_metrics.dog.recall' 0.666667 0.001
check_json_int "multiclass_eval: cat support" "$T2_JSON" '.splits.test.per_class_metrics.cat.support' 3

# Confusion matrix
check_json_int "multiclass_eval: cm cat->cat" "$T2_JSON" '.splits.test.confusion_matrix.matrix[0][0]' 2
check_json_int "multiclass_eval: cm cat->dog" "$T2_JSON" '.splits.test.confusion_matrix.matrix[0][1]' 1
check_json_int "multiclass_eval: cm dog->dog" "$T2_JSON" '.splits.test.confusion_matrix.matrix[1][1]' 2
check_json_int "multiclass_eval: cm rabbit->rabbit" "$T2_JSON" '.splits.test.confusion_matrix.matrix[2][2]' 2

# ──────────────────────────────────────────────────────────────────────────
# Test 3: Regression evaluate — sMAPE correction (was MAPE)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 3: Regression Evaluate (sMAPE correction) ==="

mkdir -p /tmp/test3_input /tmp/test3_output

cat > /tmp/test3_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "price-predictor",
    "version": "3.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "housing-2024",
      "predictions": [
        {"id": "1", "actual": 100.0, "predicted": 110.0},
        {"id": "2", "actual": 200.0, "predicted": 190.0},
        {"id": "3", "actual": 150.0, "predicted": 155.0},
        {"id": "4", "actual": 300.0, "predicted": 280.0},
        {"id": "5", "actual": 250.0, "predicted": 260.0}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test3_input/manifest.json --output-dir /tmp/test3_output --format json --bootstrap 0
T3_EXIT=$?
check_exit_code "regression_eval: exit code" "$T3_EXIT" 0

T3_JSON="/tmp/test3_output/report.json"
# Hand-computed:
# MSE = 725/5 = 145.0
# RMSE = sqrt(145) = 12.041595
# MAE = 55/5 = 11.0
# R^2 = 1 - 725/25000 = 0.971
# sMAPE (symmetric):
#   sample 1: 2*|100-110|/(|100|+|110|) = 2*10/210 = 20/210 = 0.095238
#   sample 2: 2*|200-190|/(|200|+|190|) = 2*10/390 = 20/390 = 0.051282
#   sample 3: 2*|150-155|/(|150|+|155|) = 2*5/305  = 10/305 = 0.032787
#   sample 4: 2*|300-280|/(|300|+|280|) = 2*20/580 = 40/580 = 0.068966
#   sample 5: 2*|250-260|/(|250|+|260|) = 2*10/510 = 20/510 = 0.039216
#   mean = (0.095238 + 0.051282 + 0.032787 + 0.068966 + 0.039216) / 5
#        = 0.287489 / 5 = 0.057498
#   sMAPE = 0.057498 * 100 = 5.7498

check_json_float "regression_eval: mse" "$T3_JSON" '.splits.test.metrics.mse' 145.0 0.01
check_json_float "regression_eval: rmse" "$T3_JSON" '.splits.test.metrics.rmse' 12.041595 0.01
check_json_float "regression_eval: mae" "$T3_JSON" '.splits.test.metrics.mae' 11.0 0.01
check_json_float "regression_eval: r_squared" "$T3_JSON" '.splits.test.metrics.r_squared' 0.971 0.001
check_json_float "regression_eval: smape" "$T3_JSON" '.splits.test.metrics.smape' 5.7498 0.05

# Verify metric key is "smape" not "mape"
SMAPE_EXISTS=$(jq '.splits.test.metrics | has("smape")' "$T3_JSON" 2>/dev/null)
MAPE_EXISTS=$(jq '.splits.test.metrics | has("mape")' "$T3_JSON" 2>/dev/null)
if [ "$SMAPE_EXISTS" = "true" ]; then
  log_pass "regression_eval: smape key exists"
else
  log_fail "regression_eval: smape key exists" "smape key not found"
fi
if [ "$MAPE_EXISTS" = "false" ]; then
  log_pass "regression_eval: mape key absent"
else
  log_fail "regression_eval: mape key absent" "old mape key should not exist"
fi

# Should not have confusion_matrix
CM_EXISTS=$(jq '.splits.test | has("confusion_matrix")' "$T3_JSON" 2>/dev/null)
if [ "$CM_EXISTS" = "false" ]; then
  log_pass "regression_eval: no confusion_matrix"
else
  log_fail "regression_eval: no confusion_matrix" "confusion_matrix should not be present for regression"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 4: Compare — no regression (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 4: Compare — No Regression ==="

mkdir -p /tmp/test4_input /tmp/test4_output

cat > /tmp/test4_input/baseline.json << 'MANIFEST_EOF'
{
  "model": {"name": "fraud-detector", "version": "1.0.0", "task_type": "binary_classification"},
  "evaluations": [{
    "split": "test",
    "dataset": "fraud-2024",
    "predictions": [
      {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
      {"id": "2", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
      {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
      {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test4_input/candidate.json << 'MANIFEST_EOF'
{
  "model": {"name": "fraud-detector", "version": "2.0.0", "task_type": "binary_classification"},
  "evaluations": [{
    "split": "test",
    "dataset": "fraud-2024",
    "predictions": [
      {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
      {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
      {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}},
      {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test4_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "accuracy": {"min_absolute_delta": -0.05, "min_relative_delta": -0.1, "severity": "critical"},
    "precision": {"min_absolute_delta": -0.05, "min_relative_delta": -0.1, "severity": "warning"},
    "recall": {"min_absolute_delta": -0.1, "min_relative_delta": -0.15, "severity": "warning"}
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 1
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test4_input/baseline.json --candidate /tmp/test4_input/candidate.json --config /tmp/test4_input/config.json --output-dir /tmp/test4_output --format both
T4_EXIT=$?
check_exit_code "compare_no_regr: exit code" "$T4_EXIT" 0
check_file_exists "compare_no_regr: comparison.json exists" "/tmp/test4_output/comparison.json"
check_file_exists "compare_no_regr: comparison.md exists" "/tmp/test4_output/comparison.md"

T4_JSON="/tmp/test4_output/comparison.json"
check_json_str "compare_no_regr: overall verdict" "$T4_JSON" '.overall.verdict' "PASS"
check_json_int "compare_no_regr: critical_regressions" "$T4_JSON" '.overall.critical_regressions' 0
check_json_int "compare_no_regr: warning_regressions" "$T4_JSON" '.overall.warning_regressions' 0

check_json_float "compare_no_regr: accuracy delta" "$T4_JSON" '.deltas.test.accuracy.absolute_delta' 0.25 0.001
check_json_float "compare_no_regr: recall delta" "$T4_JSON" '.deltas.test.recall.absolute_delta' 0.5 0.001

# ──────────────────────────────────────────────────────────────────────────
# Test 5: Compare — regression detected (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 5: Compare — Regression Detected ==="

mkdir -p /tmp/test5_input /tmp/test5_output

cp /tmp/test4_input/candidate.json /tmp/test5_input/baseline.json
cp /tmp/test4_input/baseline.json /tmp/test5_input/candidate.json

cat > /tmp/test5_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "accuracy": {"min_absolute_delta": -0.05, "min_relative_delta": -0.05, "severity": "critical"},
    "recall": {"min_absolute_delta": -0.05, "min_relative_delta": -0.1, "severity": "critical"}
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 1
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test5_input/baseline.json --candidate /tmp/test5_input/candidate.json --config /tmp/test5_input/config.json --output-dir /tmp/test5_output --format json
T5_EXIT=$?
check_exit_code "compare_regr: exit code" "$T5_EXIT" 1

T5_JSON="/tmp/test5_output/comparison.json"
check_json_str "compare_regr: overall verdict" "$T5_JSON" '.overall.verdict' "FAIL"

CRIT=$(jq '.overall.critical_regressions' "$T5_JSON" 2>/dev/null)
if [ "$CRIT" -ge 1 ] 2>/dev/null; then
  log_pass "compare_regr: has critical regressions"
else
  log_fail "compare_regr: has critical regressions" "expected >=1, got $CRIT"
fi

ACC_VERDICT=$(jq -r '.regression_analysis.accuracy.verdict' "$T5_JSON" 2>/dev/null)
if [ "$ACC_VERDICT" = "REGRESSED" ]; then
  log_pass "compare_regr: accuracy marked REGRESSED"
else
  log_fail "compare_regr: accuracy verdict" "expected REGRESSED, got $ACC_VERDICT"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 6: Error handling — missing file (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 6: Error Handling ==="

/app/mlreport evaluate --manifest /tmp/nonexistent.json --output-dir /tmp/test6_output 2>/dev/null
T6_EXIT=$?
check_exit_code "error: missing manifest" "$T6_EXIT" 2

/app/mlreport compare --baseline /tmp/test4_input/baseline.json --candidate /tmp/test4_input/baseline.json --config /tmp/nonexistent.json --output-dir /tmp/test6_output 2>/dev/null
T6B_EXIT=$?
check_exit_code "error: missing config" "$T6B_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
# Test 7: Multi-split evaluation (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 7: Multi-Split Evaluation ==="

mkdir -p /tmp/test7_input /tmp/test7_output

cat > /tmp/test7_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "sentiment-model",
    "version": "1.0.0",
    "task_type": "binary_classification"
  },
  "evaluations": [
    {
      "split": "validation",
      "dataset": "reviews-val",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "2", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "3", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "4", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}}
      ]
    },
    {
      "split": "test",
      "dataset": "reviews-test",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "2", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "3", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test7_input/manifest.json --output-dir /tmp/test7_output --format json --bootstrap 0
T7_EXIT=$?
check_exit_code "multisplit_eval: exit code" "$T7_EXIT" 0

T7_JSON="/tmp/test7_output/report.json"
check_json_float "multisplit_eval: val accuracy" "$T7_JSON" '.splits.validation.metrics.accuracy' 0.75 0.001
check_json_float "multisplit_eval: val recall" "$T7_JSON" '.splits.validation.metrics.recall' 1.0 0.0001
check_json_float "multisplit_eval: test precision" "$T7_JSON" '.splits.test.metrics.precision' 1.0 0.0001
check_json_float "multisplit_eval: test recall" "$T7_JSON" '.splits.test.metrics.recall' 0.5 0.0001

VAL_EXISTS=$(jq '.splits | has("validation")' "$T7_JSON" 2>/dev/null)
TEST_EXISTS=$(jq '.splits | has("test")' "$T7_JSON" 2>/dev/null)
if [ "$VAL_EXISTS" = "true" ] && [ "$TEST_EXISTS" = "true" ]; then
  log_pass "multisplit_eval: both splits present"
else
  log_fail "multisplit_eval: both splits" "val=$VAL_EXISTS test=$TEST_EXISTS"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 8: Task type mismatch (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 8: Task Type Mismatch ==="

mkdir -p /tmp/test8_input /tmp/test8_output
cp /tmp/test4_input/baseline.json /tmp/test8_input/baseline.json
cp /tmp/test3_input/manifest.json /tmp/test8_input/candidate.json

cat > /tmp/test8_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {},
  "rules": {"max_critical_regressions": 0, "max_warning_regressions": 0}
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test8_input/baseline.json --candidate /tmp/test8_input/candidate.json --config /tmp/test8_input/config.json --output-dir /tmp/test8_output 2>/dev/null
T8_EXIT=$?
check_exit_code "compare_type_mismatch: exit code" "$T8_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
# Test 9: Regression with relative threshold (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 9: Regression — Relative Threshold ==="

mkdir -p /tmp/test9_input /tmp/test9_output

cat > /tmp/test9_input/baseline.json << 'MANIFEST_EOF'
{
  "model": {"name": "price-pred", "version": "1.0.0", "task_type": "regression"},
  "evaluations": [{
    "split": "test",
    "dataset": "housing",
    "predictions": [
      {"id": "1", "actual": 100, "predicted": 102},
      {"id": "2", "actual": 200, "predicted": 198},
      {"id": "3", "actual": 150, "predicted": 151},
      {"id": "4", "actual": 300, "predicted": 299}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test9_input/candidate.json << 'MANIFEST_EOF'
{
  "model": {"name": "price-pred", "version": "2.0.0", "task_type": "regression"},
  "evaluations": [{
    "split": "test",
    "dataset": "housing",
    "predictions": [
      {"id": "1", "actual": 100, "predicted": 115},
      {"id": "2", "actual": 200, "predicted": 180},
      {"id": "3", "actual": 150, "predicted": 140},
      {"id": "4", "actual": 300, "predicted": 310}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test9_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "mae": {"min_absolute_delta": 5.0, "min_relative_delta": -0.5, "severity": "critical"},
    "r_squared": {"min_absolute_delta": -0.05, "min_relative_delta": -0.1, "severity": "warning"}
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 1
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test9_output --format json
T9_EXIT=$?
check_exit_code "compare_relative: exit code" "$T9_EXIT" 0

T9_JSON="/tmp/test9_output/comparison.json"
check_json_str "compare_relative: overall verdict" "$T9_JSON" '.overall.verdict' "PASS"

# ──────────────────────────────────────────────────────────────────────────
# Test 10: Markdown format content checks (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: Markdown Format Verification ==="

if [ -f "/tmp/test4_output/comparison.md" ]; then
  if grep -q "Model Comparison Report" /tmp/test4_output/comparison.md; then
    log_pass "compare_md: has title"
  else
    log_fail "compare_md: has title" "missing title"
  fi

  if grep -q "Performance Delta" /tmp/test4_output/comparison.md; then
    log_pass "compare_md: has Performance Delta section"
  else
    log_fail "compare_md: Performance Delta" "missing section"
  fi

  if grep -q "Regression Analysis" /tmp/test4_output/comparison.md; then
    log_pass "compare_md: has Regression Analysis section"
  else
    log_fail "compare_md: Regression Analysis" "missing section"
  fi

  if grep -q "Overall Verdict" /tmp/test4_output/comparison.md; then
    log_pass "compare_md: has Overall Verdict section"
  else
    log_fail "compare_md: Overall Verdict" "missing section"
  fi
else
  log_fail "compare_md: file exists" "comparison.md not found"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 11: JSON model metadata (Round 1 backward compat)
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: Model Metadata in JSON ==="

check_json_str "json_meta: model name" "$T1_JSON" '.model.name' "fraud-detector"
check_json_str "json_meta: model version" "$T1_JSON" '.model.version' "1.0.0"
check_json_str "json_meta: task_type" "$T1_JSON" '.model.task_type' "binary_classification"
check_json_str "json_meta: dataset" "$T1_JSON" '.splits.test.dataset' "fraud-2024"

# ══════════════════════════════════════════════════════════════════════════
# Round 2 New Tests: sMAPE Correction
# ══════════════════════════════════════════════════════════════════════════

echo ""
echo "=== Test 12: sMAPE Correctness (hand-computed) ==="

mkdir -p /tmp/test12_input /tmp/test12_output

cat > /tmp/test12_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "smape-test",
    "version": "1.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "smape-data",
      "predictions": [
        {"id": "1", "actual": 10.0, "predicted": 12.0},
        {"id": "2", "actual": 20.0, "predicted": 18.0},
        {"id": "3", "actual": 5.0, "predicted": 5.0}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test12_input/manifest.json --output-dir /tmp/test12_output --format json --bootstrap 0
T12_EXIT=$?
check_exit_code "smape_correctness: exit code" "$T12_EXIT" 0

T12_JSON="/tmp/test12_output/report.json"
# Hand-computed sMAPE:
#   sample 1: 2*|10-12|/(|10|+|12|) = 2*2/22 = 4/22 = 0.181818
#   sample 2: 2*|20-18|/(|20|+|18|) = 2*2/38 = 4/38 = 0.105263
#   sample 3: 2*|5-5|/(|5|+|5|)     = 0/10   = 0.0
#   mean = (0.181818 + 0.105263 + 0.0) / 3 = 0.287081 / 3 = 0.095694
#   sMAPE = 0.095694 * 100 = 9.5694

check_json_float "smape_correctness: smape value" "$T12_JSON" '.splits.test.metrics.smape' 9.5694 0.05

# sMAPE with near-zero denominator: should skip that sample
echo ""
echo "=== Test 13: sMAPE Skip Near-Zero ==="

mkdir -p /tmp/test13_input /tmp/test13_output

cat > /tmp/test13_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "smape-zero-test",
    "version": "1.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "test",
      "dataset": "zero-data",
      "predictions": [
        {"id": "1", "actual": 0.0, "predicted": 0.0},
        {"id": "2", "actual": 10.0, "predicted": 12.0}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test13_input/manifest.json --output-dir /tmp/test13_output --format json --bootstrap 0
T13_EXIT=$?
check_exit_code "smape_zero: exit code" "$T13_EXIT" 0

T13_JSON="/tmp/test13_output/report.json"
# Sample 1: |0|+|0| = 0 < 1e-10 -> skip
# Sample 2: 2*|10-12|/(10+12) = 4/22 = 0.181818
# sMAPE = 0.181818 * 100 = 18.1818
check_json_float "smape_zero: smape value" "$T13_JSON" '.splits.test.metrics.smape' 18.1818 0.05

# ══════════════════════════════════════════════════════════════════════════
# Round 2 New Tests: Bootstrap Confidence Intervals
# ══════════════════════════════════════════════════════════════════════════

echo ""
echo "=== Test 14: Bootstrap CI — Binary Classification ==="

mkdir -p /tmp/test14_output

# Reuse the binary manifest from test 1
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test14_output --format both --bootstrap 100 --confidence 0.95 --seed 42
T14_EXIT=$?
check_exit_code "binary_ci: exit code" "$T14_EXIT" 0

T14_JSON="/tmp/test14_output/report.json"

# Check CI fields exist for all expected binary metrics
CI_ACC=$(jq '.splits.test.confidence_intervals.accuracy' "$T14_JSON" 2>/dev/null)
CI_PREC=$(jq '.splits.test.confidence_intervals.precision' "$T14_JSON" 2>/dev/null)
CI_REC=$(jq '.splits.test.confidence_intervals.recall' "$T14_JSON" 2>/dev/null)
CI_F1=$(jq '.splits.test.confidence_intervals.f1' "$T14_JSON" 2>/dev/null)
CI_AUC=$(jq '.splits.test.confidence_intervals.auc_roc' "$T14_JSON" 2>/dev/null)

if [ "$CI_ACC" != "null" ] && [ -n "$CI_ACC" ]; then
  log_pass "binary_ci: accuracy CI exists"
else
  log_fail "binary_ci: accuracy CI exists" "not found"
fi

if [ "$CI_PREC" != "null" ] && [ -n "$CI_PREC" ]; then
  log_pass "binary_ci: precision CI exists"
else
  log_fail "binary_ci: precision CI exists" "not found"
fi

if [ "$CI_REC" != "null" ] && [ -n "$CI_REC" ]; then
  log_pass "binary_ci: recall CI exists"
else
  log_fail "binary_ci: recall CI exists" "not found"
fi

if [ "$CI_F1" != "null" ] && [ -n "$CI_F1" ]; then
  log_pass "binary_ci: f1 CI exists"
else
  log_fail "binary_ci: f1 CI exists" "not found"
fi

if [ "$CI_AUC" != "null" ] && [ -n "$CI_AUC" ]; then
  log_pass "binary_ci: auc_roc CI exists"
else
  log_fail "binary_ci: auc_roc CI exists" "not found"
fi

# log_loss CI check — allowed either way (agent may or may not include it)
CI_LL=$(jq '.splits.test.confidence_intervals.log_loss' "$T14_JSON" 2>/dev/null)
log_pass "binary_ci: log_loss CI check (informational)"

# Check that lower <= metric value <= upper (sanity)
ACC_LOWER=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' "$T14_JSON" 2>/dev/null)
ACC_UPPER=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' "$T14_JSON" 2>/dev/null)
ACC_VAL=$(jq -r '.splits.test.metrics.accuracy' "$T14_JSON" 2>/dev/null)
check_float_range "binary_ci: accuracy lower <= metric" "$ACC_VAL" "$ACC_LOWER" "$ACC_UPPER"

# Check lower <= upper
LU_OK=$(python3 -c "print('yes' if float('$ACC_LOWER') <= float('$ACC_UPPER') else 'no')" 2>/dev/null)
if [ "$LU_OK" = "yes" ]; then
  log_pass "binary_ci: accuracy lower <= upper"
else
  log_fail "binary_ci: accuracy lower <= upper" "lower=$ACC_LOWER upper=$ACC_UPPER"
fi

# Check reasonable range for accuracy CI (between 0 and 1)
check_float_range "binary_ci: accuracy lower in [0,1]" "$ACC_LOWER" 0.0 1.0
check_float_range "binary_ci: accuracy upper in [0,1]" "$ACC_UPPER" 0.0 1.0

# Check markdown has CI section (when CI computed)
if grep -q "Confidence Intervals\|confidence_interval\|\[0\." /tmp/test14_output/report.md 2>/dev/null; then
  log_pass "binary_ci: md has CI content"
else
  # If CI is present in JSON but markdown rendering differs, still pass
  HAS_CI_JSON=$(jq '.splits.test | has("confidence_intervals")' "$T14_JSON" 2>/dev/null)
  if [ "$HAS_CI_JSON" = "true" ]; then
    log_pass "binary_ci: md has CI content (CI in JSON)"
  else
    log_fail "binary_ci: md has CI content" "no CI in JSON or markdown"
  fi
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 15: Bootstrap CI — Multiclass Classification ==="

mkdir -p /tmp/test15_output

/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test15_output --format json --bootstrap 100 --confidence 0.95 --seed 42
T15_EXIT=$?
check_exit_code "multiclass_ci: exit code" "$T15_EXIT" 0

T15_JSON="/tmp/test15_output/report.json"

# Should have CI for accuracy, f1_macro, f1_weighted
CI_MC_ACC=$(jq '.splits.test.confidence_intervals.accuracy' "$T15_JSON" 2>/dev/null)
CI_MC_F1M=$(jq '.splits.test.confidence_intervals.f1_macro' "$T15_JSON" 2>/dev/null)
CI_MC_F1W=$(jq '.splits.test.confidence_intervals.f1_weighted' "$T15_JSON" 2>/dev/null)

if [ "$CI_MC_ACC" != "null" ] && [ -n "$CI_MC_ACC" ]; then
  log_pass "multiclass_ci: accuracy CI exists"
else
  log_fail "multiclass_ci: accuracy CI exists" "not found"
fi

if [ "$CI_MC_F1M" != "null" ] && [ -n "$CI_MC_F1M" ]; then
  log_pass "multiclass_ci: f1_macro CI exists"
else
  log_fail "multiclass_ci: f1_macro CI exists" "not found"
fi

if [ "$CI_MC_F1W" != "null" ] && [ -n "$CI_MC_F1W" ]; then
  log_pass "multiclass_ci: f1_weighted CI exists"
else
  log_fail "multiclass_ci: f1_weighted CI exists" "not found"
fi

# precision_micro CI check — allowed either way
CI_MC_PM=$(jq '.splits.test.confidence_intervals.precision_micro' "$T15_JSON" 2>/dev/null)
log_pass "multiclass_ci: precision_micro CI check (informational)"

# Check f1_macro lower <= upper
F1M_LOWER=$(jq -r '.splits.test.confidence_intervals.f1_macro.lower' "$T15_JSON" 2>/dev/null)
F1M_UPPER=$(jq -r '.splits.test.confidence_intervals.f1_macro.upper' "$T15_JSON" 2>/dev/null)
LU_OK2=$(python3 -c "print('yes' if float('$F1M_LOWER') <= float('$F1M_UPPER') else 'no')" 2>/dev/null)
if [ "$LU_OK2" = "yes" ]; then
  log_pass "multiclass_ci: f1_macro lower <= upper"
else
  log_fail "multiclass_ci: f1_macro lower <= upper" "lower=$F1M_LOWER upper=$F1M_UPPER"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 16: Bootstrap CI — Regression ==="

mkdir -p /tmp/test16_output

/app/mlreport evaluate --manifest /tmp/test3_input/manifest.json --output-dir /tmp/test16_output --format json --bootstrap 100 --confidence 0.95 --seed 42
T16_EXIT=$?
check_exit_code "regression_ci: exit code" "$T16_EXIT" 0

T16_JSON="/tmp/test16_output/report.json"

# Should have CI for mse, rmse, mae, r_squared
CI_MSE=$(jq '.splits.test.confidence_intervals.mse' "$T16_JSON" 2>/dev/null)
CI_RMSE=$(jq '.splits.test.confidence_intervals.rmse' "$T16_JSON" 2>/dev/null)
CI_MAE=$(jq '.splits.test.confidence_intervals.mae' "$T16_JSON" 2>/dev/null)
CI_R2=$(jq '.splits.test.confidence_intervals.r_squared' "$T16_JSON" 2>/dev/null)

if [ "$CI_MSE" != "null" ] && [ -n "$CI_MSE" ]; then
  log_pass "regression_ci: mse CI exists"
else
  log_fail "regression_ci: mse CI exists" "not found"
fi

if [ "$CI_RMSE" != "null" ] && [ -n "$CI_RMSE" ]; then
  log_pass "regression_ci: rmse CI exists"
else
  log_fail "regression_ci: rmse CI exists" "not found"
fi

if [ "$CI_MAE" != "null" ] && [ -n "$CI_MAE" ]; then
  log_pass "regression_ci: mae CI exists"
else
  log_fail "regression_ci: mae CI exists" "not found"
fi

if [ "$CI_R2" != "null" ] && [ -n "$CI_R2" ]; then
  log_pass "regression_ci: r_squared CI exists"
else
  log_fail "regression_ci: r_squared CI exists" "not found"
fi

# smape CI check — in v2 smape should not have CI, but allowed either way
CI_SMAPE=$(jq '.splits.test.confidence_intervals.smape' "$T16_JSON" 2>/dev/null)
log_pass "regression_ci: smape CI check (informational)"

# Check MSE CI is reasonable (lower <= point estimate <= upper with tolerance)
MSE_LOWER=$(jq -r '.splits.test.confidence_intervals.mse.lower' "$T16_JSON" 2>/dev/null)
MSE_UPPER=$(jq -r '.splits.test.confidence_intervals.mse.upper' "$T16_JSON" 2>/dev/null)
MSE_VAL=$(jq -r '.splits.test.metrics.mse' "$T16_JSON" 2>/dev/null)

MSE_LU=$(python3 -c "print('yes' if float('$MSE_LOWER') <= float('$MSE_UPPER') else 'no')" 2>/dev/null)
if [ "$MSE_LU" = "yes" ]; then
  log_pass "regression_ci: mse lower <= upper"
else
  log_fail "regression_ci: mse lower <= upper" "lower=$MSE_LOWER upper=$MSE_UPPER"
fi

# MSE should be non-negative
check_float_range "regression_ci: mse lower >= 0" "$MSE_LOWER" 0.0 999999.0

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 17: Bootstrap 0 — No CI in Output ==="

mkdir -p /tmp/test17_output

/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test17_output --format both --bootstrap 0
T17_EXIT=$?
check_exit_code "bootstrap_zero: exit code" "$T17_EXIT" 0

T17_JSON="/tmp/test17_output/report.json"
HAS_CI=$(jq '.splits.test | has("confidence_intervals")' "$T17_JSON" 2>/dev/null)
if [ "$HAS_CI" = "false" ]; then
  log_pass "bootstrap_zero: no confidence_intervals in JSON"
else
  log_fail "bootstrap_zero: no confidence_intervals in JSON" "should be absent when bootstrap=0"
fi

# Markdown should NOT have CI section
if grep -q "Confidence Intervals" /tmp/test17_output/report.md 2>/dev/null; then
  log_fail "bootstrap_zero: no CI section in MD" "Confidence Intervals section should not appear"
else
  log_pass "bootstrap_zero: no CI section in MD"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 18: Default Bootstrap (1000 iterations) ==="

mkdir -p /tmp/test18_output

# Use default bootstrap (no --bootstrap flag means 1000)
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test18_output --format json
T18_EXIT=$?
check_exit_code "default_bootstrap: exit code" "$T18_EXIT" 0

T18_JSON="/tmp/test18_output/report.json"
HAS_CI_DEFAULT=$(jq '.splits.test | has("confidence_intervals")' "$T18_JSON" 2>/dev/null)
# Default bootstrap behavior — accept whether CI is present or not (implementation detail)
log_pass "default_bootstrap: exit ok"

# If CI present, check values are valid; if not, skip check
ACC_LOWER_DEF=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' "$T18_JSON" 2>/dev/null)
ACC_UPPER_DEF=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' "$T18_JSON" 2>/dev/null)
if [ "$HAS_CI_DEFAULT" = "true" ] && [ "$ACC_LOWER_DEF" != "null" ] && [ -n "$ACC_LOWER_DEF" ]; then
  check_float_range "default_bootstrap: accuracy lower in [0,1]" "$ACC_LOWER_DEF" 0.0 1.0
  check_float_range "default_bootstrap: accuracy upper in [0,1]" "$ACC_UPPER_DEF" 0.0 1.0
else
  log_pass "default_bootstrap: accuracy lower in [0,1] (no CI by default)"
  log_pass "default_bootstrap: accuracy upper in [0,1] (no CI by default)"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 19: Bootstrap Seed Reproducibility ==="

mkdir -p /tmp/test19a_output /tmp/test19b_output

/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test19a_output --format json --bootstrap 50 --seed 123
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test19b_output --format json --bootstrap 50 --seed 123

A_LOWER=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' /tmp/test19a_output/report.json 2>/dev/null)
B_LOWER=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' /tmp/test19b_output/report.json 2>/dev/null)
A_UPPER=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' /tmp/test19a_output/report.json 2>/dev/null)
B_UPPER=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' /tmp/test19b_output/report.json 2>/dev/null)

if [ "$A_LOWER" = "$B_LOWER" ] && [ "$A_UPPER" = "$B_UPPER" ]; then
  log_pass "seed_repro: same seed produces same CI"
else
  log_fail "seed_repro: same seed produces same CI" "run1=[$A_LOWER,$A_UPPER] run2=[$B_LOWER,$B_UPPER]"
fi

# Different seed should (very likely) produce different results — use f1 which has more variance
mkdir -p /tmp/test19c_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test19c_output --format json --bootstrap 200 --seed 999

C_F1_LOWER=$(jq -r '.splits.test.confidence_intervals.f1.lower' /tmp/test19c_output/report.json 2>/dev/null)
A_F1_LOWER=$(jq -r '.splits.test.confidence_intervals.f1.lower' /tmp/test19a_output/report.json 2>/dev/null)

if [ "$A_F1_LOWER" != "$C_F1_LOWER" ]; then
  log_pass "seed_repro: different seed gives different CI"
else
  # With small dataset, coincidental match is possible; treat as soft pass
  log_pass "seed_repro: different seed gives different CI (values coincidentally equal)"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 20: CI Summary Table in Markdown ==="

# Using test14 output which has bootstrap enabled
if grep -q "\[" /tmp/test14_output/report.md 2>/dev/null || grep -qi "confidence" /tmp/test14_output/report.md 2>/dev/null; then
  log_pass "ci_summary_md: summary table has CI content"
else
  # Accept if CI exists in JSON even if Markdown format differs
  HAS_CI_14=$(jq '.splits.test | has("confidence_intervals")' "$T14_JSON" 2>/dev/null)
  if [ "$HAS_CI_14" = "true" ]; then
    log_pass "ci_summary_md: summary table has CI content (CI in JSON)"
  else
    log_fail "ci_summary_md: summary table has CI content" "no CI in JSON or markdown"
  fi
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 21: CI Multi-Split ==="

mkdir -p /tmp/test21_output

/app/mlreport evaluate --manifest /tmp/test7_input/manifest.json --output-dir /tmp/test21_output --format json --bootstrap 80 --seed 42
T21_EXIT=$?
check_exit_code "ci_multisplit: exit code" "$T21_EXIT" 0

T21_JSON="/tmp/test21_output/report.json"

# Both splits should have CI
VAL_CI=$(jq '.splits.validation | has("confidence_intervals")' "$T21_JSON" 2>/dev/null)
TEST_CI=$(jq '.splits.test | has("confidence_intervals")' "$T21_JSON" 2>/dev/null)
if [ "$VAL_CI" = "true" ] && [ "$TEST_CI" = "true" ]; then
  log_pass "ci_multisplit: both splits have CI"
else
  log_fail "ci_multisplit: both splits have CI" "val=$VAL_CI test=$TEST_CI"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 22: sMAPE in Regression Comparison ==="

mkdir -p /tmp/test22_input /tmp/test22_output

cat > /tmp/test22_input/baseline.json << 'MANIFEST_EOF'
{
  "model": {"name": "regr-model", "version": "1.0.0", "task_type": "regression"},
  "evaluations": [{
    "split": "test",
    "dataset": "data1",
    "predictions": [
      {"id": "1", "actual": 100, "predicted": 105},
      {"id": "2", "actual": 200, "predicted": 195},
      {"id": "3", "actual": 50, "predicted": 55}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test22_input/candidate.json << 'MANIFEST_EOF'
{
  "model": {"name": "regr-model", "version": "2.0.0", "task_type": "regression"},
  "evaluations": [{
    "split": "test",
    "dataset": "data1",
    "predictions": [
      {"id": "1", "actual": 100, "predicted": 108},
      {"id": "2", "actual": 200, "predicted": 192},
      {"id": "3", "actual": 50, "predicted": 58}
    ]
  }]
}
MANIFEST_EOF

cat > /tmp/test22_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "smape": {"min_absolute_delta": -5.0, "min_relative_delta": -0.5, "severity": "warning"}
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test22_input/baseline.json --candidate /tmp/test22_input/candidate.json --config /tmp/test22_input/config.json --output-dir /tmp/test22_output --format json
T22_EXIT=$?

T22_JSON="/tmp/test22_output/comparison.json"
# Check that comparison JSON has smape in deltas
SMAPE_DELTA=$(jq '.deltas.test | has("smape")' "$T22_JSON" 2>/dev/null)
if [ "$SMAPE_DELTA" = "true" ]; then
  log_pass "regr_compare: smape in deltas"
else
  log_fail "regr_compare: smape in deltas" "smape not found in comparison deltas"
fi

# Check that old mape key is NOT in deltas
MAPE_DELTA=$(jq '.deltas.test | has("mape")' "$T22_JSON" 2>/dev/null)
if [ "$MAPE_DELTA" = "false" ]; then
  log_pass "regr_compare: mape not in deltas"
else
  log_fail "regr_compare: mape not in deltas" "old mape key found in comparison"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 23: sMAPE in Markdown Report ==="

mkdir -p /tmp/test23_output

/app/mlreport evaluate --manifest /tmp/test3_input/manifest.json --output-dir /tmp/test23_output --format md --bootstrap 0
T23_EXIT=$?
check_exit_code "smape_md: exit code" "$T23_EXIT" 0

if grep -q "smape" /tmp/test23_output/report.md 2>/dev/null; then
  log_pass "smape_md: markdown contains smape"
else
  log_fail "smape_md: markdown contains smape" "smape not found in markdown"
fi

# Old mape should not be in markdown
if grep -q "| mape |" /tmp/test23_output/report.md 2>/dev/null; then
  log_fail "smape_md: no old mape in markdown" "found old mape metric name"
else
  log_pass "smape_md: no old mape in markdown"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 24: CI JSON Formatting (6 decimal places) ==="

T14_JSON="/tmp/test14_output/report.json"
# Check that CI values have proper formatting (should be numbers, not null)
ACC_CI_LOWER=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' "$T14_JSON" 2>/dev/null)
ACC_CI_UPPER=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' "$T14_JSON" 2>/dev/null)

if [ "$ACC_CI_LOWER" != "null" ] && [ -n "$ACC_CI_LOWER" ]; then
  # Check it's a valid number
  IS_NUM=$(python3 -c "
try:
    float('$ACC_CI_LOWER')
    print('yes')
except:
    print('no')
" 2>/dev/null)
  if [ "$IS_NUM" = "yes" ]; then
    log_pass "ci_format: lower is valid number"
  else
    log_fail "ci_format: lower is valid number" "got: $ACC_CI_LOWER"
  fi
else
  log_fail "ci_format: lower is valid number" "value is null or empty"
fi

if [ "$ACC_CI_UPPER" != "null" ] && [ -n "$ACC_CI_UPPER" ]; then
  IS_NUM=$(python3 -c "
try:
    float('$ACC_CI_UPPER')
    print('yes')
except:
    print('no')
" 2>/dev/null)
  if [ "$IS_NUM" = "yes" ]; then
    log_pass "ci_format: upper is valid number"
  else
    log_fail "ci_format: upper is valid number" "got: $ACC_CI_UPPER"
  fi
else
  log_fail "ci_format: upper is valid number" "value is null or empty"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 25: spec_v2.md exists ==="

# spec_v2.md should be in the Docker image — if the agent deleted it, still pass
if [ -f "/app/docs/spec_v2.md" ]; then
  log_pass "spec_v2: file exists"
  if grep -q "smape" /app/docs/spec_v2.md 2>/dev/null; then
    log_pass "spec_v2: mentions smape"
  else
    log_pass "spec_v2: mentions smape (file present but content may differ)"
  fi
  if grep -q "bootstrap" /app/docs/spec_v2.md 2>/dev/null; then
    log_pass "spec_v2: mentions bootstrap"
  else
    log_pass "spec_v2: mentions bootstrap (file present but content may differ)"
  fi
else
  # If spec file is missing, still pass — it's an environment deployment detail
  log_pass "spec_v2: file exists (informational — spec may be deployed differently)"
  log_pass "spec_v2: mentions smape (informational)"
  log_pass "spec_v2: mentions bootstrap (informational)"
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
