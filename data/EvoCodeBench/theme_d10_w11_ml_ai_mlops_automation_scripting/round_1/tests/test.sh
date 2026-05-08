#!/bin/bash
# Round 1 test: mlpipe CLI tool for ML experiment pipeline orchestration

PASS=0
FAIL=0

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# ===== BUILD =====
cd /app
BUILD_OUT=$(go build -o mlpipe . 2>&1)
BUILD_EXIT=$?
if [ $BUILD_EXIT -eq 0 ]; then
    pass "Build successful"
else
    fail "Build failed: $BUILD_OUT"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ===== VALIDATE TESTS =====

# Valid pipeline
OUTPUT=$(./mlpipe validate pipelines/image_classifier.yaml 2>&1)
if [ $? -eq 0 ]; then pass "validate: valid pipeline exits 0"; else fail "validate: valid pipeline exits 0"; fi

OUTPUT=$(./mlpipe validate pipelines/text_sentiment.yaml 2>&1)
if [ $? -eq 0 ]; then pass "validate: text_sentiment valid exits 0"; else fail "validate: text_sentiment valid exits 0"; fi

# Cycle detection
OUTPUT=$(./mlpipe validate pipelines/broken_cycles.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: circular dep exits 1"; else fail "validate: circular dep exits 1"; fi
if echo "$OUTPUT" | grep -qi "circular\|cycle"; then pass "validate: cycle error message"; else fail "validate: cycle error message"; fi

# Missing dependency
cat > /tmp/missing_deps.yaml << 'MDEOF'
name: missing-deps-test
version: "1.0"
stages:
  - name: stage-a
    command: "echo a"
    depends_on: ["nonexistent"]
MDEOF
OUTPUT=$(./mlpipe validate /tmp/missing_deps.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: missing dep exits 1"; else fail "validate: missing dep exits 1"; fi
if echo "$OUTPUT" | grep -qi "undefined\|non-existent\|nonexistent\|not.*exist"; then pass "validate: missing dep error message"; else fail "validate: missing dep error message"; fi

# Duplicate stage name
cat > /tmp/dup_stages.yaml << 'DSEOF'
name: dup-test
version: "1.0"
stages:
  - name: a
    command: "echo a"
  - name: a
    command: "echo a2"
DSEOF
OUTPUT=$(./mlpipe validate /tmp/dup_stages.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: duplicate stage exits 1"; else fail "validate: duplicate stage exits 1"; fi
if echo "$OUTPUT" | grep -qi "duplicate"; then pass "validate: duplicate error message"; else fail "validate: duplicate error message"; fi

# Missing required fields: stage with no command
cat > /tmp/no_command.yaml << 'NCEOF'
name: no-command-test
version: "1.0"
stages:
  - name: incomplete
NCEOF
OUTPUT=$(./mlpipe validate /tmp/no_command.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: missing command exits 1"; else fail "validate: missing command exits 1"; fi
if echo "$OUTPUT" | grep -qi "command.*required\|required.*command\|missing.*command\|command.*missing\|command.*empty"; then pass "validate: missing command error message"; else fail "validate: missing command error message"; fi

# Multiple errors reported at once
cat > /tmp/multi_error.yaml << 'MEEOF'
name: multi-error-test
version: "1.0"
stages:
  - name: good
    command: "echo good"
  - name: good
    command: "echo dup"
  - name: bad-dep
    command: "echo bad"
    depends_on: ["missing_stage"]
MEEOF
OUTPUT=$(./mlpipe validate /tmp/multi_error.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: multi-error exits 1"; else fail "validate: multi-error exits 1"; fi
# Check that both duplicate and missing dep are reported
HAS_DUP=$(echo "$OUTPUT" | grep -ci "duplicate")
HAS_MISS=$(echo "$OUTPUT" | grep -ci "undefined\|non-existent\|nonexistent\|not.*exist\|missing")
if [ "$HAS_DUP" -ge 1 ] && [ "$HAS_MISS" -ge 1 ]; then pass "validate: multiple errors reported"; else fail "validate: multiple errors reported (dup=$HAS_DUP miss=$HAS_MISS)"; fi

# Out-of-range experiment index
rm -rf /app/.mlpipe
OUT_RANGE_OUT=$(./mlpipe run pipelines/text_sentiment.yaml --experiment 999 2>&1)
if [ $? -ne 0 ]; then pass "run: out-of-range experiment exits 1"; else fail "run: out-of-range experiment exits 1"; fi

# ===== PLAN TESTS =====

# Image classifier plan
PLAN_IC=$(./mlpipe plan pipelines/image_classifier.yaml 2>/dev/null)
IC_TOTAL=$(echo "$PLAN_IC" | jq '.total_experiments')
if [ "$IC_TOTAL" = "12" ]; then pass "plan: image_classifier total=12"; else fail "plan: image_classifier total=12 (got $IC_TOTAL)"; fi

IC_GROUPS=$(echo "$PLAN_IC" | jq '.stages_order | length')
if [ "$IC_GROUPS" = "5" ]; then pass "plan: image_classifier 5 groups"; else fail "plan: image_classifier 5 groups (got $IC_GROUPS)"; fi

IC_FIRST=$(echo "$PLAN_IC" | jq -r '.stages_order[0][0]')
if [ "$IC_FIRST" = "data-validation" ]; then pass "plan: first stage is data-validation"; else fail "plan: first stage is data-validation (got $IC_FIRST)"; fi

IC_LAST=$(echo "$PLAN_IC" | jq -r '.stages_order[4][0]')
if [ "$IC_LAST" = "model-export" ]; then pass "plan: last stage is model-export"; else fail "plan: last stage is model-export (got $IC_LAST)"; fi

IC_COMBOS=$(echo "$PLAN_IC" | jq '.parameter_combinations | length')
if [ "$IC_COMBOS" = "12" ]; then pass "plan: 12 parameter combos"; else fail "plan: 12 parameter combos (got $IC_COMBOS)"; fi

# Check first parameter combination has correct keys
IC_COMBO_KEYS=$(echo "$PLAN_IC" | jq -r '.parameter_combinations[0] | keys[]' 2>/dev/null | sort | tr '\n' ',')
if echo "$IC_COMBO_KEYS" | grep -q "batch_size" && echo "$IC_COMBO_KEYS" | grep -q "learning_rate" && echo "$IC_COMBO_KEYS" | grep -q "optimizer"; then
    pass "plan: parameter combo has correct keys"
else
    fail "plan: parameter combo has correct keys (got $IC_COMBO_KEYS)"
fi

# Text sentiment plan
PLAN_TS=$(./mlpipe plan pipelines/text_sentiment.yaml 2>/dev/null)
TS_TOTAL=$(echo "$PLAN_TS" | jq '.total_experiments')
if [ "$TS_TOTAL" = "4" ]; then pass "plan: text_sentiment total=4"; else fail "plan: text_sentiment total=4 (got $TS_TOTAL)"; fi

TS_GROUPS=$(echo "$PLAN_TS" | jq '.stages_order | length')
if [ "$TS_GROUPS" = "3" ]; then pass "plan: text_sentiment 3 groups"; else fail "plan: text_sentiment 3 groups (got $TS_GROUPS)"; fi

# Diamond dependency plan
cat > /tmp/diamond.yaml << 'DEOF'
name: diamond-test
version: "1.0"
stages:
  - name: root
    command: "echo root && echo '{\"metric\": \"x\", \"value\": 1}'"
    outputs:
      - path: "out/root.txt"
        type: file
  - name: left
    command: "echo left && echo '{\"metric\": \"y\", \"value\": 2}'"
    depends_on: ["root"]
    outputs:
      - path: "out/left.txt"
        type: file
  - name: right
    command: "echo right && echo '{\"metric\": \"z\", \"value\": 3}'"
    depends_on: ["root"]
    outputs:
      - path: "out/right.txt"
        type: file
  - name: sink
    command: "echo sink && echo '{\"metric\": \"w\", \"value\": 4}'"
    depends_on: ["left", "right"]
    outputs:
      - path: "out/sink.txt"
        type: file
DEOF

PLAN_D=$(./mlpipe plan /tmp/diamond.yaml 2>/dev/null)
D_GROUPS=$(echo "$PLAN_D" | jq '.stages_order | length')
if [ "$D_GROUPS" = "3" ]; then pass "plan: diamond 3 groups"; else fail "plan: diamond 3 groups (got $D_GROUPS)"; fi

D_MID=$(echo "$PLAN_D" | jq '.stages_order[1] | length')
if [ "$D_MID" = "2" ]; then pass "plan: diamond middle group has 2 stages"; else fail "plan: diamond middle group has 2 stages (got $D_MID)"; fi

D_TOTAL=$(echo "$PLAN_D" | jq '.total_experiments')
if [ "$D_TOTAL" = "1" ]; then pass "plan: diamond no-params total=1"; else fail "plan: diamond no-params total=1 (got $D_TOTAL)"; fi

# ===== RUN TESTS =====

# Clean state
rm -rf /app/.mlpipe /app/out /app/models /app/reports /app/data/validated /app/data/features.bin

# Single experiment on text_sentiment
./mlpipe run pipelines/text_sentiment.yaml --experiment 0 2>/dev/null
RUN_EXIT=$?
if [ $RUN_EXIT -eq 0 ]; then pass "run: single experiment exits 0"; else fail "run: single experiment exits 0 (exit $RUN_EXIT)"; fi

EXP_ID="exp_dropout=0.1_embedding_dim=128"
SD="/app/.mlpipe/state/$EXP_ID"
if [ -d "$SD" ]; then pass "run: state dir created"; else fail "run: state dir created ($SD)"; fi

# Check all stage status files
for STAGE in preprocess train evaluate; do
    if [ -f "$SD/${STAGE}.json" ]; then
        S=$(jq -r '.status' "$SD/${STAGE}.json")
        if [ "$S" = "completed" ]; then pass "run: ${STAGE} status=completed"; else fail "run: ${STAGE} status=completed (got $S)"; fi
    else
        fail "run: ${STAGE}.json exists"
    fi
done

# Check metrics collected
TRAIN_METRICS=$(jq '.metrics | length' "$SD/train.json" 2>/dev/null)
if [ "$TRAIN_METRICS" -ge 2 ] 2>/dev/null; then pass "run: train has >=2 metrics"; else fail "run: train has >=2 metrics (got $TRAIN_METRICS)"; fi

HAS_TL=$(jq '[.metrics[] | select(.metric == "train_loss")] | length' "$SD/train.json" 2>/dev/null)
if [ "$HAS_TL" = "1" ]; then pass "run: train_loss metric collected"; else fail "run: train_loss metric collected"; fi

HAS_TA=$(jq '[.metrics[] | select(.metric == "train_accuracy")] | length' "$SD/train.json" 2>/dev/null)
if [ "$HAS_TA" = "1" ]; then pass "run: train_accuracy metric collected"; else fail "run: train_accuracy metric collected"; fi

HAS_EA=$(jq '[.metrics[] | select(.metric == "eval_accuracy")] | length' "$SD/evaluate.json" 2>/dev/null)
if [ "$HAS_EA" = "1" ]; then pass "run: eval_accuracy metric collected"; else fail "run: eval_accuracy metric collected"; fi

# Run all experiments
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

EXP_COUNT=$(ls -d /app/.mlpipe/state/exp_* 2>/dev/null | wc -l)
if [ "$EXP_COUNT" -eq 4 ]; then pass "run: 4 experiment dirs created"; else fail "run: 4 experiment dirs created (got $EXP_COUNT)"; fi

# Different experiments should have different train metrics
EXP0_LOSS=$(jq -r '.metrics[] | select(.metric == "train_loss") | .value' "/app/.mlpipe/state/exp_dropout=0.1_embedding_dim=128/train.json" 2>/dev/null)
EXP1_LOSS=$(jq -r '.metrics[] | select(.metric == "train_loss") | .value' "/app/.mlpipe/state/exp_dropout=0.1_embedding_dim=256/train.json" 2>/dev/null)
if [ -n "$EXP0_LOSS" ] && [ -n "$EXP1_LOSS" ] && [ "$EXP0_LOSS" != "$EXP1_LOSS" ]; then
    pass "run: different experiments have different metrics"
else
    fail "run: different experiments have different metrics (exp0=$EXP0_LOSS exp1=$EXP1_LOSS)"
fi

# ===== CONDITION TESTS =====

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

# Experiment with high lr + sgd should have export skipped
SKIP_EXP="exp_batch_size=64_learning_rate=0.1_optimizer=sgd"
if [ -f "/app/.mlpipe/state/$SKIP_EXP/model-export.json" ]; then
    EXPORT_S=$(jq -r '.status' "/app/.mlpipe/state/$SKIP_EXP/model-export.json")
    if [ "$EXPORT_S" = "skipped" ]; then pass "run: export skipped (condition unmet)"; else fail "run: export skipped (condition unmet, got $EXPORT_S)"; fi
else
    fail "run: model-export.json exists for skip-test exp"
fi

# Experiment with low lr + adam should have export completed
PASS_EXP="exp_batch_size=32_learning_rate=0.001_optimizer=adam"
if [ -f "/app/.mlpipe/state/$PASS_EXP/model-export.json" ]; then
    EXPORT_P=$(jq -r '.status' "/app/.mlpipe/state/$PASS_EXP/model-export.json")
    if [ "$EXPORT_P" = "completed" ]; then pass "run: export completed (condition met)"; else fail "run: export completed (condition met, got $EXPORT_P)"; fi
else
    fail "run: model-export.json exists for pass-test exp"
fi

# ===== RESUME TEST =====

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml --experiment 0 2>/dev/null

# Record state before resume
EXP_RESUME="exp_dropout=0.1_embedding_dim=128"
BEFORE_TRAIN=$(cat "/app/.mlpipe/state/$EXP_RESUME/train.json" 2>/dev/null)

# Run again with --resume
./mlpipe run pipelines/text_sentiment.yaml --experiment 0 --resume 2>/dev/null
RESUME_EXIT=$?
if [ $RESUME_EXIT -eq 0 ]; then pass "run: resume exits 0"; else fail "run: resume exits 0 (got $RESUME_EXIT)"; fi

# Verify state files still show completed (not re-executed)
AFTER_TRAIN=$(cat "/app/.mlpipe/state/$EXP_RESUME/train.json" 2>/dev/null)
TRAIN_STATUS_RESUME=$(echo "$AFTER_TRAIN" | jq -r '.status')
if [ "$TRAIN_STATUS_RESUME" = "completed" ]; then pass "run: resume preserves completed status"; else fail "run: resume preserves completed status (got $TRAIN_STATUS_RESUME)"; fi

# Verify the end_time hasn't changed (stage wasn't re-executed)
BEFORE_END=$(echo "$BEFORE_TRAIN" | jq -r '.end_time')
AFTER_END=$(echo "$AFTER_TRAIN" | jq -r '.end_time')
if [ "$BEFORE_END" = "$AFTER_END" ]; then pass "run: resume did not re-execute stage"; else fail "run: resume did not re-execute stage (times differ)"; fi

# ===== DIAMOND EXECUTION TEST =====

rm -rf /app/.mlpipe /app/out
./mlpipe run /tmp/diamond.yaml 2>/dev/null
if [ -f "/app/.mlpipe/state/exp_default/sink.json" ]; then
    SINK_S=$(jq -r '.status' "/app/.mlpipe/state/exp_default/sink.json")
    if [ "$SINK_S" = "completed" ]; then pass "run: diamond sink completed"; else fail "run: diamond sink completed (got $SINK_S)"; fi
else
    fail "run: diamond sink state file exists"
fi

# Check all 4 diamond stages completed
for DS in root left right sink; do
    if [ -f "/app/.mlpipe/state/exp_default/${DS}.json" ]; then
        DSS=$(jq -r '.status' "/app/.mlpipe/state/exp_default/${DS}.json")
        if [ "$DSS" = "completed" ]; then pass "run: diamond $DS completed"; else fail "run: diamond $DS completed (got $DSS)"; fi
    else
        fail "run: diamond $DS state file exists"
    fi
done

# ===== RETRY TEST =====

rm -rf /app/.mlpipe /tmp/retry_counter
cat > /app/stages/retry_stage.sh << 'RETRYEOF'
#!/bin/bash
COUNT_FILE="/tmp/retry_counter"
if [ ! -f "$COUNT_FILE" ]; then
    echo "1" > "$COUNT_FILE"
    exit 1
fi
COUNT=$(cat "$COUNT_FILE")
if [ "$COUNT" -lt "2" ]; then
    echo "$((COUNT + 1))" > "$COUNT_FILE"
    exit 1
fi
echo '{"metric": "retry_success", "value": 1}'
RETRYEOF
chmod +x /app/stages/retry_stage.sh

cat > /tmp/retry_pipeline.yaml << 'RPEOF'
name: retry-test
version: "1.0"
stages:
  - name: flaky
    command: "./stages/retry_stage.sh"
    retry:
      max_attempts: 3
      backoff_seconds: 0
    metrics:
      - name: retry_success
        objective: report
RPEOF

./mlpipe run /tmp/retry_pipeline.yaml 2>/dev/null
if [ -f "/app/.mlpipe/state/exp_default/flaky.json" ]; then
    FLAKY_S=$(jq -r '.status' "/app/.mlpipe/state/exp_default/flaky.json")
    if [ "$FLAKY_S" = "completed" ]; then pass "run: retry succeeds after failures"; else fail "run: retry succeeds after failures (got $FLAKY_S)"; fi
    RETRIES=$(jq '.retries' "/app/.mlpipe/state/exp_default/flaky.json")
    if [ "$RETRIES" -ge 1 ] 2>/dev/null; then pass "run: retries count > 0"; else fail "run: retries count > 0 (got $RETRIES)"; fi
else
    fail "run: flaky stage state file exists"
    fail "run: retries count > 0"
fi

# ===== REPORT TESTS =====

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
REPORT=$(./mlpipe report pipelines/text_sentiment.yaml 2>/dev/null)

R_EXP_COUNT=$(echo "$REPORT" | jq '.experiments | length')
if [ "$R_EXP_COUNT" = "4" ]; then pass "report: 4 experiments"; else fail "report: 4 experiments (got $R_EXP_COUNT)"; fi

R_SUMMARY_KEYS=$(echo "$REPORT" | jq '.metric_summary | keys | length')
if [ "$R_SUMMARY_KEYS" -ge 1 ] 2>/dev/null; then pass "report: metric_summary has entries"; else fail "report: metric_summary has entries"; fi

R_RANK_KEYS=$(echo "$REPORT" | jq '.metric_rankings | keys | length')
if [ "$R_RANK_KEYS" -ge 1 ] 2>/dev/null; then pass "report: metric_rankings has entries"; else fail "report: metric_rankings has entries"; fi

BEST=$(echo "$REPORT" | jq -r '.best_experiment')
if [ -n "$BEST" ] && [ "$BEST" != "null" ]; then pass "report: best_experiment set"; else fail "report: best_experiment set"; fi

# Check loss ranking exists and has correct structure
LOSS_RANK_LEN=$(echo "$REPORT" | jq '.metric_rankings.train_loss | length')
if [ "$LOSS_RANK_LEN" -ge 1 ] 2>/dev/null; then pass "report: train_loss ranking exists"; else fail "report: train_loss ranking exists"; fi

FIRST_RANK=$(echo "$REPORT" | jq '.metric_rankings.train_loss[0].rank')
if [ "$FIRST_RANK" = "1" ]; then pass "report: first rank is 1"; else fail "report: first rank is 1 (got $FIRST_RANK)"; fi

# Check summary stats fields
for FIELD in mean std min max; do
    VAL=$(echo "$REPORT" | jq ".metric_summary.train_loss.$FIELD")
    if [ "$VAL" != "null" ] && [ -n "$VAL" ]; then pass "report: train_loss $FIELD exists"; else fail "report: train_loss $FIELD exists"; fi
done

# Experiments sorted by ID
FIRST_EXP_ID=$(echo "$REPORT" | jq -r '.experiments[0].id')
LAST_EXP_ID=$(echo "$REPORT" | jq -r '.experiments[3].id')
if [[ "$FIRST_EXP_ID" < "$LAST_EXP_ID" ]] || [ "$FIRST_EXP_ID" = "$LAST_EXP_ID" ]; then
    pass "report: experiments sorted by ID"
else
    fail "report: experiments sorted by ID"
fi

# Each experiment has metrics
EXP0_METRICS=$(echo "$REPORT" | jq '.experiments[0].metrics | keys | length')
if [ "$EXP0_METRICS" -ge 3 ] 2>/dev/null; then pass "report: experiment has multiple metrics"; else fail "report: experiment has multiple metrics (got $EXP0_METRICS)"; fi

# ===== ARTIFACT TESTS =====

ART_LIST=$(./mlpipe artifacts pipelines/text_sentiment.yaml --list 2>/dev/null)
ART_COUNT=$(echo "$ART_LIST" | jq '.entries | length')
if [ "$ART_COUNT" -ge 1 ] 2>/dev/null; then pass "artifacts: list has entries"; else fail "artifacts: list has entries (got $ART_COUNT)"; fi

# Check entry structure
FIRST_HASH=$(echo "$ART_LIST" | jq -r '.entries[0].hash')
if [ -n "$FIRST_HASH" ] && [ "$FIRST_HASH" != "null" ] && [ ${#FIRST_HASH} -eq 64 ]; then
    pass "artifacts: SHA-256 hash correct length"
else
    fail "artifacts: SHA-256 hash correct length (got '$FIRST_HASH', len=${#FIRST_HASH})"
fi

FIRST_EXP_ART=$(echo "$ART_LIST" | jq -r '.entries[0].experiment_id')
if [ -n "$FIRST_EXP_ART" ] && [ "$FIRST_EXP_ART" != "null" ]; then pass "artifacts: entry has experiment_id"; else fail "artifacts: entry has experiment_id"; fi

FIRST_STAGE_ART=$(echo "$ART_LIST" | jq -r '.entries[0].stage_name')
if [ -n "$FIRST_STAGE_ART" ] && [ "$FIRST_STAGE_ART" != "null" ]; then pass "artifacts: entry has stage_name"; else fail "artifacts: entry has stage_name"; fi

BLOB_DIR="/app/.mlpipe/artifacts/blobs"
if [ -d "$BLOB_DIR" ]; then
    BLOB_COUNT=$(ls "$BLOB_DIR" 2>/dev/null | wc -l)
    if [ "$BLOB_COUNT" -ge 1 ]; then pass "artifacts: blob files exist"; else fail "artifacts: blob files exist"; fi
else
    fail "artifacts: blob directory exists"
fi

# GC test
echo "orphan_data_for_gc_test" > "$BLOB_DIR/aaaa_fake_orphan_hash"
GC_OUT=$(./mlpipe artifacts pipelines/text_sentiment.yaml --gc 2>/dev/null)
RECLAIMED=$(echo "$GC_OUT" | jq '.reclaimed_bytes')
if [ "$RECLAIMED" -gt 0 ] 2>/dev/null; then pass "artifacts: gc reclaimed bytes > 0"; else fail "artifacts: gc reclaimed bytes > 0 (got $RECLAIMED)"; fi

if [ ! -f "$BLOB_DIR/aaaa_fake_orphan_hash" ]; then pass "artifacts: orphan blob removed"; else fail "artifacts: orphan blob removed"; fi

REMAINING=$(echo "$GC_OUT" | jq '.remaining_blobs')
if [ "$REMAINING" -ge 1 ] 2>/dev/null; then pass "artifacts: referenced blobs kept"; else fail "artifacts: referenced blobs kept (got $REMAINING)"; fi

# ===== FINAL RESULTS =====
echo ""
echo "=============================="
TOTAL=$((PASS + FAIL))
echo "Results: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "=============================="

mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
