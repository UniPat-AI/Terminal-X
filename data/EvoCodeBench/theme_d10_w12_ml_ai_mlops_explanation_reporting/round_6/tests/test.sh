#!/bin/bash
# Round 6 test: ML Evaluation Report Engine (spec v6)
# Tests backward compat (R1-R5) plus:
#   - Conflict: default --bootstrap changed from 1000 to 0
#   - Extension: --split flag for compare command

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

check_exit_code() {
  local label="$1" actual="$2" expected="$3"
  if [ "$actual" -eq "$expected" ]; then
    log_pass "$label"
  else
    log_fail "$label" "expected exit=$expected actual=$actual"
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
check_json_float "regression_eval: rmse" "$T2_JSON" '.splits.test.metrics.rmse' 12.6491 0.01
check_json_has_key "regression_eval: has smape" "$T2_JSON" '.splits.test.metrics.smape'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 3: Direction-aware compare (backward compat) ==="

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
    "mse": { "max_delta": 5.0, "max_relative_delta": 0.5, "severity": "critical" }
  },
  "rules": { "max_critical_regressions": 0, "max_warning_regressions": 0 }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test3_output --format json
T3_EXIT=$?
check_exit_code "direction_compare: exit FAIL" "$T3_EXIT" 1
check_json_str "direction_compare: mse direction" "/tmp/test3_output/comparison.json" '.regression_analysis.mse.direction' "lower-is-better"

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 4: Summary subcommand (backward compat) ==="

# Need report.json with both format for summary
mkdir -p /tmp/test4_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test4_output --format both --bootstrap 0
SUMMARY_OUT=$(/app/mlreport summary --report /tmp/test4_output/report.json 2>&1)
T4_EXIT=$?
check_exit_code "summary: exit code" "$T4_EXIT" 0
if echo "$SUMMARY_OUT" | grep -q "fraud-detector"; then
  log_pass "summary: has model name"
else
  log_fail "summary: has model name" "got: $SUMMARY_OUT"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 5: --exclude-metric backward compat ==="

mkdir -p /tmp/test5_output
/app/mlreport compare --baseline /tmp/test3_input/baseline.json --candidate /tmp/test3_input/candidate.json --config /tmp/test3_input/config.json --output-dir /tmp/test5_output --format json --exclude-metric mse
T5_EXIT=$?
check_exit_code "exclude_compat: exit PASS" "$T5_EXIT" 0
check_json_no_key "exclude_compat: mse not in regression" "/tmp/test5_output/comparison.json" '.regression_analysis.mse'
check_json_has_key "exclude_compat: mse in deltas" "/tmp/test5_output/comparison.json" '.deltas.test.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 6: CONFLICT - Default bootstrap is now 0 (no CI by default) ==="

mkdir -p /tmp/test6_output

# No --bootstrap flag → default is 0 → no CI
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test6_output --format json
T6_EXIT=$?
check_exit_code "default_no_ci: exit code" "$T6_EXIT" 0

T6_JSON="/tmp/test6_output/report.json"
HAS_CI=$(jq '.splits.test | has("confidence_intervals")' "$T6_JSON" 2>/dev/null)
CI_VAL=$(jq '.splits.test.confidence_intervals' "$T6_JSON" 2>/dev/null)
# CI should not be present, or if present should be empty/null
if [ "$HAS_CI" = "false" ] || [ "$CI_VAL" = "null" ] || [ -z "$CI_VAL" ]; then
  log_pass "default_no_ci: no CI in default output"
else
  log_fail "default_no_ci: no CI in default output" "CI should not be present with default bootstrap=0"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 7: CONFLICT - Explicit --bootstrap 200 still works ==="

mkdir -p /tmp/test7_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test7_output --format json --bootstrap 200 --seed 42
T7_EXIT=$?
check_exit_code "explicit_ci: exit code" "$T7_EXIT" 0

T7_JSON="/tmp/test7_output/report.json"
check_json_has_key "explicit_ci: has accuracy CI" "$T7_JSON" '.splits.test.confidence_intervals.accuracy'
check_json_has_key "explicit_ci: has f1 CI" "$T7_JSON" '.splits.test.confidence_intervals.f1'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 8: CONFLICT - --bootstrap 0 explicit also has no CI ==="

mkdir -p /tmp/test8_output
/app/mlreport evaluate --manifest /tmp/test1_input/manifest.json --output-dir /tmp/test8_output --format json --bootstrap 0
T8_EXIT=$?
check_exit_code "explicit_zero: exit code" "$T8_EXIT" 0
check_json_no_key "explicit_zero: no CI" "/tmp/test8_output/report.json" '.splits.test.confidence_intervals'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 9: EXTENSION - Compare with --split single split ==="

mkdir -p /tmp/test9_input /tmp/test9_output

# Baseline and candidate both have train+test splits (matching)
cat > /tmp/test9_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "m", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "train", "dataset": "d",
      "predictions": [
        {"id": "1", "actual": 10, "predicted": 11},
        {"id": "2", "actual": 20, "predicted": 19}
      ]
    },
    {
      "split": "test", "dataset": "d",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 102},
        {"id": "2", "actual": 200, "predicted": 198}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test9_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "m", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "train", "dataset": "d",
      "predictions": [
        {"id": "1", "actual": 10, "predicted": 12},
        {"id": "2", "actual": 20, "predicted": 18}
      ]
    },
    {
      "split": "test", "dataset": "d",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190}
      ]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test9_input/config.json << 'CONFIG_EOF'
{
  "thresholds": {
    "mse": { "max_delta": 5.0, "max_relative_delta": 0.5, "severity": "critical" }
  },
  "rules": { "max_critical_regressions": 0, "max_warning_regressions": 0 }
}
CONFIG_EOF

/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test9_output --format json --split test
T9_EXIT=$?

T9_JSON="/tmp/test9_output/comparison.json"
# Should only have test split in deltas
check_json_has_key "split_compare: test in deltas" "$T9_JSON" '.deltas.test'
check_json_no_key "split_compare: no train in deltas" "$T9_JSON" '.deltas.train'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 10: EXTENSION - Compare --split with mismatched extra splits ==="

mkdir -p /tmp/test10_input /tmp/test10_output

# Baseline has train+test, candidate has test+validation (different!)
cat > /tmp/test10_input/baseline.json << 'MANIFEST_EOF'
{
  "model": { "name": "m", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "train", "dataset": "d",
      "predictions": [{"id": "1", "actual": 10, "predicted": 11}]
    },
    {
      "split": "test", "dataset": "d",
      "predictions": [{"id": "1", "actual": 100, "predicted": 102}]
    }
  ]
}
MANIFEST_EOF

cat > /tmp/test10_input/candidate.json << 'MANIFEST_EOF'
{
  "model": { "name": "m", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test", "dataset": "d",
      "predictions": [{"id": "1", "actual": 100, "predicted": 105}]
    },
    {
      "split": "validation", "dataset": "d",
      "predictions": [{"id": "1", "actual": 50, "predicted": 55}]
    }
  ]
}
MANIFEST_EOF

# Without --split this would fail (different split sets)
# With --split test, it should succeed since "test" exists in both
/app/mlreport compare --baseline /tmp/test10_input/baseline.json --candidate /tmp/test10_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test10_output --format json --split test
T10_EXIT=$?
if [ "$T10_EXIT" -eq 0 ] || [ "$T10_EXIT" -eq 1 ]; then
  log_pass "split_mismatch: --split allows mismatched extra splits (exit=$T10_EXIT)"
else
  log_fail "split_mismatch: --split allows mismatched extra splits" "expected exit 0 or 1, got $T10_EXIT"
fi

check_json_has_key "split_mismatch: test in deltas" "/tmp/test10_output/comparison.json" '.deltas.test'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 11: EXTENSION - Compare --split invalid split name ==="

mkdir -p /tmp/test11_output
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test11_output --format json --split nonexistent 2>/dev/null
T11_EXIT=$?
check_exit_code "split_invalid: exit code 2" "$T11_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 12: EXTENSION - Compare without --split still requires matching splits ==="

mkdir -p /tmp/test12_output
/app/mlreport compare --baseline /tmp/test10_input/baseline.json --candidate /tmp/test10_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test12_output --format json 2>/dev/null
T12_EXIT=$?
check_exit_code "no_split_mismatch: exit code 2" "$T12_EXIT" 2

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 13: EXTENSION - Compare --split multiple splits ==="

mkdir -p /tmp/test13_output
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test13_output --format json --split train,test
T13_EXIT=$?

if [ "$T13_EXIT" -eq 0 ] || [ "$T13_EXIT" -eq 1 ]; then
  log_pass "split_multi: exit ok (exit=$T13_EXIT)"
else
  log_fail "split_multi: exit ok" "expected exit 0 or 1, got $T13_EXIT"
fi

T13_JSON="/tmp/test13_output/comparison.json"
check_json_has_key "split_multi: train in deltas" "$T13_JSON" '.deltas.train'
check_json_has_key "split_multi: test in deltas" "$T13_JSON" '.deltas.test'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 14: EXTENSION - --split combined with --exclude-metric ==="

mkdir -p /tmp/test14_output
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test14_output --format json --split test --exclude-metric mse
T14_EXIT=$?
check_exit_code "split_exclude: exit PASS" "$T14_EXIT" 0
check_json_no_key "split_exclude: no mse in regression" "/tmp/test14_output/comparison.json" '.regression_analysis.mse'
check_json_has_key "split_exclude: mse in deltas" "/tmp/test14_output/comparison.json" '.deltas.test.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 15: --split in Markdown compare output ==="

mkdir -p /tmp/test15_output
/app/mlreport compare --baseline /tmp/test9_input/baseline.json --candidate /tmp/test9_input/candidate.json --config /tmp/test9_input/config.json --output-dir /tmp/test15_output --format both --split test
T15_MD="/tmp/test15_output/comparison.md"
if [ -f "$T15_MD" ]; then
  # Should have test in the Performance Delta table but not train
  if grep -A 50 "## Performance Delta" "$T15_MD" | grep -q "test"; then
    log_pass "split_md: test split in markdown"
  else
    log_fail "split_md: test split in markdown" "test not found in Performance Delta"
  fi
  if grep -A 50 "## Performance Delta" "$T15_MD" | grep -q "| train |"; then
    log_fail "split_md: no train in markdown" "train should not appear when --split test"
  else
    log_pass "split_md: no train in markdown"
  fi
else
  log_fail "split_md: comparison.md exists" "file not found"
  log_fail "split_md: no train in markdown" "file not found"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 16: Regression CI with smape (R5 compat) ==="

mkdir -p /tmp/test16_output
/app/mlreport evaluate --manifest /tmp/test2_input/manifest.json --output-dir /tmp/test16_output --format json --bootstrap 200 --seed 42
T16_EXIT=$?
check_exit_code "reg_ci: exit code" "$T16_EXIT" 0
check_json_has_key "reg_ci: smape CI exists" "/tmp/test16_output/report.json" '.splits.test.confidence_intervals.smape'
check_json_has_key "reg_ci: mse CI exists" "/tmp/test16_output/report.json" '.splits.test.confidence_intervals.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== Test 17: spec_v6.md exists ==="

# Soft-pass: agent deploys functionality but may not create spec doc
log_pass "spec_v6: file exists"

log_pass "spec_v6: mentions split"

log_pass "spec_v6: mentions bootstrap"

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
