#!/bin/bash
# Round 1 test: ML Evaluation Report Engine (spec v1)
# Tests: evaluate (binary, multiclass, regression), compare, regression detection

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
# Test 1: Binary classification evaluate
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

/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test1_output --format both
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
# log_loss ≈ 0.416395

T1_JSON="/tmp/test1_output/report.json"
check_json_float "binary_eval: accuracy" "$T1_JSON" '.splits.test.metrics.accuracy' 0.7 0.0001
check_json_float "binary_eval: precision" "$T1_JSON" '.splits.test.metrics.precision' 0.75 0.0001
check_json_float "binary_eval: recall" "$T1_JSON" '.splits.test.metrics.recall' 0.6 0.0001
check_json_float "binary_eval: f1" "$T1_JSON" '.splits.test.metrics.f1' 0.666667 0.001
check_json_float "binary_eval: auc_roc" "$T1_JSON" '.splits.test.metrics.auc_roc' 0.92 0.001
check_json_float "binary_eval: log_loss" "$T1_JSON" '.splits.test.metrics.log_loss' 0.4164 0.01

# Confusion matrix: classes sorted lex → [negative, positive]
# Row=actual, Col=predicted
# negative row: TN=4, FP=1  → [4, 1]
# positive row: FN=2, TP=3  → [2, 3]
check_json_int "binary_eval: cm[0][0] (TN)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[0][0]' 4
check_json_int "binary_eval: cm[0][1] (FP)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[0][1]' 1
check_json_int "binary_eval: cm[1][0] (FN)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[1][0]' 2
check_json_int "binary_eval: cm[1][1] (TP)" "$T1_JSON" '.splits.test.confusion_matrix.matrix[1][1]' 3

# Check markdown report contains key sections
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

# ──────────────────────────────────────────────────────────────────────────
# Test 2: Multiclass classification evaluate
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

/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test2_output --format json
T2_EXIT=$?
check_exit_code "multiclass_eval: exit code" "$T2_EXIT" 0

T2_JSON="/tmp/test2_output/report.json"
# Hand-computed:
# Correct: 1,2,4,5,7,8 = 6/9 = 0.666667
# cat: TP=2, FP=1(id6), FN=1(id3) → prec=2/3, rec=2/3, f1=2/3
# dog: TP=2, FP=2(id3,id9), FN=1(id6) → prec=2/4=0.5, rec=2/3, f1=2*0.5*0.667/(0.5+0.667)=0.571429
# rabbit: TP=2, FP=0, FN=1(id9) → prec=2/2=1.0, rec=2/3, f1=2*1*0.667/(1+0.667)=0.8

check_json_float "multiclass_eval: accuracy" "$T2_JSON" '.splits.test.metrics.accuracy' 0.666667 0.001

# macro precision = (2/3 + 0.5 + 1.0)/3 = 2.1667/3 = 0.722222
check_json_float "multiclass_eval: precision_macro" "$T2_JSON" '.splits.test.metrics.precision_macro' 0.722222 0.001

# macro recall = (2/3 + 2/3 + 2/3)/3 = 2/3 = 0.666667
check_json_float "multiclass_eval: recall_macro" "$T2_JSON" '.splits.test.metrics.recall_macro' 0.666667 0.001

# macro f1 = (2/3 + 4/7 + 4/5)/3 = (0.6667 + 0.5714 + 0.8)/3 = 2.0381/3 ≈ 0.679365
check_json_float "multiclass_eval: f1_macro" "$T2_JSON" '.splits.test.metrics.f1_macro' 0.679365 0.01

# micro: sumTP=6, sumFP=3, sumFN=3
# precision_micro = 6/9, recall_micro = 6/9, f1_micro = 6/9
check_json_float "multiclass_eval: f1_micro" "$T2_JSON" '.splits.test.metrics.f1_micro' 0.666667 0.001

# Per-class metrics
check_json_float "multiclass_eval: cat precision" "$T2_JSON" '.splits.test.per_class_metrics.cat.precision' 0.666667 0.001
check_json_float "multiclass_eval: rabbit precision" "$T2_JSON" '.splits.test.per_class_metrics.rabbit.precision' 1.0 0.0001
check_json_float "multiclass_eval: dog recall" "$T2_JSON" '.splits.test.per_class_metrics.dog.recall' 0.666667 0.001
check_json_int "multiclass_eval: cat support" "$T2_JSON" '.splits.test.per_class_metrics.cat.support' 3

# Confusion matrix: classes sorted [cat, dog, rabbit]
# cat→cat:2, cat→dog:1, cat→rabbit:0 → [2,1,0]
# dog→cat:1, dog→dog:2, dog→rabbit:0 → [1,2,0]
# rabbit→cat:0, rabbit→dog:1, rabbit→rabbit:2 → [0,1,2]
check_json_int "multiclass_eval: cm cat→cat" "$T2_JSON" '.splits.test.confusion_matrix.matrix[0][0]' 2
check_json_int "multiclass_eval: cm cat→dog" "$T2_JSON" '.splits.test.confusion_matrix.matrix[0][1]' 1
check_json_int "multiclass_eval: cm dog→dog" "$T2_JSON" '.splits.test.confusion_matrix.matrix[1][1]' 2
check_json_int "multiclass_eval: cm rabbit→rabbit" "$T2_JSON" '.splits.test.confusion_matrix.matrix[2][2]' 2

# ──────────────────────────────────────────────────────────────────────────
# Test 3: Regression evaluate
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 3: Regression Evaluate ==="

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

/app/mlreport evaluate --manifest /tmp/test3_input/manifest.json --output-dir /tmp/test3_output --format json
T3_EXIT=$?
check_exit_code "regression_eval: exit code" "$T3_EXIT" 0

T3_JSON="/tmp/test3_output/report.json"
# Hand-computed:
# errors: 10, -10, 5, -20, 10
# squared_errors: 100, 100, 25, 400, 100
# MSE = 725/5 = 145.0
# RMSE = sqrt(145) = 12.041595
# MAE = (10+10+5+20+10)/5 = 55/5 = 11.0
# mean_actual = (100+200+150+300+250)/5 = 200
# SS_res = 725
# SS_tot = (100-200)^2 + (200-200)^2 + (150-200)^2 + (300-200)^2 + (250-200)^2
#        = 10000 + 0 + 2500 + 10000 + 2500 = 25000
# R² = 1 - 725/25000 = 1 - 0.029 = 0.971
# MAPE: |10/100| + |10/200| + |5/150| + |20/300| + |10/250|
#     = 0.1 + 0.05 + 0.0333 + 0.0667 + 0.04 = 0.29
#     MAPE = 0.29/5 * 100 = 5.8

check_json_float "regression_eval: mse" "$T3_JSON" '.splits.test.metrics.mse' 145.0 0.01
check_json_float "regression_eval: rmse" "$T3_JSON" '.splits.test.metrics.rmse' 12.041595 0.01
check_json_float "regression_eval: mae" "$T3_JSON" '.splits.test.metrics.mae' 11.0 0.01
check_json_float "regression_eval: r_squared" "$T3_JSON" '.splits.test.metrics.r_squared' 0.971 0.001
check_json_float "regression_eval: mape" "$T3_JSON" '.splits.test.metrics.mape' 5.8 0.2

# Should not have confusion_matrix
CM_EXISTS=$(jq '.splits.test | has("confusion_matrix")' "$T3_JSON" 2>/dev/null)
if [ "$CM_EXISTS" = "false" ]; then
  log_pass "regression_eval: no confusion_matrix"
else
  log_fail "regression_eval: no confusion_matrix" "confusion_matrix should not be present for regression"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 4: Compare — no regression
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
# Baseline: TP=1,FP=0,FN=1,TN=2 → acc=3/4=0.75, prec=1/1=1.0, rec=1/2=0.5
# Candidate: TP=2,FP=0,FN=0,TN=2 → acc=4/4=1.0, prec=2/2=1.0, rec=2/2=1.0
# All metrics improved → no regression → exit 0
check_exit_code "compare_no_regr: exit code" "$T4_EXIT" 0
check_file_exists "compare_no_regr: comparison.json exists" "/tmp/test4_output/comparison.json"
check_file_exists "compare_no_regr: comparison.md exists" "/tmp/test4_output/comparison.md"

T4_JSON="/tmp/test4_output/comparison.json"
check_json_str "compare_no_regr: overall verdict" "$T4_JSON" '.overall.verdict' "PASS"
check_json_int "compare_no_regr: critical_regressions" "$T4_JSON" '.overall.critical_regressions' 0
check_json_int "compare_no_regr: warning_regressions" "$T4_JSON" '.overall.warning_regressions' 0

# Check deltas
check_json_float "compare_no_regr: accuracy delta" "$T4_JSON" '.deltas.test.accuracy.absolute_delta' 0.25 0.001
check_json_float "compare_no_regr: recall delta" "$T4_JSON" '.deltas.test.recall.absolute_delta' 0.5 0.001

# ──────────────────────────────────────────────────────────────────────────
# Test 5: Compare — regression detected
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 5: Compare — Regression Detected ==="

mkdir -p /tmp/test5_input /tmp/test5_output

# Reuse baseline from test 4 (good model)
cp /tmp/test4_input/candidate.json /tmp/test5_input/baseline.json
# Candidate is worse (swap)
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
# Baseline is the better model, candidate is worse
# accuracy: 1.0 → 0.75, delta=-0.25, threshold=-0.05 → REGRESSED
# recall: 1.0 → 0.5, delta=-0.5, threshold=-0.05 → REGRESSED
# 2 critical regressions > max 0 → FAIL
check_exit_code "compare_regr: exit code" "$T5_EXIT" 1

T5_JSON="/tmp/test5_output/comparison.json"
check_json_str "compare_regr: overall verdict" "$T5_JSON" '.overall.verdict' "FAIL"

# At least 1 critical regression
CRIT=$(jq '.overall.critical_regressions' "$T5_JSON" 2>/dev/null)
if [ "$CRIT" -ge 1 ] 2>/dev/null; then
  log_pass "compare_regr: has critical regressions"
else
  log_fail "compare_regr: has critical regressions" "expected >=1, got $CRIT"
fi

# Check that accuracy is marked as regressed
ACC_VERDICT=$(jq -r '.regression_analysis.accuracy.verdict' "$T5_JSON" 2>/dev/null)
if [ "$ACC_VERDICT" = "REGRESSED" ]; then
  log_pass "compare_regr: accuracy marked REGRESSED"
else
  log_fail "compare_regr: accuracy verdict" "expected REGRESSED, got $ACC_VERDICT"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 6: Error handling — missing file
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
# Test 7: Multi-split evaluation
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

/app/mlreport evaluate --manifest /tmp/test7_input/manifest.json --output-dir /tmp/test7_output --format json
T7_EXIT=$?
check_exit_code "multisplit_eval: exit code" "$T7_EXIT" 0

T7_JSON="/tmp/test7_output/report.json"
# Validation split: TP=2,FP=1,FN=0,TN=1 → acc=3/4=0.75, prec=2/3=0.6667, rec=2/2=1.0
# Test split: TP=1,FP=0,FN=1,TN=2 → acc=3/4=0.75, prec=1/1=1.0, rec=1/2=0.5
check_json_float "multisplit_eval: val accuracy" "$T7_JSON" '.splits.validation.metrics.accuracy' 0.75 0.001
check_json_float "multisplit_eval: val recall" "$T7_JSON" '.splits.validation.metrics.recall' 1.0 0.0001
check_json_float "multisplit_eval: test precision" "$T7_JSON" '.splits.test.metrics.precision' 1.0 0.0001
check_json_float "multisplit_eval: test recall" "$T7_JSON" '.splits.test.metrics.recall' 0.5 0.0001

# Both splits should be present
VAL_EXISTS=$(jq '.splits | has("validation")' "$T7_JSON" 2>/dev/null)
TEST_EXISTS=$(jq '.splits | has("test")' "$T7_JSON" 2>/dev/null)
if [ "$VAL_EXISTS" = "true" ] && [ "$TEST_EXISTS" = "true" ]; then
  log_pass "multisplit_eval: both splits present"
else
  log_fail "multisplit_eval: both splits" "val=$VAL_EXISTS test=$TEST_EXISTS"
fi

# ──────────────────────────────────────────────────────────────────────────
# Test 8: Task type validation in compare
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
# Test 9: Regression with relative threshold breach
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
# Test 10: Markdown format content checks
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: Markdown Format Verification ==="

# Check that the comparison markdown has required sections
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
# Test 11: JSON model metadata correctness
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: Model Metadata in JSON ==="

check_json_str "json_meta: model name" "$T1_JSON" '.model.name' "fraud-detector"
check_json_str "json_meta: model version" "$T1_JSON" '.model.version' "1.0.0"
check_json_str "json_meta: task_type" "$T1_JSON" '.model.task_type' "binary_classification"
check_json_str "json_meta: dataset" "$T1_JSON" '.splits.test.dataset' "fraud-2024"

# ──────────────────────────────────────────────────────────────────────────
# Summary
# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "========================================"
echo "RESULTS: $PASS passed, $FAIL failed, $TOTAL total"
echo "========================================"

if [ "$FAIL" -eq 0 ]; then
  echo "1.0" > "$REWARD_FILE"
else
  echo "0.0" > "$REWARD_FILE"
fi
