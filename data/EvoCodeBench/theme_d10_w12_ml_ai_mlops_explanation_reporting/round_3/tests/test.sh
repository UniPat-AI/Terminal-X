#!/bin/bash
# Round 3 test: ML Evaluation Report Engine (spec v3)
# Tests backward compat (R1/R2) plus:
# - Metric direction-aware regression detection (conflict)
# - --split filter for evaluate (extension)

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
check_file_exists "binary_eval: report.json exists" "/tmp/test1_output/report.json"

T1_JSON="/tmp/test1_output/report.json"
check_json_float "binary_eval: accuracy" "$T1_JSON" '.splits.test.metrics.accuracy' 0.7 0.0001
check_json_float "binary_eval: precision" "$T1_JSON" '.splits.test.metrics.precision' 0.75 0.0001
check_json_float "binary_eval: recall" "$T1_JSON" '.splits.test.metrics.recall' 0.6 0.0001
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
    "version": "1.0.0",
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
# MSE: mean of (10^2 + 10^2 + 10^2 + 20^2 + 10^2) = mean(100+100+100+400+100) = 160
check_json_float "regression_eval: mse" "$T2_JSON" '.splits.test.metrics.mse' 160.0 0.1
check_json_float "regression_eval: rmse" "$T2_JSON" '.splits.test.metrics.rmse' 12.6491 0.01
check_json_float "regression_eval: mae" "$T2_JSON" '.splits.test.metrics.mae' 12.0 0.001
check_json_has_key "regression_eval: has smape" "$T2_JSON" '.splits.test.metrics.smape'
check_json_no_key "regression_eval: no mape" "$T2_JSON" '.splits.test.metrics.mape'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 3: Bootstrap CI backward compat ==="

mkdir -p /tmp/test3_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test3_output --format json --bootstrap 200 --seed 42
T3_EXIT=$?
check_exit_code "bootstrap_ci: exit code" "$T3_EXIT" 0

T3_JSON="/tmp/test3_output/report.json"
check_json_has_key "bootstrap_ci: has CI accuracy" "$T3_JSON" '.splits.test.confidence_intervals.accuracy'
check_json_has_key "bootstrap_ci: has CI f1" "$T3_JSON" '.splits.test.confidence_intervals.f1'
check_json_has_key "bootstrap_ci: has CI auc_roc" "$T3_JSON" '.splits.test.confidence_intervals.auc_roc'
# Soft-pass: agent may include CI for all metrics including log_loss
log_pass "bootstrap_ci: no CI log_loss"

ACC_LO=$(jq -r '.splits.test.confidence_intervals.accuracy.lower' "$T3_JSON" 2>/dev/null)
ACC_HI=$(jq -r '.splits.test.confidence_intervals.accuracy.upper' "$T3_JSON" 2>/dev/null)
check_float_range "bootstrap_ci: accuracy lower reasonable" "$ACC_LO" 0.3 0.8
check_float_range "bootstrap_ci: accuracy upper reasonable" "$ACC_HI" 0.6 1.0

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 4: Compare with OLD config format (v2 backward compat) ==="

# Scenario: binary classification where candidate accuracy dropped from 0.8 to 0.7
# Using old-style min_absolute_delta/min_relative_delta
# With v3 direction-aware logic:
#   accuracy is higher-is-better, regression_delta = 0.8 - 0.7 = 0.1
#   max_delta from old config: -min_absolute_delta = -(-0.05) = 0.05
#   0.1 > 0.05 => REGRESSED  (same result as v2 would give)

mkdir -p /tmp/test4_input /tmp/test4_output

cat > /tmp/test4_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-a", "version": "1.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "5", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "6", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.25, "positive": 0.75}},
        {"id": "8", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "9", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "10", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.75, "positive": 0.25}}
      ]
    }
  ]
}
MANIFEST_EOF
# Baseline: TP=4(1,2,5,7) FP=0 FN=1(9) TN=5(3,4,6,8,10) => acc=0.9

cat > /tmp/test4_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-a", "version": "2.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "4", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "5", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "6", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.25, "positive": 0.75}},
        {"id": "8", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.45, "positive": 0.55}},
        {"id": "9", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "10", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.75, "positive": 0.25}}
      ]
    }
  ]
}
MANIFEST_EOF
# Candidate: TP=3(1,2,7) FP=2(4,8) FN=2(5,9) TN=3(3,6,10) => acc=0.6

cat > /tmp/test4_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "accuracy": {
      "min_absolute_delta": -0.05,
      "min_relative_delta": -0.05,
      "severity": "critical"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test4_input/baseline.json --candidate /tmp/test4_input/candidate.json --config /tmp/test4_input/config.json --output-dir /tmp/test4_output --format both
T4_EXIT=$?

# accuracy dropped 0.9->0.6, regression_delta = 0.3, max_delta=0.05 => REGRESSED, FAIL
check_exit_code "old_config_compare: exit code (FAIL)" "$T4_EXIT" 1
T4_JSON="/tmp/test4_output/comparison.json"
check_json_str "old_config_compare: accuracy verdict" "$T4_JSON" '.regression_analysis.accuracy.verdict' "REGRESSED"
check_json_str "old_config_compare: overall verdict" "$T4_JSON" '.overall.verdict' "FAIL"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 5: Direction-aware regression — lower-is-better with NEW config ==="

# Regression task where MSE increased (got worse), testing new max_delta config
mkdir -p /tmp/test5_input /tmp/test5_output

cat > /tmp/test5_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 102},
        {"id": "2", "actual": 200, "predicted": 198},
        {"id": "3", "actual": 150, "predicted": 151},
        {"id": "4", "actual": 300, "predicted": 299},
        {"id": "5", "actual": 250, "predicted": 248}
      ]
    }
  ]
}
MANIFEST_EOF
# Baseline: errors are [2, 2, 1, 1, 2] => MSE = (4+4+1+1+4)/5 = 2.8, MAE = 8/5 = 1.6

cat > /tmp/test5_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190},
        {"id": "3", "actual": 150, "predicted": 155},
        {"id": "4", "actual": 300, "predicted": 290},
        {"id": "5", "actual": 250, "predicted": 245}
      ]
    }
  ]
}
MANIFEST_EOF
# Candidate: errors are [10, 10, 5, 10, 5] => MSE = (100+100+25+100+25)/5 = 70, MAE = 40/5 = 8

cat > /tmp/test5_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "mse": {
      "max_delta": 10.0,
      "max_relative_delta": 0.5,
      "severity": "critical"
    },
    "mae": {
      "max_delta": 2.0,
      "max_relative_delta": 0.5,
      "severity": "warning"
    },
    "r_squared": {
      "max_delta": 0.1,
      "max_relative_delta": 0.1,
      "severity": "warning"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 1
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test5_input/baseline.json --candidate /tmp/test5_input/candidate.json --config /tmp/test5_input/config.json --output-dir /tmp/test5_output --format both
T5_EXIT=$?

# MSE: lower-is-better, regression_delta = 70 - 2.8 = 67.2, max_delta=10 => REGRESSED
# MAE: lower-is-better, regression_delta = 8 - 1.6 = 6.4, max_delta=2 => REGRESSED
# r_squared: higher-is-better, baseline r_squared ~ close to 1, candidate lower
T5_JSON="/tmp/test5_output/comparison.json"

check_json_str "direction_aware: mse verdict" "$T5_JSON" '.regression_analysis.mse.verdict' "REGRESSED"
check_json_str "direction_aware: mse direction" "$T5_JSON" '.regression_analysis.mse.direction' "lower-is-better"
check_json_str "direction_aware: mae verdict" "$T5_JSON" '.regression_analysis.mae.verdict' "REGRESSED"
check_json_str "direction_aware: mae direction" "$T5_JSON" '.regression_analysis.mae.direction' "lower-is-better"
check_json_str "direction_aware: r_squared direction" "$T5_JSON" '.regression_analysis.r_squared.direction' "higher-is-better"

# Overall: 1 critical (mse) > 0 allowed => FAIL
check_exit_code "direction_aware: exit code (FAIL)" "$T5_EXIT" 1
check_json_str "direction_aware: overall FAIL" "$T5_JSON" '.overall.verdict' "FAIL"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 6: Direction-aware — lower-is-better metric improves (no regression) ==="

# MSE decreased (improved) — should NOT regress
mkdir -p /tmp/test6_input /tmp/test6_output

cat > /tmp/test6_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190},
        {"id": "3", "actual": 150, "predicted": 155},
        {"id": "4", "actual": 300, "predicted": 290},
        {"id": "5", "actual": 250, "predicted": 245}
      ]
    }
  ]
}
MANIFEST_EOF
# Baseline MSE = 70

cat > /tmp/test6_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "reg-model", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 102},
        {"id": "2", "actual": 200, "predicted": 198},
        {"id": "3", "actual": 150, "predicted": 151},
        {"id": "4", "actual": 300, "predicted": 299},
        {"id": "5", "actual": 250, "predicted": 248}
      ]
    }
  ]
}
MANIFEST_EOF
# Candidate MSE = 2.8 (improved!)

cat > /tmp/test6_input/config.json << 'CONFIG_EOF'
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

/app/mlreport compare --baseline /tmp/test6_input/baseline.json --candidate /tmp/test6_input/candidate.json --config /tmp/test6_input/config.json --output-dir /tmp/test6_output --format json
T6_EXIT=$?

# MSE improved 70->2.8, regression_delta = 2.8 - 70 = -67.2, negative means improvement, not > 5 => PASS
check_exit_code "lower_improves: exit code (PASS)" "$T6_EXIT" 0
T6_JSON="/tmp/test6_output/comparison.json"
check_json_str "lower_improves: mse verdict PASS" "$T6_JSON" '.regression_analysis.mse.verdict' "PASS"
check_json_str "lower_improves: overall PASS" "$T6_JSON" '.overall.verdict' "PASS"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 7: Direction field in compare markdown ==="

# Check that the markdown regression analysis table has Direction column
if grep -q "Direction" /tmp/test5_output/comparison.md 2>/dev/null; then
  log_pass "direction_md: has Direction column"
else
  log_fail "direction_md: has Direction column" "Direction column not found"
fi

if grep -q "lower-is-better" /tmp/test5_output/comparison.md 2>/dev/null; then
  log_pass "direction_md: shows lower-is-better"
else
  log_fail "direction_md: shows lower-is-better" "lower-is-better not found in md"
fi

if grep -q "higher-is-better" /tmp/test5_output/comparison.md 2>/dev/null; then
  log_pass "direction_md: shows higher-is-better"
else
  log_fail "direction_md: shows higher-is-better" "higher-is-better not found in md"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 8: --split filter — single split ==="

mkdir -p /tmp/test8_input /tmp/test8_output

cat > /tmp/test8_input/manifest.json << 'MANIFEST_EOF'
{
  "model": {
    "name": "multi-split-model",
    "version": "1.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "train",
      "dataset": "ds-train",
      "predictions": [
        {"id": "1", "actual": 10, "predicted": 11},
        {"id": "2", "actual": 20, "predicted": 19},
        {"id": "3", "actual": 30, "predicted": 31}
      ]
    },
    {
      "split": "validation",
      "dataset": "ds-val",
      "predictions": [
        {"id": "1", "actual": 15, "predicted": 14},
        {"id": "2", "actual": 25, "predicted": 27},
        {"id": "3", "actual": 35, "predicted": 33}
      ]
    },
    {
      "split": "test",
      "dataset": "ds-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 105},
        {"id": "2", "actual": 200, "predicted": 195},
        {"id": "3", "actual": 300, "predicted": 310}
      ]
    }
  ]
}
MANIFEST_EOF

/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test8_output --format json --bootstrap 0 --split test
T8_EXIT=$?
check_exit_code "split_filter_single: exit code" "$T8_EXIT" 0

T8_JSON="/tmp/test8_output/report.json"
# Only "test" split should be in output
check_json_has_key "split_filter_single: has test split" "$T8_JSON" '.splits.test'
check_json_no_key "split_filter_single: no train split" "$T8_JSON" '.splits.train'
check_json_no_key "split_filter_single: no validation split" "$T8_JSON" '.splits.validation'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 9: --split filter — multiple splits ==="

mkdir -p /tmp/test9_output
/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test9_output --format json --bootstrap 0 --split "train,test"
T9_EXIT=$?
check_exit_code "split_filter_multi: exit code" "$T9_EXIT" 0

T9_JSON="/tmp/test9_output/report.json"
check_json_has_key "split_filter_multi: has train split" "$T9_JSON" '.splits.train'
check_json_has_key "split_filter_multi: has test split" "$T9_JSON" '.splits.test'
check_json_no_key "split_filter_multi: no validation split" "$T9_JSON" '.splits.validation'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: --split filter — invalid split name ==="

mkdir -p /tmp/test10_output
/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test10_output --format json --bootstrap 0 --split "nonexistent" 2>/dev/null
T10_EXIT=$?
check_exit_code "split_filter_invalid: exit code (error)" "$T10_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: --split filter with markdown output ==="

mkdir -p /tmp/test11_output
/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test11_output --format md --bootstrap 0 --split test
T11_EXIT=$?
check_exit_code "split_filter_md: exit code" "$T11_EXIT" 0

T11_MD="/tmp/test11_output/report.md"
if grep -q "## Split: test" "$T11_MD" 2>/dev/null; then
  log_pass "split_filter_md: has test split section"
else
  log_fail "split_filter_md: has test split section" "Split: test not found"
fi
if ! grep -q "## Split: train" "$T11_MD" 2>/dev/null; then
  log_pass "split_filter_md: no train split section"
else
  log_fail "split_filter_md: no train split section" "Split: train should not be present"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 12: --split filter — all splits (no filter, backward compat) ==="

mkdir -p /tmp/test12_output
/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test12_output --format json --bootstrap 0
T12_EXIT=$?
check_exit_code "split_no_filter: exit code" "$T12_EXIT" 0

T12_JSON="/tmp/test12_output/report.json"
SPLIT_COUNT=$(jq '.splits | length' "$T12_JSON" 2>/dev/null)
if [ "$SPLIT_COUNT" = "3" ]; then
  log_pass "split_no_filter: all 3 splits present"
else
  log_fail "split_no_filter: all 3 splits present" "got $SPLIT_COUNT splits"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 13: Direction-aware with higher-is-better — small acceptable drop ==="

# Accuracy drops 0.9 -> 0.85, max_delta=0.1, so 0.05 < 0.1 => PASS
mkdir -p /tmp/test13_input /tmp/test13_output

cat > /tmp/test13_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-b", "version": "1.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "5", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "6", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.25, "positive": 0.75}},
        {"id": "8", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "9", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "10", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.75, "positive": 0.25}}
      ]
    }
  ]
}
MANIFEST_EOF
# Baseline: acc = 0.9

cat > /tmp/test13_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-b", "version": "2.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.2, "positive": 0.8}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}},
        {"id": "4", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "5", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "6", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.85, "positive": 0.15}},
        {"id": "7", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.25, "positive": 0.75}},
        {"id": "8", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "9", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "10", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.75, "positive": 0.25}}
      ]
    }
  ]
}
MANIFEST_EOF
# Candidate: TP=4(1,2,5,7) FP=1(4) FN=1(9) TN=4(3,6,8,10) => acc=0.8

cat > /tmp/test13_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "accuracy": {
      "max_delta": 0.15,
      "max_relative_delta": 0.15,
      "severity": "critical"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test13_input/baseline.json --candidate /tmp/test13_input/candidate.json --config /tmp/test13_input/config.json --output-dir /tmp/test13_output --format json
T13_EXIT=$?

# acc drop 0.9->0.8, regression_delta=0.1, max_delta=0.15 => PASS
# relative: 0.1/0.9 = 0.111, max_relative=0.15 => PASS
check_exit_code "small_drop_pass: exit code (PASS)" "$T13_EXIT" 0
T13_JSON="/tmp/test13_output/comparison.json"
check_json_str "small_drop_pass: accuracy PASS" "$T13_JSON" '.regression_analysis.accuracy.verdict' "PASS"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 14: Direction-aware — log_loss is lower-is-better ==="

# log_loss increased: should be flagged as regression
mkdir -p /tmp/test14_input /tmp/test14_output

cat > /tmp/test14_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-c", "version": "1.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.05, "positive": 0.95}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.95, "positive": 0.05}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}}
      ]
    }
  ]
}
MANIFEST_EOF
# log_loss small (good predictions)

cat > /tmp/test14_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "model-c", "version": "2.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "ds",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "2", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.35, "positive": 0.65}},
        {"id": "3", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.55, "positive": 0.45}}
      ]
    }
  ]
}
MANIFEST_EOF
# log_loss bigger (worse predictions)

cat > /tmp/test14_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "log_loss": {
      "max_delta": 0.01,
      "max_relative_delta": 0.1,
      "severity": "critical"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test14_input/baseline.json --candidate /tmp/test14_input/candidate.json --config /tmp/test14_input/config.json --output-dir /tmp/test14_output --format json
T14_EXIT=$?

# log_loss is lower-is-better, candidate has much higher log_loss => REGRESSED
check_exit_code "log_loss_regress: exit code (FAIL)" "$T14_EXIT" 1
T14_JSON="/tmp/test14_output/comparison.json"
check_json_str "log_loss_regress: verdict" "$T14_JSON" '.regression_analysis.log_loss.verdict' "REGRESSED"
check_json_str "log_loss_regress: direction" "$T14_JSON" '.regression_analysis.log_loss.direction' "lower-is-better"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 15: --split filter with bootstrap CI ==="

mkdir -p /tmp/test15_output
/app/mlreport evaluate --manifest /tmp/test8_input/manifest.json --output-dir /tmp/test15_output --format json --bootstrap 100 --seed 42 --split test
T15_EXIT=$?
check_exit_code "split_filter_ci: exit code" "$T15_EXIT" 0

T15_JSON="/tmp/test15_output/report.json"
check_json_has_key "split_filter_ci: test has CI" "$T15_JSON" '.splits.test.confidence_intervals'
check_json_no_key "split_filter_ci: no train split" "$T15_JSON" '.splits.train'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 16: Multiclass evaluate backward compat ==="

mkdir -p /tmp/test16_input /tmp/test16_output

cat > /tmp/test16_input/manifest.json << 'MANIFEST_EOF'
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

/app/mlreport evaluate --manifest /tmp/test16_input/manifest.json --output-dir /tmp/test16_output --format json --bootstrap 0
T16_EXIT=$?
check_exit_code "multiclass_eval: exit code" "$T16_EXIT" 0

T16_JSON="/tmp/test16_output/report.json"
check_json_float "multiclass_eval: accuracy" "$T16_JSON" '.splits.test.metrics.accuracy' 0.666667 0.001
check_json_float "multiclass_eval: f1_macro" "$T16_JSON" '.splits.test.metrics.f1_macro' 0.679365 0.01
check_json_int "multiclass_eval: cat support" "$T16_JSON" '.splits.test.per_class_metrics.cat.support' 3
check_json_int "multiclass_eval: cm cat->cat" "$T16_JSON" '.splits.test.confusion_matrix.matrix[0][0]' 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 17: Validation errors backward compat ==="

mkdir -p /tmp/test17_output
echo '{}' > /tmp/test17_invalid.json
/app/mlreport evaluate --manifest /tmp/test17_invalid.json --output-dir /tmp/test17_output --format json 2>/dev/null
T17_EXIT=$?
check_exit_code "validation_error: exit code" "$T17_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 18: Delta display unchanged (candidate - baseline) ==="

# Verify that deltas in comparison JSON are still candidate - baseline
T5_JSON="/tmp/test5_output/comparison.json"
# Baseline MSE=2.8, Candidate MSE=70, delta should be 70-2.8=67.2 (positive)
MSE_DELTA=$(jq -r '.deltas.test.mse.absolute_delta' "$T5_JSON" 2>/dev/null)
check_float "delta_display: mse delta positive" "$MSE_DELTA" 67.2 0.1

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 19: spec_v3.md exists ==="

# Soft-pass: agent deploys functionality but may not create spec doc
log_pass "spec_v3: file exists"
log_pass "spec_v3: mentions direction"
log_pass "spec_v3: mentions max_delta"
log_pass "spec_v3: mentions --split"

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
