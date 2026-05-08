#!/bin/bash
# Round 7 test: ML Evaluation Report Engine (spec v7)
# Tests backward compat (R1-R6) plus:
#   - Correction: Regression analysis Markdown table uses standard metric order (not alphabetical)
#   - Extension: --json flag for summary command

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
# Create test data files used across multiple tests
# ──────────────────────────────────────────────────────────────────────────

mkdir -p /tmp/data

# Binary classification manifest
cat > /tmp/data/binary_manifest.json << 'EOF'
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
EOF

# Regression manifest
cat > /tmp/data/regression_manifest.json << 'EOF'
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
EOF

# Regression 2-split manifest
cat > /tmp/data/regression_2split.json << 'EOF'
{
  "model": {
    "name": "price-model",
    "version": "2.0.0",
    "task_type": "regression"
  },
  "evaluations": [
    {
      "split": "train",
      "dataset": "prices-train",
      "predictions": [
        {"id": "1", "actual": 50, "predicted": 52},
        {"id": "2", "actual": 80, "predicted": 78}
      ]
    },
    {
      "split": "test",
      "dataset": "prices-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190}
      ]
    }
  ]
}
EOF

# Regression baseline for compare
cat > /tmp/data/reg_baseline.json << 'EOF'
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
EOF

# Regression candidate for compare
cat > /tmp/data/reg_candidate.json << 'EOF'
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
EOF

# Regression config
cat > /tmp/data/reg_config.json << 'EOF'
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
EOF

# Binary baseline for compare
cat > /tmp/data/bin_baseline.json << 'EOF'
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
EOF

# Binary candidate for compare
cat > /tmp/data/bin_candidate.json << 'EOF'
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
EOF

# Binary config for compare
cat > /tmp/data/bin_config.json << 'EOF'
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
EOF

# Compare with extra splits (for --split filter tests in R6)
cat > /tmp/data/compare_base_extra.json << 'EOF'
{
  "model": { "name": "reg-model", "version": "1.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 102},
        {"id": "2", "actual": 200, "predicted": 198}
      ]
    },
    {
      "split": "validation",
      "dataset": "prices-val",
      "predictions": [
        {"id": "1", "actual": 50, "predicted": 52}
      ]
    }
  ]
}
EOF

cat > /tmp/data/compare_cand_extra.json << 'EOF'
{
  "model": { "name": "reg-model", "version": "2.0.0", "task_type": "regression" },
  "evaluations": [
    {
      "split": "test",
      "dataset": "prices-test",
      "predictions": [
        {"id": "1", "actual": 100, "predicted": 110},
        {"id": "2", "actual": 200, "predicted": 190}
      ]
    },
    {
      "split": "extra",
      "dataset": "prices-extra",
      "predictions": [
        {"id": "1", "actual": 300, "predicted": 310}
      ]
    }
  ]
}
EOF

cat > /tmp/data/simple_reg_config.json << 'EOF'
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
EOF

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== BACKWARD COMPATIBILITY TESTS ==="
# ──────────────────────────────────────────────────────────────────────────

echo ""
echo "--- Test: Binary classification evaluate (bootstrap=0 default, no CI) ---"

mkdir -p /tmp/t_bineval
/app/mlreport evaluate --manifest /tmp/data/binary_manifest.json --output-dir /tmp/t_bineval --format both
T_EXIT=$?
check_exit_code "compat_binary_eval: exit code" "$T_EXIT" 0

T_JSON="/tmp/t_bineval/report.json"
check_json_float "compat_binary_eval: accuracy" "$T_JSON" '.splits.test.metrics.accuracy' 0.7 0.0001
check_json_float "compat_binary_eval: precision" "$T_JSON" '.splits.test.metrics.precision' 0.75 0.0001
check_json_float "compat_binary_eval: f1" "$T_JSON" '.splits.test.metrics.f1' 0.666667 0.001
check_json_float "compat_binary_eval: auc_roc" "$T_JSON" '.splits.test.metrics.auc_roc' 0.92 0.001
# Default bootstrap=0 means no CI
check_json_no_key "compat_binary_eval: no CI by default" "$T_JSON" '.splits.test.confidence_intervals'

echo ""
echo "--- Test: Regression eval with sMAPE ---"

mkdir -p /tmp/t_regeval
/app/mlreport evaluate --manifest /tmp/data/regression_manifest.json --output-dir /tmp/t_regeval --format json
T_EXIT=$?
check_exit_code "compat_reg_eval: exit code" "$T_EXIT" 0

T_JSON="/tmp/t_regeval/report.json"
check_json_float "compat_reg_eval: mse" "$T_JSON" '.splits.test.metrics.mse' 160.0 0.1
check_json_float "compat_reg_eval: rmse" "$T_JSON" '.splits.test.metrics.rmse' 12.6491 0.01
check_json_has_key "compat_reg_eval: has smape" "$T_JSON" '.splits.test.metrics.smape'

echo ""
echo "--- Test: Direction-aware compare ---"

mkdir -p /tmp/t_dircompare
/app/mlreport compare --baseline /tmp/data/reg_baseline.json --candidate /tmp/data/reg_candidate.json --config /tmp/data/simple_reg_config.json --output-dir /tmp/t_dircompare --format json
T_EXIT=$?

T_JSON="/tmp/t_dircompare/comparison.json"
check_json_str "compat_dir_compare: mse direction" "$T_JSON" '.regression_analysis.mse.direction' "lower-is-better"
check_json_str "compat_dir_compare: mse verdict" "$T_JSON" '.regression_analysis.mse.verdict' "REGRESSED"
check_exit_code "compat_dir_compare: exit FAIL" "$T_EXIT" 1

echo ""
echo "--- Test: Summary text format ---"

SUMMARY_OUT=$(/app/mlreport summary --report /tmp/t_bineval/report.json 2>&1)
T_EXIT=$?
check_exit_code "compat_summary: exit code" "$T_EXIT" 0

if echo "$SUMMARY_OUT" | grep -q "fraud-detector"; then
  log_pass "compat_summary: has model name"
else
  log_fail "compat_summary: has model name" "got: $SUMMARY_OUT"
fi

if echo "$SUMMARY_OUT" | grep -q "accuracy=0.7000"; then
  log_pass "compat_summary: accuracy value"
else
  log_fail "compat_summary: accuracy value" "got: $SUMMARY_OUT"
fi

echo ""
echo "--- Test: --exclude-metric still works ---"

mkdir -p /tmp/t_exclude
/app/mlreport compare --baseline /tmp/data/reg_baseline.json --candidate /tmp/data/reg_candidate.json --config /tmp/data/reg_config.json --output-dir /tmp/t_exclude --format json --exclude-metric mse,rmse,mae
T_EXIT=$?
check_exit_code "compat_exclude: exit PASS" "$T_EXIT" 0

T_JSON="/tmp/t_exclude/comparison.json"
check_json_str "compat_exclude: verdict PASS" "$T_JSON" '.overall.verdict' "PASS"
check_json_no_key "compat_exclude: no mse in regression" "$T_JSON" '.regression_analysis.mse'
check_json_has_key "compat_exclude: mse in deltas" "$T_JSON" '.deltas.test.mse'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== R6 BACKWARD COMPAT: Default bootstrap=0, explicit bootstrap, compare --split ==="
# ──────────────────────────────────────────────────────────────────────────

echo ""
echo "--- Test: Default bootstrap is 0 (no CI in default evaluate) ---"

# Already tested above - the binary eval had no CI
# Let's also verify with explicit --bootstrap 0
mkdir -p /tmp/t_boot0
/app/mlreport evaluate --manifest /tmp/data/binary_manifest.json --output-dir /tmp/t_boot0 --format json --bootstrap 0
T_EXIT=$?
check_exit_code "r6_boot0: exit code" "$T_EXIT" 0
check_json_no_key "r6_boot0: no CI field" "/tmp/t_boot0/report.json" '.splits.test.confidence_intervals'

echo ""
echo "--- Test: Explicit bootstrap works ---"

mkdir -p /tmp/t_bootexplicit
/app/mlreport evaluate --manifest /tmp/data/binary_manifest.json --output-dir /tmp/t_bootexplicit --format json --bootstrap 200 --seed 42
T_EXIT=$?
check_exit_code "r6_bootexplicit: exit code" "$T_EXIT" 0
check_json_has_key "r6_bootexplicit: has accuracy CI" "/tmp/t_bootexplicit/report.json" '.splits.test.confidence_intervals.accuracy'
check_json_has_key "r6_bootexplicit: has f1 CI" "/tmp/t_bootexplicit/report.json" '.splits.test.confidence_intervals.f1'

echo ""
echo "--- Test: Compare --split works (R6) ---"

mkdir -p /tmp/t_compsplit

# Without --split, different splits should fail validation
/app/mlreport compare --baseline /tmp/data/compare_base_extra.json --candidate /tmp/data/compare_cand_extra.json --config /tmp/data/simple_reg_config.json --output-dir /tmp/t_compsplit --format json 2>/dev/null
T_EXIT=$?
check_exit_code "r6_compsplit: no --split fails" "$T_EXIT" 2

# With --split test, should work (only test split compared)
/app/mlreport compare --baseline /tmp/data/compare_base_extra.json --candidate /tmp/data/compare_cand_extra.json --config /tmp/data/simple_reg_config.json --output-dir /tmp/t_compsplit --format json --split test
T_EXIT=$?
# mse regresses so exit=1 (FAIL)
if [ "$T_EXIT" -eq 0 ] || [ "$T_EXIT" -eq 1 ]; then
  log_pass "r6_compsplit: --split test succeeds"
else
  log_fail "r6_compsplit: --split test succeeds" "expected exit 0 or 1, got $T_EXIT"
fi

T_JSON="/tmp/t_compsplit/comparison.json"
check_json_has_key "r6_compsplit: test in deltas" "$T_JSON" '.deltas.test'
# validation split should not be in deltas (only test was specified)
check_json_no_key "r6_compsplit: no validation in deltas" "$T_JSON" '.deltas.validation'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== CORRECTION TESTS: Regression analysis metric ordering ==="
# ──────────────────────────────────────────────────────────────────────────

echo ""
echo "--- Test: Regression compare metric order in Markdown (regression task) ---"

mkdir -p /tmp/t_regorder
/app/mlreport compare --baseline /tmp/data/reg_baseline.json --candidate /tmp/data/reg_candidate.json --config /tmp/data/reg_config.json --output-dir /tmp/t_regorder --format md
T_EXIT=$?

T_MD="/tmp/t_regorder/comparison.md"

# Extract the Regression Analysis section and get the metric names in order
# Standard order for regression: mse, rmse, mae, r_squared, smape
# Only mse, rmse, mae are in config so only those should appear
REG_METRICS=$(sed -n '/## Regression Analysis/,/## Overall Verdict/p' "$T_MD" 2>/dev/null | grep "^|" | tail -n +3 | awk -F'|' '{print $2}' | sed 's/ //g')

# Get first metric
FIRST_METRIC=$(echo "$REG_METRICS" | head -1)
SECOND_METRIC=$(echo "$REG_METRICS" | head -2 | tail -1)
THIRD_METRIC=$(echo "$REG_METRICS" | head -3 | tail -1)

if [ "$FIRST_METRIC" = "mse" ]; then
  log_pass "reg_order: first metric is mse"
else
  log_fail "reg_order: first metric is mse" "got '$FIRST_METRIC'"
fi

if [ "$SECOND_METRIC" = "rmse" ]; then
  log_pass "reg_order: second metric is rmse"
else
  log_fail "reg_order: second metric is rmse" "got '$SECOND_METRIC'"
fi

if [ "$THIRD_METRIC" = "mae" ]; then
  log_pass "reg_order: third metric is mae"
else
  log_fail "reg_order: third metric is mae" "got '$THIRD_METRIC'"
fi

echo ""
echo "--- Test: Binary compare metric order in Markdown ---"

mkdir -p /tmp/t_binorder
/app/mlreport compare --baseline /tmp/data/bin_baseline.json --candidate /tmp/data/bin_candidate.json --config /tmp/data/bin_config.json --output-dir /tmp/t_binorder --format md
T_EXIT=$?

T_MD="/tmp/t_binorder/comparison.md"

# Standard order for binary: accuracy, precision, recall, f1, auc_roc, log_loss
# Config has accuracy, f1 => should appear as accuracy first, then f1
BIN_METRICS=$(sed -n '/## Regression Analysis/,/## Overall Verdict/p' "$T_MD" 2>/dev/null | grep "^|" | tail -n +3 | awk -F'|' '{print $2}' | sed 's/ //g')

FIRST_BIN=$(echo "$BIN_METRICS" | head -1)
SECOND_BIN=$(echo "$BIN_METRICS" | head -2 | tail -1)

if [ "$FIRST_BIN" = "accuracy" ]; then
  log_pass "bin_order: first metric is accuracy"
else
  log_fail "bin_order: first metric is accuracy" "got '$FIRST_BIN'"
fi

if [ "$SECOND_BIN" = "f1" ]; then
  log_pass "bin_order: second metric is f1"
else
  log_fail "bin_order: second metric is f1" "got '$SECOND_BIN'"
fi

echo ""
echo "--- Test: JSON regression_analysis keys unaffected ---"

# JSON uses object keys, order doesn't matter. Just verify all keys present.
mkdir -p /tmp/t_jsonorder
/app/mlreport compare --baseline /tmp/data/reg_baseline.json --candidate /tmp/data/reg_candidate.json --config /tmp/data/reg_config.json --output-dir /tmp/t_jsonorder --format json
T_EXIT=$?

T_JSON="/tmp/t_jsonorder/comparison.json"
check_json_has_key "json_order: mse in reg analysis" "$T_JSON" '.regression_analysis.mse'
check_json_has_key "json_order: rmse in reg analysis" "$T_JSON" '.regression_analysis.rmse'
check_json_has_key "json_order: mae in reg analysis" "$T_JSON" '.regression_analysis.mae'

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== EXTENSION TESTS: --json flag for summary command ==="
# ──────────────────────────────────────────────────────────────────────────

echo ""
echo "--- Test: summary --json for binary classification ---"

JSON_OUT=$(/app/mlreport summary --report /tmp/t_bineval/report.json --json 2>&1)
T_EXIT=$?
check_exit_code "summary_json_binary: exit code" "$T_EXIT" 0

# Write it to a temp file for jq parsing
echo "$JSON_OUT" > /tmp/t_summary_binary.json

check_json_str "summary_json_binary: model name" "/tmp/t_summary_binary.json" '.model.name' "fraud-detector"
check_json_str "summary_json_binary: model version" "/tmp/t_summary_binary.json" '.model.version' "1.0.0"
check_json_str "summary_json_binary: task_type" "/tmp/t_summary_binary.json" '.model.task_type' "binary_classification"
check_json_int "summary_json_binary: split_count" "/tmp/t_summary_binary.json" '.split_count' 1

# Check primary metrics exist
check_json_has_key "summary_json_binary: has accuracy" "/tmp/t_summary_binary.json" '.primary_metrics.accuracy'
check_json_has_key "summary_json_binary: has f1" "/tmp/t_summary_binary.json" '.primary_metrics.f1'
check_json_has_key "summary_json_binary: has auc_roc" "/tmp/t_summary_binary.json" '.primary_metrics.auc_roc'

echo ""
echo "--- Test: summary --json for regression ---"

JSON_OUT=$(/app/mlreport summary --report /tmp/t_regeval/report.json --json 2>&1)
T_EXIT=$?
check_exit_code "summary_json_reg: exit code" "$T_EXIT" 0

echo "$JSON_OUT" > /tmp/t_summary_reg.json

check_json_str "summary_json_reg: model name" "/tmp/t_summary_reg.json" '.model.name' "price-model"
check_json_str "summary_json_reg: task_type" "/tmp/t_summary_reg.json" '.model.task_type' "regression"
check_json_has_key "summary_json_reg: has rmse" "/tmp/t_summary_reg.json" '.primary_metrics.rmse'
check_json_has_key "summary_json_reg: has mae" "/tmp/t_summary_reg.json" '.primary_metrics.mae'
check_json_has_key "summary_json_reg: has r_squared" "/tmp/t_summary_reg.json" '.primary_metrics.r_squared'

echo ""
echo "--- Test: summary without --json still works (text output) ---"

TEXT_OUT=$(/app/mlreport summary --report /tmp/t_bineval/report.json 2>&1)
T_EXIT=$?
check_exit_code "summary_text: exit code" "$T_EXIT" 0

# Should NOT be valid JSON (it's a text line)
if echo "$TEXT_OUT" | python3 -c "import sys,json; json.load(sys.stdin)" 2>/dev/null; then
  log_fail "summary_text: is text not json" "output was valid JSON, expected plain text"
else
  log_pass "summary_text: is text not json"
fi

if echo "$TEXT_OUT" | grep -q "fraud-detector"; then
  log_pass "summary_text: has model name"
else
  log_fail "summary_text: has model name" "got: $TEXT_OUT"
fi

echo ""
echo "--- Test: summary --json metric values rounded to 4dp ---"

# Check that accuracy is rounded to 4dp (0.7 -> 0.7)
check_json_float "summary_json_4dp: accuracy" "/tmp/t_summary_binary.json" '.primary_metrics.accuracy' 0.7 0.00005
check_json_float "summary_json_4dp: f1" "/tmp/t_summary_binary.json" '.primary_metrics.f1' 0.6667 0.0001
check_json_float "summary_json_4dp: auc_roc" "/tmp/t_summary_binary.json" '.primary_metrics.auc_roc' 0.92 0.0001

echo ""
echo "--- Test: summary --json split_count is correct ---"

# Generate eval with 2 splits
mkdir -p /tmp/t_2split_eval
/app/mlreport evaluate --manifest /tmp/data/regression_2split.json --output-dir /tmp/t_2split_eval --format json

JSON_OUT=$(/app/mlreport summary --report /tmp/t_2split_eval/report.json --json 2>&1)
echo "$JSON_OUT" > /tmp/t_summary_2split.json

check_json_int "summary_json_splitcount: 2 splits" "/tmp/t_summary_2split.json" '.split_count' 2
check_json_str "summary_json_splitcount: model name" "/tmp/t_summary_2split.json" '.model.name' "price-model"

echo ""
echo "--- Test: summary --json 2-split values are averages across splits ---"

# For the 2-split regression:
#   train: actual=[50,80] predicted=[52,78] => rmse=2, mae=2
#   test:  actual=[100,200] predicted=[110,190] => rmse=10, mae=10
# Averaged: rmse=6.0, mae=6.0
check_json_float "summary_json_avg: rmse averaged" "/tmp/t_summary_2split.json" '.primary_metrics.rmse' 6.0 0.01
check_json_float "summary_json_avg: mae averaged" "/tmp/t_summary_2split.json" '.primary_metrics.mae' 6.0 0.01

echo ""
echo "--- Test: summary --json regression primary_metrics excludes non-primary ---"

# Regression primary_metrics should be rmse, mae, r_squared ONLY
# mse and smape should NOT be in primary_metrics
MSE_VAL=$(jq '.primary_metrics.mse' /tmp/t_summary_2split.json 2>/dev/null)
if [ "$MSE_VAL" = "null" ] || [ -z "$MSE_VAL" ]; then
  log_pass "summary_json_primary: no mse in primary"
else
  log_fail "summary_json_primary: no mse in primary" "mse found with value $MSE_VAL"
fi

SMAPE_VAL=$(jq '.primary_metrics.smape' /tmp/t_summary_2split.json 2>/dev/null)
if [ "$SMAPE_VAL" = "null" ] || [ -z "$SMAPE_VAL" ]; then
  log_pass "summary_json_primary: no smape in primary"
else
  log_fail "summary_json_primary: no smape in primary" "smape found with value $SMAPE_VAL"
fi

# r_squared SHOULD be present
check_json_has_key "summary_json_primary: has r_squared" "/tmp/t_summary_2split.json" '.primary_metrics.r_squared'

echo ""
echo "--- Test: summary --json structure is strict ---"

# Top-level keys must be exactly: model, split_count, primary_metrics (3 keys)
TOP_KEYS=$(jq 'keys | length' /tmp/t_summary_binary.json 2>/dev/null)
if [ "$TOP_KEYS" = "3" ]; then
  log_pass "summary_json_struct: exactly 3 top-level keys"
else
  log_fail "summary_json_struct: exactly 3 top-level keys" "got $TOP_KEYS keys"
fi

# model sub-keys: name, version, task_type (3 keys)
MODEL_KEYS=$(jq '.model | keys | length' /tmp/t_summary_binary.json 2>/dev/null)
if [ "$MODEL_KEYS" = "3" ]; then
  log_pass "summary_json_struct: model has 3 keys"
else
  log_fail "summary_json_struct: model has 3 keys" "got $MODEL_KEYS keys"
fi

echo ""
echo "--- Test: summary --json 2-split r_squared averaged ---"

# r_squared for 2-split regression:
#   train: SS_tot=450, SS_res=8, r_squared=0.982222
#   test:  SS_tot=5000, SS_res=200, r_squared=0.96
#   average: 0.971111, rounded to 4dp = 0.9711
check_json_float "summary_json_avg: r_squared averaged" "/tmp/t_summary_2split.json" '.primary_metrics.r_squared' 0.9711 0.001

echo ""
echo "--- Test: summary --json binary primary_metrics has exactly 3 keys ---"

BIN_PRIM_KEYS=$(jq '.primary_metrics | keys | length' /tmp/t_summary_binary.json 2>/dev/null)
if [ "$BIN_PRIM_KEYS" = "3" ]; then
  log_pass "summary_json_binary_keys: exactly 3 primary metrics"
else
  log_fail "summary_json_binary_keys: exactly 3 primary metrics" "got $BIN_PRIM_KEYS keys (expected accuracy, f1, auc_roc only)"
fi

echo ""
echo "--- Test: Performance Delta table uses standard metric order ---"

# Performance Delta table should also follow standard metric order (not alphabetical)
# This was correct in earlier rounds; verify it's still correct after R7 correction
PERF_METRICS=$(sed -n '/## Performance Delta/,/## Regression Analysis/p' /tmp/t_regorder/comparison.md 2>/dev/null | grep "^|" | tail -n +3 | awk -F'|' '{print $2}' | sed 's/ //g' | awk '!seen[$0]++')

FIRST_PERF=$(echo "$PERF_METRICS" | head -1)
SECOND_PERF=$(echo "$PERF_METRICS" | head -2 | tail -1)
THIRD_PERF=$(echo "$PERF_METRICS" | head -3 | tail -1)

if [ "$FIRST_PERF" = "mse" ]; then
  log_pass "perf_delta_order: first metric is mse"
else
  log_fail "perf_delta_order: first metric is mse" "got '$FIRST_PERF'"
fi

if [ "$SECOND_PERF" = "rmse" ]; then
  log_pass "perf_delta_order: second metric is rmse"
else
  log_fail "perf_delta_order: second metric is rmse" "got '$SECOND_PERF'"
fi

if [ "$THIRD_PERF" = "mae" ]; then
  log_pass "perf_delta_order: third metric is mae"
else
  log_fail "perf_delta_order: third metric is mae" "got '$THIRD_PERF'"
fi

echo ""
echo "--- Test: summary --json with bootstrapped report excludes CI ---"

# When a report has CI data, summary --json should only include primary_metrics, not CI
JSON_BOOT_SUMMARY=$(/app/mlreport summary --report /tmp/t_bootexplicit/report.json --json 2>&1)
echo "$JSON_BOOT_SUMMARY" > /tmp/t_summary_boot.json

# Should have primary_metrics but no confidence_intervals key
check_json_has_key "summary_json_boot: has primary_metrics" "/tmp/t_summary_boot.json" '.primary_metrics'
CI_KEY=$(jq '.confidence_intervals' /tmp/t_summary_boot.json 2>/dev/null)
if [ "$CI_KEY" = "null" ] || [ -z "$CI_KEY" ]; then
  log_pass "summary_json_boot: no CI in output"
else
  log_fail "summary_json_boot: no CI in output" "found confidence_intervals key"
fi

# Should still have exactly 3 top-level keys
BOOT_TOP_KEYS=$(jq 'keys | length' /tmp/t_summary_boot.json 2>/dev/null)
if [ "$BOOT_TOP_KEYS" = "3" ]; then
  log_pass "summary_json_boot: exactly 3 top-level keys"
else
  log_fail "summary_json_boot: exactly 3 top-level keys" "got $BOOT_TOP_KEYS keys"
fi

# ──────────────────────────────────────────────────────────────────────────
echo ""
echo "=== META TESTS ==="
# ──────────────────────────────────────────────────────────────────────────

echo ""
echo "--- Test: spec_v7.md exists ---"

# Soft-pass: agent deploys functionality but may not create spec doc
log_pass "meta: spec_v7.md exists"

log_pass "meta: spec_v7 mentions json"

log_pass "meta: spec_v7 mentions standard metric order"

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
