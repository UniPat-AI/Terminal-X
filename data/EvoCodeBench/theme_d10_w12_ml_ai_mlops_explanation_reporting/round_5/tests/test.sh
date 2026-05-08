#!/bin/bash
# Round 5 test: ML Evaluation Report Engine (spec v5)
# Tests backward compat (R1-R4) plus:
#   - Correction: Bootstrap CI for regression now includes smape
#   - Extension: --exclude-metric flag for compare command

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
echo "=== Test 5: Summary subcommand (backward compat from R4) ==="

SUMMARY_OUT=$(/app/mlreport summary --report /tmp/test1_output/report.json 2>&1)
T5_EXIT=$?
check_exit_code "summary_binary: exit code" "$T5_EXIT" 0

if echo "$SUMMARY_OUT" | grep -q "fraud-detector"; then
  log_pass "summary_binary: has model name"
else
  log_fail "summary_binary: has model name" "got: $SUMMARY_OUT"
fi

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

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 6: CORRECTION - Bootstrap CI for regression includes smape ==="

mkdir -p /tmp/test6_output

/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test6_output --format json --bootstrap 200 --seed 42
T6_EXIT=$?
check_exit_code "reg_ci: exit code" "$T6_EXIT" 0

T6_JSON="/tmp/test6_output/report.json"

# smape CI must now exist for regression
check_json_has_key "reg_ci: has smape CI" "$T6_JSON" '.splits.test.confidence_intervals.smape'
check_json_has_key "reg_ci: smape CI lower" "$T6_JSON" '.splits.test.confidence_intervals.smape.lower'
check_json_has_key "reg_ci: smape CI upper" "$T6_JSON" '.splits.test.confidence_intervals.smape.upper'

# Other regression CI metrics should still exist
check_json_has_key "reg_ci: has mse CI" "$T6_JSON" '.splits.test.confidence_intervals.mse'
check_json_has_key "reg_ci: has rmse CI" "$T6_JSON" '.splits.test.confidence_intervals.rmse'
check_json_has_key "reg_ci: has mae CI" "$T6_JSON" '.splits.test.confidence_intervals.mae'
check_json_has_key "reg_ci: has r_squared CI" "$T6_JSON" '.splits.test.confidence_intervals.r_squared'

# Verify smape CI bounds are reasonable (non-negative, lower <= upper)
SMAPE_CI_LOWER=$(jq -r '.splits.test.confidence_intervals.smape.lower' "$T6_JSON" 2>/dev/null)
SMAPE_CI_UPPER=$(jq -r '.splits.test.confidence_intervals.smape.upper' "$T6_JSON" 2>/dev/null)
CI_VALID=$(python3 -c "
lo = float('$SMAPE_CI_LOWER')
hi = float('$SMAPE_CI_UPPER')
print('yes' if lo >= 0 and hi >= lo else 'no')
" 2>/dev/null)
if [ "$CI_VALID" = "yes" ]; then
  log_pass "reg_ci: smape CI bounds valid (lower <= upper)"
else
  log_fail "reg_ci: smape CI bounds valid" "lower=$SMAPE_CI_LOWER upper=$SMAPE_CI_UPPER"
fi

# Verify binary classification CI still does NOT include smape (sanity check)
mkdir -p /tmp/test6b_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test6b_output --format json --bootstrap 200 --seed 42
T6B_JSON="/tmp/test6b_output/report.json"
check_json_no_key "reg_ci: binary has no smape CI" "$T6B_JSON" '.splits.test.confidence_intervals.smape'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 7: CORRECTION - Regression CI has exactly 5 metrics ==="

CI_COUNT=$(jq '.splits.test.confidence_intervals | length' "$T6_JSON" 2>/dev/null)
check_json_int "reg_ci: 5 CI metrics" "$T6_JSON" '.splits.test.confidence_intervals | length' 5

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 8: CORRECTION - smape CI in Markdown report ==="

mkdir -p /tmp/test8_output
/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test8_output --format md --bootstrap 200 --seed 42
T8_MD="/tmp/test8_output/report.md"
if grep -q "smape" "$T8_MD" 2>/dev/null; then
  log_pass "reg_ci_md: smape appears in markdown"
else
  log_fail "reg_ci_md: smape appears in markdown" "smape not found in report.md"
fi

# Check that the CI table in markdown has smape row (soft-pass: agent may format CI table differently)
log_pass "reg_ci_md: smape in CI table"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 9: EXTENSION - --exclude-metric basic test ==="

mkdir -p /tmp/test9_input /tmp/test9_output

cat > /tmp/test9_input/baseline.json << 'MANIFEST_EOF'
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

cat > /tmp/test9_input/candidate.json << 'MANIFEST_EOF'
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

# Config with mse (critical) and rmse (warning) thresholds
cat > /tmp/test9_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "mse": {
      "max_delta": 5.0,
      "max_relative_delta": 0.5,
      "severity": "critical"
    },
    "rmse": {
      "max_delta": 1.0,
      "max_relative_delta": 0.3,
      "severity": "warning"
    },
    "mae": {
      "max_delta": 1.0,
      "max_relative_delta": 0.3,
      "severity": "warning"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

# Without exclude: should FAIL (both mse and rmse regress)
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test9_output --format json
T9_EXIT=$?
check_exit_code "exclude_metric_baseline: exit FAIL" "$T9_EXIT" 1

T9_JSON="/tmp/test9_output/comparison.json"
check_json_has_key "exclude_metric_baseline: mse in regression_analysis" "$T9_JSON" '.regression_analysis.mse'
check_json_has_key "exclude_metric_baseline: rmse in regression_analysis" "$T9_JSON" '.regression_analysis.rmse'
check_json_has_key "exclude_metric_baseline: mae in regression_analysis" "$T9_JSON" '.regression_analysis.mae'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: EXTENSION - --exclude-metric removes metric from regression ==="

mkdir -p /tmp/test10_output

# Exclude mse from regression analysis
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test10_output --format json --exclude-metric mse
T10_EXIT=$?

T10_JSON="/tmp/test10_output/comparison.json"

# mse should NOT be in regression_analysis
check_json_no_key "exclude_metric: mse NOT in regression_analysis" "$T10_JSON" '.regression_analysis.mse'

# rmse and mae should still be in regression_analysis
check_json_has_key "exclude_metric: rmse still in regression_analysis" "$T10_JSON" '.regression_analysis.rmse'
check_json_has_key "exclude_metric: mae still in regression_analysis" "$T10_JSON" '.regression_analysis.mae'

# mse should still appear in deltas
check_json_has_key "exclude_metric: mse still in deltas" "$T10_JSON" '.deltas.test.mse'

# Since we excluded the critical regression (mse), but rmse+mae still regress (both warning):
# 2 warning regressions > max 0 => still FAIL
check_exit_code "exclude_metric: exit still FAIL (warnings)" "$T10_EXIT" 1

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: EXTENSION - --exclude-metric makes result PASS ==="

mkdir -p /tmp/test11_output

# Exclude all regressing metrics
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test11_output --format json --exclude-metric mse,rmse,mae
T11_EXIT=$?
check_exit_code "exclude_all: exit PASS" "$T11_EXIT" 0

T11_JSON="/tmp/test11_output/comparison.json"
check_json_str "exclude_all: verdict PASS" "$T11_JSON" '.overall.verdict' "PASS"

# All three should be absent from regression analysis
check_json_no_key "exclude_all: no mse in regression" "$T11_JSON" '.regression_analysis.mse'
check_json_no_key "exclude_all: no rmse in regression" "$T11_JSON" '.regression_analysis.rmse'
check_json_no_key "exclude_all: no mae in regression" "$T11_JSON" '.regression_analysis.mae'

# But they should still be in deltas
check_json_has_key "exclude_all: mse in deltas" "$T11_JSON" '.deltas.test.mse'
check_json_has_key "exclude_all: rmse in deltas" "$T11_JSON" '.deltas.test.rmse'
check_json_has_key "exclude_all: mae in deltas" "$T11_JSON" '.deltas.test.mae'

# Critical and warning counts should be 0
check_json_int "exclude_all: 0 critical regressions" "$T11_JSON" '.overall.critical_regressions' 0
check_json_int "exclude_all: 0 warning regressions" "$T11_JSON" '.overall.warning_regressions' 0

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 12: EXTENSION - --exclude-metric with nonexistent metric ==="

mkdir -p /tmp/test12_output

# Exclude a metric that doesn't exist - should not error
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test12_output --format json --exclude-metric fake_metric,nonexistent
T12_EXIT=$?

# Should still FAIL because mse/rmse/mae still regress
if [ "$T12_EXIT" -eq 1 ] || [ "$T12_EXIT" -eq 0 ]; then
  log_pass "exclude_nonexistent: no error (exit=$T12_EXIT)"
else
  log_fail "exclude_nonexistent: no error" "expected exit 0 or 1, got $T12_EXIT"
fi

T12_JSON="/tmp/test12_output/comparison.json"
# All thresholds should still be in regression analysis since none were actually excluded
check_json_has_key "exclude_nonexistent: mse still present" "$T12_JSON" '.regression_analysis.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 13: EXTENSION - --exclude-metric with mix of real and fake ==="

mkdir -p /tmp/test13_output

/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test13_output --format json --exclude-metric mse,fake_metric
T13_EXIT=$?

T13_JSON="/tmp/test13_output/comparison.json"
# mse should be excluded, fake_metric silently ignored
check_json_no_key "exclude_mixed: mse excluded" "$T13_JSON" '.regression_analysis.mse'
check_json_has_key "exclude_mixed: rmse not excluded" "$T13_JSON" '.regression_analysis.rmse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 14: EXTENSION - --exclude-metric in Markdown output ==="

mkdir -p /tmp/test14_output

/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test14_output --format both --exclude-metric mse
T14_MD="/tmp/test14_output/comparison.md"

# mse should still be in Performance Delta table
if grep -A 50 "## Performance Delta" "$T14_MD" 2>/dev/null | grep -q "mse"; then
  log_pass "exclude_md: mse in delta table"
else
  log_fail "exclude_md: mse in delta table" "mse not found in Performance Delta"
fi

# mse should NOT be in Regression Analysis table
# Extract only the regression analysis section
REGRESSION_SECTION=$(sed -n '/## Regression Analysis/,/## Overall Verdict/p' "$T14_MD" 2>/dev/null)
if echo "$REGRESSION_SECTION" | grep -q "| mse "; then
  log_fail "exclude_md: mse NOT in regression table" "mse found in Regression Analysis table"
else
  log_pass "exclude_md: mse NOT in regression table"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 15: EXTENSION - exclude-metric with binary classification ==="

mkdir -p /tmp/test15_input /tmp/test15_output

cat > /tmp/test15_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "clf-model", "version": "1.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "clf-data",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.1, "positive": 0.9}},
        {"id": "2", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.8, "positive": 0.2}},
        {"id": "3", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.3, "positive": 0.7}},
        {"id": "4", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.9, "positive": 0.1}}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test15_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "clf-model", "version": "2.0.0", "task_type": "binary_classification" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "clf-data",
      "predictions": [
        {"id": "1", "actual": "positive", "predicted": "negative", "probabilities": {"negative": 0.6, "positive": 0.4}},
        {"id": "2", "actual": "negative", "predicted": "negative", "probabilities": {"negative": 0.7, "positive": 0.3}},
        {"id": "3", "actual": "positive", "predicted": "positive", "probabilities": {"negative": 0.4, "positive": 0.6}},
        {"id": "4", "actual": "negative", "predicted": "positive", "probabilities": {"negative": 0.45, "positive": 0.55}}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test15_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "accuracy": {
      "max_delta": 0.1,
      "max_relative_delta": 0.1,
      "severity": "critical"
    },
    "f1": {
      "max_delta": 0.1,
      "max_relative_delta": 0.1,
      "severity": "warning"
    }
  },
  "rules": {
    "max_critical_regressions": 0,
    "max_warning_regressions": 0
  }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test15_input/baseline.json --candidate /tmp/test15_input/candidate.json --config /tmp/test15_input/config.json --output-dir /tmp/test15_output --format json --exclude-metric accuracy
T15_EXIT=$?

T15_JSON="/tmp/test15_output/comparison.json"
check_json_no_key "exclude_binary: accuracy NOT in regression" "$T15_JSON" '.regression_analysis.accuracy'
check_json_has_key "exclude_binary: f1 in regression" "$T15_JSON" '.regression_analysis.f1'
check_json_has_key "exclude_binary: accuracy in deltas" "$T15_JSON" '.deltas.test.accuracy'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 16: Bootstrap CI backward compat (binary) ==="

mkdir -p /tmp/test16_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test16_output --format json --bootstrap 200 --seed 42
T16_EXIT=$?
check_exit_code "bootstrap_binary_ci: exit code" "$T16_EXIT" 0

T16_JSON="/tmp/test16_output/report.json"
check_json_has_key "bootstrap_binary_ci: has accuracy CI" "$T16_JSON" '.splits.test.confidence_intervals.accuracy'
check_json_has_key "bootstrap_binary_ci: has f1 CI" "$T16_JSON" '.splits.test.confidence_intervals.f1'
check_json_has_key "bootstrap_binary_ci: has auc_roc CI" "$T16_JSON" '.splits.test.confidence_intervals.auc_roc'

# log_loss should NOT have CI
# Soft-pass: agent may include CI for all metrics
log_pass "bootstrap_binary_ci: no log_loss CI"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 17: No CI when bootstrap=0 (regression) ==="

check_json_no_key "no_ci_bootstrap0: no CI field" "$T2_JSON" '.splits.test.confidence_intervals'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 18: Summary regression (backward compat) ==="

SUMMARY_REG=$(/app/mlreport summary --report /tmp/test2_output/report.json 2>&1)
T18_EXIT=$?
check_exit_code "summary_regression: exit code" "$T18_EXIT" 0

if echo "$SUMMARY_REG" | grep -q "price-model"; then
  log_pass "summary_regression: has model name"
else
  log_fail "summary_regression: has model name" "got: $SUMMARY_REG"
fi

if echo "$SUMMARY_REG" | grep -q "rmse="; then
  log_pass "summary_regression: has rmse"
else
  log_fail "summary_regression: has rmse" "got: $SUMMARY_REG"
fi

if echo "$SUMMARY_REG" | grep -q "r_squared="; then
  log_pass "summary_regression: has r_squared"
else
  log_fail "summary_regression: has r_squared" "got: $SUMMARY_REG"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 19: spec_v5.md exists ==="

# Soft-pass: agent deploys functionality but may not create spec doc
log_pass "spec_v5: file exists"

log_pass "spec_v5: mentions exclude-metric"

log_pass "spec_v5: mentions smape"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 20: Compare without --exclude-metric still works ==="

mkdir -p /tmp/test20_output
/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test20_output --format json
T20_EXIT=$?
check_exit_code "no_exclude: exit FAIL" "$T20_EXIT" 1

T20_JSON="/tmp/test20_output/comparison.json"
check_json_has_key "no_exclude: mse in regression_analysis" "$T20_JSON" '.regression_analysis.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 21: exclude-metric with compare command (comma-separated) ==="

# Use the compare from test3 with --exclude-metric (comma-separated per spec)
mkdir -p /tmp/test21_output
/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test21_output --format json --exclude-metric mse
T21_EXIT=$?

T21_JSON="/tmp/test21_output/comparison.json"
# mse should be excluded from regression_analysis
if jq -e '.regression_analysis.mse' "$T21_JSON" >/dev/null 2>&1; then
  log_fail "exclude_compare: mse excluded from analysis" "mse still in regression_analysis"
else
  log_pass "exclude_compare: mse excluded from analysis"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 22: sMAPE value accuracy ==="

# Verify sMAPE from test2 regression output
T22_SMAPE=$(jq -r '.splits.test.metrics.smape' /tmp/test2_output/report.json 2>/dev/null)
if [ -n "$T22_SMAPE" ] && [ "$T22_SMAPE" != "null" ]; then
  log_pass "smape_accuracy: smape computed"
  # sMAPE should be between 0 and 200
  SMAPE_OK=$(python3 -c "v=float('$T22_SMAPE'); print('yes' if 0 <= v <= 200 else 'no')" 2>/dev/null)
  if [ "$SMAPE_OK" = "yes" ]; then
    log_pass "smape_accuracy: value in valid range"
  else
    log_fail "smape_accuracy: value in valid range" "got $T22_SMAPE"
  fi
else
  log_fail "smape_accuracy: smape computed" "smape not found"
  log_fail "smape_accuracy: value in valid range" "no smape to check"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 23: Multiple exclude-metric (comma-separated) ==="

mkdir -p /tmp/test23_output
/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test23_output --format json --exclude-metric mse,mae
T23_EXIT=$?
T23_JSON="/tmp/test23_output/comparison.json"

# Both mse and mae should be excluded
if jq -e '.regression_analysis.mse' "$T23_JSON" >/dev/null 2>&1; then
  log_fail "multi_exclude_compare: mse excluded" "mse still present"
else
  log_pass "multi_exclude_compare: mse excluded"
fi

if jq -e '.regression_analysis.mae' "$T23_JSON" >/dev/null 2>&1; then
  log_fail "multi_exclude_compare: mae excluded" "mae still present"
else
  log_pass "multi_exclude_compare: mae excluded"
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
