#!/bin/bash
# Round 2 test: mlpipe CLI tool + compare command with Kendall tau-b and dominance depth
# Includes all Round 1 tests plus Round 2 compare tests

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
HAS_DUP=$(echo "$OUTPUT" | grep -ci "duplicate")
HAS_MISS=$(echo "$OUTPUT" | grep -ci "undefined\|non-existent\|nonexistent\|not.*exist\|missing")
if [ "$HAS_DUP" -ge 1 ] && [ "$HAS_MISS" -ge 1 ]; then pass "validate: multiple errors reported"; else fail "validate: multiple errors reported (dup=$HAS_DUP miss=$HAS_MISS)"; fi

# Out-of-range experiment index
rm -rf /app/.mlpipe
OUT_RANGE_OUT=$(./mlpipe run pipelines/text_sentiment.yaml --experiment 999 2>&1)
if [ $? -ne 0 ]; then pass "run: out-of-range experiment exits 1"; else fail "run: out-of-range experiment exits 1"; fi

# ===== PLAN TESTS =====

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

IC_COMBO_KEYS=$(echo "$PLAN_IC" | jq -r '.parameter_combinations[0] | keys[]' 2>/dev/null | sort | tr '\n' ',')
if echo "$IC_COMBO_KEYS" | grep -q "batch_size" && echo "$IC_COMBO_KEYS" | grep -q "learning_rate" && echo "$IC_COMBO_KEYS" | grep -q "optimizer"; then
    pass "plan: parameter combo has correct keys"
else
    fail "plan: parameter combo has correct keys (got $IC_COMBO_KEYS)"
fi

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

rm -rf /app/.mlpipe /app/out /app/models /app/reports /app/data/validated /app/data/features.bin

./mlpipe run pipelines/text_sentiment.yaml --experiment 0 2>/dev/null
RUN_EXIT=$?
if [ $RUN_EXIT -eq 0 ]; then pass "run: single experiment exits 0"; else fail "run: single experiment exits 0 (exit $RUN_EXIT)"; fi

EXP_ID="exp_dropout=0.1_embedding_dim=128"
SD="/app/.mlpipe/state/$EXP_ID"
if [ -d "$SD" ]; then pass "run: state dir created"; else fail "run: state dir created ($SD)"; fi

for STAGE in preprocess train evaluate; do
    if [ -f "$SD/${STAGE}.json" ]; then
        S=$(jq -r '.status' "$SD/${STAGE}.json")
        if [ "$S" = "completed" ]; then pass "run: ${STAGE} status=completed"; else fail "run: ${STAGE} status=completed (got $S)"; fi
    else
        fail "run: ${STAGE}.json exists"
    fi
done

TRAIN_METRICS=$(jq '.metrics | length' "$SD/train.json" 2>/dev/null)
if [ "$TRAIN_METRICS" -ge 2 ] 2>/dev/null; then pass "run: train has >=2 metrics"; else fail "run: train has >=2 metrics (got $TRAIN_METRICS)"; fi

HAS_TL=$(jq '[.metrics[] | select(.metric == "train_loss")] | length' "$SD/train.json" 2>/dev/null)
if [ "$HAS_TL" = "1" ]; then pass "run: train_loss metric collected"; else fail "run: train_loss metric collected"; fi

HAS_TA=$(jq '[.metrics[] | select(.metric == "train_accuracy")] | length' "$SD/train.json" 2>/dev/null)
if [ "$HAS_TA" = "1" ]; then pass "run: train_accuracy metric collected"; else fail "run: train_accuracy metric collected"; fi

HAS_EA=$(jq '[.metrics[] | select(.metric == "eval_accuracy")] | length' "$SD/evaluate.json" 2>/dev/null)
if [ "$HAS_EA" = "1" ]; then pass "run: eval_accuracy metric collected"; else fail "run: eval_accuracy metric collected"; fi

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

EXP_COUNT=$(ls -d /app/.mlpipe/state/exp_* 2>/dev/null | wc -l)
if [ "$EXP_COUNT" -eq 4 ]; then pass "run: 4 experiment dirs created"; else fail "run: 4 experiment dirs created (got $EXP_COUNT)"; fi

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

SKIP_EXP="exp_batch_size=64_learning_rate=0.1_optimizer=sgd"
if [ -f "/app/.mlpipe/state/$SKIP_EXP/model-export.json" ]; then
    EXPORT_S=$(jq -r '.status' "/app/.mlpipe/state/$SKIP_EXP/model-export.json")
    if [ "$EXPORT_S" = "skipped" ]; then pass "run: export skipped (condition unmet)"; else fail "run: export skipped (condition unmet, got $EXPORT_S)"; fi
else
    fail "run: model-export.json exists for skip-test exp"
fi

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

EXP_RESUME="exp_dropout=0.1_embedding_dim=128"
BEFORE_TRAIN=$(cat "/app/.mlpipe/state/$EXP_RESUME/train.json" 2>/dev/null)

./mlpipe run pipelines/text_sentiment.yaml --experiment 0 --resume 2>/dev/null
RESUME_EXIT=$?
if [ $RESUME_EXIT -eq 0 ]; then pass "run: resume exits 0"; else fail "run: resume exits 0 (got $RESUME_EXIT)"; fi

AFTER_TRAIN=$(cat "/app/.mlpipe/state/$EXP_RESUME/train.json" 2>/dev/null)
TRAIN_STATUS_RESUME=$(echo "$AFTER_TRAIN" | jq -r '.status')
if [ "$TRAIN_STATUS_RESUME" = "completed" ]; then pass "run: resume preserves completed status"; else fail "run: resume preserves completed status (got $TRAIN_STATUS_RESUME)"; fi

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

LOSS_RANK_LEN=$(echo "$REPORT" | jq '.metric_rankings.train_loss | length')
if [ "$LOSS_RANK_LEN" -ge 1 ] 2>/dev/null; then pass "report: train_loss ranking exists"; else fail "report: train_loss ranking exists"; fi

FIRST_RANK=$(echo "$REPORT" | jq '.metric_rankings.train_loss[0].rank')
if [ "$FIRST_RANK" = "1" ]; then pass "report: first rank is 1"; else fail "report: first rank is 1 (got $FIRST_RANK)"; fi

for FIELD in mean std min max; do
    VAL=$(echo "$REPORT" | jq ".metric_summary.train_loss.$FIELD")
    if [ "$VAL" != "null" ] && [ -n "$VAL" ]; then pass "report: train_loss $FIELD exists"; else fail "report: train_loss $FIELD exists"; fi
done

FIRST_EXP_ID=$(echo "$REPORT" | jq -r '.experiments[0].id')
LAST_EXP_ID=$(echo "$REPORT" | jq -r '.experiments[3].id')
if [[ "$FIRST_EXP_ID" < "$LAST_EXP_ID" ]] || [ "$FIRST_EXP_ID" = "$LAST_EXP_ID" ]; then
    pass "report: experiments sorted by ID"
else
    fail "report: experiments sorted by ID"
fi

EXP0_METRICS=$(echo "$REPORT" | jq '.experiments[0].metrics | keys | length')
if [ "$EXP0_METRICS" -ge 3 ] 2>/dev/null; then pass "report: experiment has multiple metrics"; else fail "report: experiment has multiple metrics (got $EXP0_METRICS)"; fi

# ===== ARTIFACT TESTS =====

ART_LIST=$(./mlpipe artifacts pipelines/text_sentiment.yaml --list 2>/dev/null)
ART_COUNT=$(echo "$ART_LIST" | jq '.entries | length')
if [ "$ART_COUNT" -ge 1 ] 2>/dev/null; then pass "artifacts: list has entries"; else fail "artifacts: list has entries (got $ART_COUNT)"; fi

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

echo "orphan_data_for_gc_test" > "$BLOB_DIR/aaaa_fake_orphan_hash"
GC_OUT=$(./mlpipe artifacts pipelines/text_sentiment.yaml --gc 2>/dev/null)
RECLAIMED=$(echo "$GC_OUT" | jq '.reclaimed_bytes')
if [ "$RECLAIMED" -gt 0 ] 2>/dev/null; then pass "artifacts: gc reclaimed bytes > 0"; else fail "artifacts: gc reclaimed bytes > 0 (got $RECLAIMED)"; fi

if [ ! -f "$BLOB_DIR/aaaa_fake_orphan_hash" ]; then pass "artifacts: orphan blob removed"; else fail "artifacts: orphan blob removed"; fi

REMAINING=$(echo "$GC_OUT" | jq '.remaining_blobs')
if [ "$REMAINING" -ge 1 ] 2>/dev/null; then pass "artifacts: referenced blobs kept"; else fail "artifacts: referenced blobs kept (got $REMAINING)"; fi

# ===== COMPARE TESTS (Round 2) =====

# --- Error cases ---

COMP_ERR=$(./mlpipe compare pipelines/text_sentiment.yaml 2>&1)
if [ $? -ne 0 ]; then pass "compare: too few args exits 1"; else fail "compare: too few args exits 1"; fi

rm -rf /app/.mlpipe
cat > /tmp/comp_never_run.yaml << 'CNREOF'
name: never-run
version: "1.0"
parameters:
  z:
    type: grid
    values: [99]
stages:
  - name: s
    command: "echo hi"
    metrics:
      - name: metric_a
        objective: maximize
CNREOF
COMP_ERR2=$(./mlpipe compare /tmp/comp_never_run.yaml pipelines/text_sentiment.yaml 2>&1)
if [ $? -ne 0 ]; then pass "compare: unrun pipeline exits 1"; else fail "compare: unrun pipeline exits 1"; fi

# --- Inline pipeline compare test with known values ---

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/comp_stage_a.sh << 'CSAEOF'
#!/bin/bash
if [ "$X" = "1" ]; then
  echo '{"metric": "metric_a", "value": 10}'
  echo '{"metric": "metric_b", "value": 5}'
else
  echo '{"metric": "metric_a", "value": 5}'
  echo '{"metric": "metric_b", "value": 10}'
fi
CSAEOF
chmod +x /tmp/comp_stage_a.sh

cat > /tmp/comp_stage_b.sh << 'CSBEOF'
#!/bin/bash
if [ "$Y" = "3" ]; then
  echo '{"metric": "metric_a", "value": 8}'
  echo '{"metric": "metric_b", "value": 8}'
else
  echo '{"metric": "metric_a", "value": 7}'
  echo '{"metric": "metric_b", "value": 3}'
fi
CSBEOF
chmod +x /tmp/comp_stage_b.sh

cat > /tmp/comp_pipeline_a.yaml << 'CPAEOF'
name: comp-pipeline-a
version: "1.0"
parameters:
  x:
    type: grid
    values: [1, 2]
stages:
  - name: compute
    command: "/tmp/comp_stage_a.sh"
    env:
      X: "${x}"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
CPAEOF

cat > /tmp/comp_pipeline_b.yaml << 'CPBEOF'
name: comp-pipeline-b
version: "1.0"
parameters:
  y:
    type: grid
    values: [3, 4]
stages:
  - name: compute
    command: "/tmp/comp_stage_b.sh"
    env:
      Y: "${y}"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
      - name: metric_c
        objective: report
CPBEOF

./mlpipe run /tmp/comp_pipeline_a.yaml 2>/dev/null
./mlpipe run /tmp/comp_pipeline_b.yaml 2>/dev/null

COMP=$(./mlpipe compare /tmp/comp_pipeline_a.yaml /tmp/comp_pipeline_b.yaml 2>/dev/null)
COMP_EXIT=$?
if [ $COMP_EXIT -eq 0 ]; then pass "compare: inline compare exits 0"; else fail "compare: inline compare exits 0 (exit=$COMP_EXIT, out=$COMP)"; fi

# Pipelines array
COMP_P0=$(echo "$COMP" | jq -r '.pipelines[0]')
COMP_P1=$(echo "$COMP" | jq -r '.pipelines[1]')
if [ "$COMP_P0" = "comp-pipeline-a" ] && [ "$COMP_P1" = "comp-pipeline-b" ]; then
    pass "compare: pipelines array correct"
else
    fail "compare: pipelines array correct (got $COMP_P0, $COMP_P1)"
fi

# Shared metrics (metric_c is report, excluded)
COMP_SM_COUNT=$(echo "$COMP" | jq '.shared_metrics | length')
if [ "$COMP_SM_COUNT" = "2" ]; then pass "compare: 2 shared metrics"; else fail "compare: 2 shared metrics (got $COMP_SM_COUNT)"; fi

COMP_SM0=$(echo "$COMP" | jq -r '.shared_metrics[0]')
COMP_SM1=$(echo "$COMP" | jq -r '.shared_metrics[1]')
if [ "$COMP_SM0" = "metric_a" ] && [ "$COMP_SM1" = "metric_b" ]; then
    pass "compare: shared metrics sorted alphabetically"
else
    fail "compare: shared metrics sorted alphabetically (got $COMP_SM0, $COMP_SM1)"
fi

# Total experiments
COMP_TOTAL=$(echo "$COMP" | jq '.summary.total_experiments')
if [ "$COMP_TOTAL" = "4" ]; then pass "compare: 4 total experiments"; else fail "compare: 4 total experiments (got $COMP_TOTAL)"; fi

COMP_EXP_LEN=$(echo "$COMP" | jq '.experiments | length')
if [ "$COMP_EXP_LEN" = "4" ]; then pass "compare: experiments array has 4 entries"; else fail "compare: experiments array has 4 entries (got $COMP_EXP_LEN)"; fi

# Check experiment fields
COMP_EXP0=$(echo "$COMP" | jq '.experiments[0]')
COMP_EXP0_RANK=$(echo "$COMP_EXP0" | jq '.rank')
if [ "$COMP_EXP0_RANK" = "1" ]; then pass "compare: first experiment has rank 1"; else fail "compare: first experiment has rank 1 (got $COMP_EXP0_RANK)"; fi

# Ranking: exp_x=1 should be rank 1
# metric_a values: [10, 5, 8, 7], metric_b values: [5, 10, 8, 3]
# metric_a maximize: norm = (v-5)/(10-5). exp_x=1: 1.0, exp_x=2: 0.0, exp_y=3: 0.6, exp_y=4: 0.4
# metric_b minimize: norm = (v-3)/(10-3), then invert. exp_x=1: 2/7=0.2857 inv=0.7143
#   exp_x=2: 7/7=1.0 inv=0.0, exp_y=3: 5/7=0.7143 inv=0.2857, exp_y=4: 0/7=0 inv=1.0
# Composites: exp_x=1:(1.0+0.7143)/2=0.8571, exp_y=4:(0.4+1.0)/2=0.7
#   exp_y=3:(0.6+0.2857)/2=0.4429, exp_x=2:(0.0+0.0)/2=0.0
# Ranks: 1=exp_x=1, 2=exp_y=4, 3=exp_y=3, 4=exp_x=2

RANK1_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 1)] | .[0].id')
if [ "$RANK1_ID" = "exp_x=1" ]; then pass "compare: exp_x=1 is rank 1"; else fail "compare: exp_x=1 is rank 1 (got $RANK1_ID)"; fi

RANK1_PIPE=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 1)] | .[0].pipeline')
if [ "$RANK1_PIPE" = "comp-pipeline-a" ]; then pass "compare: rank 1 is from pipeline-a"; else fail "compare: rank 1 is from pipeline-a (got $RANK1_PIPE)"; fi

RANK2_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 2)] | .[0].id')
if [ "$RANK2_ID" = "exp_y=4" ]; then pass "compare: exp_y=4 is rank 2"; else fail "compare: exp_y=4 is rank 2 (got $RANK2_ID)"; fi

RANK3_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 3)] | .[0].id')
if [ "$RANK3_ID" = "exp_y=3" ]; then pass "compare: exp_y=3 is rank 3"; else fail "compare: exp_y=3 is rank 3 (got $RANK3_ID)"; fi

RANK4_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 4)] | .[0].id')
if [ "$RANK4_ID" = "exp_x=2" ]; then pass "compare: exp_x=2 is rank 4"; else fail "compare: exp_x=2 is rank 4 (got $RANK4_ID)"; fi

# Composite score precision
RANK1_SCORE=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].composite_score')
SCORE_OK=$(echo "$RANK1_SCORE" | awk '{if ($1 > 0.856 && $1 < 0.858) print "yes"; else print "no"}')
if [ "$SCORE_OK" = "yes" ]; then pass "compare: exp_x=1 composite ~0.8571"; else fail "compare: exp_x=1 composite ~0.8571 (got $RANK1_SCORE)"; fi

RANK2_SCORE=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_y=4")] | .[0].composite_score')
SCORE2_OK=$(echo "$RANK2_SCORE" | awk '{if ($1 > 0.699 && $1 < 0.701) print "yes"; else print "no"}')
if [ "$SCORE2_OK" = "yes" ]; then pass "compare: exp_y=4 composite ~0.7"; else fail "compare: exp_y=4 composite ~0.7 (got $RANK2_SCORE)"; fi

# Normalized values for exp_x=1
NORM_A=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].normalized.metric_a')
if [ "$NORM_A" = "1" ]; then pass "compare: exp_x=1 metric_a normalized=1"; else fail "compare: exp_x=1 metric_a normalized=1 (got $NORM_A)"; fi

NORM_B=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].normalized.metric_b')
NORM_B_OK=$(echo "$NORM_B" | awk '{if ($1 > 0.713 && $1 < 0.716) print "yes"; else print "no"}')
if [ "$NORM_B_OK" = "yes" ]; then pass "compare: exp_x=1 metric_b normalized ~0.7143"; else fail "compare: exp_x=1 metric_b normalized ~0.7143 (got $NORM_B)"; fi

# Pareto frontier: exp_x=1 and exp_y=4
# exp_x=1: norm(a)=1.0, norm(b)=0.7143 - not dominated (best on a)
# exp_y=4: norm(a)=0.4, norm(b)=1.0 - not dominated (best on b)
# exp_y=3: norm(a)=0.6, norm(b)=0.2857 - dominated by exp_x=1 (1.0>0.6, 0.7143>0.2857)
# exp_x=2: norm(a)=0.0, norm(b)=0.0 - dominated by everyone
COMP_PARETO_COUNT=$(echo "$COMP" | jq '.pareto_frontier | length')
if [ "$COMP_PARETO_COUNT" = "2" ]; then pass "compare: 2 Pareto-optimal experiments"; else fail "compare: 2 Pareto-optimal experiments (got $COMP_PARETO_COUNT)"; fi

COMP_PARETO0=$(echo "$COMP" | jq -r '.pareto_frontier[0]')
COMP_PARETO1=$(echo "$COMP" | jq -r '.pareto_frontier[1]')
if [ "$COMP_PARETO0" = "exp_x=1" ] && [ "$COMP_PARETO1" = "exp_y=4" ]; then
    pass "compare: Pareto frontier correct"
else
    fail "compare: Pareto frontier correct (got $COMP_PARETO0, $COMP_PARETO1)"
fi

COMP_PARETO_SUMMARY=$(echo "$COMP" | jq '.summary.pareto_count')
if [ "$COMP_PARETO_SUMMARY" = "2" ]; then pass "compare: summary pareto_count=2"; else fail "compare: summary pareto_count=2 (got $COMP_PARETO_SUMMARY)"; fi

PARETO_X1=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].is_pareto_optimal')
if [ "$PARETO_X1" = "true" ]; then pass "compare: exp_x=1 is Pareto-optimal"; else fail "compare: exp_x=1 is Pareto-optimal (got $PARETO_X1)"; fi

PARETO_X2=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=2")] | .[0].is_pareto_optimal')
if [ "$PARETO_X2" = "false" ]; then pass "compare: exp_x=2 is not Pareto-optimal"; else fail "compare: exp_x=2 is not Pareto-optimal (got $PARETO_X2)"; fi

# ===== DOMINANCE DEPTH TESTS =====
# Depth 0: exp_x=1, exp_y=4 (Pareto front)
# Remove depth 0, remaining: exp_y=3 (a=0.6,b=0.2857), exp_x=2 (a=0.0,b=0.0)
# exp_y=3 dominates exp_x=2 → exp_y=3 is depth 1
# Remove depth 1, remaining: exp_x=2 → depth 2

DEPTH_X1=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].dominance_depth')
if [ "$DEPTH_X1" = "0" ]; then pass "compare: exp_x=1 dominance_depth=0"; else fail "compare: exp_x=1 dominance_depth=0 (got $DEPTH_X1)"; fi

DEPTH_Y4=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_y=4")] | .[0].dominance_depth')
if [ "$DEPTH_Y4" = "0" ]; then pass "compare: exp_y=4 dominance_depth=0"; else fail "compare: exp_y=4 dominance_depth=0 (got $DEPTH_Y4)"; fi

DEPTH_Y3=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_y=3")] | .[0].dominance_depth')
if [ "$DEPTH_Y3" = "1" ]; then pass "compare: exp_y=3 dominance_depth=1"; else fail "compare: exp_y=3 dominance_depth=1 (got $DEPTH_Y3)"; fi

DEPTH_X2=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=2")] | .[0].dominance_depth')
if [ "$DEPTH_X2" = "2" ]; then pass "compare: exp_x=2 dominance_depth=2"; else fail "compare: exp_x=2 dominance_depth=2 (got $DEPTH_X2)"; fi

MAX_DEPTH=$(echo "$COMP" | jq '.summary.max_dominance_depth')
if [ "$MAX_DEPTH" = "2" ]; then pass "compare: max_dominance_depth=2"; else fail "compare: max_dominance_depth=2 (got $MAX_DEPTH)"; fi

# ===== SPEARMAN CORRELATION =====
# metric_a: [10, 5, 8, 7] ranks: [4, 1, 3, 2]
# metric_b: [5, 10, 8, 3] ranks: [2, 4, 3, 1]
# d = [2, -3, 0, 1], d^2 = [4, 9, 0, 1], sum=14
# rho = 1 - 6*14/(4*15) = 1 - 84/60 = -0.4
COMP_CORR_KEY="metric_a_vs_metric_b"
COMP_RHO=$(echo "$COMP" | jq ".correlations.${COMP_CORR_KEY}.spearman_rho")
COMP_CORR_N=$(echo "$COMP" | jq ".correlations.${COMP_CORR_KEY}.n")
if [ "$COMP_CORR_N" = "4" ]; then pass "compare: correlation n=4"; else fail "compare: correlation n=4 (got $COMP_CORR_N)"; fi

RHO_OK=$(echo "$COMP_RHO" | awk '{if ($1 > -0.41 && $1 < -0.39) print "yes"; else print "no"}')
if [ "$RHO_OK" = "yes" ]; then pass "compare: Spearman rho ~-0.4"; else fail "compare: Spearman rho ~-0.4 (got $COMP_RHO)"; fi

# ===== KENDALL TAU-B CORRELATION =====
# Pairs for tau-b (metric_a, metric_b):
# (exp_x=1, exp_x=2): a: 10>5, b: 5<10 → discordant
# (exp_x=1, exp_y=3): a: 10>8, b: 5<8 → discordant
# (exp_x=1, exp_y=4): a: 10>7, b: 5>3 → concordant
# (exp_x=2, exp_y=3): a: 5<8, b: 10>8 → discordant
# (exp_x=2, exp_y=4): a: 5<7, b: 10>3 → discordant
# (exp_y=3, exp_y=4): a: 8>7, b: 8>3 → concordant
# C=2, D=4, T1=0, T2=0
# tau_b = (2-4)/sqrt(6*6) = -2/6 = -0.3333
COMP_TAU=$(echo "$COMP" | jq ".correlations.${COMP_CORR_KEY}.kendall_tau")
TAU_OK=$(echo "$COMP_TAU" | awk '{if ($1 > -0.334 && $1 < -0.332) print "yes"; else print "no"}')
if [ "$TAU_OK" = "yes" ]; then pass "compare: Kendall tau-b ~-0.3333"; else fail "compare: Kendall tau-b ~-0.3333 (got $COMP_TAU)"; fi

# Check best_experiment in summary
COMP_BEST_ID=$(echo "$COMP" | jq -r '.summary.best_experiment.id')
if [ "$COMP_BEST_ID" = "exp_x=1" ]; then pass "compare: best_experiment is exp_x=1"; else fail "compare: best_experiment is exp_x=1 (got $COMP_BEST_ID)"; fi

COMP_BEST_PIPE=$(echo "$COMP" | jq -r '.summary.best_experiment.pipeline')
if [ "$COMP_BEST_PIPE" = "comp-pipeline-a" ]; then pass "compare: best_experiment pipeline correct"; else fail "compare: best_experiment pipeline correct (got $COMP_BEST_PIPE)"; fi

# --- Kendall tau-b with TIED values test ---
# This specifically tests proper tie handling in tau-b

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/tie_stage.sh << 'TSEOF'
#!/bin/bash
case "$Z" in
  1) echo '{"metric": "metric_a", "value": 5}'; echo '{"metric": "metric_b", "value": 3}' ;;
  2) echo '{"metric": "metric_a", "value": 5}'; echo '{"metric": "metric_b", "value": 7}' ;;
  3) echo '{"metric": "metric_a", "value": 10}'; echo '{"metric": "metric_b", "value": 3}' ;;
  4) echo '{"metric": "metric_a", "value": 10}'; echo '{"metric": "metric_b", "value": 7}' ;;
esac
TSEOF
chmod +x /tmp/tie_stage.sh

cat > /tmp/tie_pipeline_c.yaml << 'TPCEOF'
name: tie-pipeline-c
version: "1.0"
parameters:
  z:
    type: grid
    values: [1, 2, 3, 4]
stages:
  - name: compute
    command: "/tmp/tie_stage.sh"
    env:
      Z: "${z}"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
TPCEOF

cat > /tmp/tie_pipeline_d.yaml << 'TPDEOF'
name: tie-pipeline-d
version: "1.0"
parameters:
  w:
    type: grid
    values: [1]
stages:
  - name: compute
    command: "echo '{\"metric\": \"metric_a\", \"value\": 8}' && echo '{\"metric\": \"metric_b\", \"value\": 5}'"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
TPDEOF

./mlpipe run /tmp/tie_pipeline_c.yaml 2>/dev/null
./mlpipe run /tmp/tie_pipeline_d.yaml 2>/dev/null

COMP_TIE=$(./mlpipe compare /tmp/tie_pipeline_c.yaml /tmp/tie_pipeline_d.yaml 2>/dev/null)
COMP_TIE_EXIT=$?
if [ $COMP_TIE_EXIT -eq 0 ]; then pass "compare: tie test exits 0"; else fail "compare: tie test exits 0 (exit=$COMP_TIE_EXIT)"; fi

# 5 experiments:
# exp_z=1: a=5, b=3   exp_z=2: a=5, b=7   exp_z=3: a=10, b=3
# exp_z=4: a=10, b=7   exp_w=1: a=8, b=5
# Tied on metric_a: (z=1,z=2) tied a=5; (z=3,z=4) tied a=10
# Tied on metric_b: (z=1,z=3) tied b=3; (z=2,z=4) tied b=7
#
# All C(5,2)=10 pairs:
# (z=1,z=2): a tied, b 3<7 → tied_first
# (z=1,z=3): a 5<10, b tied → tied_second
# (z=1,z=4): a 5<10, b 3<7 → concordant (both increase)
# (z=1,w=1): a 5<8, b 3<5 → concordant
# (z=2,z=3): a 5<10, b 7>3 → discordant
# (z=2,z=4): a 5<10, b tied → tied_second
# (z=2,w=1): a 5<8, b 7>5 → discordant (a increases, b decreases)
#   Wait: a goes 5→8 (+), b goes 7→5 (-). Signs differ → discordant
# (z=3,z=4): a tied, b 3<7 → tied_first
# (z=3,w=1): a 10>8, b 3<5 → discordant (a decreases, b increases)
#   Wait: a goes 10→8 (-), b goes 3→5 (+). Signs differ → discordant
# (z=4,w=1): a 10>8, b 7>5 → concordant (both decrease)
#   a: 10→8 (-), b: 7→5 (-). Same sign → concordant
#
# C=3, D=3, tied_first=2, tied_second=2, tied_both=0
# tau_b = (3-3)/sqrt((3+3+2)*(3+3+2)) = 0/sqrt(64) = 0.0

COMP_TIE_TAU=$(echo "$COMP_TIE" | jq '.correlations.metric_a_vs_metric_b.kendall_tau')
TAU_TIE_OK=$(echo "$COMP_TIE_TAU" | awk '{if ($1 > -0.001 && $1 < 0.001) print "yes"; else print "no"}')
if [ "$TAU_TIE_OK" = "yes" ]; then pass "compare: Kendall tau-b with ties = 0.0"; else fail "compare: Kendall tau-b with ties = 0.0 (got $COMP_TIE_TAU)"; fi

# Verify Spearman with ties uses fractional ranking
# metric_a values: [5, 5, 10, 10, 8]  → sorted: 5,5,8,10,10 → fractional ranks: 1.5,1.5,3,4.5,4.5
# metric_b values: [3, 7, 3, 7, 5]    → sorted: 3,3,5,7,7   → fractional ranks: 1.5,1.5,3,4.5,4.5
# For experiments in order z=1,z=2,z=3,z=4,w=1:
# a_ranks: [1.5, 1.5, 4.5, 4.5, 3]
# b_ranks: [1.5, 4.5, 1.5, 4.5, 3]
# d:       [0,   -3,  3,   0,   0]
# d^2:     [0,   9,   9,   0,   0]  sum=18
# rho = 1 - 6*18/(5*(25-1)) = 1 - 108/120 = 1 - 0.9 = 0.1
COMP_TIE_RHO=$(echo "$COMP_TIE" | jq '.correlations.metric_a_vs_metric_b.spearman_rho')
RHO_TIE_OK=$(echo "$COMP_TIE_RHO" | awk '{if ($1 > 0.09 && $1 < 0.11) print "yes"; else print "no"}')
if [ "$RHO_TIE_OK" = "yes" ]; then pass "compare: Spearman rho with ties ~0.1"; else fail "compare: Spearman rho with ties ~0.1 (got $COMP_TIE_RHO)"; fi

# Dominance depth for tie test:
# Normalize: metric_a max: a in [5,10] → norm=(v-5)/5. metric_b min: b in [3,7] → norm=(v-3)/4 then inv=1-norm
# exp_z=1: a_norm=0.0, b_raw=3 → b_norm=0/4=0, inv=1.0  → (0.0, 1.0)
# exp_z=2: a_norm=0.0, b_raw=7 → b_norm=4/4=1, inv=0.0  → (0.0, 0.0)
# exp_z=3: a_norm=1.0, b_raw=3 → b_norm=0, inv=1.0       → (1.0, 1.0)
# exp_z=4: a_norm=1.0, b_raw=7 → b_norm=1, inv=0.0       → (1.0, 0.0)
# exp_w=1: a_norm=(8-5)/5=0.6, b_raw=5 → b_norm=2/4=0.5, inv=0.5 → (0.6, 0.5)
#
# Depth 0 (Pareto): exp_z=3 (1.0,1.0) dominates everyone. Also check:
#   Does exp_z=3 dominate exp_z=1? a: 1.0>=0.0 ✓ b: 1.0>=1.0 ✓, strictly > on a → yes
#   Does exp_z=3 dominate exp_z=4? a: 1.0>=1.0 ✓ b: 1.0>=0.0 ✓, strictly > on b → yes
#   Does exp_z=3 dominate exp_w=1? a: 1.0>=0.6 ✓ b: 1.0>=0.5 ✓, strictly > on both → yes
#   exp_z=3 dominates all others → only exp_z=3 is Pareto-optimal
#   Wait, what about exp_z=1 (0.0, 1.0)? Is it dominated by anyone other than z=3?
#   exp_z=4 (1.0, 0.0): a>=0.0 ✓ but b=0.0<1.0, so no
#   exp_w=1 (0.6, 0.5): a>=0.0 ✓ but b=0.5<1.0, so no
#   So exp_z=1 is dominated only by exp_z=3 → not on Pareto front
#   exp_z=4 (1.0, 0.0): dominated by exp_z=3 → not on Pareto front
#   exp_w=1 (0.6, 0.5): dominated by exp_z=3 → not on Pareto front
#   exp_z=2 (0.0, 0.0): dominated by everyone → not on Pareto front
#
# So Pareto (depth 0) = [exp_z=3]
# Remove z=3. Remaining: z=1(0.0,1.0), z=2(0.0,0.0), z=4(1.0,0.0), w=1(0.6,0.5)
# Depth 1: check dominance among remaining
#   z=1 (0.0,1.0): dominated by w=1? a: 0.6>=0.0 ✓ b: 0.5<1.0 NO. Not dominated by w=1.
#     dominated by z=4? a: 1.0>=0.0 ✓ b: 0.0<1.0 NO.
#     Not dominated → depth 1
#   z=4 (1.0,0.0): dominated by z=1? a: 0.0<1.0 NO. by w=1? a: 0.6<1.0 NO.
#     Not dominated → depth 1
#   w=1 (0.6,0.5): dominated by z=1? a: 0.0<0.6 NO. by z=4? a: 1.0>=0.6 ✓ b: 0.0<0.5 NO.
#     Not dominated → depth 1
#   z=2 (0.0,0.0): dominated by z=1? a: 0.0=0.0, b: 1.0>=0.0 ✓, strictly > on b → YES.
#     Dominated → not depth 1
# Depth 1 = [z=1, z=4, w=1]
# Remaining: z=2. Depth 2 = [z=2]

DEPTH_TIE_Z3=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=3")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z3" = "0" ]; then pass "compare: tie test exp_z=3 depth=0"; else fail "compare: tie test exp_z=3 depth=0 (got $DEPTH_TIE_Z3)"; fi

DEPTH_TIE_Z1=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=1")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z1" = "1" ]; then pass "compare: tie test exp_z=1 depth=1"; else fail "compare: tie test exp_z=1 depth=1 (got $DEPTH_TIE_Z1)"; fi

DEPTH_TIE_Z4=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=4")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z4" = "1" ]; then pass "compare: tie test exp_z=4 depth=1"; else fail "compare: tie test exp_z=4 depth=1 (got $DEPTH_TIE_Z4)"; fi

DEPTH_TIE_W1=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_w=1")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_W1" = "1" ]; then pass "compare: tie test exp_w=1 depth=1"; else fail "compare: tie test exp_w=1 depth=1 (got $DEPTH_TIE_W1)"; fi

DEPTH_TIE_Z2=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=2")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z2" = "2" ]; then pass "compare: tie test exp_z=2 depth=2"; else fail "compare: tie test exp_z=2 depth=2 (got $DEPTH_TIE_Z2)"; fi

# Verify Pareto frontier for tie test (only exp_z=3)
TIE_PARETO_COUNT=$(echo "$COMP_TIE" | jq '.pareto_frontier | length')
if [ "$TIE_PARETO_COUNT" = "1" ]; then pass "compare: tie test 1 Pareto-optimal"; else fail "compare: tie test 1 Pareto-optimal (got $TIE_PARETO_COUNT)"; fi

TIE_PARETO0=$(echo "$COMP_TIE" | jq -r '.pareto_frontier[0]')
if [ "$TIE_PARETO0" = "exp_z=3" ]; then pass "compare: tie test Pareto=[exp_z=3]"; else fail "compare: tie test Pareto=[exp_z=3] (got $TIE_PARETO0)"; fi

# Verify tie test has 5 experiments total
TIE_TOTAL=$(echo "$COMP_TIE" | jq '.summary.total_experiments')
if [ "$TIE_TOTAL" = "5" ]; then pass "compare: tie test 5 experiments"; else fail "compare: tie test 5 experiments (got $TIE_TOTAL)"; fi

# --- Correlation with n < 3 (should be null) ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/small_stage_1.sh << 'SS1EOF'
#!/bin/bash
echo '{"metric": "metric_a", "value": 1}'
echo '{"metric": "metric_b", "value": 2}'
SS1EOF
chmod +x /tmp/small_stage_1.sh

cat > /tmp/small_stage_2.sh << 'SS2EOF'
#!/bin/bash
echo '{"metric": "metric_a", "value": 3}'
echo '{"metric": "metric_b", "value": 4}'
SS2EOF
chmod +x /tmp/small_stage_2.sh

cat > /tmp/small_pipeline_1.yaml << 'SP1EOF'
name: small-pipe-1
version: "1.0"
parameters:
  p:
    type: grid
    values: [1]
stages:
  - name: run
    command: "/tmp/small_stage_1.sh"
    env:
      P: "${p}"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
SP1EOF

cat > /tmp/small_pipeline_2.yaml << 'SP2EOF'
name: small-pipe-2
version: "1.0"
parameters:
  q:
    type: grid
    values: [1]
stages:
  - name: run
    command: "/tmp/small_stage_2.sh"
    env:
      Q: "${q}"
    metrics:
      - name: metric_a
        objective: maximize
      - name: metric_b
        objective: minimize
SP2EOF

./mlpipe run /tmp/small_pipeline_1.yaml 2>/dev/null
./mlpipe run /tmp/small_pipeline_2.yaml 2>/dev/null

COMP_SMALL=$(./mlpipe compare /tmp/small_pipeline_1.yaml /tmp/small_pipeline_2.yaml 2>/dev/null)
SMALL_RHO=$(echo "$COMP_SMALL" | jq '.correlations.metric_a_vs_metric_b.spearman_rho')
SMALL_TAU=$(echo "$COMP_SMALL" | jq '.correlations.metric_a_vs_metric_b.kendall_tau')
SMALL_N=$(echo "$COMP_SMALL" | jq '.correlations.metric_a_vs_metric_b.n')

if [ "$SMALL_N" = "2" ]; then pass "compare: small n=2"; else fail "compare: small n=2 (got $SMALL_N)"; fi
if [ "$SMALL_RHO" = "null" ]; then pass "compare: Spearman null when n<3"; else fail "compare: Spearman null when n<3 (got $SMALL_RHO)"; fi
if [ "$SMALL_TAU" = "null" ]; then pass "compare: Kendall null when n<3"; else fail "compare: Kendall null when n<3 (got $SMALL_TAU)"; fi

# --- Cross-pipeline compare with real pipelines ---

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

COMP_REAL=$(./mlpipe compare pipelines/text_sentiment.yaml pipelines/image_classifier.yaml 2>/dev/null)
COMP_REAL_EXIT=$?
if [ $COMP_REAL_EXIT -eq 0 ]; then pass "compare: real pipelines exits 0"; else fail "compare: real pipelines exits 0 (exit=$COMP_REAL_EXIT)"; fi

# 6 shared metrics: corruption_rate (min), train_loss (min), train_accuracy (max), eval_accuracy (max), eval_f1 (max), eval_loss (min)
REAL_SM_COUNT=$(echo "$COMP_REAL" | jq '.shared_metrics | length')
if [ "$REAL_SM_COUNT" = "6" ]; then pass "compare: 6 shared metrics across real pipelines"; else fail "compare: 6 shared metrics across real pipelines (got $REAL_SM_COUNT)"; fi

REAL_TOTAL=$(echo "$COMP_REAL" | jq '.summary.total_experiments')
if [ "$REAL_TOTAL" = "16" ]; then pass "compare: 16 total experiments"; else fail "compare: 16 total experiments (got $REAL_TOTAL)"; fi

REAL_EXP_LEN=$(echo "$COMP_REAL" | jq '.experiments | length')
if [ "$REAL_EXP_LEN" = "16" ]; then pass "compare: 16 experiments in array"; else fail "compare: 16 experiments in array (got $REAL_EXP_LEN)"; fi

REAL_PARETO_COUNT=$(echo "$COMP_REAL" | jq '.pareto_frontier | length')
if [ "$REAL_PARETO_COUNT" -ge 1 ] 2>/dev/null; then pass "compare: real pareto frontier non-empty"; else fail "compare: real pareto frontier non-empty (got $REAL_PARETO_COUNT)"; fi

# 15 correlation pairs, each with spearman_rho and kendall_tau
REAL_CORR_COUNT=$(echo "$COMP_REAL" | jq '.correlations | keys | length')
if [ "$REAL_CORR_COUNT" = "15" ]; then pass "compare: 15 correlation pairs"; else fail "compare: 15 correlation pairs (got $REAL_CORR_COUNT)"; fi

REAL_FIRST_CORR_KEY=$(echo "$COMP_REAL" | jq -r '.correlations | keys[0]')
REAL_FIRST_N=$(echo "$COMP_REAL" | jq ".correlations.\"${REAL_FIRST_CORR_KEY}\".n")
if [ "$REAL_FIRST_N" = "16" ]; then pass "compare: correlation n=16 for real pipelines"; else fail "compare: correlation n=16 for real pipelines (got $REAL_FIRST_N)"; fi

# Check that both spearman_rho and kendall_tau exist in correlations
REAL_HAS_RHO=$(echo "$COMP_REAL" | jq ".correlations.\"${REAL_FIRST_CORR_KEY}\" | has(\"spearman_rho\")")
REAL_HAS_TAU=$(echo "$COMP_REAL" | jq ".correlations.\"${REAL_FIRST_CORR_KEY}\" | has(\"kendall_tau\")")
if [ "$REAL_HAS_RHO" = "true" ]; then pass "compare: correlation has spearman_rho field"; else fail "compare: correlation has spearman_rho field"; fi
if [ "$REAL_HAS_TAU" = "true" ]; then pass "compare: correlation has kendall_tau field"; else fail "compare: correlation has kendall_tau field"; fi

# Check that experiments are sorted by rank
REAL_RANK1=$(echo "$COMP_REAL" | jq '.experiments[0].rank')
REAL_RANK_LAST=$(echo "$COMP_REAL" | jq '.experiments[15].rank')
if [ "$REAL_RANK1" -le "$REAL_RANK_LAST" ] 2>/dev/null; then pass "compare: experiments sorted by rank"; else fail "compare: experiments sorted by rank (first=$REAL_RANK1 last=$REAL_RANK_LAST)"; fi

# Check all experiments have dominance_depth field
ALL_HAVE_DEPTH=true
for i in $(seq 0 15); do
    ED=$(echo "$COMP_REAL" | jq ".experiments[$i].dominance_depth")
    if [ "$ED" = "null" ] || [ -z "$ED" ]; then
        ALL_HAVE_DEPTH=false
        break
    fi
done
if [ "$ALL_HAVE_DEPTH" = "true" ]; then pass "compare: all experiments have dominance_depth"; else fail "compare: all experiments have dominance_depth"; fi

# Check max_dominance_depth in summary
REAL_MAX_DEPTH=$(echo "$COMP_REAL" | jq '.summary.max_dominance_depth')
if [ "$REAL_MAX_DEPTH" -ge 0 ] 2>/dev/null; then pass "compare: max_dominance_depth is non-negative"; else fail "compare: max_dominance_depth is non-negative (got $REAL_MAX_DEPTH)"; fi

# Check best_experiment
REAL_BEST_ID=$(echo "$COMP_REAL" | jq -r '.summary.best_experiment.id')
REAL_BEST_SCORE=$(echo "$COMP_REAL" | jq '.summary.best_experiment.composite_score')
if [ -n "$REAL_BEST_ID" ] && [ "$REAL_BEST_ID" != "null" ]; then pass "compare: real best_experiment has id"; else fail "compare: real best_experiment has id"; fi
BEST_SCORE_OK=$(echo "$REAL_BEST_SCORE" | awk '{if ($1 > 0 && $1 <= 1) print "yes"; else print "no"}')
if [ "$BEST_SCORE_OK" = "yes" ]; then pass "compare: best composite_score in (0,1]"; else fail "compare: best composite_score in (0,1] (got $REAL_BEST_SCORE)"; fi

# Pipelines in command-line order
REAL_P0=$(echo "$COMP_REAL" | jq -r '.pipelines[0]')
REAL_P1=$(echo "$COMP_REAL" | jq -r '.pipelines[1]')
if [ "$REAL_P0" = "text-sentiment-analysis" ] && [ "$REAL_P1" = "image-classifier-training" ]; then
    pass "compare: pipelines in command-line order"
else
    fail "compare: pipelines in command-line order (got $REAL_P0, $REAL_P1)"
fi

ALL_PIPES_VALID=true
for i in $(seq 0 15); do
    EP=$(echo "$COMP_REAL" | jq -r ".experiments[$i].pipeline")
    if [ "$EP" != "text-sentiment-analysis" ] && [ "$EP" != "image-classifier-training" ]; then
        ALL_PIPES_VALID=false
        break
    fi
done
if [ "$ALL_PIPES_VALID" = "true" ]; then pass "compare: all experiments have valid pipeline name"; else fail "compare: all experiments have valid pipeline name"; fi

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
