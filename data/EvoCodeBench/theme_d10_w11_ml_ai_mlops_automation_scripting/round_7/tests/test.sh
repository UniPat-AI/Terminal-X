#!/bin/bash
# Round 7 test: mlpipe CLI + profile command + importance-weighted compare
# Includes all Round 1-6 tests plus Round 7 profile and compare changes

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

OUTPUT=$(./mlpipe validate pipelines/image_classifier.yaml 2>&1)
if [ $? -eq 0 ]; then pass "validate: valid pipeline exits 0"; else fail "validate: valid pipeline exits 0"; fi

OUTPUT=$(./mlpipe validate pipelines/text_sentiment.yaml 2>&1)
if [ $? -eq 0 ]; then pass "validate: text_sentiment valid exits 0"; else fail "validate: text_sentiment valid exits 0"; fi

OUTPUT=$(./mlpipe validate pipelines/broken_cycles.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: circular dep exits 1"; else fail "validate: circular dep exits 1"; fi
if echo "$OUTPUT" | grep -qi "circular\|cycle"; then pass "validate: cycle error message"; else fail "validate: cycle error message"; fi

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

cat > /tmp/no_command.yaml << 'NCEOF'
name: no-command-test
version: "1.0"
stages:
  - name: incomplete
NCEOF
OUTPUT=$(./mlpipe validate /tmp/no_command.yaml 2>&1)
if [ $? -ne 0 ]; then pass "validate: missing command exits 1"; else fail "validate: missing command exits 1"; fi
if echo "$OUTPUT" | grep -qi "command.*required\|required.*command\|missing.*command\|command.*missing\|command.*empty"; then pass "validate: missing command error message"; else fail "validate: missing command error message"; fi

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

# ===== REPORT TESTS (with sample std correction + composite scoring) =====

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

# --- Round 3 correction: sample std verification ---
REPORT_STD=$(echo "$REPORT" | jq '.metric_summary.train_loss.std')
STD_IS_SAMPLE=$(echo "$REPORT_STD" | awk '{if ($1 > 0.074 && $1 < 0.076) print "yes"; else print "no"}')
if [ "$STD_IS_SAMPLE" = "yes" ]; then pass "report: std uses sample (Bessel) correction ~0.0748"; else fail "report: std uses sample (Bessel) correction ~0.0748 (got $REPORT_STD)"; fi

STD_NOT_POP=$(echo "$REPORT_STD" | awk '{if ($1 > 0.064 && $1 < 0.066) print "pop"; else print "ok"}')
if [ "$STD_NOT_POP" = "ok" ]; then pass "report: std is not population std"; else fail "report: std is not population std (got $REPORT_STD, looks like population)"; fi

REPORT_MEAN=$(echo "$REPORT" | jq '.metric_summary.train_loss.mean')
MEAN_OK=$(echo "$REPORT_MEAN" | awk '{if ($1 > 0.671 && $1 < 0.673) print "yes"; else print "no"}')
if [ "$MEAN_OK" = "yes" ]; then pass "report: train_loss mean ~0.672"; else fail "report: train_loss mean ~0.672 (got $REPORT_MEAN)"; fi

# --- Test std=0 when only 1 experiment ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml --experiment 0 2>/dev/null
REPORT_SINGLE=$(./mlpipe report pipelines/text_sentiment.yaml 2>/dev/null)
SINGLE_STD=$(echo "$REPORT_SINGLE" | jq '.metric_summary.train_loss.std')
if [ "$SINGLE_STD" = "0" ]; then pass "report: std=0 with single experiment"; else fail "report: std=0 with single experiment (got $SINGLE_STD)"; fi

# --- Round 4: composite_scores field on text_sentiment ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
REPORT=$(./mlpipe report pipelines/text_sentiment.yaml 2>/dev/null)

# composite_scores field exists and has 4 entries
CS_COUNT=$(echo "$REPORT" | jq '.composite_scores | length')
if [ "$CS_COUNT" = "4" ]; then pass "report: composite_scores has 4 entries"; else fail "report: composite_scores has 4 entries (got $CS_COUNT)"; fi

# Check composite score for best experiment: exp_dropout=0.1_embedding_dim=128 ~ 0.9167
CS_BEST=$(echo "$REPORT" | jq '.composite_scores["exp_dropout=0.1_embedding_dim=128"]')
CS_BEST_OK=$(echo "$CS_BEST" | awk '{if ($1 > 0.915 && $1 < 0.918) print "yes"; else print "no"}')
if [ "$CS_BEST_OK" = "yes" ]; then pass "report: composite score exp128_d01 ~0.9167"; else fail "report: composite score exp128_d01 ~0.9167 (got $CS_BEST)"; fi

# Check composite score for worst: exp_dropout=0.3_embedding_dim=256 ~ 0.0833
CS_WORST=$(echo "$REPORT" | jq '.composite_scores["exp_dropout=0.3_embedding_dim=256"]')
CS_WORST_OK=$(echo "$CS_WORST" | awk '{if ($1 > 0.082 && $1 < 0.085) print "yes"; else print "no"}')
if [ "$CS_WORST_OK" = "yes" ]; then pass "report: composite score exp256_d03 ~0.0833"; else fail "report: composite score exp256_d03 ~0.0833 (got $CS_WORST)"; fi

# best_experiment matches highest composite score
BEST_CS=$(echo "$REPORT" | jq -r '.best_experiment')
if [ "$BEST_CS" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "report: best_experiment = exp_dropout=0.1_embedding_dim=128"
else
    fail "report: best_experiment = exp_dropout=0.1_embedding_dim=128 (got $BEST_CS)"
fi

# Verify composite scores are ordered: best > second > third > worst
CS_SECOND=$(echo "$REPORT" | jq '.composite_scores["exp_dropout=0.3_embedding_dim=128"]')
CS_THIRD=$(echo "$REPORT" | jq '.composite_scores["exp_dropout=0.1_embedding_dim=256"]')
ORDER_OK=$(echo "$CS_BEST $CS_SECOND $CS_THIRD $CS_WORST" | awk '{if ($1 > $2 && $2 > $3 && $3 > $4) print "yes"; else print "no"}')
if [ "$ORDER_OK" = "yes" ]; then pass "report: composite scores ordering correct"; else fail "report: composite scores ordering correct (got $CS_BEST $CS_SECOND $CS_THIRD $CS_WORST)"; fi

# --- Round 4: normalized_metrics field ---
NM_COUNT=$(echo "$REPORT" | jq '.normalized_metrics | length')
if [ "$NM_COUNT" = "4" ]; then pass "report: normalized_metrics has 4 entries"; else fail "report: normalized_metrics has 4 entries (got $NM_COUNT)"; fi

# Best experiment should have train_loss normalized=1.0 (lowest loss, minimize)
NM_BEST_TL=$(echo "$REPORT" | jq '.normalized_metrics["exp_dropout=0.1_embedding_dim=128"].train_loss')
if [ "$NM_BEST_TL" = "1" ]; then pass "report: normalized train_loss=1.0 for best exp"; else fail "report: normalized train_loss=1.0 for best exp (got $NM_BEST_TL)"; fi

# Worst experiment should have train_loss normalized=0
NM_WORST_TL=$(echo "$REPORT" | jq '.normalized_metrics["exp_dropout=0.3_embedding_dim=256"].train_loss')
if [ "$NM_WORST_TL" = "0" ]; then pass "report: normalized train_loss=0 for worst exp"; else fail "report: normalized train_loss=0 for worst exp (got $NM_WORST_TL)"; fi

# corruption_rate is constant → normalized=0.5 for all
NM_CR=$(echo "$REPORT" | jq '.normalized_metrics["exp_dropout=0.1_embedding_dim=128"].corruption_rate')
NM_CR_OK=$(echo "$NM_CR" | awk '{if ($1 > 0.499 && $1 < 0.501) print "yes"; else print "no"}')
if [ "$NM_CR_OK" = "yes" ]; then pass "report: constant metric normalized=0.5"; else fail "report: constant metric normalized=0.5 (got $NM_CR)"; fi

# Check number of metrics per experiment in normalized_metrics (6 objective metrics)
NM_MCOUNT=$(echo "$REPORT" | jq '.normalized_metrics["exp_dropout=0.1_embedding_dim=128"] | length')
if [ "$NM_MCOUNT" = "6" ]; then pass "report: normalized_metrics has 6 metrics per exp"; else fail "report: normalized_metrics has 6 metrics per exp (got $NM_MCOUNT)"; fi

# --- Round 4: metric_importance field ---
MI_COUNT=$(echo "$REPORT" | jq '.metric_importance | length')
if [ "$MI_COUNT" = "6" ]; then pass "report: metric_importance has 6 entries"; else fail "report: metric_importance has 6 entries (got $MI_COUNT)"; fi

# corruption_rate importance should be 0 (constant metric → all normalized to 0.5 → std=0)
MI_CR=$(echo "$REPORT" | jq '.metric_importance.corruption_rate')
if [ "$MI_CR" = "0" ]; then pass "report: importance=0 for constant metric"; else fail "report: importance=0 for constant metric (got $MI_CR)"; fi

# train_loss importance ~0.5054 (sample std of [1.0, 0.865, 0.135, 0.0])
MI_TL=$(echo "$REPORT" | jq '.metric_importance.train_loss')
MI_TL_OK=$(echo "$MI_TL" | awk '{if ($1 > 0.504 && $1 < 0.507) print "yes"; else print "no"}')
if [ "$MI_TL_OK" = "yes" ]; then pass "report: train_loss importance ~0.5054"; else fail "report: train_loss importance ~0.5054 (got $MI_TL)"; fi

# eval_accuracy importance ~0.5774 (sample std of [1.0, 1.0, 0.0, 0.0])
MI_EA=$(echo "$REPORT" | jq '.metric_importance.eval_accuracy')
MI_EA_OK=$(echo "$MI_EA" | awk '{if ($1 > 0.576 && $1 < 0.579) print "yes"; else print "no"}')
if [ "$MI_EA_OK" = "yes" ]; then pass "report: eval_accuracy importance ~0.5774"; else fail "report: eval_accuracy importance ~0.5774 (got $MI_EA)"; fi

# --- Round 4: score_sensitivity field ---
SS_COUNT=$(echo "$REPORT" | jq '.score_sensitivity | length')
if [ "$SS_COUNT" = "6" ]; then pass "report: score_sensitivity has 6 entries"; else fail "report: score_sensitivity has 6 entries (got $SS_COUNT)"; fi

# Removing any metric should not change best experiment (d01e128 dominates)
SS_CR_BEST=$(echo "$REPORT" | jq -r '.score_sensitivity.corruption_rate.best_without')
if [ "$SS_CR_BEST" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "report: sensitivity corruption_rate best_without unchanged"
else
    fail "report: sensitivity corruption_rate best_without unchanged (got $SS_CR_BEST)"
fi

SS_TL_BEST=$(echo "$REPORT" | jq -r '.score_sensitivity.train_loss.best_without')
if [ "$SS_TL_BEST" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "report: sensitivity train_loss best_without unchanged"
else
    fail "report: sensitivity train_loss best_without unchanged (got $SS_TL_BEST)"
fi

# Removing corruption_rate (constant metric) → max_composite = 1.0
SS_CR_MAX=$(echo "$REPORT" | jq '.score_sensitivity.corruption_rate.max_composite')
if [ "$SS_CR_MAX" = "1" ]; then pass "report: sensitivity removing constant → max_composite=1.0"; else fail "report: sensitivity removing constant → max_composite=1.0 (got $SS_CR_MAX)"; fi

# Removing train_loss → max_composite = 0.9
SS_TL_MAX=$(echo "$REPORT" | jq '.score_sensitivity.train_loss.max_composite')
SS_TL_MAX_OK=$(echo "$SS_TL_MAX" | awk '{if ($1 > 0.899 && $1 < 0.901) print "yes"; else print "no"}')
if [ "$SS_TL_MAX_OK" = "yes" ]; then pass "report: sensitivity removing train_loss → max_composite ~0.9"; else fail "report: sensitivity removing train_loss → max_composite ~0.9 (got $SS_TL_MAX)"; fi

# ===== ARTIFACT TESTS =====

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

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

# ===== COMPARE TESTS (from Round 2) =====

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

COMP_P0=$(echo "$COMP" | jq -r '.pipelines[0]')
COMP_P1=$(echo "$COMP" | jq -r '.pipelines[1]')
if [ "$COMP_P0" = "comp-pipeline-a" ] && [ "$COMP_P1" = "comp-pipeline-b" ]; then
    pass "compare: pipelines array correct"
else
    fail "compare: pipelines array correct (got $COMP_P0, $COMP_P1)"
fi

COMP_SM_COUNT=$(echo "$COMP" | jq '.shared_metrics | length')
if [ "$COMP_SM_COUNT" = "2" ]; then pass "compare: 2 shared metrics"; else fail "compare: 2 shared metrics (got $COMP_SM_COUNT)"; fi

COMP_TOTAL=$(echo "$COMP" | jq '.summary.total_experiments')
if [ "$COMP_TOTAL" = "4" ]; then pass "compare: 4 total experiments"; else fail "compare: 4 total experiments (got $COMP_TOTAL)"; fi

RANK1_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 1)] | .[0].id')
if [ "$RANK1_ID" = "exp_x=1" ]; then pass "compare: exp_x=1 is rank 1"; else fail "compare: exp_x=1 is rank 1 (got $RANK1_ID)"; fi

RANK2_ID=$(echo "$COMP" | jq -r '[.experiments[] | select(.rank == 2)] | .[0].id')
if [ "$RANK2_ID" = "exp_y=4" ]; then pass "compare: exp_y=4 is rank 2"; else fail "compare: exp_y=4 is rank 2 (got $RANK2_ID)"; fi

RANK1_SCORE=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].composite_score')
SCORE_OK=$(echo "$RANK1_SCORE" | awk '{if ($1 > 0.851 && $1 < 0.854) print "yes"; else print "no"}')
if [ "$SCORE_OK" = "yes" ]; then pass "compare: exp_x=1 composite ~0.8525"; else fail "compare: exp_x=1 composite ~0.8525 (got $RANK1_SCORE)"; fi

COMP_PARETO_COUNT=$(echo "$COMP" | jq '.pareto_frontier | length')
if [ "$COMP_PARETO_COUNT" = "2" ]; then pass "compare: 2 Pareto-optimal experiments"; else fail "compare: 2 Pareto-optimal experiments (got $COMP_PARETO_COUNT)"; fi

DEPTH_X1=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=1")] | .[0].dominance_depth')
if [ "$DEPTH_X1" = "0" ]; then pass "compare: exp_x=1 dominance_depth=0"; else fail "compare: exp_x=1 dominance_depth=0 (got $DEPTH_X1)"; fi

DEPTH_Y3=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_y=3")] | .[0].dominance_depth')
if [ "$DEPTH_Y3" = "1" ]; then pass "compare: exp_y=3 dominance_depth=1"; else fail "compare: exp_y=3 dominance_depth=1 (got $DEPTH_Y3)"; fi

DEPTH_X2=$(echo "$COMP" | jq '[.experiments[] | select(.id == "exp_x=2")] | .[0].dominance_depth')
if [ "$DEPTH_X2" = "2" ]; then pass "compare: exp_x=2 dominance_depth=2"; else fail "compare: exp_x=2 dominance_depth=2 (got $DEPTH_X2)"; fi

COMP_CORR_KEY="metric_a_vs_metric_b"
COMP_TAU=$(echo "$COMP" | jq ".correlations.${COMP_CORR_KEY}.kendall_tau")
TAU_OK=$(echo "$COMP_TAU" | awk '{if ($1 > -0.334 && $1 < -0.332) print "yes"; else print "no"}')
if [ "$TAU_OK" = "yes" ]; then pass "compare: Kendall tau-b ~-0.3333"; else fail "compare: Kendall tau-b ~-0.3333 (got $COMP_TAU)"; fi

COMP_RHO=$(echo "$COMP" | jq ".correlations.${COMP_CORR_KEY}.spearman_rho")
RHO_OK=$(echo "$COMP_RHO" | awk '{if ($1 > -0.41 && $1 < -0.39) print "yes"; else print "no"}')
if [ "$RHO_OK" = "yes" ]; then pass "compare: Spearman rho ~-0.4"; else fail "compare: Spearman rho ~-0.4 (got $COMP_RHO)"; fi

# --- Kendall tau-b with TIED values ---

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

COMP_TIE_TAU=$(echo "$COMP_TIE" | jq '.correlations.metric_a_vs_metric_b.kendall_tau')
TAU_TIE_OK=$(echo "$COMP_TIE_TAU" | awk '{if ($1 > -0.001 && $1 < 0.001) print "yes"; else print "no"}')
if [ "$TAU_TIE_OK" = "yes" ]; then pass "compare: Kendall tau-b with ties = 0.0"; else fail "compare: Kendall tau-b with ties = 0.0 (got $COMP_TIE_TAU)"; fi

COMP_TIE_RHO=$(echo "$COMP_TIE" | jq '.correlations.metric_a_vs_metric_b.spearman_rho')
RHO_TIE_OK=$(echo "$COMP_TIE_RHO" | awk '{if ($1 > 0.09 && $1 < 0.11) print "yes"; else print "no"}')
if [ "$RHO_TIE_OK" = "yes" ]; then pass "compare: Spearman rho with ties ~0.1"; else fail "compare: Spearman rho with ties ~0.1 (got $COMP_TIE_RHO)"; fi

DEPTH_TIE_Z3=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=3")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z3" = "0" ]; then pass "compare: tie test exp_z=3 depth=0"; else fail "compare: tie test exp_z=3 depth=0 (got $DEPTH_TIE_Z3)"; fi

DEPTH_TIE_Z2=$(echo "$COMP_TIE" | jq '[.experiments[] | select(.id == "exp_z=2")] | .[0].dominance_depth')
if [ "$DEPTH_TIE_Z2" = "2" ]; then pass "compare: tie test exp_z=2 depth=2"; else fail "compare: tie test exp_z=2 depth=2 (got $DEPTH_TIE_Z2)"; fi

# --- Correlation with n < 3 ---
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

REAL_SM_COUNT=$(echo "$COMP_REAL" | jq '.shared_metrics | length')
if [ "$REAL_SM_COUNT" = "6" ]; then pass "compare: 6 shared metrics across real pipelines"; else fail "compare: 6 shared metrics across real pipelines (got $REAL_SM_COUNT)"; fi

REAL_TOTAL=$(echo "$COMP_REAL" | jq '.summary.total_experiments')
if [ "$REAL_TOTAL" = "16" ]; then pass "compare: 16 total experiments"; else fail "compare: 16 total experiments (got $REAL_TOTAL)"; fi

REAL_CORR_COUNT=$(echo "$COMP_REAL" | jq '.correlations | keys | length')
if [ "$REAL_CORR_COUNT" = "15" ]; then pass "compare: 15 correlation pairs"; else fail "compare: 15 correlation pairs (got $REAL_CORR_COUNT)"; fi

# ===== SWEEP TESTS (Round 3) =====

# --- Sweep error cases ---

SWEEP_ERR1=$(./mlpipe sweep 2>&1)
if [ $? -ne 0 ]; then pass "sweep: no args exits 1"; else fail "sweep: no args exits 1"; fi

SWEEP_ERR2=$(./mlpipe sweep pipelines/image_classifier.yaml --metric nonexistent_metric --param learning_rate 2>&1)
if [ $? -ne 0 ]; then pass "sweep: invalid metric exits 1"; else fail "sweep: invalid metric exits 1"; fi
if echo "$SWEEP_ERR2" | grep -qi "not found\|not.*found"; then pass "sweep: invalid metric error message"; else fail "sweep: invalid metric error message"; fi

SWEEP_ERR3=$(./mlpipe sweep pipelines/image_classifier.yaml --metric train_loss --param nonexistent_param 2>&1)
if [ $? -ne 0 ]; then pass "sweep: invalid param exits 1"; else fail "sweep: invalid param exits 1"; fi
if echo "$SWEEP_ERR3" | grep -qi "not found\|not.*found"; then pass "sweep: invalid param error message"; else fail "sweep: invalid param error message"; fi

# --- Main sweep test: image_classifier train_loss by learning_rate ---

SWEEP=$(./mlpipe sweep pipelines/image_classifier.yaml --metric train_loss --param learning_rate 2>/dev/null)
SWEEP_EXIT=$?
if [ $SWEEP_EXIT -eq 0 ]; then pass "sweep: exits 0"; else fail "sweep: exits 0 (exit=$SWEEP_EXIT, out=$SWEEP)"; fi

SWEEP_PARAM=$(echo "$SWEEP" | jq -r '.parameter')
if [ "$SWEEP_PARAM" = "learning_rate" ]; then pass "sweep: parameter field correct"; else fail "sweep: parameter field correct (got $SWEEP_PARAM)"; fi

SWEEP_METRIC=$(echo "$SWEEP" | jq -r '.metric')
if [ "$SWEEP_METRIC" = "train_loss" ]; then pass "sweep: metric field correct"; else fail "sweep: metric field correct (got $SWEEP_METRIC)"; fi

SWEEP_OBJ=$(echo "$SWEEP" | jq -r '.objective')
if [ "$SWEEP_OBJ" = "minimize" ]; then pass "sweep: objective field correct"; else fail "sweep: objective field correct (got $SWEEP_OBJ)"; fi

SWEEP_GROUPS=$(echo "$SWEEP" | jq '.groups | length')
if [ "$SWEEP_GROUPS" = "3" ]; then pass "sweep: 3 groups"; else fail "sweep: 3 groups (got $SWEEP_GROUPS)"; fi

SWEEP_G0_VAL=$(echo "$SWEEP" | jq -r '.groups[0].value')
SWEEP_G1_VAL=$(echo "$SWEEP" | jq -r '.groups[1].value')
SWEEP_G2_VAL=$(echo "$SWEEP" | jq -r '.groups[2].value')
if [ "$SWEEP_G0_VAL" = "0.001" ] && [ "$SWEEP_G1_VAL" = "0.01" ] && [ "$SWEEP_G2_VAL" = "0.1" ]; then
    pass "sweep: groups sorted alphabetically by value"
else
    fail "sweep: groups sorted alphabetically by value (got $SWEEP_G0_VAL, $SWEEP_G1_VAL, $SWEEP_G2_VAL)"
fi

SWEEP_G0_COUNT=$(echo "$SWEEP" | jq '.groups[0].count')
SWEEP_G1_COUNT=$(echo "$SWEEP" | jq '.groups[1].count')
SWEEP_G2_COUNT=$(echo "$SWEEP" | jq '.groups[2].count')
if [ "$SWEEP_G0_COUNT" = "4" ] && [ "$SWEEP_G1_COUNT" = "4" ] && [ "$SWEEP_G2_COUNT" = "4" ]; then
    pass "sweep: all groups have count=4"
else
    fail "sweep: all groups have count=4 (got $SWEEP_G0_COUNT, $SWEEP_G1_COUNT, $SWEEP_G2_COUNT)"
fi

SWEEP_G0_MEAN=$(echo "$SWEEP" | jq '.groups[0].mean')
G0_MEAN_OK=$(echo "$SWEEP_G0_MEAN" | awk '{if ($1 > 0.532 && $1 < 0.534) print "yes"; else print "no"}')
if [ "$G0_MEAN_OK" = "yes" ]; then pass "sweep: LR=0.001 mean ~0.533"; else fail "sweep: LR=0.001 mean ~0.533 (got $SWEEP_G0_MEAN)"; fi

SWEEP_G1_MEAN=$(echo "$SWEEP" | jq '.groups[1].mean')
G1_MEAN_OK=$(echo "$SWEEP_G1_MEAN" | awk '{if ($1 > 0.622 && $1 < 0.624) print "yes"; else print "no"}')
if [ "$G1_MEAN_OK" = "yes" ]; then pass "sweep: LR=0.01 mean ~0.623"; else fail "sweep: LR=0.01 mean ~0.623 (got $SWEEP_G1_MEAN)"; fi

SWEEP_G2_MEAN=$(echo "$SWEEP" | jq '.groups[2].mean')
G2_MEAN_OK=$(echo "$SWEEP_G2_MEAN" | awk '{if ($1 > 1.522 && $1 < 1.524) print "yes"; else print "no"}')
if [ "$G2_MEAN_OK" = "yes" ]; then pass "sweep: LR=0.1 mean ~1.523"; else fail "sweep: LR=0.1 mean ~1.523 (got $SWEEP_G2_MEAN)"; fi

SWEEP_G0_STD=$(echo "$SWEEP" | jq '.groups[0].std')
G0_STD_OK=$(echo "$SWEEP_G0_STD" | awk '{if ($1 > 0.034 && $1 < 0.035) print "yes"; else print "no"}')
if [ "$G0_STD_OK" = "yes" ]; then pass "sweep: LR=0.001 std ~0.0343"; else fail "sweep: LR=0.001 std ~0.0343 (got $SWEEP_G0_STD)"; fi

SWEEP_G0_MIN=$(echo "$SWEEP" | jq '.groups[0].min')
G0_MIN_OK=$(echo "$SWEEP_G0_MIN" | awk '{if ($1 > 0.491 && $1 < 0.493) print "yes"; else print "no"}')
if [ "$G0_MIN_OK" = "yes" ]; then pass "sweep: LR=0.001 min ~0.492"; else fail "sweep: LR=0.001 min ~0.492 (got $SWEEP_G0_MIN)"; fi

SWEEP_G0_MAX=$(echo "$SWEEP" | jq '.groups[0].max')
G0_MAX_OK=$(echo "$SWEEP_G0_MAX" | awk '{if ($1 > 0.573 && $1 < 0.575) print "yes"; else print "no"}')
if [ "$G0_MAX_OK" = "yes" ]; then pass "sweep: LR=0.001 max ~0.574"; else fail "sweep: LR=0.001 max ~0.574 (got $SWEEP_G0_MAX)"; fi

SWEEP_F=$(echo "$SWEEP" | jq '.anova_f')
F_NOT_NULL=$(echo "$SWEEP_F" | awk '{if ($1 != "null") print "yes"; else print "no"}')
if [ "$F_NOT_NULL" = "yes" ]; then pass "sweep: anova_f is not null"; else fail "sweep: anova_f is not null (got $SWEEP_F)"; fi

F_OK=$(echo "$SWEEP_F" | awk '{if ($1 > 1019 && $1 < 1022) print "yes"; else print "no"}')
if [ "$F_OK" = "yes" ]; then pass "sweep: anova_f ~1020.5"; else fail "sweep: anova_f ~1020.5 (got $SWEEP_F)"; fi

SWEEP_BEST=$(echo "$SWEEP" | jq -r '.best_value')
if [ "$SWEEP_BEST" = "0.001" ]; then pass "sweep: best_value=0.001 (minimize)"; else fail "sweep: best_value=0.001 (minimize) (got $SWEEP_BEST)"; fi

SWEEP_ES=$(echo "$SWEEP" | jq '.effect_size')
ES_NOT_NULL=$(echo "$SWEEP_ES" | awk '{if ($1 != "null") print "yes"; else print "no"}')
if [ "$ES_NOT_NULL" = "yes" ]; then pass "sweep: effect_size is not null"; else fail "sweep: effect_size is not null (got $SWEEP_ES)"; fi

ES_OK=$(echo "$SWEEP_ES" | awk '{if ($1 > 28.5 && $1 < 29.2) print "yes"; else print "no"}')
if [ "$ES_OK" = "yes" ]; then pass "sweep: effect_size ~28.89"; else fail "sweep: effect_size ~28.89 (got $SWEEP_ES)"; fi

# --- Sweep with single-value parameter ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/single_stage.sh << 'SSEOF'
#!/bin/bash
V=$((V_PARAM * 10))
echo "{\"metric\": \"val\", \"value\": $V}"
SSEOF
chmod +x /tmp/single_stage.sh

cat > /tmp/single_group_pipeline.yaml << 'SGEOF'
name: single-group-test
version: "1.0"
parameters:
  v_param:
    type: grid
    values: [1]
  other:
    type: grid
    values: [1, 2, 3]
stages:
  - name: run
    command: "/tmp/single_stage.sh"
    env:
      V_PARAM: "${v_param}"
    metrics:
      - name: val
        objective: maximize
SGEOF

./mlpipe run /tmp/single_group_pipeline.yaml 2>/dev/null
SWEEP_SINGLE=$(./mlpipe sweep /tmp/single_group_pipeline.yaml --metric val --param v_param 2>/dev/null)
SWEEP_SINGLE_EXIT=$?
if [ $SWEEP_SINGLE_EXIT -eq 0 ]; then pass "sweep: single group exits 0"; else fail "sweep: single group exits 0"; fi

SINGLE_GROUPS=$(echo "$SWEEP_SINGLE" | jq '.groups | length')
if [ "$SINGLE_GROUPS" = "1" ]; then pass "sweep: single group has 1 group"; else fail "sweep: single group has 1 group (got $SINGLE_GROUPS)"; fi

SINGLE_F=$(echo "$SWEEP_SINGLE" | jq '.anova_f')
if [ "$SINGLE_F" = "null" ]; then pass "sweep: anova_f null when K<2"; else fail "sweep: anova_f null when K<2 (got $SINGLE_F)"; fi

SINGLE_ES=$(echo "$SWEEP_SINGLE" | jq '.effect_size')
if [ "$SINGLE_ES" = "null" ]; then pass "sweep: effect_size null when K<2"; else fail "sweep: effect_size null when K<2 (got $SINGLE_ES)"; fi

# --- Sweep on text_sentiment train_loss by embedding_dim ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

SWEEP_TS=$(./mlpipe sweep pipelines/text_sentiment.yaml --metric train_loss --param embedding_dim 2>/dev/null)
SWEEP_TS_EXIT=$?
if [ $SWEEP_TS_EXIT -eq 0 ]; then pass "sweep: text_sentiment exits 0"; else fail "sweep: text_sentiment exits 0 (exit=$SWEEP_TS_EXIT)"; fi

SWEEP_TS_GROUPS=$(echo "$SWEEP_TS" | jq '.groups | length')
if [ "$SWEEP_TS_GROUPS" = "2" ]; then pass "sweep: text_sentiment 2 groups by embedding_dim"; else fail "sweep: text_sentiment 2 groups by embedding_dim (got $SWEEP_TS_GROUPS)"; fi

SWEEP_TS_G0=$(echo "$SWEEP_TS" | jq -r '.groups[0].value')
SWEEP_TS_G1=$(echo "$SWEEP_TS" | jq -r '.groups[1].value')
if [ "$SWEEP_TS_G0" = "128" ] && [ "$SWEEP_TS_G1" = "256" ]; then
    pass "sweep: text_sentiment groups sorted (128, 256)"
else
    fail "sweep: text_sentiment groups sorted (got $SWEEP_TS_G0, $SWEEP_TS_G1)"
fi

SWEEP_TS_G0_COUNT=$(echo "$SWEEP_TS" | jq '.groups[0].count')
SWEEP_TS_G1_COUNT=$(echo "$SWEEP_TS" | jq '.groups[1].count')
if [ "$SWEEP_TS_G0_COUNT" = "2" ] && [ "$SWEEP_TS_G1_COUNT" = "2" ]; then
    pass "sweep: text_sentiment 2 per group"
else
    fail "sweep: text_sentiment 2 per group (got $SWEEP_TS_G0_COUNT, $SWEEP_TS_G1_COUNT)"
fi

SWEEP_TS_G0_MEAN=$(echo "$SWEEP_TS" | jq '.groups[0].mean')
TS_G0_MEAN_OK=$(echo "$SWEEP_TS_G0_MEAN" | awk '{if ($1 > 0.607 && $1 < 0.609) print "yes"; else print "no"}')
if [ "$TS_G0_MEAN_OK" = "yes" ]; then pass "sweep: emb=128 mean ~0.608"; else fail "sweep: emb=128 mean ~0.608 (got $SWEEP_TS_G0_MEAN)"; fi

SWEEP_TS_BEST=$(echo "$SWEEP_TS" | jq -r '.best_value')
if [ "$SWEEP_TS_BEST" = "128" ]; then pass "sweep: text_sentiment best_value=128"; else fail "sweep: text_sentiment best_value=128 (got $SWEEP_TS_BEST)"; fi

SWEEP_TS_F=$(echo "$SWEEP_TS" | jq '.anova_f')
if [ "$SWEEP_TS_F" != "null" ]; then pass "sweep: text_sentiment anova_f non-null"; else fail "sweep: text_sentiment anova_f non-null"; fi

# ===== ROUND 4: COMPOSITE SCORING CONFLICT TEST =====
# This test creates an inline pipeline where composite scoring and rank-based
# scoring give DIFFERENT best_experiment results, proving the conflict.
# Under rank-sum: all tied at avg rank 2.0, so exp_v=a wins alphabetically
# Under composite: exp_v=b wins with score 0.746

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/conflict_stage.sh << 'CFLEOF'
#!/bin/bash
case "$V" in
  a) echo '{"metric": "metric1", "value": 10}'; echo '{"metric": "metric2", "value": 8}' ;;
  b) echo '{"metric": "metric1", "value": 8}'; echo '{"metric": "metric2", "value": 3}' ;;
  c) echo '{"metric": "metric1", "value": 1}'; echo '{"metric": "metric2", "value": 1}' ;;
esac
CFLEOF
chmod +x /tmp/conflict_stage.sh

cat > /tmp/conflict_pipeline.yaml << 'CFLPEOF'
name: conflict-test
version: "1.0"
parameters:
  v:
    type: grid
    values: ["a", "b", "c"]
stages:
  - name: compute
    command: "/tmp/conflict_stage.sh"
    env:
      V: "${v}"
    metrics:
      - name: metric1
        objective: maximize
      - name: metric2
        objective: minimize
CFLPEOF

./mlpipe run /tmp/conflict_pipeline.yaml 2>/dev/null
CONFLICT_REPORT=$(./mlpipe report /tmp/conflict_pipeline.yaml 2>/dev/null)
CONFLICT_EXIT=$?
if [ $CONFLICT_EXIT -eq 0 ]; then pass "conflict: report exits 0"; else fail "conflict: report exits 0 (exit=$CONFLICT_EXIT)"; fi

# composite_scores field exists
CONFLICT_CS_COUNT=$(echo "$CONFLICT_REPORT" | jq '.composite_scores | length')
if [ "$CONFLICT_CS_COUNT" = "3" ]; then pass "conflict: composite_scores has 3 entries"; else fail "conflict: composite_scores has 3 entries (got $CONFLICT_CS_COUNT)"; fi

# Verify composite scores: a=0.5, b=0.746, c=0.5
CONFLICT_CS_A=$(echo "$CONFLICT_REPORT" | jq '.composite_scores["exp_v=a"]')
CS_A_OK=$(echo "$CONFLICT_CS_A" | awk '{if ($1 > 0.499 && $1 < 0.501) print "yes"; else print "no"}')
if [ "$CS_A_OK" = "yes" ]; then pass "conflict: exp_v=a composite ~0.5"; else fail "conflict: exp_v=a composite ~0.5 (got $CONFLICT_CS_A)"; fi

CONFLICT_CS_B=$(echo "$CONFLICT_REPORT" | jq '.composite_scores["exp_v=b"]')
CS_B_OK=$(echo "$CONFLICT_CS_B" | awk '{if ($1 > 0.745 && $1 < 0.747) print "yes"; else print "no"}')
if [ "$CS_B_OK" = "yes" ]; then pass "conflict: exp_v=b composite ~0.746"; else fail "conflict: exp_v=b composite ~0.746 (got $CONFLICT_CS_B)"; fi

CONFLICT_CS_C=$(echo "$CONFLICT_REPORT" | jq '.composite_scores["exp_v=c"]')
CS_C_OK=$(echo "$CONFLICT_CS_C" | awk '{if ($1 > 0.499 && $1 < 0.501) print "yes"; else print "no"}')
if [ "$CS_C_OK" = "yes" ]; then pass "conflict: exp_v=c composite ~0.5"; else fail "conflict: exp_v=c composite ~0.5 (got $CONFLICT_CS_C)"; fi

# best_experiment must be exp_v=b (highest composite), NOT exp_v=a (old rank-based)
CONFLICT_BEST=$(echo "$CONFLICT_REPORT" | jq -r '.best_experiment')
if [ "$CONFLICT_BEST" = "exp_v=b" ]; then
    pass "conflict: best_experiment = exp_v=b (composite winner, not rank-based)"
else
    fail "conflict: best_experiment = exp_v=b (got $CONFLICT_BEST; rank-based would give exp_v=a)"
fi

# metric_rankings should still use ordinal ranks (unchanged)
CONFLICT_MR_COUNT=$(echo "$CONFLICT_REPORT" | jq '.metric_rankings | keys | length')
if [ "$CONFLICT_MR_COUNT" = "2" ]; then pass "conflict: metric_rankings has 2 metrics"; else fail "conflict: metric_rankings has 2 metrics (got $CONFLICT_MR_COUNT)"; fi

# --- Conflict: normalized_metrics ---
CONFLICT_NM_COUNT=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics | length')
if [ "$CONFLICT_NM_COUNT" = "3" ]; then pass "conflict: normalized_metrics has 3 entries"; else fail "conflict: normalized_metrics has 3 entries (got $CONFLICT_NM_COUNT)"; fi

# exp_v=a: metric1(max)=1.0, metric2(min)=0.0
CONFLICT_NM_A_M1=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=a"].metric1')
if [ "$CONFLICT_NM_A_M1" = "1" ]; then pass "conflict: exp_v=a metric1 normalized=1.0"; else fail "conflict: exp_v=a metric1 normalized=1.0 (got $CONFLICT_NM_A_M1)"; fi

CONFLICT_NM_A_M2=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=a"].metric2')
if [ "$CONFLICT_NM_A_M2" = "0" ]; then pass "conflict: exp_v=a metric2 normalized=0.0"; else fail "conflict: exp_v=a metric2 normalized=0.0 (got $CONFLICT_NM_A_M2)"; fi

# exp_v=b: metric1(max)=7/9≈0.7778, metric2(min)=5/7≈0.7143
CONFLICT_NM_B_M1=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=b"].metric1')
CNM_B_M1_OK=$(echo "$CONFLICT_NM_B_M1" | awk '{if ($1 > 0.777 && $1 < 0.779) print "yes"; else print "no"}')
if [ "$CNM_B_M1_OK" = "yes" ]; then pass "conflict: exp_v=b metric1 normalized ~0.7778"; else fail "conflict: exp_v=b metric1 normalized ~0.7778 (got $CONFLICT_NM_B_M1)"; fi

CONFLICT_NM_B_M2=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=b"].metric2')
CNM_B_M2_OK=$(echo "$CONFLICT_NM_B_M2" | awk '{if ($1 > 0.713 && $1 < 0.716) print "yes"; else print "no"}')
if [ "$CNM_B_M2_OK" = "yes" ]; then pass "conflict: exp_v=b metric2 normalized ~0.7143"; else fail "conflict: exp_v=b metric2 normalized ~0.7143 (got $CONFLICT_NM_B_M2)"; fi

# exp_v=c: metric1(max)=0.0, metric2(min)=1.0
CONFLICT_NM_C_M1=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=c"].metric1')
if [ "$CONFLICT_NM_C_M1" = "0" ]; then pass "conflict: exp_v=c metric1 normalized=0.0"; else fail "conflict: exp_v=c metric1 normalized=0.0 (got $CONFLICT_NM_C_M1)"; fi

CONFLICT_NM_C_M2=$(echo "$CONFLICT_REPORT" | jq '.normalized_metrics["exp_v=c"].metric2')
if [ "$CONFLICT_NM_C_M2" = "1" ]; then pass "conflict: exp_v=c metric2 normalized=1.0"; else fail "conflict: exp_v=c metric2 normalized=1.0 (got $CONFLICT_NM_C_M2)"; fi

# --- Conflict: metric_importance ---
CONFLICT_MI_COUNT=$(echo "$CONFLICT_REPORT" | jq '.metric_importance | length')
if [ "$CONFLICT_MI_COUNT" = "2" ]; then pass "conflict: metric_importance has 2 entries"; else fail "conflict: metric_importance has 2 entries (got $CONFLICT_MI_COUNT)"; fi

# metric1 importance ~0.5251 (sample std of [1.0, 7/9, 0.0])
CONFLICT_MI_M1=$(echo "$CONFLICT_REPORT" | jq '.metric_importance.metric1')
CMI_M1_OK=$(echo "$CONFLICT_MI_M1" | awk '{if ($1 > 0.524 && $1 < 0.527) print "yes"; else print "no"}')
if [ "$CMI_M1_OK" = "yes" ]; then pass "conflict: metric1 importance ~0.5251"; else fail "conflict: metric1 importance ~0.5251 (got $CONFLICT_MI_M1)"; fi

# metric2 importance ~0.5151 (sample std of [0.0, 5/7, 1.0])
CONFLICT_MI_M2=$(echo "$CONFLICT_REPORT" | jq '.metric_importance.metric2')
CMI_M2_OK=$(echo "$CONFLICT_MI_M2" | awk '{if ($1 > 0.514 && $1 < 0.517) print "yes"; else print "no"}')
if [ "$CMI_M2_OK" = "yes" ]; then pass "conflict: metric2 importance ~0.5151"; else fail "conflict: metric2 importance ~0.5151 (got $CONFLICT_MI_M2)"; fi

# --- Conflict: score_sensitivity ---
CONFLICT_SS_COUNT=$(echo "$CONFLICT_REPORT" | jq '.score_sensitivity | length')
if [ "$CONFLICT_SS_COUNT" = "2" ]; then pass "conflict: score_sensitivity has 2 entries"; else fail "conflict: score_sensitivity has 2 entries (got $CONFLICT_SS_COUNT)"; fi

# Remove metric1 → only metric2 remains → best=exp_v=c (highest metric2 normalized=1.0)
CONFLICT_SS_M1_BEST=$(echo "$CONFLICT_REPORT" | jq -r '.score_sensitivity.metric1.best_without')
if [ "$CONFLICT_SS_M1_BEST" = "exp_v=c" ]; then
    pass "conflict: sensitivity metric1 best_without=exp_v=c"
else
    fail "conflict: sensitivity metric1 best_without=exp_v=c (got $CONFLICT_SS_M1_BEST)"
fi

CONFLICT_SS_M1_MAX=$(echo "$CONFLICT_REPORT" | jq '.score_sensitivity.metric1.max_composite')
if [ "$CONFLICT_SS_M1_MAX" = "1" ]; then pass "conflict: sensitivity metric1 max_composite=1.0"; else fail "conflict: sensitivity metric1 max_composite=1.0 (got $CONFLICT_SS_M1_MAX)"; fi

# Remove metric2 → only metric1 remains → best=exp_v=a (highest metric1 normalized=1.0)
CONFLICT_SS_M2_BEST=$(echo "$CONFLICT_REPORT" | jq -r '.score_sensitivity.metric2.best_without')
if [ "$CONFLICT_SS_M2_BEST" = "exp_v=a" ]; then
    pass "conflict: sensitivity metric2 best_without=exp_v=a"
else
    fail "conflict: sensitivity metric2 best_without=exp_v=a (got $CONFLICT_SS_M2_BEST)"
fi

CONFLICT_SS_M2_MAX=$(echo "$CONFLICT_REPORT" | jq '.score_sensitivity.metric2.max_composite')
if [ "$CONFLICT_SS_M2_MAX" = "1" ]; then pass "conflict: sensitivity metric2 max_composite=1.0"; else fail "conflict: sensitivity metric2 max_composite=1.0 (got $CONFLICT_SS_M2_MAX)"; fi

# ===== ROUND 4: REPORT-ONLY METRICS EDGE CASE =====
# All metrics have objective "report" → composite_scores={}, best_experiment=alphabetically first

rm -rf /app/.mlpipe

cat > /tmp/report_only_stage.sh << 'ROEOF'
#!/bin/bash
echo "{\"metric\": \"info_metric\", \"value\": $RO_VAL}"
ROEOF
chmod +x /tmp/report_only_stage.sh

cat > /tmp/report_only_pipeline.yaml << 'ROPEOF'
name: report-only-test
version: "1.0"
parameters:
  ro_val:
    type: grid
    values: [10, 20]
stages:
  - name: info
    command: "/tmp/report_only_stage.sh"
    env:
      RO_VAL: "${ro_val}"
    metrics:
      - name: info_metric
        objective: report
ROPEOF

./mlpipe run /tmp/report_only_pipeline.yaml 2>/dev/null
RO_REPORT=$(./mlpipe report /tmp/report_only_pipeline.yaml 2>/dev/null)
RO_EXIT=$?
if [ $RO_EXIT -eq 0 ]; then pass "report-only: report exits 0"; else fail "report-only: report exits 0 (exit=$RO_EXIT)"; fi

# composite_scores should be empty
RO_CS_COUNT=$(echo "$RO_REPORT" | jq '.composite_scores | length')
if [ "$RO_CS_COUNT" = "0" ]; then pass "report-only: composite_scores is empty"; else fail "report-only: composite_scores is empty (got $RO_CS_COUNT)"; fi

# best_experiment should be alphabetically first
RO_BEST=$(echo "$RO_REPORT" | jq -r '.best_experiment')
if [ "$RO_BEST" = "exp_ro_val=10" ]; then
    pass "report-only: best_experiment = alphabetically first"
else
    fail "report-only: best_experiment = alphabetically first (got $RO_BEST)"
fi

# metric_rankings should be empty (no objective metrics)
RO_MR_COUNT=$(echo "$RO_REPORT" | jq '.metric_rankings | keys | length')
if [ "$RO_MR_COUNT" = "0" ]; then pass "report-only: metric_rankings empty"; else fail "report-only: metric_rankings empty (got $RO_MR_COUNT)"; fi

# normalized_metrics should be empty (no objective metrics)
RO_NM_COUNT=$(echo "$RO_REPORT" | jq '.normalized_metrics | length')
if [ "$RO_NM_COUNT" = "0" ]; then pass "report-only: normalized_metrics is empty"; else fail "report-only: normalized_metrics is empty (got $RO_NM_COUNT)"; fi

# metric_importance should be empty (no objective metrics)
RO_MI_COUNT=$(echo "$RO_REPORT" | jq '.metric_importance | length')
if [ "$RO_MI_COUNT" = "0" ]; then pass "report-only: metric_importance is empty"; else fail "report-only: metric_importance is empty (got $RO_MI_COUNT)"; fi

# score_sensitivity should be empty (no objective metrics)
RO_SS_COUNT=$(echo "$RO_REPORT" | jq '.score_sensitivity | length')
if [ "$RO_SS_COUNT" = "0" ]; then pass "report-only: score_sensitivity is empty"; else fail "report-only: score_sensitivity is empty (got $RO_SS_COUNT)"; fi

# metric_summary should still include report metrics
RO_MS_COUNT=$(echo "$RO_REPORT" | jq '.metric_summary | keys | length')
if [ "$RO_MS_COUNT" -ge 1 ] 2>/dev/null; then pass "report-only: metric_summary has entries"; else fail "report-only: metric_summary has entries (got $RO_MS_COUNT)"; fi


# ===== ROUND 5: EXPORT COMMAND =====

# --- Export on text_sentiment (run already done at the top of this test) ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

EXPORT_TS=$(./mlpipe export pipelines/text_sentiment.yaml 2>/dev/null)
EXPORT_TS_EXIT=$?
if [ $EXPORT_TS_EXIT -eq 0 ]; then pass "export: text_sentiment exits 0"; else fail "export: text_sentiment exits 0 (exit=$EXPORT_TS_EXIT)"; fi

# Check header column count
# experiment_id + 2 params + 7*(raw+norm) + composite_score + pareto_optimal = 1+2+14+1+1 = 19
EXPORT_TS_HEADER=$(echo "$EXPORT_TS" | head -1)
EXPORT_TS_COLS=$(echo "$EXPORT_TS_HEADER" | awk -F',' '{print NF}')
if [ "$EXPORT_TS_COLS" = "19" ]; then pass "export: text_sentiment 19 columns"; else fail "export: text_sentiment 19 columns (got $EXPORT_TS_COLS)"; fi

# Check first column is experiment_id
EXPORT_TS_COL1=$(echo "$EXPORT_TS_HEADER" | cut -d',' -f1)
if [ "$EXPORT_TS_COL1" = "experiment_id" ]; then pass "export: first col is experiment_id"; else fail "export: first col is experiment_id (got $EXPORT_TS_COL1)"; fi

# Check last two columns are composite_score and pareto_optimal
EXPORT_TS_LAST2=$(echo "$EXPORT_TS_HEADER" | awk -F',' '{print $(NF-1)","$NF}')
if [ "$EXPORT_TS_LAST2" = "composite_score,pareto_optimal" ]; then
    pass "export: last cols are composite_score,pareto_optimal"
else
    fail "export: last cols are composite_score,pareto_optimal (got $EXPORT_TS_LAST2)"
fi

# Check param columns are in alphabetical order (dropout before embedding_dim)
EXPORT_TS_COL2=$(echo "$EXPORT_TS_HEADER" | cut -d',' -f2)
EXPORT_TS_COL3=$(echo "$EXPORT_TS_HEADER" | cut -d',' -f3)
if [ "$EXPORT_TS_COL2" = "dropout" ] && [ "$EXPORT_TS_COL3" = "embedding_dim" ]; then
    pass "export: params alphabetical (dropout, embedding_dim)"
else
    fail "export: params alphabetical (got $EXPORT_TS_COL2, $EXPORT_TS_COL3)"
fi

# Check that metric columns come in pairs: raw then _norm
# First metric column (col 4) should be corruption_rate, col 5 should be corruption_rate_norm
EXPORT_TS_COL4=$(echo "$EXPORT_TS_HEADER" | cut -d',' -f4)
EXPORT_TS_COL5=$(echo "$EXPORT_TS_HEADER" | cut -d',' -f5)
if [ "$EXPORT_TS_COL4" = "corruption_rate" ] && [ "$EXPORT_TS_COL5" = "corruption_rate_norm" ]; then
    pass "export: metric pair corruption_rate + _norm"
else
    fail "export: metric pair corruption_rate + _norm (got $EXPORT_TS_COL4, $EXPORT_TS_COL5)"
fi

# Check 4 data rows + 1 header = 5 lines total
EXPORT_TS_LINES=$(echo "$EXPORT_TS" | wc -l)
if [ "$EXPORT_TS_LINES" = "5" ]; then pass "export: text_sentiment 5 lines"; else fail "export: text_sentiment 5 lines (got $EXPORT_TS_LINES)"; fi

# Check default sort: alphabetical by experiment_id
EXPORT_TS_ROW1_ID=$(echo "$EXPORT_TS" | sed -n '2p' | cut -d',' -f1)
if [ "$EXPORT_TS_ROW1_ID" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "export: default sort alphabetical (first=d01e128)"
else
    fail "export: default sort alphabetical (got $EXPORT_TS_ROW1_ID)"
fi

# Check parameter extraction: first data row dropout=0.1 embedding_dim=128
EXPORT_TS_ROW1_P1=$(echo "$EXPORT_TS" | sed -n '2p' | cut -d',' -f2)
EXPORT_TS_ROW1_P2=$(echo "$EXPORT_TS" | sed -n '2p' | cut -d',' -f3)
if [ "$EXPORT_TS_ROW1_P1" = "0.1" ] && [ "$EXPORT_TS_ROW1_P2" = "128" ]; then
    pass "export: parameter extraction correct (0.1, 128)"
else
    fail "export: parameter extraction correct (got $EXPORT_TS_ROW1_P1, $EXPORT_TS_ROW1_P2)"
fi

# Check composite_score column (second-to-last field)
EXPORT_TS_ROW1_CS=$(echo "$EXPORT_TS" | sed -n '2p' | awk -F',' '{print $(NF-1)}')
EXPORT_TS_CS_OK=$(echo "$EXPORT_TS_ROW1_CS" | awk '{if ($1 > 0.915 && $1 < 0.918) print "yes"; else print "no"}')
if [ "$EXPORT_TS_CS_OK" = "yes" ]; then pass "export: composite_score ~0.9167 for best"; else fail "export: composite_score ~0.9167 for best (got $EXPORT_TS_ROW1_CS)"; fi

# Check corruption_rate_norm is empty (corruption_rate has objective minimize but is constant=0.02 for all)
# Constant metric → normalized = 0.5
EXPORT_TS_ROW1_CR_NORM=$(echo "$EXPORT_TS" | sed -n '2p' | cut -d',' -f5)
CR_NORM_OK=$(echo "$EXPORT_TS_ROW1_CR_NORM" | awk '{if ($1 > 0.499 && $1 < 0.501) print "yes"; else print "no"}')
if [ "$CR_NORM_OK" = "yes" ]; then pass "export: corruption_rate_norm=0.5 (constant)"; else fail "export: corruption_rate_norm=0.5 (constant) (got $EXPORT_TS_ROW1_CR_NORM)"; fi

# Check num_samples_norm is empty (objective=report)
# num_samples is alphabetically between eval_loss and train_accuracy
# Columns: experiment_id, dropout, embedding_dim, corruption_rate, corruption_rate_norm, eval_accuracy, eval_accuracy_norm, eval_f1, eval_f1_norm, eval_loss, eval_loss_norm, num_samples, num_samples_norm, train_accuracy, train_accuracy_norm, train_loss, train_loss_norm, composite_score, pareto_optimal
# num_samples_norm is column 13
EXPORT_TS_ROW1_NS_NORM=$(echo "$EXPORT_TS" | sed -n '2p' | cut -d',' -f13)
if [ -z "$EXPORT_TS_ROW1_NS_NORM" ]; then pass "export: num_samples_norm is empty (report objective)"; else fail "export: num_samples_norm is empty (report objective) (got '$EXPORT_TS_ROW1_NS_NORM')"; fi

# Check pareto_optimal column
# exp_dropout=0.1_embedding_dim=128 is the only Pareto-optimal (dominates all others)
EXPORT_TS_ROW1_PARETO=$(echo "$EXPORT_TS" | sed -n '2p' | awk -F',' '{print $NF}')
if [ "$EXPORT_TS_ROW1_PARETO" = "yes" ]; then pass "export: d01e128 is Pareto-optimal"; else fail "export: d01e128 is Pareto-optimal (got $EXPORT_TS_ROW1_PARETO)"; fi

# Check that only d01e128 is Pareto-optimal
EXPORT_TS_PARETO_YES=$(echo "$EXPORT_TS" | tail -n +2 | awk -F',' '{print $NF}' | grep -c "yes")
if [ "$EXPORT_TS_PARETO_YES" = "1" ]; then pass "export: exactly 1 Pareto-optimal experiment"; else fail "export: exactly 1 Pareto-optimal experiment (got $EXPORT_TS_PARETO_YES)"; fi

# --- Export with --sort-by composite_score --descending ---
EXPORT_TS_SORTED=$(./mlpipe export pipelines/text_sentiment.yaml --sort-by composite_score --descending 2>/dev/null)
EXPORT_SORT_EXIT=$?
if [ $EXPORT_SORT_EXIT -eq 0 ]; then pass "export: sort-by exits 0"; else fail "export: sort-by exits 0 (exit=$EXPORT_SORT_EXIT)"; fi

# First data row should be the best experiment (highest composite)
EXPORT_SORTED_ROW1_ID=$(echo "$EXPORT_TS_SORTED" | sed -n '2p' | cut -d',' -f1)
if [ "$EXPORT_SORTED_ROW1_ID" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "export: sort descending composite first=best exp"
else
    fail "export: sort descending composite first=best exp (got $EXPORT_SORTED_ROW1_ID)"
fi

# --- Export with invalid sort column → error ---
./mlpipe export pipelines/text_sentiment.yaml --sort-by nonexistent 2>/dev/null
EXPORT_INVALID_EXIT=$?
if [ $EXPORT_INVALID_EXIT -ne 0 ]; then pass "export: invalid sort column exits non-zero"; else fail "export: invalid sort column exits non-zero"; fi

# --- Export with --format json ---
EXPORT_JSON=$(./mlpipe export pipelines/text_sentiment.yaml --format json 2>/dev/null)
EXPORT_JSON_EXIT=$?
if [ $EXPORT_JSON_EXIT -eq 0 ]; then pass "export: json format exits 0"; else fail "export: json format exits 0 (exit=$EXPORT_JSON_EXIT)"; fi

# JSON should be a valid array with 4 elements
EXPORT_JSON_LEN=$(echo "$EXPORT_JSON" | jq 'length')
if [ "$EXPORT_JSON_LEN" = "4" ]; then pass "export: json has 4 elements"; else fail "export: json has 4 elements (got $EXPORT_JSON_LEN)"; fi

# JSON first element should have experiment_id (string)
EXPORT_JSON_EID=$(echo "$EXPORT_JSON" | jq -r '.[0].experiment_id')
if [ "$EXPORT_JSON_EID" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "export: json first element experiment_id correct"
else
    fail "export: json first element experiment_id correct (got $EXPORT_JSON_EID)"
fi

# JSON composite_score should be a number (not string)
EXPORT_JSON_CS_TYPE=$(echo "$EXPORT_JSON" | jq '.[0].composite_score | type')
if [ "$EXPORT_JSON_CS_TYPE" = "\"number\"" ]; then pass "export: json composite_score is number"; else fail "export: json composite_score is number (got $EXPORT_JSON_CS_TYPE)"; fi

# JSON pareto_optimal should be a string
EXPORT_JSON_PO_TYPE=$(echo "$EXPORT_JSON" | jq '.[0].pareto_optimal | type')
if [ "$EXPORT_JSON_PO_TYPE" = "\"string\"" ]; then pass "export: json pareto_optimal is string"; else fail "export: json pareto_optimal is string (got $EXPORT_JSON_PO_TYPE)"; fi

# JSON num_samples_norm should be null (report objective → empty)
EXPORT_JSON_NS_NORM=$(echo "$EXPORT_JSON" | jq '.[0].num_samples_norm')
if [ "$EXPORT_JSON_NS_NORM" = "null" ]; then pass "export: json num_samples_norm is null"; else fail "export: json num_samples_norm is null (got $EXPORT_JSON_NS_NORM)"; fi

# --- Export with --format markdown ---
EXPORT_MD=$(./mlpipe export pipelines/text_sentiment.yaml --format markdown 2>/dev/null)
EXPORT_MD_EXIT=$?
if [ $EXPORT_MD_EXIT -eq 0 ]; then pass "export: markdown format exits 0"; else fail "export: markdown format exits 0 (exit=$EXPORT_MD_EXIT)"; fi

# Markdown should have 6 lines (header + separator + 4 data rows)
EXPORT_MD_LINES=$(echo "$EXPORT_MD" | wc -l)
if [ "$EXPORT_MD_LINES" = "6" ]; then pass "export: markdown 6 lines"; else fail "export: markdown 6 lines (got $EXPORT_MD_LINES)"; fi

# Markdown header starts and ends with |
EXPORT_MD_HEADER=$(echo "$EXPORT_MD" | head -1)
EXPORT_MD_H_OK=$(echo "$EXPORT_MD_HEADER" | grep -c '^|.*|$')
if [ "$EXPORT_MD_H_OK" = "1" ]; then pass "export: markdown header has pipes"; else fail "export: markdown header has pipes"; fi

# Markdown separator row has --- for first 3 cols and ---: for numeric cols
EXPORT_MD_SEP=$(echo "$EXPORT_MD" | sed -n '2p')
EXPORT_MD_SEP_FIRST=$(echo "$EXPORT_MD_SEP" | awk -F'|' '{print $2}' | tr -d ' ')
EXPORT_MD_SEP_LAST=$(echo "$EXPORT_MD_SEP" | awk -F'|' '{print $(NF-1)}' | tr -d ' ')
if [ "$EXPORT_MD_SEP_FIRST" = "---" ]; then pass "export: markdown separator first col left-aligned"; else fail "export: markdown separator first col left-aligned (got '$EXPORT_MD_SEP_FIRST')"; fi
if [ "$EXPORT_MD_SEP_LAST" = "---:" ]; then pass "export: markdown separator last col right-aligned"; else fail "export: markdown separator last col right-aligned (got '$EXPORT_MD_SEP_LAST')"; fi

# --- Export with --filter ---
EXPORT_FILTER=$(./mlpipe export pipelines/text_sentiment.yaml --filter "dropout=0.1" 2>/dev/null)
EXPORT_FILTER_EXIT=$?
if [ $EXPORT_FILTER_EXIT -eq 0 ]; then pass "export: filter exits 0"; else fail "export: filter exits 0 (exit=$EXPORT_FILTER_EXIT)"; fi

# Filter by dropout=0.1 should give 2 experiments
EXPORT_FILTER_LINES=$(echo "$EXPORT_FILTER" | wc -l)
if [ "$EXPORT_FILTER_LINES" = "3" ]; then pass "export: filter dropout=0.1 gives 3 lines (header+2)"; else fail "export: filter dropout=0.1 gives 3 lines (got $EXPORT_FILTER_LINES)"; fi

# --- Export with numeric filter ---
EXPORT_NFILTER=$(./mlpipe export pipelines/text_sentiment.yaml --filter "composite_score>0.5" 2>/dev/null)
EXPORT_NFILTER_EXIT=$?
if [ $EXPORT_NFILTER_EXIT -eq 0 ]; then pass "export: numeric filter exits 0"; else fail "export: numeric filter exits 0 (exit=$EXPORT_NFILTER_EXIT)"; fi

EXPORT_NFILTER_LINES=$(echo "$EXPORT_NFILTER" | wc -l)
# 2 of 4 have composite > 0.5 (d01e128=0.9167, d03e128=0.8716), so should be 3 lines
if [ "$EXPORT_NFILTER_LINES" = "3" ]; then pass "export: numeric filter composite_score>0.5 gives 3 lines"; else fail "export: numeric filter composite_score>0.5 gives 3 lines (got $EXPORT_NFILTER_LINES)"; fi

# Filter by pareto_optimal=yes should give only 1 experiment
EXPORT_PFILTER=$(./mlpipe export pipelines/text_sentiment.yaml --filter "pareto_optimal=yes" 2>/dev/null)
EXPORT_PFILTER_LINES=$(echo "$EXPORT_PFILTER" | wc -l)
if [ "$EXPORT_PFILTER_LINES" = "2" ]; then pass "export: filter pareto_optimal=yes gives 2 lines (header+1)"; else fail "export: filter pareto_optimal=yes gives 2 lines (got $EXPORT_PFILTER_LINES)"; fi

# Multiple filters (AND): dropout=0.1 AND embedding_dim=128
EXPORT_MFILTER=$(./mlpipe export pipelines/text_sentiment.yaml --filter "dropout=0.1" --filter "embedding_dim=128" 2>/dev/null)
EXPORT_MFILTER_LINES=$(echo "$EXPORT_MFILTER" | wc -l)
if [ "$EXPORT_MFILTER_LINES" = "2" ]; then pass "export: multiple filters gives 2 lines (header+1)"; else fail "export: multiple filters gives 2 lines (got $EXPORT_MFILTER_LINES)"; fi

# Invalid filter column → error
./mlpipe export pipelines/text_sentiment.yaml --filter "nonexistent=value" 2>/dev/null
EXPORT_FILT_INVALID_EXIT=$?
if [ $EXPORT_FILT_INVALID_EXIT -ne 0 ]; then pass "export: invalid filter column exits non-zero"; else fail "export: invalid filter column exits non-zero"; fi

# --- Export on conflict pipeline ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

cat > /tmp/r5_conflict_stage.sh << 'R5CEOF'
#!/bin/bash
case "$V" in
  a) echo '{"metric": "metric1", "value": 10}'; echo '{"metric": "metric2", "value": 8}' ;;
  b) echo '{"metric": "metric1", "value": 8}'; echo '{"metric": "metric2", "value": 3}' ;;
  c) echo '{"metric": "metric1", "value": 1}'; echo '{"metric": "metric2", "value": 1}' ;;
esac
R5CEOF
chmod +x /tmp/r5_conflict_stage.sh

cat > /tmp/r5_conflict_pipeline.yaml << 'R5CPEOF'
name: conflict-export-test
version: "1.0"
parameters:
  v:
    type: grid
    values: ["a", "b", "c"]
stages:
  - name: compute
    command: "/tmp/r5_conflict_stage.sh"
    env:
      V: "${v}"
    metrics:
      - name: metric1
        objective: maximize
      - name: metric2
        objective: minimize
R5CPEOF

./mlpipe run /tmp/r5_conflict_pipeline.yaml 2>/dev/null

EXPORT_CF=$(./mlpipe export /tmp/r5_conflict_pipeline.yaml 2>/dev/null)
EXPORT_CF_EXIT=$?
if [ $EXPORT_CF_EXIT -eq 0 ]; then pass "export: conflict pipeline exits 0"; else fail "export: conflict pipeline exits 0 (exit=$EXPORT_CF_EXIT)"; fi

# Header: experiment_id,v,metric1,metric1_norm,metric2,metric2_norm,composite_score,pareto_optimal → 8 columns
EXPORT_CF_COLS=$(echo "$EXPORT_CF" | head -1 | awk -F',' '{print NF}')
if [ "$EXPORT_CF_COLS" = "8" ]; then pass "export: conflict 8 columns"; else fail "export: conflict 8 columns (got $EXPORT_CF_COLS)"; fi

# 3 experiments + 1 header = 4 lines
EXPORT_CF_LINES=$(echo "$EXPORT_CF" | wc -l)
if [ "$EXPORT_CF_LINES" = "4" ]; then pass "export: conflict 4 lines"; else fail "export: conflict 4 lines (got $EXPORT_CF_LINES)"; fi

# All 3 experiments should be Pareto-optimal in the conflict scenario
EXPORT_CF_PARETO_YES=$(echo "$EXPORT_CF" | tail -n +2 | awk -F',' '{print $NF}' | grep -c "yes")
if [ "$EXPORT_CF_PARETO_YES" = "3" ]; then pass "export: conflict all 3 Pareto-optimal"; else fail "export: conflict all 3 Pareto-optimal (got $EXPORT_CF_PARETO_YES)"; fi

# Check norm columns for exp_v=a: metric1_norm=1.0, metric2_norm=0.0
EXPORT_CF_ROW_A=$(echo "$EXPORT_CF" | grep "^exp_v=a,")
EXPORT_CF_A_M1_NORM=$(echo "$EXPORT_CF_ROW_A" | cut -d',' -f4)
EXPORT_CF_A_M2_NORM=$(echo "$EXPORT_CF_ROW_A" | cut -d',' -f6)
CF_A_M1N_OK=$(echo "$EXPORT_CF_A_M1_NORM" | awk '{if ($1 > 0.999 && $1 < 1.001) print "yes"; else print "no"}')
CF_A_M2N_OK=$(echo "$EXPORT_CF_A_M2_NORM" | awk '{if ($1 > -0.001 && $1 < 0.001) print "yes"; else print "no"}')
if [ "$CF_A_M1N_OK" = "yes" ]; then pass "export: exp_v=a metric1_norm=1.0"; else fail "export: exp_v=a metric1_norm=1.0 (got $EXPORT_CF_A_M1_NORM)"; fi
if [ "$CF_A_M2N_OK" = "yes" ]; then pass "export: exp_v=a metric2_norm=0.0"; else fail "export: exp_v=a metric2_norm=0.0 (got $EXPORT_CF_A_M2_NORM)"; fi

# Sort by composite_score descending → first should be exp_v=b (highest: 0.746)
EXPORT_CF_SORT=$(./mlpipe export /tmp/r5_conflict_pipeline.yaml --sort-by composite_score --descending 2>/dev/null)
EXPORT_CF_SORT_FIRST=$(echo "$EXPORT_CF_SORT" | sed -n '2p' | cut -d',' -f1)
if [ "$EXPORT_CF_SORT_FIRST" = "exp_v=b" ]; then
    pass "export: conflict sort by composite desc first=b"
else
    fail "export: conflict sort by composite desc first=b (got $EXPORT_CF_SORT_FIRST)"
fi

# --- Export JSON on conflict pipeline ---
EXPORT_CF_JSON=$(./mlpipe export /tmp/r5_conflict_pipeline.yaml --format json --sort-by composite_score --descending 2>/dev/null)
EXPORT_CF_JSON_LEN=$(echo "$EXPORT_CF_JSON" | jq 'length')
if [ "$EXPORT_CF_JSON_LEN" = "3" ]; then pass "export: conflict json has 3 elements"; else fail "export: conflict json has 3 elements (got $EXPORT_CF_JSON_LEN)"; fi

# JSON first element should be exp_v=b (highest composite)
EXPORT_CF_JSON_FIRST=$(echo "$EXPORT_CF_JSON" | jq -r '.[0].experiment_id')
if [ "$EXPORT_CF_JSON_FIRST" = "exp_v=b" ]; then pass "export: conflict json sort correct"; else fail "export: conflict json sort correct (got $EXPORT_CF_JSON_FIRST)"; fi

# JSON metric1_norm should be a number
EXPORT_CF_JSON_M1N_TYPE=$(echo "$EXPORT_CF_JSON" | jq '.[0].metric1_norm | type')
if [ "$EXPORT_CF_JSON_M1N_TYPE" = "\"number\"" ]; then pass "export: conflict json metric1_norm is number"; else fail "export: conflict json metric1_norm is number (got $EXPORT_CF_JSON_M1N_TYPE)"; fi

# --- Export on report-only pipeline (no objective metrics → all Pareto-optimal, empty composite_score) ---
rm -rf /app/.mlpipe

cat > /tmp/r5_ro_stage.sh << 'R5ROEOF'
#!/bin/bash
echo "{\"metric\": \"info_metric\", \"value\": $RO_VAL}"
R5ROEOF
chmod +x /tmp/r5_ro_stage.sh

cat > /tmp/r5_ro_pipeline.yaml << 'R5ROPEOF'
name: report-only-export
version: "1.0"
parameters:
  ro_val:
    type: grid
    values: [10, 20]
stages:
  - name: info
    command: "/tmp/r5_ro_stage.sh"
    env:
      RO_VAL: "${ro_val}"
    metrics:
      - name: info_metric
        objective: report
R5ROPEOF

./mlpipe run /tmp/r5_ro_pipeline.yaml 2>/dev/null

EXPORT_RO=$(./mlpipe export /tmp/r5_ro_pipeline.yaml 2>/dev/null)
EXPORT_RO_EXIT=$?
if [ $EXPORT_RO_EXIT -eq 0 ]; then pass "export: report-only exits 0"; else fail "export: report-only exits 0 (exit=$EXPORT_RO_EXIT)"; fi

# composite_score column should be empty for report-only metrics
EXPORT_RO_ROW1_CS=$(echo "$EXPORT_RO" | sed -n '2p' | awk -F',' '{print $(NF-1)}')
if [ -z "$EXPORT_RO_ROW1_CS" ]; then pass "export: report-only empty composite_score"; else fail "export: report-only empty composite_score (got '$EXPORT_RO_ROW1_CS')"; fi

# All experiments should be Pareto-optimal (no objective metrics)
EXPORT_RO_PARETO_YES=$(echo "$EXPORT_RO" | tail -n +2 | awk -F',' '{print $NF}' | grep -c "yes")
if [ "$EXPORT_RO_PARETO_YES" = "2" ]; then pass "export: report-only all Pareto-optimal"; else fail "export: report-only all Pareto-optimal (got $EXPORT_RO_PARETO_YES)"; fi

# info_metric_norm should be empty (report objective)
EXPORT_RO_NORM=$(echo "$EXPORT_RO" | sed -n '2p' | cut -d',' -f4)
if [ -z "$EXPORT_RO_NORM" ]; then pass "export: report-only info_metric_norm is empty"; else fail "export: report-only info_metric_norm is empty (got '$EXPORT_RO_NORM')"; fi

# --- Export JSON on report-only (composite_score should be null) ---
EXPORT_RO_JSON=$(./mlpipe export /tmp/r5_ro_pipeline.yaml --format json 2>/dev/null)
EXPORT_RO_JSON_CS=$(echo "$EXPORT_RO_JSON" | jq '.[0].composite_score')
if [ "$EXPORT_RO_JSON_CS" = "null" ]; then pass "export: report-only json composite_score is null"; else fail "export: report-only json composite_score is null (got $EXPORT_RO_JSON_CS)"; fi

# --- Export with multi-underscore param names (image_classifier) ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

EXPORT_IC=$(./mlpipe export pipelines/image_classifier.yaml 2>/dev/null)
EXPORT_IC_EXIT=$?
if [ $EXPORT_IC_EXIT -eq 0 ]; then pass "export: image_classifier exits 0"; else fail "export: image_classifier exits 0 (exit=$EXPORT_IC_EXIT)"; fi

# 3 params + 7 metrics*(raw+norm) + experiment_id + composite_score + pareto_optimal
# = 1 + 3 + 14 + 1 + 1 = 20 columns
EXPORT_IC_HEADER=$(echo "$EXPORT_IC" | head -1)
EXPORT_IC_COLS=$(echo "$EXPORT_IC_HEADER" | awk -F',' '{print NF}')
if [ "$EXPORT_IC_COLS" = "20" ]; then pass "export: image_classifier 20 columns"; else fail "export: image_classifier 20 columns (got $EXPORT_IC_COLS)"; fi

# Check param extraction for exp_batch_size=32_learning_rate=0.001_optimizer=adam
EXPORT_IC_ADAM_ROW=$(echo "$EXPORT_IC" | grep "exp_batch_size=32_learning_rate=0.001_optimizer=adam")
EXPORT_IC_ADAM_BS=$(echo "$EXPORT_IC_ADAM_ROW" | cut -d',' -f2)
EXPORT_IC_ADAM_LR=$(echo "$EXPORT_IC_ADAM_ROW" | cut -d',' -f3)
EXPORT_IC_ADAM_OPT=$(echo "$EXPORT_IC_ADAM_ROW" | cut -d',' -f4)
if [ "$EXPORT_IC_ADAM_BS" = "32" ] && [ "$EXPORT_IC_ADAM_LR" = "0.001" ] && [ "$EXPORT_IC_ADAM_OPT" = "adam" ]; then
    pass "export: multi-underscore param extraction correct"
else
    fail "export: multi-underscore param extraction (got bs=$EXPORT_IC_ADAM_BS lr=$EXPORT_IC_ADAM_LR opt=$EXPORT_IC_ADAM_OPT)"
fi

# 12 experiments in image_classifier (2x3x2 grid) + 1 header = 13 lines
EXPORT_IC_LINES=$(echo "$EXPORT_IC" | wc -l)
if [ "$EXPORT_IC_LINES" = "13" ]; then pass "export: image_classifier 13 lines"; else fail "export: image_classifier 13 lines (got $EXPORT_IC_LINES)"; fi

# --- Sort by _norm column (test that _norm columns are sortable) ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
EXPORT_NORM_SORT=$(./mlpipe export pipelines/text_sentiment.yaml --sort-by eval_accuracy_norm --descending 2>/dev/null)
EXPORT_NORM_SORT_EXIT=$?
if [ $EXPORT_NORM_SORT_EXIT -eq 0 ]; then pass "export: sort by _norm column exits 0"; else fail "export: sort by _norm column exits 0 (exit=$EXPORT_NORM_SORT_EXIT)"; fi

# First row should have highest eval_accuracy_norm (=1.0)
EXPORT_NORM_SORT_FIRST=$(echo "$EXPORT_NORM_SORT" | sed -n '2p' | cut -d',' -f1)
# d01e128 and d03e128 both have eval_accuracy=0.8524 (same since eval doesn't depend on dropout)
# They'd both have norm=1.0. Tie-break: d01e128 < d03e128, so d01e128 comes first
if [ "$EXPORT_NORM_SORT_FIRST" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "export: sort by _norm descending first=d01e128 (tie-break)"
else
    fail "export: sort by _norm descending first=d01e128 (got $EXPORT_NORM_SORT_FIRST)"
fi


# ===== ROUND 6: EXPERIMENT SCOPING FIX + STATUS COMMAND =====

# --- Test 1: Experiment scoping in report ---
# Run BOTH text_sentiment AND image_classifier, then verify report only returns the correct pipeline's experiments
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

# Report on text_sentiment should only have 4 experiments, NOT 4+12=16
R6_REPORT_TS=$(./mlpipe report pipelines/text_sentiment.yaml 2>/dev/null)
R6_REPORT_TS_EXIT=$?
if [ $R6_REPORT_TS_EXIT -eq 0 ]; then pass "report scoping: text_sentiment exits 0"; else fail "report scoping: text_sentiment exits 0 (exit=$R6_REPORT_TS_EXIT)"; fi

R6_REPORT_TS_COUNT=$(echo "$R6_REPORT_TS" | jq '.experiments | length')
if [ "$R6_REPORT_TS_COUNT" = "4" ]; then
    pass "report scoping: text_sentiment has exactly 4 experiments"
else
    fail "report scoping: text_sentiment has exactly 4 experiments (got $R6_REPORT_TS_COUNT)"
fi

# Verify all experiments have the right prefix (dropout= and embedding_dim=)
R6_REPORT_TS_IDS=$(echo "$R6_REPORT_TS" | jq -r '.experiments[].id' | sort)
R6_REPORT_TS_VALID=$(echo "$R6_REPORT_TS_IDS" | grep -c "exp_dropout=")
if [ "$R6_REPORT_TS_VALID" = "4" ]; then
    pass "report scoping: all 4 experiments match text_sentiment grid"
else
    fail "report scoping: all 4 experiments match text_sentiment grid (matched $R6_REPORT_TS_VALID)"
fi

# Report on image_classifier should only have 12 experiments
R6_REPORT_IC=$(./mlpipe report pipelines/image_classifier.yaml 2>/dev/null)
R6_REPORT_IC_COUNT=$(echo "$R6_REPORT_IC" | jq '.experiments | length')
if [ "$R6_REPORT_IC_COUNT" = "12" ]; then
    pass "report scoping: image_classifier has exactly 12 experiments"
else
    fail "report scoping: image_classifier has exactly 12 experiments (got $R6_REPORT_IC_COUNT)"
fi

# Verify image_classifier experiments have correct prefix
R6_REPORT_IC_VALID=$(echo "$R6_REPORT_IC" | jq -r '.experiments[].id' | grep -c "exp_batch_size=")
if [ "$R6_REPORT_IC_VALID" = "12" ]; then
    pass "report scoping: all 12 experiments match image_classifier grid"
else
    fail "report scoping: all 12 experiments match image_classifier grid (matched $R6_REPORT_IC_VALID)"
fi

# Verify metric_summary only includes metrics from the correct pipeline
R6_TS_HAS_CORRUPTION=$(echo "$R6_REPORT_TS" | jq 'has("metric_summary") and (.metric_summary | has("corruption_rate"))')
R6_TS_HAS_EXPORT=$(echo "$R6_REPORT_TS" | jq '.metric_summary | has("export_size_mb")')
if [ "$R6_TS_HAS_CORRUPTION" = "true" ]; then pass "report scoping: text_sentiment has corruption_rate metric"; else fail "report scoping: text_sentiment has corruption_rate metric"; fi
if [ "$R6_TS_HAS_EXPORT" = "false" ]; then pass "report scoping: text_sentiment lacks export_size_mb metric"; else fail "report scoping: text_sentiment lacks export_size_mb metric"; fi

# Verify best_experiment is from the correct pipeline
R6_TS_BEST=$(echo "$R6_REPORT_TS" | jq -r '.best_experiment')
R6_TS_BEST_OK=$(echo "$R6_TS_BEST" | grep -c "exp_dropout=")
if [ "$R6_TS_BEST_OK" = "1" ]; then pass "report scoping: best_experiment is from text_sentiment"; else fail "report scoping: best_experiment is from text_sentiment (got $R6_TS_BEST)"; fi

# --- Test 2: Experiment scoping in export ---
R6_EXPORT_TS=$(./mlpipe export pipelines/text_sentiment.yaml 2>/dev/null)
R6_EXPORT_TS_LINES=$(echo "$R6_EXPORT_TS" | wc -l)
if [ "$R6_EXPORT_TS_LINES" = "5" ]; then
    pass "export scoping: text_sentiment has 5 lines (header+4)"
else
    fail "export scoping: text_sentiment has 5 lines (got $R6_EXPORT_TS_LINES)"
fi

R6_EXPORT_IC=$(./mlpipe export pipelines/image_classifier.yaml 2>/dev/null)
R6_EXPORT_IC_LINES=$(echo "$R6_EXPORT_IC" | wc -l)
if [ "$R6_EXPORT_IC_LINES" = "13" ]; then
    pass "export scoping: image_classifier has 13 lines (header+12)"
else
    fail "export scoping: image_classifier has 13 lines (got $R6_EXPORT_IC_LINES)"
fi

# Verify export text_sentiment doesn't contain image_classifier experiments
R6_EXPORT_TS_BAD=$(echo "$R6_EXPORT_TS" | grep -c "batch_size=" || true)
if [ "$R6_EXPORT_TS_BAD" = "0" ]; then
    pass "export scoping: text_sentiment export has no image_classifier experiments"
else
    fail "export scoping: text_sentiment export has image_classifier experiments ($R6_EXPORT_TS_BAD lines)"
fi

# --- Test 3: Sweep scoping ---
R6_SWEEP_TS=$(./mlpipe sweep pipelines/text_sentiment.yaml --metric train_loss --param dropout 2>/dev/null)
R6_SWEEP_TS_EXIT=$?
if [ $R6_SWEEP_TS_EXIT -eq 0 ]; then pass "sweep scoping: text_sentiment exits 0"; else fail "sweep scoping: text_sentiment exits 0 (exit=$R6_SWEEP_TS_EXIT)"; fi

# Sweep on text_sentiment dropout should have 2 groups (0.1, 0.3), each with count=2
R6_SWEEP_TS_GROUPS=$(echo "$R6_SWEEP_TS" | jq '.groups | length')
if [ "$R6_SWEEP_TS_GROUPS" = "2" ]; then
    pass "sweep scoping: text_sentiment has 2 groups"
else
    fail "sweep scoping: text_sentiment has 2 groups (got $R6_SWEEP_TS_GROUPS)"
fi

R6_SWEEP_TS_G0_COUNT=$(echo "$R6_SWEEP_TS" | jq '.groups[0].count')
if [ "$R6_SWEEP_TS_G0_COUNT" = "2" ]; then
    pass "sweep scoping: each group has count=2"
else
    fail "sweep scoping: each group has count=2 (got $R6_SWEEP_TS_G0_COUNT)"
fi

# --- Test 4: Report/export error when no experiments found for pipeline ---
cat > /tmp/r6_empty_pipeline.yaml << 'R6EEOF'
name: empty-pipeline-test
version: "1.0"
parameters:
  x:
    type: grid
    values: [1, 2]
stages:
  - name: compute
    command: "echo '{\"metric\": \"m1\", \"value\": 42}'"
    metrics:
      - name: m1
        objective: maximize
R6EEOF

./mlpipe report /tmp/r6_empty_pipeline.yaml 2>/dev/null
R6_EMPTY_REPORT_EXIT=$?
if [ $R6_EMPTY_REPORT_EXIT -ne 0 ]; then pass "report scoping: unrun pipeline exits non-zero"; else fail "report scoping: unrun pipeline exits non-zero"; fi

./mlpipe export /tmp/r6_empty_pipeline.yaml 2>/dev/null
R6_EMPTY_EXPORT_EXIT=$?
if [ $R6_EMPTY_EXPORT_EXIT -ne 0 ]; then pass "export scoping: unrun pipeline exits non-zero"; else fail "export scoping: unrun pipeline exits non-zero"; fi

# --- Test 5: Status command - basic fields on text_sentiment (both pipelines ran) ---
R6_STATUS_TS=$(./mlpipe status pipelines/text_sentiment.yaml 2>/dev/null)
R6_STATUS_TS_EXIT=$?
if [ $R6_STATUS_TS_EXIT -eq 0 ]; then pass "status: text_sentiment exits 0"; else fail "status: text_sentiment exits 0 (exit=$R6_STATUS_TS_EXIT)"; fi

R6_STATUS_TS_NAME=$(echo "$R6_STATUS_TS" | jq -r '.pipeline')
if [ "$R6_STATUS_TS_NAME" = "text-sentiment-analysis" ]; then pass "status: pipeline name correct"; else fail "status: pipeline name correct (got $R6_STATUS_TS_NAME)"; fi

R6_STATUS_TS_TOTAL=$(echo "$R6_STATUS_TS" | jq '.total_experiments')
if [ "$R6_STATUS_TS_TOTAL" = "4" ]; then pass "status: total_experiments=4"; else fail "status: total_experiments=4 (got $R6_STATUS_TS_TOTAL)"; fi

R6_STATUS_TS_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.completed_experiments')
if [ "$R6_STATUS_TS_COMPLETED" = "4" ]; then pass "status: completed_experiments=4"; else fail "status: completed_experiments=4 (got $R6_STATUS_TS_COMPLETED)"; fi

R6_STATUS_TS_FAILED=$(echo "$R6_STATUS_TS" | jq '.failed_experiments')
R6_STATUS_TS_PENDING=$(echo "$R6_STATUS_TS" | jq '.pending_experiments')
if [ "$R6_STATUS_TS_FAILED" = "0" ]; then pass "status: failed_experiments=0"; else fail "status: failed_experiments=0 (got $R6_STATUS_TS_FAILED)"; fi
if [ "$R6_STATUS_TS_PENDING" = "0" ]; then pass "status: pending_experiments=0"; else fail "status: pending_experiments=0 (got $R6_STATUS_TS_PENDING)"; fi

# --- Test 6: Status experiments array ---
R6_STATUS_TS_EXP_COUNT=$(echo "$R6_STATUS_TS" | jq '.experiments | length')
if [ "$R6_STATUS_TS_EXP_COUNT" = "4" ]; then pass "status: experiments array has 4 entries"; else fail "status: experiments array has 4 entries (got $R6_STATUS_TS_EXP_COUNT)"; fi

R6_STATUS_TS_EXP_FIRST=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].id')
if [ "$R6_STATUS_TS_EXP_FIRST" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "status: experiments sorted alphabetically"
else
    fail "status: experiments sorted alphabetically (got $R6_STATUS_TS_EXP_FIRST)"
fi

R6_STATUS_TS_EXP0_STATUS=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].status')
if [ "$R6_STATUS_TS_EXP0_STATUS" = "completed" ]; then pass "status: first experiment completed"; else fail "status: first experiment completed (got $R6_STATUS_TS_EXP0_STATUS)"; fi

# --- Test 7: Status stages per experiment ---
R6_STATUS_TS_EXP0_STAGES=$(echo "$R6_STATUS_TS" | jq '.experiments[0].stages | length')
if [ "$R6_STATUS_TS_EXP0_STAGES" = "3" ]; then pass "status: experiment has 3 stages"; else fail "status: experiment has 3 stages (got $R6_STATUS_TS_EXP0_STAGES)"; fi

R6_STATUS_TS_EXP0_TOTAL_STAGES=$(echo "$R6_STATUS_TS" | jq '.experiments[0].total_stages')
if [ "$R6_STATUS_TS_EXP0_TOTAL_STAGES" = "3" ]; then pass "status: total_stages=3"; else fail "status: total_stages=3 (got $R6_STATUS_TS_EXP0_TOTAL_STAGES)"; fi

R6_STATUS_TS_EXP0_COMP_STAGES=$(echo "$R6_STATUS_TS" | jq '.experiments[0].completed_stages')
if [ "$R6_STATUS_TS_EXP0_COMP_STAGES" = "3" ]; then pass "status: completed_stages=3"; else fail "status: completed_stages=3 (got $R6_STATUS_TS_EXP0_COMP_STAGES)"; fi

# Stage info fields
R6_STATUS_TS_S0_NAME=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].stages[0].name')
R6_STATUS_TS_S0_STATUS=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].stages[0].status')
R6_STATUS_TS_S0_EXIT=$(echo "$R6_STATUS_TS" | jq '.experiments[0].stages[0].exit_code')
if [ "$R6_STATUS_TS_S0_STATUS" = "completed" ]; then pass "status: stage status completed"; else fail "status: stage status completed (got $R6_STATUS_TS_S0_STATUS)"; fi
if [ "$R6_STATUS_TS_S0_EXIT" = "0" ]; then pass "status: stage exit_code 0"; else fail "status: stage exit_code 0 (got $R6_STATUS_TS_S0_EXIT)"; fi

# Stages should be in topological order: preprocess, train, evaluate
R6_STATUS_TS_S1_NAME=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].stages[1].name')
R6_STATUS_TS_S2_NAME=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].stages[2].name')
if [ "$R6_STATUS_TS_S0_NAME" = "preprocess" ] && [ "$R6_STATUS_TS_S1_NAME" = "train" ] && [ "$R6_STATUS_TS_S2_NAME" = "evaluate" ]; then
    pass "status: stages in topological order"
else
    fail "status: stages in topological order (got $R6_STATUS_TS_S0_NAME, $R6_STATUS_TS_S1_NAME, $R6_STATUS_TS_S2_NAME)"
fi

# --- Test 8: Stage duration fields ---
R6_S0_DURATION=$(echo "$R6_STATUS_TS" | jq '.experiments[0].stages[0].duration_seconds')
R6_S0_DUR_VALID=$(echo "$R6_STATUS_TS" | jq '.experiments[0].stages[0].duration_seconds >= 0')
if [ "$R6_S0_DUR_VALID" = "true" ]; then pass "status: stage duration_seconds >= 0"; else fail "status: stage duration_seconds >= 0 (got $R6_S0_DURATION)"; fi

# Duration should be rounded to 1 decimal: value * 10 should be an integer
R6_S0_DUR_CHECK=$(echo "$R6_STATUS_TS" | jq '(.experiments[0].stages[0].duration_seconds * 10 | round) == (.experiments[0].stages[0].duration_seconds * 10)')
if [ "$R6_S0_DUR_CHECK" = "true" ]; then pass "status: duration_seconds rounded to 1 decimal"; else fail "status: duration_seconds rounded to 1 decimal (got $R6_S0_DURATION)"; fi

# total_duration_seconds per experiment
R6_EXP0_TOTAL_DUR=$(echo "$R6_STATUS_TS" | jq '.experiments[0].total_duration_seconds')
R6_EXP0_TOTAL_DUR_VALID=$(echo "$R6_STATUS_TS" | jq '.experiments[0].total_duration_seconds >= 0')
if [ "$R6_EXP0_TOTAL_DUR_VALID" = "true" ]; then pass "status: total_duration_seconds >= 0"; else fail "status: total_duration_seconds >= 0 (got $R6_EXP0_TOTAL_DUR)"; fi

# total_duration_seconds should be sum of all stage durations (compare at 1dp precision)
R6_EXP0_SUM_DUR=$(echo "$R6_STATUS_TS" | jq '[.experiments[0].stages[].duration_seconds] | add')
R6_EXP0_DUR_EQ=$(echo "$R6_STATUS_TS" | jq '((.experiments[0].total_duration_seconds * 10 | round) - ([.experiments[0].stages[].duration_seconds] | add * 10 | round) | fabs) <= 1')
if [ "$R6_EXP0_DUR_EQ" = "true" ]; then pass "status: total_duration = sum of stage durations"; else fail "status: total_duration = sum of stage durations (total=$R6_EXP0_TOTAL_DUR, sum=$R6_EXP0_SUM_DUR)"; fi

# --- Test 9: Parameters field ---
# First experiment is exp_dropout=0.1_embedding_dim=128
R6_EXP0_DROPOUT=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].parameters.dropout')
R6_EXP0_EMBDIM=$(echo "$R6_STATUS_TS" | jq -r '.experiments[0].parameters.embedding_dim')
if [ "$R6_EXP0_DROPOUT" = "0.1" ]; then pass "status: parameters.dropout correct"; else fail "status: parameters.dropout correct (got $R6_EXP0_DROPOUT)"; fi
if [ "$R6_EXP0_EMBDIM" = "128" ]; then pass "status: parameters.embedding_dim correct"; else fail "status: parameters.embedding_dim correct (got $R6_EXP0_EMBDIM)"; fi

# Verify last experiment (exp_dropout=0.3_embedding_dim=256) params
R6_EXP3_DROPOUT=$(echo "$R6_STATUS_TS" | jq -r '.experiments[3].parameters.dropout')
R6_EXP3_EMBDIM=$(echo "$R6_STATUS_TS" | jq -r '.experiments[3].parameters.embedding_dim')
if [ "$R6_EXP3_DROPOUT" = "0.3" ]; then pass "status: last exp parameters.dropout correct"; else fail "status: last exp parameters.dropout correct (got $R6_EXP3_DROPOUT)"; fi
if [ "$R6_EXP3_EMBDIM" = "256" ]; then pass "status: last exp parameters.embedding_dim correct"; else fail "status: last exp parameters.embedding_dim correct (got $R6_EXP3_EMBDIM)"; fi

# Number of parameter keys should equal pipeline parameter count
R6_EXP0_PARAM_KEYS=$(echo "$R6_STATUS_TS" | jq '.experiments[0].parameters | keys | length')
if [ "$R6_EXP0_PARAM_KEYS" = "2" ]; then pass "status: parameters has 2 keys"; else fail "status: parameters has 2 keys (got $R6_EXP0_PARAM_KEYS)"; fi

# --- Test 10: Stage summary ---
R6_STATUS_TS_SS_KEYS=$(echo "$R6_STATUS_TS" | jq '.stage_summary | keys | length')
if [ "$R6_STATUS_TS_SS_KEYS" = "3" ]; then pass "status: stage_summary has 3 stages"; else fail "status: stage_summary has 3 stages (got $R6_STATUS_TS_SS_KEYS)"; fi

R6_SS_PREPROCESS_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.completed')
if [ "$R6_SS_PREPROCESS_COMPLETED" = "4" ]; then pass "status: stage_summary preprocess completed=4"; else fail "status: stage_summary preprocess completed=4 (got $R6_SS_PREPROCESS_COMPLETED)"; fi

R6_SS_PREPROCESS_FAILED=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.failed')
if [ "$R6_SS_PREPROCESS_FAILED" = "0" ]; then pass "status: stage_summary preprocess failed=0"; else fail "status: stage_summary preprocess failed=0 (got $R6_SS_PREPROCESS_FAILED)"; fi

R6_SS_TRAIN_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.stage_summary.train.completed')
if [ "$R6_SS_TRAIN_COMPLETED" = "4" ]; then pass "status: stage_summary train completed=4"; else fail "status: stage_summary train completed=4 (got $R6_SS_TRAIN_COMPLETED)"; fi

# mean_duration_seconds and max_duration_seconds in stage_summary
R6_SS_PREPROCESS_MEAN=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.mean_duration_seconds')
R6_SS_PREPROCESS_MEAN_VALID=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.mean_duration_seconds >= 0')
if [ "$R6_SS_PREPROCESS_MEAN_VALID" = "true" ]; then pass "status: stage_summary mean_duration_seconds >= 0"; else fail "status: stage_summary mean_duration_seconds >= 0 (got $R6_SS_PREPROCESS_MEAN)"; fi

R6_SS_PREPROCESS_MAX=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.max_duration_seconds')
R6_SS_PREPROCESS_MAX_VALID=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.max_duration_seconds >= 0')
if [ "$R6_SS_PREPROCESS_MAX_VALID" = "true" ]; then pass "status: stage_summary max_duration_seconds >= 0"; else fail "status: stage_summary max_duration_seconds >= 0 (got $R6_SS_PREPROCESS_MAX)"; fi

# max should be >= mean
R6_SS_MAX_GE_MEAN=$(echo "$R6_STATUS_TS" | jq '.stage_summary.preprocess.max_duration_seconds >= .stage_summary.preprocess.mean_duration_seconds')
if [ "$R6_SS_MAX_GE_MEAN" = "true" ]; then pass "status: stage_summary max >= mean duration"; else fail "status: stage_summary max >= mean duration"; fi

# mean_duration rounded to 1 decimal
R6_SS_MEAN_ROUNDED=$(echo "$R6_STATUS_TS" | jq '(.stage_summary.preprocess.mean_duration_seconds * 10 | round) == (.stage_summary.preprocess.mean_duration_seconds * 10)')
if [ "$R6_SS_MEAN_ROUNDED" = "true" ]; then pass "status: stage_summary mean_duration rounded to 1dp"; else fail "status: stage_summary mean_duration rounded to 1dp"; fi

# --- Test 11: Parameter breakdown ---
R6_PB_KEYS=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown | keys | length')
if [ "$R6_PB_KEYS" = "2" ]; then pass "status: parameter_breakdown has 2 params"; else fail "status: parameter_breakdown has 2 params (got $R6_PB_KEYS)"; fi

# Parameter names should be sorted alphabetically
R6_PB_FIRST_KEY=$(echo "$R6_STATUS_TS" | jq -r '.parameter_breakdown | keys[0]')
if [ "$R6_PB_FIRST_KEY" = "dropout" ]; then pass "status: parameter_breakdown keys sorted"; else fail "status: parameter_breakdown keys sorted (got $R6_PB_FIRST_KEY)"; fi

# Check dropout breakdown: 0.1 and 0.3 each have 2 experiments (2 embedding_dim values)
R6_PB_DROPOUT_01_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.dropout["0.1"].completed')
R6_PB_DROPOUT_01_FAILED=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.dropout["0.1"].failed')
R6_PB_DROPOUT_01_PENDING=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.dropout["0.1"].pending')
if [ "$R6_PB_DROPOUT_01_COMPLETED" = "2" ]; then pass "status: param_breakdown dropout=0.1 completed=2"; else fail "status: param_breakdown dropout=0.1 completed=2 (got $R6_PB_DROPOUT_01_COMPLETED)"; fi
if [ "$R6_PB_DROPOUT_01_FAILED" = "0" ]; then pass "status: param_breakdown dropout=0.1 failed=0"; else fail "status: param_breakdown dropout=0.1 failed=0 (got $R6_PB_DROPOUT_01_FAILED)"; fi
if [ "$R6_PB_DROPOUT_01_PENDING" = "0" ]; then pass "status: param_breakdown dropout=0.1 pending=0"; else fail "status: param_breakdown dropout=0.1 pending=0 (got $R6_PB_DROPOUT_01_PENDING)"; fi

R6_PB_DROPOUT_03_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.dropout["0.3"].completed')
if [ "$R6_PB_DROPOUT_03_COMPLETED" = "2" ]; then pass "status: param_breakdown dropout=0.3 completed=2"; else fail "status: param_breakdown dropout=0.3 completed=2 (got $R6_PB_DROPOUT_03_COMPLETED)"; fi

# Check embedding_dim breakdown
R6_PB_EDIM_128_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.embedding_dim["128"].completed')
R6_PB_EDIM_256_COMPLETED=$(echo "$R6_STATUS_TS" | jq '.parameter_breakdown.embedding_dim["256"].completed')
if [ "$R6_PB_EDIM_128_COMPLETED" = "2" ]; then pass "status: param_breakdown embedding_dim=128 completed=2"; else fail "status: param_breakdown embedding_dim=128 completed=2 (got $R6_PB_EDIM_128_COMPLETED)"; fi
if [ "$R6_PB_EDIM_256_COMPLETED" = "2" ]; then pass "status: param_breakdown embedding_dim=256 completed=2"; else fail "status: param_breakdown embedding_dim=256 completed=2 (got $R6_PB_EDIM_256_COMPLETED)"; fi

# Values within each param should be sorted alphabetically
R6_PB_DROPOUT_VALS=$(echo "$R6_STATUS_TS" | jq -r '.parameter_breakdown.dropout | keys | join(",")')
if [ "$R6_PB_DROPOUT_VALS" = "0.1,0.3" ]; then pass "status: param_breakdown values sorted"; else fail "status: param_breakdown values sorted (got $R6_PB_DROPOUT_VALS)"; fi

# --- Test 12: Health section ---
R6_HEALTH_CR=$(echo "$R6_STATUS_TS" | jq '.health.completion_rate')
if [ "$R6_HEALTH_CR" = "1" ]; then pass "status: health completion_rate=1.0"; else fail "status: health completion_rate=1.0 (got $R6_HEALTH_CR)"; fi

R6_HEALTH_FR=$(echo "$R6_STATUS_TS" | jq '.health.failure_rate')
if [ "$R6_HEALTH_FR" = "0" ]; then pass "status: health failure_rate=0"; else fail "status: health failure_rate=0 (got $R6_HEALTH_FR)"; fi

# No failures, so most_failed_stage should be null
R6_HEALTH_MFS=$(echo "$R6_STATUS_TS" | jq '.health.most_failed_stage')
if [ "$R6_HEALTH_MFS" = "null" ]; then pass "status: health most_failed_stage null (no failures)"; else fail "status: health most_failed_stage null (got $R6_HEALTH_MFS)"; fi

# slowest_stage should be null or a valid stage name
# (when stages execute very quickly, all durations may round to 0, making null acceptable)
R6_HEALTH_SS=$(echo "$R6_STATUS_TS" | jq -r '.health.slowest_stage // "null_val"')
if [ "$R6_HEALTH_SS" = "null_val" ] || [ "$R6_HEALTH_SS" = "preprocess" ] || [ "$R6_HEALTH_SS" = "train" ] || [ "$R6_HEALTH_SS" = "evaluate" ]; then
    pass "status: health slowest_stage is null or valid stage"
else
    fail "status: health slowest_stage is null or valid stage (got $R6_HEALTH_SS)"
fi

# No pending experiments, so estimated_remaining_seconds should be 0
R6_HEALTH_ERS=$(echo "$R6_STATUS_TS" | jq '.health.estimated_remaining_seconds')
if [ "$R6_HEALTH_ERS" = "0" ]; then pass "status: health estimated_remaining_seconds=0"; else fail "status: health estimated_remaining_seconds=0 (got $R6_HEALTH_ERS)"; fi

# --- Test 13: Status on image_classifier (12 experiments, 5 stages) ---
R6_STATUS_IC=$(./mlpipe status pipelines/image_classifier.yaml 2>/dev/null)
R6_STATUS_IC_EXIT=$?
if [ $R6_STATUS_IC_EXIT -eq 0 ]; then pass "status: image_classifier exits 0"; else fail "status: image_classifier exits 0 (exit=$R6_STATUS_IC_EXIT)"; fi

R6_STATUS_IC_TOTAL=$(echo "$R6_STATUS_IC" | jq '.total_experiments')
if [ "$R6_STATUS_IC_TOTAL" = "12" ]; then pass "status: image_classifier total_experiments=12"; else fail "status: image_classifier total_experiments=12 (got $R6_STATUS_IC_TOTAL)"; fi

R6_STATUS_IC_COMPLETED=$(echo "$R6_STATUS_IC" | jq '.completed_experiments')
if [ "$R6_STATUS_IC_COMPLETED" = "12" ]; then pass "status: image_classifier completed_experiments=12"; else fail "status: image_classifier completed_experiments=12 (got $R6_STATUS_IC_COMPLETED)"; fi

R6_STATUS_IC_EXP0_STAGES=$(echo "$R6_STATUS_IC" | jq '.experiments[0].stages | length')
if [ "$R6_STATUS_IC_EXP0_STAGES" = "5" ]; then pass "status: image_classifier experiment has 5 stages"; else fail "status: image_classifier experiment has 5 stages (got $R6_STATUS_IC_EXP0_STAGES)"; fi

R6_STATUS_IC_SS_KEYS=$(echo "$R6_STATUS_IC" | jq '.stage_summary | keys | length')
if [ "$R6_STATUS_IC_SS_KEYS" = "5" ]; then pass "status: image_classifier stage_summary has 5 stages"; else fail "status: image_classifier stage_summary has 5 stages (got $R6_STATUS_IC_SS_KEYS)"; fi

# IC parameter breakdown should have 3 params (batch_size, learning_rate, optimizer)
R6_STATUS_IC_PB_KEYS=$(echo "$R6_STATUS_IC" | jq '.parameter_breakdown | keys | length')
if [ "$R6_STATUS_IC_PB_KEYS" = "3" ]; then pass "status: IC param_breakdown has 3 params"; else fail "status: IC param_breakdown has 3 params (got $R6_STATUS_IC_PB_KEYS)"; fi

# learning_rate=0.001 has 4 experiments (2 batch_size * 2 optimizer)
R6_IC_LR001=$(echo "$R6_STATUS_IC" | jq '.parameter_breakdown.learning_rate["0.001"].completed')
if [ "$R6_IC_LR001" = "4" ]; then pass "status: IC lr=0.001 completed=4"; else fail "status: IC lr=0.001 completed=4 (got $R6_IC_LR001)"; fi

# IC experiments should have parameters extracted
R6_IC_EXP0_PARAMS_KEYS=$(echo "$R6_STATUS_IC" | jq '.experiments[0].parameters | keys | length')
if [ "$R6_IC_EXP0_PARAMS_KEYS" = "3" ]; then pass "status: IC experiment has 3 parameter keys"; else fail "status: IC experiment has 3 parameter keys (got $R6_IC_EXP0_PARAMS_KEYS)"; fi

# IC health: completion_rate should be 1.0 (all completed)
R6_IC_HEALTH_CR=$(echo "$R6_STATUS_IC" | jq '.health.completion_rate')
if [ "$R6_IC_HEALTH_CR" = "1" ]; then pass "status: IC health completion_rate=1.0"; else fail "status: IC health completion_rate=1.0 (got $R6_IC_HEALTH_CR)"; fi

# --- Test 14: Status on pipeline that hasn't been run ---
rm -rf /app/.mlpipe
R6_STATUS_EMPTY=$(./mlpipe status pipelines/text_sentiment.yaml 2>/dev/null)
R6_STATUS_EMPTY_EXIT=$?
if [ $R6_STATUS_EMPTY_EXIT -eq 0 ]; then pass "status: unrun pipeline exits 0"; else fail "status: unrun pipeline exits 0 (exit=$R6_STATUS_EMPTY_EXIT)"; fi

R6_STATUS_EMPTY_TOTAL=$(echo "$R6_STATUS_EMPTY" | jq '.total_experiments')
if [ "$R6_STATUS_EMPTY_TOTAL" = "4" ]; then pass "status: unrun still shows total=4"; else fail "status: unrun still shows total=4 (got $R6_STATUS_EMPTY_TOTAL)"; fi

R6_STATUS_EMPTY_COMPLETED=$(echo "$R6_STATUS_EMPTY" | jq '.completed_experiments')
if [ "$R6_STATUS_EMPTY_COMPLETED" = "0" ]; then pass "status: unrun completed=0"; else fail "status: unrun completed=0 (got $R6_STATUS_EMPTY_COMPLETED)"; fi

R6_STATUS_EMPTY_PENDING=$(echo "$R6_STATUS_EMPTY" | jq '.pending_experiments')
if [ "$R6_STATUS_EMPTY_PENDING" = "4" ]; then pass "status: unrun pending=4"; else fail "status: unrun pending=4 (got $R6_STATUS_EMPTY_PENDING)"; fi

# Each experiment should be pending
R6_STATUS_EMPTY_EXP0_STATUS=$(echo "$R6_STATUS_EMPTY" | jq -r '.experiments[0].status')
if [ "$R6_STATUS_EMPTY_EXP0_STATUS" = "pending" ]; then pass "status: unrun experiment is pending"; else fail "status: unrun experiment is pending (got $R6_STATUS_EMPTY_EXP0_STATUS)"; fi

# Pending stages: status=pending, exit_code=-1, duration_seconds=0
R6_STATUS_EMPTY_S0_STATUS=$(echo "$R6_STATUS_EMPTY" | jq -r '.experiments[0].stages[0].status')
R6_STATUS_EMPTY_S0_EXIT=$(echo "$R6_STATUS_EMPTY" | jq '.experiments[0].stages[0].exit_code')
R6_STATUS_EMPTY_S0_DUR=$(echo "$R6_STATUS_EMPTY" | jq '.experiments[0].stages[0].duration_seconds')
if [ "$R6_STATUS_EMPTY_S0_STATUS" = "pending" ]; then pass "status: unrun stage is pending"; else fail "status: unrun stage is pending (got $R6_STATUS_EMPTY_S0_STATUS)"; fi
if [ "$R6_STATUS_EMPTY_S0_EXIT" = "-1" ]; then pass "status: unrun stage exit_code=-1"; else fail "status: unrun stage exit_code=-1 (got $R6_STATUS_EMPTY_S0_EXIT)"; fi
if [ "$R6_STATUS_EMPTY_S0_DUR" = "0" ]; then pass "status: unrun stage duration_seconds=0"; else fail "status: unrun stage duration_seconds=0 (got $R6_STATUS_EMPTY_S0_DUR)"; fi

# total_duration_seconds for pending experiment should be 0
R6_STATUS_EMPTY_EXP0_TOTAL_DUR=$(echo "$R6_STATUS_EMPTY" | jq '.experiments[0].total_duration_seconds')
if [ "$R6_STATUS_EMPTY_EXP0_TOTAL_DUR" = "0" ]; then pass "status: unrun total_duration_seconds=0"; else fail "status: unrun total_duration_seconds=0 (got $R6_STATUS_EMPTY_EXP0_TOTAL_DUR)"; fi

# Parameters should still be extracted even for pending experiments
R6_STATUS_EMPTY_EXP0_DROPOUT=$(echo "$R6_STATUS_EMPTY" | jq -r '.experiments[0].parameters.dropout')
if [ "$R6_STATUS_EMPTY_EXP0_DROPOUT" = "0.1" ]; then pass "status: unrun params still extracted"; else fail "status: unrun params still extracted (got $R6_STATUS_EMPTY_EXP0_DROPOUT)"; fi

# Stage summary should show all pending
R6_STATUS_EMPTY_SS_PENDING=$(echo "$R6_STATUS_EMPTY" | jq '.stage_summary.preprocess.pending')
if [ "$R6_STATUS_EMPTY_SS_PENDING" = "4" ]; then pass "status: unrun stage_summary pending=4"; else fail "status: unrun stage_summary pending=4 (got $R6_STATUS_EMPTY_SS_PENDING)"; fi

# mean and max duration should be 0 when nothing completed
R6_STATUS_EMPTY_SS_MEAN=$(echo "$R6_STATUS_EMPTY" | jq '.stage_summary.preprocess.mean_duration_seconds')
R6_STATUS_EMPTY_SS_MAX=$(echo "$R6_STATUS_EMPTY" | jq '.stage_summary.preprocess.max_duration_seconds')
if [ "$R6_STATUS_EMPTY_SS_MEAN" = "0" ]; then pass "status: unrun mean_duration=0"; else fail "status: unrun mean_duration=0 (got $R6_STATUS_EMPTY_SS_MEAN)"; fi
if [ "$R6_STATUS_EMPTY_SS_MAX" = "0" ]; then pass "status: unrun max_duration=0"; else fail "status: unrun max_duration=0 (got $R6_STATUS_EMPTY_SS_MAX)"; fi

# Health on unrun pipeline
R6_STATUS_EMPTY_HEALTH_CR=$(echo "$R6_STATUS_EMPTY" | jq '.health.completion_rate')
R6_STATUS_EMPTY_HEALTH_FR=$(echo "$R6_STATUS_EMPTY" | jq '.health.failure_rate')
if [ "$R6_STATUS_EMPTY_HEALTH_CR" = "0" ]; then pass "status: unrun health completion_rate=0"; else fail "status: unrun health completion_rate=0 (got $R6_STATUS_EMPTY_HEALTH_CR)"; fi
if [ "$R6_STATUS_EMPTY_HEALTH_FR" = "0" ]; then pass "status: unrun health failure_rate=0"; else fail "status: unrun health failure_rate=0 (got $R6_STATUS_EMPTY_HEALTH_FR)"; fi

R6_STATUS_EMPTY_HEALTH_MFS=$(echo "$R6_STATUS_EMPTY" | jq '.health.most_failed_stage')
R6_STATUS_EMPTY_HEALTH_SS=$(echo "$R6_STATUS_EMPTY" | jq '.health.slowest_stage')
if [ "$R6_STATUS_EMPTY_HEALTH_MFS" = "null" ]; then pass "status: unrun health most_failed_stage=null"; else fail "status: unrun health most_failed_stage=null (got $R6_STATUS_EMPTY_HEALTH_MFS)"; fi
if [ "$R6_STATUS_EMPTY_HEALTH_SS" = "null" ]; then pass "status: unrun health slowest_stage=null"; else fail "status: unrun health slowest_stage=null (got $R6_STATUS_EMPTY_HEALTH_SS)"; fi

# estimated_remaining_seconds should be 0 (no completed to estimate from)
R6_STATUS_EMPTY_HEALTH_ERS=$(echo "$R6_STATUS_EMPTY" | jq '.health.estimated_remaining_seconds')
if [ "$R6_STATUS_EMPTY_HEALTH_ERS" = "0" ]; then pass "status: unrun health estimated_remaining=0"; else fail "status: unrun health estimated_remaining=0 (got $R6_STATUS_EMPTY_HEALTH_ERS)"; fi

# parameter_breakdown should show all pending
R6_STATUS_EMPTY_PB_D01=$(echo "$R6_STATUS_EMPTY" | jq '.parameter_breakdown.dropout["0.1"].pending')
R6_STATUS_EMPTY_PB_D01_COMP=$(echo "$R6_STATUS_EMPTY" | jq '.parameter_breakdown.dropout["0.1"].completed')
if [ "$R6_STATUS_EMPTY_PB_D01" = "2" ]; then pass "status: unrun param_breakdown dropout=0.1 pending=2"; else fail "status: unrun param_breakdown dropout=0.1 pending=2 (got $R6_STATUS_EMPTY_PB_D01)"; fi
if [ "$R6_STATUS_EMPTY_PB_D01_COMP" = "0" ]; then pass "status: unrun param_breakdown dropout=0.1 completed=0"; else fail "status: unrun param_breakdown dropout=0.1 completed=0 (got $R6_STATUS_EMPTY_PB_D01_COMP)"; fi

# --- Test 15: Status on invalid pipeline ---
./mlpipe status pipelines/broken_cycles.yaml 2>/dev/null
R6_STATUS_BROKEN_EXIT=$?
if [ $R6_STATUS_BROKEN_EXIT -ne 0 ]; then pass "status: broken pipeline exits non-zero"; else fail "status: broken pipeline exits non-zero"; fi

# --- Test 16: --filter-status flag ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

# Filter completed - should return all 4 (all completed)
R6_FS_COMPLETED=$(./mlpipe status pipelines/text_sentiment.yaml --filter-status completed 2>/dev/null)
R6_FS_COMP_COUNT=$(echo "$R6_FS_COMPLETED" | jq '.experiments | length')
if [ "$R6_FS_COMP_COUNT" = "4" ]; then pass "status: --filter-status completed returns 4"; else fail "status: --filter-status completed returns 4 (got $R6_FS_COMP_COUNT)"; fi

# Filter failed - should return 0 (none failed)
R6_FS_FAILED=$(./mlpipe status pipelines/text_sentiment.yaml --filter-status failed 2>/dev/null)
R6_FS_FAIL_COUNT=$(echo "$R6_FS_FAILED" | jq '.experiments | length')
if [ "$R6_FS_FAIL_COUNT" = "0" ]; then pass "status: --filter-status failed returns 0"; else fail "status: --filter-status failed returns 0 (got $R6_FS_FAIL_COUNT)"; fi

# Summary counts should NOT be affected by filter
R6_FS_FAIL_TOTAL=$(echo "$R6_FS_FAILED" | jq '.total_experiments')
R6_FS_FAIL_COMP_TOTAL=$(echo "$R6_FS_FAILED" | jq '.completed_experiments')
if [ "$R6_FS_FAIL_TOTAL" = "4" ]; then pass "status: filter doesn't affect total_experiments"; else fail "status: filter doesn't affect total_experiments (got $R6_FS_FAIL_TOTAL)"; fi
if [ "$R6_FS_FAIL_COMP_TOTAL" = "4" ]; then pass "status: filter doesn't affect completed_experiments"; else fail "status: filter doesn't affect completed_experiments (got $R6_FS_FAIL_COMP_TOTAL)"; fi

# stage_summary should still have all stages with correct counts (not filtered)
R6_FS_FAIL_SS_COMP=$(echo "$R6_FS_FAILED" | jq '.stage_summary.preprocess.completed')
if [ "$R6_FS_FAIL_SS_COMP" = "4" ]; then pass "status: filter doesn't affect stage_summary"; else fail "status: filter doesn't affect stage_summary (got $R6_FS_FAIL_SS_COMP)"; fi

# health should still be computed from all experiments
R6_FS_FAIL_HEALTH_CR=$(echo "$R6_FS_FAILED" | jq '.health.completion_rate')
if [ "$R6_FS_FAIL_HEALTH_CR" = "1" ]; then pass "status: filter doesn't affect health"; else fail "status: filter doesn't affect health (got $R6_FS_FAIL_HEALTH_CR)"; fi

# parameter_breakdown should still be computed from all experiments
R6_FS_FAIL_PB=$(echo "$R6_FS_FAILED" | jq '.parameter_breakdown.dropout["0.1"].completed')
if [ "$R6_FS_FAIL_PB" = "2" ]; then pass "status: filter doesn't affect parameter_breakdown"; else fail "status: filter doesn't affect parameter_breakdown (got $R6_FS_FAIL_PB)"; fi

# Filter pending on fully-run pipeline should return empty array (not null)
R6_FS_PENDING=$(./mlpipe status pipelines/text_sentiment.yaml --filter-status pending 2>/dev/null)
R6_FS_PEND_TYPE=$(echo "$R6_FS_PENDING" | jq '.experiments | type')
if [ "$R6_FS_PEND_TYPE" = '"array"' ]; then pass "status: filtered empty result is array not null"; else fail "status: filtered empty result is array not null (got $R6_FS_PEND_TYPE)"; fi
R6_FS_PEND_LEN=$(echo "$R6_FS_PENDING" | jq '.experiments | length')
if [ "$R6_FS_PEND_LEN" = "0" ]; then pass "status: --filter-status pending returns 0 on completed pipeline"; else fail "status: --filter-status pending returns 0 (got $R6_FS_PEND_LEN)"; fi

# --- Test 17: --stage flag ---
R6_STAGE_FILTER=$(./mlpipe status pipelines/text_sentiment.yaml --stage train 2>/dev/null)
R6_SF_EXIT=$?
if [ $R6_SF_EXIT -eq 0 ]; then pass "status: --stage train exits 0"; else fail "status: --stage train exits 0 (exit=$R6_SF_EXIT)"; fi

# Each experiment should only show 1 stage
R6_SF_STAGE_COUNT=$(echo "$R6_STAGE_FILTER" | jq '.experiments[0].stages | length')
if [ "$R6_SF_STAGE_COUNT" = "1" ]; then pass "status: --stage filters to 1 stage per experiment"; else fail "status: --stage filters to 1 stage per experiment (got $R6_SF_STAGE_COUNT)"; fi

# That stage should be "train"
R6_SF_STAGE_NAME=$(echo "$R6_STAGE_FILTER" | jq -r '.experiments[0].stages[0].name')
if [ "$R6_SF_STAGE_NAME" = "train" ]; then pass "status: --stage shows correct stage"; else fail "status: --stage shows correct stage (got $R6_SF_STAGE_NAME)"; fi

# All experiments should still be shown (stage filter doesn't filter experiments)
R6_SF_EXP_COUNT=$(echo "$R6_STAGE_FILTER" | jq '.experiments | length')
if [ "$R6_SF_EXP_COUNT" = "4" ]; then pass "status: --stage doesn't filter experiments"; else fail "status: --stage doesn't filter experiments (got $R6_SF_EXP_COUNT)"; fi

# stage_summary should still include all stages
R6_SF_SS_KEYS=$(echo "$R6_STAGE_FILTER" | jq '.stage_summary | keys | length')
if [ "$R6_SF_SS_KEYS" = "3" ]; then pass "status: --stage doesn't affect stage_summary"; else fail "status: --stage doesn't affect stage_summary (got $R6_SF_SS_KEYS)"; fi

# Invalid stage should error
./mlpipe status pipelines/text_sentiment.yaml --stage nonexistent 2>/dev/null
R6_SF_INVALID_EXIT=$?
if [ $R6_SF_INVALID_EXIT -ne 0 ]; then pass "status: --stage invalid exits non-zero"; else fail "status: --stage invalid exits non-zero"; fi

# --- Test 18: Combined --filter-status and --stage flags ---
R6_COMBINED=$(./mlpipe status pipelines/text_sentiment.yaml --filter-status completed --stage evaluate 2>/dev/null)
R6_COMB_EXIT=$?
if [ $R6_COMB_EXIT -eq 0 ]; then pass "status: combined flags exit 0"; else fail "status: combined flags exit 0 (exit=$R6_COMB_EXIT)"; fi

R6_COMB_EXP_COUNT=$(echo "$R6_COMBINED" | jq '.experiments | length')
R6_COMB_STAGE_COUNT=$(echo "$R6_COMBINED" | jq '.experiments[0].stages | length')
R6_COMB_STAGE_NAME=$(echo "$R6_COMBINED" | jq -r '.experiments[0].stages[0].name')
if [ "$R6_COMB_EXP_COUNT" = "4" ]; then pass "status: combined shows 4 completed experiments"; else fail "status: combined shows 4 completed experiments (got $R6_COMB_EXP_COUNT)"; fi
if [ "$R6_COMB_STAGE_COUNT" = "1" ]; then pass "status: combined shows 1 stage per experiment"; else fail "status: combined shows 1 stage per experiment (got $R6_COMB_STAGE_COUNT)"; fi
if [ "$R6_COMB_STAGE_NAME" = "evaluate" ]; then pass "status: combined stage is evaluate"; else fail "status: combined stage is evaluate (got $R6_COMB_STAGE_NAME)"; fi

# --- Test 19: Composite scores still correct after scoping fix ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

R6_CS_REPORT=$(./mlpipe report pipelines/text_sentiment.yaml 2>/dev/null)
R6_CS_BEST=$(echo "$R6_CS_REPORT" | jq -r '.best_experiment')
if [ "$R6_CS_BEST" = "exp_dropout=0.1_embedding_dim=128" ]; then
    pass "report scoping: best_experiment still d01e128 after scoping fix"
else
    fail "report scoping: best_experiment still d01e128 after scoping fix (got $R6_CS_BEST)"
fi

# Verify composite_scores only has 4 entries
R6_CS_COUNT=$(echo "$R6_CS_REPORT" | jq '.composite_scores | length')
if [ "$R6_CS_COUNT" = "4" ]; then pass "report scoping: composite_scores has 4 entries"; else fail "report scoping: composite_scores has 4 entries (got $R6_CS_COUNT)"; fi

# Verify normalized_metrics only has 4 entries
R6_NM_COUNT=$(echo "$R6_CS_REPORT" | jq '.normalized_metrics | length')
if [ "$R6_NM_COUNT" = "4" ]; then pass "report scoping: normalized_metrics has 4 entries"; else fail "report scoping: normalized_metrics has 4 entries (got $R6_NM_COUNT)"; fi

# ===== ROUND 7: IMPORTANCE-WEIGHTED COMPARE + PROFILE COMMAND =====

# --- Test R7-1: Compare with importance-weighted composite scoring ---
# Set up two pipelines where one shared metric is constant (std=0 → weight=0)
# Under importance weighting, the constant metric should have no effect on composite scores

cat > /tmp/r7_pipe_w1.yaml << 'W1EOF'
name: weight-test-1
version: "1.0"
parameters:
  x:
    type: grid
    values: [1, 2]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
W1EOF

cat > /tmp/r7_pipe_w2.yaml << 'W2EOF'
name: weight-test-2
version: "1.0"
parameters:
  y:
    type: grid
    values: [a, b]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
W2EOF

rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin

# Create state files manually with controlled metrics
# m1 is constant (10) across all experiments → std=0 → weight=0
# m2 varies: 100, 80, 20, 0 → gets full weight under importance weighting
mkdir -p /app/.mlpipe/state/exp_x=1
cat > /app/.mlpipe/state/exp_x=1/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":100}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_x=2
cat > /app/.mlpipe/state/exp_x=2/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":80}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_y=a
cat > /app/.mlpipe/state/exp_y=a/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":20}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_y=b
cat > /app/.mlpipe/state/exp_y=b/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":0}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

R7_COMPARE=$(./mlpipe compare /tmp/r7_pipe_w1.yaml /tmp/r7_pipe_w2.yaml 2>/dev/null)
R7_COMPARE_EXIT=$?
if [ $R7_COMPARE_EXIT -eq 0 ]; then pass "compare weighted: exits 0"; else fail "compare weighted: exits 0 (exit=$R7_COMPARE_EXIT)"; fi

# Best experiment should be exp_x=1 (highest m2=100, and m2 has all the weight)
R7_CMP_BEST=$(echo "$R7_COMPARE" | jq -r '.summary.best_experiment.id')
if [ "$R7_CMP_BEST" = "exp_x=1" ]; then pass "compare weighted: best is exp_x=1 (highest m2)"; else fail "compare weighted: best is exp_x=1 (got $R7_CMP_BEST)"; fi

# exp_x=1 should have composite_score = 1.0 (since m1 has weight 0, only m2 matters, and m2_norm=1.0)
R7_CMP_BEST_SCORE=$(echo "$R7_COMPARE" | jq '[.experiments[] | select(.id=="exp_x=1")][0].composite_score')
# Under importance weighting with constant m1, composite should be exactly 1.0 (or very close)
R7_CMP_SCORE_CHECK=$(echo "$R7_CMP_BEST_SCORE" | awk '{print ($1 > 0.99 && $1 <= 1.01) ? "ok" : "fail"}')
if [ "$R7_CMP_SCORE_CHECK" = "ok" ]; then
    pass "compare weighted: exp_x=1 composite ≈ 1.0 (importance weighting)"
else
    fail "compare weighted: exp_x=1 composite ≈ 1.0 (got $R7_CMP_BEST_SCORE)"
fi

# exp_y=b should have composite_score = 0.0 (m2=0, normalized to 0.0, and only m2 has weight)
R7_CMP_WORST_SCORE=$(echo "$R7_COMPARE" | jq '[.experiments[] | select(.id=="exp_y=b")][0].composite_score')
R7_CMP_WORST_CHECK=$(echo "$R7_CMP_WORST_SCORE" | awk '{print ($1 >= -0.01 && $1 < 0.01) ? "ok" : "fail"}')
if [ "$R7_CMP_WORST_CHECK" = "ok" ]; then
    pass "compare weighted: exp_y=b composite ≈ 0.0"
else
    fail "compare weighted: exp_y=b composite ≈ 0.0 (got $R7_CMP_WORST_SCORE)"
fi

# Under EQUAL weighting, exp_x=1 would have composite=(0.5+1.0)/2=0.75, NOT 1.0
# This test specifically distinguishes importance weighting from equal weighting
R7_CMP_NOT_EQUAL=$(echo "$R7_CMP_BEST_SCORE" | awk '{print ($1 > 0.8) ? "ok" : "fail"}')
if [ "$R7_CMP_NOT_EQUAL" = "ok" ]; then
    pass "compare weighted: composite > 0.8 confirms not equal weighting"
else
    fail "compare weighted: composite > 0.8 confirms not equal weighting (got $R7_CMP_BEST_SCORE)"
fi

# Verify compare output structure is unchanged
R7_CMP_HAS_PARETO=$(echo "$R7_COMPARE" | jq 'has("pareto_frontier")')
R7_CMP_HAS_CORR=$(echo "$R7_COMPARE" | jq 'has("correlations")')
R7_CMP_HAS_SUMMARY=$(echo "$R7_COMPARE" | jq 'has("summary")')
R7_CMP_HAS_NORM=$(echo "$R7_COMPARE" | jq '.experiments[0] | has("normalized")')
if [ "$R7_CMP_HAS_PARETO" = "true" ]; then pass "compare weighted: has pareto_frontier"; else fail "compare weighted: has pareto_frontier"; fi
if [ "$R7_CMP_HAS_CORR" = "true" ]; then pass "compare weighted: has correlations"; else fail "compare weighted: has correlations"; fi
if [ "$R7_CMP_HAS_SUMMARY" = "true" ]; then pass "compare weighted: has summary"; else fail "compare weighted: has summary"; fi
if [ "$R7_CMP_HAS_NORM" = "true" ]; then pass "compare weighted: experiments have normalized"; else fail "compare weighted: experiments have normalized"; fi

# Verify normalized values are NOT affected by weighting change
# m1 all=10, range=0 → all normalized to 0.5
R7_CMP_M1_NORM=$(echo "$R7_COMPARE" | jq '[.experiments[] | select(.id=="exp_x=1")][0].normalized.m1')
if [ "$R7_CMP_M1_NORM" = "0.5" ]; then pass "compare weighted: m1 normalized still 0.5 (constant)"; else fail "compare weighted: m1 normalized still 0.5 (got $R7_CMP_M1_NORM)"; fi

# Ranks should follow composite order
R7_CMP_RANK1=$(echo "$R7_COMPARE" | jq '[.experiments[] | select(.id=="exp_x=1")][0].rank')
R7_CMP_RANK4=$(echo "$R7_COMPARE" | jq '[.experiments[] | select(.id=="exp_y=b")][0].rank')
if [ "$R7_CMP_RANK1" = "1" ]; then pass "compare weighted: exp_x=1 rank 1"; else fail "compare weighted: exp_x=1 rank 1 (got $R7_CMP_RANK1)"; fi

# exp_y=b should be rank 4 (worst)
R7_CMP_RANK4_OK=$(echo "$R7_CMP_RANK4" | awk '{print ($1 >= 3) ? "ok" : "fail"}')
if [ "$R7_CMP_RANK4_OK" = "ok" ]; then pass "compare weighted: exp_y=b rank >= 3"; else fail "compare weighted: exp_y=b rank >= 3 (got $R7_CMP_RANK4)"; fi

# --- Test R7-2: Compare with varying metrics (both metrics have non-zero std) ---
rm -rf /app/.mlpipe

cat > /tmp/r7_pipe_v1.yaml << 'V1EOF'
name: vary-test-1
version: "1.0"
parameters:
  x:
    type: grid
    values: [1, 2]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
V1EOF

cat > /tmp/r7_pipe_v2.yaml << 'V2EOF'
name: vary-test-2
version: "1.0"
parameters:
  y:
    type: grid
    values: [a, b]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
V2EOF

# m1: [100, 0, 50, 80] → range=100, spread widely
# m2: [0, 60, 60, 60] → range=60, 3 of 4 clustered at 60
mkdir -p /app/.mlpipe/state/exp_x=1
cat > /app/.mlpipe/state/exp_x=1/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":100},{"metric":"m2","value":0}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_x=2
cat > /app/.mlpipe/state/exp_x=2/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":0},{"metric":"m2","value":60}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_y=a
cat > /app/.mlpipe/state/exp_y=a/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":50},{"metric":"m2","value":60}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_y=b
cat > /app/.mlpipe/state/exp_y=b/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":80},{"metric":"m2","value":60}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

R7_COMPARE2=$(./mlpipe compare /tmp/r7_pipe_v1.yaml /tmp/r7_pipe_v2.yaml 2>/dev/null)
R7_COMPARE2_EXIT=$?
if [ $R7_COMPARE2_EXIT -eq 0 ]; then pass "compare weighted: varying metrics exits 0"; else fail "compare weighted: varying metrics exits 0 (exit=$R7_COMPARE2_EXIT)"; fi

# Verify all 4 experiments present
R7_CMP2_COUNT=$(echo "$R7_COMPARE2" | jq '.experiments | length')
if [ "$R7_CMP2_COUNT" = "4" ]; then pass "compare weighted: 4 experiments"; else fail "compare weighted: 4 experiments (got $R7_CMP2_COUNT)"; fi

# Verify composite scores are numbers (not null)
R7_CMP2_CS_TYPE=$(echo "$R7_COMPARE2" | jq '.experiments[0].composite_score | type')
if [ "$R7_CMP2_CS_TYPE" = '"number"' ]; then pass "compare weighted: composite_score is number"; else fail "compare weighted: composite_score is number (got $R7_CMP2_CS_TYPE)"; fi

# Verify dominance_depth still present and correct
R7_CMP2_DD_TYPE=$(echo "$R7_COMPARE2" | jq '.experiments[0].dominance_depth | type')
if [ "$R7_CMP2_DD_TYPE" = '"number"' ]; then pass "compare weighted: dominance_depth present"; else fail "compare weighted: dominance_depth present (got $R7_CMP2_DD_TYPE)"; fi

# --- Test R7-3: Compare with identical metrics (fallback to equal weights) ---
rm -rf /app/.mlpipe

cat > /tmp/r7_pipe_s1.yaml << 'S1EOF'
name: single-test-1
version: "1.0"
parameters:
  p:
    type: grid
    values: [1]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
S1EOF

cat > /tmp/r7_pipe_s2.yaml << 'S2EOF'
name: single-test-2
version: "1.0"
parameters:
  q:
    type: grid
    values: [1]
stages:
  - name: compute
    command: "echo done"
    metrics:
      - name: m1
        objective: maximize
      - name: m2
        objective: maximize
S2EOF

mkdir -p /app/.mlpipe/state/exp_p=1
cat > /app/.mlpipe/state/exp_p=1/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":20}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

mkdir -p /app/.mlpipe/state/exp_q=1
cat > /app/.mlpipe/state/exp_q=1/compute.json << 'SJEOF'
{"name":"compute","status":"completed","exit_code":0,"metrics":[{"metric":"m1","value":10},{"metric":"m2","value":20}],"start_time":"2026-01-01T00:00:00Z","end_time":"2026-01-01T00:00:01Z","retries":0}
SJEOF

# Two experiments with identical metrics: all normalized to 0.5, std=0, fallback to equal weights
# Both m1 and m2 normalized to 0.5, composite should be 0.5
R7_COMPARE3=$(./mlpipe compare /tmp/r7_pipe_s1.yaml /tmp/r7_pipe_s2.yaml 2>/dev/null)
R7_COMPARE3_EXIT=$?
if [ $R7_COMPARE3_EXIT -eq 0 ]; then pass "compare weighted: single exp exits 0"; else fail "compare weighted: single exp exits 0 (exit=$R7_COMPARE3_EXIT)"; fi

R7_CMP3_SCORE=$(echo "$R7_COMPARE3" | jq '.experiments[0].composite_score')
if [ "$R7_CMP3_SCORE" = "0.5" ]; then
    pass "compare weighted: single exp composite=0.5 (equal weight fallback)"
else
    fail "compare weighted: single exp composite=0.5 (got $R7_CMP3_SCORE)"
fi

# --- Test R7-4: Profile command basic test on text_sentiment ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/text_sentiment.yaml 2>/dev/null

R7_PROFILE_TS=$(./mlpipe profile pipelines/text_sentiment.yaml 2>/dev/null)
R7_PROFILE_TS_EXIT=$?
if [ $R7_PROFILE_TS_EXIT -eq 0 ]; then pass "profile: text_sentiment exits 0"; else fail "profile: text_sentiment exits 0 (exit=$R7_PROFILE_TS_EXIT)"; fi

# Check top-level fields
R7_PROF_PIPELINE=$(echo "$R7_PROFILE_TS" | jq -r '.pipeline')
if [ "$R7_PROF_PIPELINE" = "text-sentiment-analysis" ]; then pass "profile: pipeline name correct"; else fail "profile: pipeline name correct (got $R7_PROF_PIPELINE)"; fi

R7_PROF_TOTAL=$(echo "$R7_PROFILE_TS" | jq '.total_experiments')
if [ "$R7_PROF_TOTAL" = "4" ]; then pass "profile: total_experiments=4"; else fail "profile: total_experiments=4 (got $R7_PROF_TOTAL)"; fi

R7_PROF_COMPLETED=$(echo "$R7_PROFILE_TS" | jq '.completed_experiments')
if [ "$R7_PROF_COMPLETED" = "4" ]; then pass "profile: completed_experiments=4"; else fail "profile: completed_experiments=4 (got $R7_PROF_COMPLETED)"; fi

# --- Test R7-5: Profile critical_path structure ---
R7_PROF_CP_STAGES=$(echo "$R7_PROFILE_TS" | jq '.critical_path.stages | length')
R7_PROF_CP_DUR=$(echo "$R7_PROFILE_TS" | jq '.critical_path.mean_duration_seconds')
R7_PROF_CP_FRAC=$(echo "$R7_PROFILE_TS" | jq '.critical_path.fraction_of_total')

# text_sentiment has 3 stages: preprocess→train→evaluate (linear chain)
# Stages may run sub-second so all durations can be 0 → critical path may have fewer stages
# Exact critical path verification is in synthetic test R7-10
if [ "$R7_PROF_CP_STAGES" -ge 1 ] 2>/dev/null; then pass "profile: critical_path has >= 1 stages"; else fail "profile: critical_path has >= 1 stages (got $R7_PROF_CP_STAGES)"; fi

# fraction_of_total: 1.0 for non-zero durations, 0 when all durations are 0
R7_PROF_FRAC_CHECK=$(echo "$R7_PROF_CP_FRAC" | awk '{print (($1 >= 0.99 && $1 <= 1.01) || $1 == 0) ? "ok" : "fail"}')
if [ "$R7_PROF_FRAC_CHECK" = "ok" ]; then
    pass "profile: fraction_of_total valid for linear chain"
else
    fail "profile: fraction_of_total valid for linear chain (got $R7_PROF_CP_FRAC)"
fi

# Critical path first stage should be preprocess (always the DAG root)
R7_PROF_CP_FIRST=$(echo "$R7_PROFILE_TS" | jq -r '.critical_path.stages[0]')
R7_PROF_CP_LAST=$(echo "$R7_PROFILE_TS" | jq -r '.critical_path.stages[-1]')
if [ "$R7_PROF_CP_FIRST" = "preprocess" ]; then pass "profile: critical_path starts with preprocess"; else fail "profile: critical_path starts with preprocess (got $R7_PROF_CP_FIRST)"; fi
# Last stage: evaluate for non-zero durations, preprocess when all 0 (degenerate)
if [ "$R7_PROF_CP_LAST" = "evaluate" ] || [ "$R7_PROF_CP_LAST" = "preprocess" ]; then pass "profile: critical_path ends with valid stage"; else fail "profile: critical_path ends with valid stage (got $R7_PROF_CP_LAST)"; fi

# mean_duration_seconds should be >= 0
R7_PROF_DUR_OK=$(echo "$R7_PROF_CP_DUR" | awk '{print ($1 >= 0) ? "ok" : "fail"}')
if [ "$R7_PROF_DUR_OK" = "ok" ]; then pass "profile: critical_path duration >= 0"; else fail "profile: critical_path duration >= 0 (got $R7_PROF_CP_DUR)"; fi

# --- Test R7-6: Profile stage_profiles structure ---
R7_PROF_SP_COUNT=$(echo "$R7_PROFILE_TS" | jq '.stage_profiles | length')
if [ "$R7_PROF_SP_COUNT" = "3" ]; then pass "profile: 3 stage profiles"; else fail "profile: 3 stage profiles (got $R7_PROF_SP_COUNT)"; fi

# Check first stage profile has all required fields
R7_PROF_SP0=$(echo "$R7_PROFILE_TS" | jq '.stage_profiles[0]')
R7_PROF_SP0_NAME=$(echo "$R7_PROF_SP0" | jq -r '.name')
R7_PROF_SP0_MEAN=$(echo "$R7_PROF_SP0" | jq '.mean_duration_seconds')
R7_PROF_SP0_STD=$(echo "$R7_PROF_SP0" | jq '.std_duration_seconds')
R7_PROF_SP0_CV=$(echo "$R7_PROF_SP0" | jq '.coefficient_of_variation')
R7_PROF_SP0_BS=$(echo "$R7_PROF_SP0" | jq '.bottleneck_score')
R7_PROF_SP0_IB=$(echo "$R7_PROF_SP0" | jq '.is_bottleneck')

if [ "$R7_PROF_SP0_NAME" = "preprocess" ]; then pass "profile: first stage is preprocess (topo order)"; else fail "profile: first stage is preprocess (got $R7_PROF_SP0_NAME)"; fi

# mean_duration_seconds >= 0
R7_PROF_SP0_MEAN_OK=$(echo "$R7_PROF_SP0_MEAN" | awk '{print ($1 >= 0) ? "ok" : "fail"}')
if [ "$R7_PROF_SP0_MEAN_OK" = "ok" ]; then pass "profile: stage mean_duration >= 0"; else fail "profile: stage mean_duration >= 0 (got $R7_PROF_SP0_MEAN)"; fi

# std_duration_seconds >= 0
R7_PROF_SP0_STD_OK=$(echo "$R7_PROF_SP0_STD" | awk '{print ($1 >= 0) ? "ok" : "fail"}')
if [ "$R7_PROF_SP0_STD_OK" = "ok" ]; then pass "profile: stage std_duration >= 0"; else fail "profile: stage std_duration >= 0 (got $R7_PROF_SP0_STD)"; fi

# cv >= 0
R7_PROF_SP0_CV_OK=$(echo "$R7_PROF_SP0_CV" | awk '{print ($1 >= 0) ? "ok" : "fail"}')
if [ "$R7_PROF_SP0_CV_OK" = "ok" ]; then pass "profile: stage cv >= 0"; else fail "profile: stage cv >= 0 (got $R7_PROF_SP0_CV)"; fi

# bottleneck_score between 0 and 1
R7_PROF_SP0_BS_OK=$(echo "$R7_PROF_SP0_BS" | awk '{print ($1 >= 0 && $1 <= 1) ? "ok" : "fail"}')
if [ "$R7_PROF_SP0_BS_OK" = "ok" ]; then pass "profile: bottleneck_score in [0,1]"; else fail "profile: bottleneck_score in [0,1] (got $R7_PROF_SP0_BS)"; fi

# Sum of all bottleneck_scores should be ≈ 1.0 (or 0 when all durations are 0)
R7_PROF_BS_SUM=$(echo "$R7_PROFILE_TS" | jq '[.stage_profiles[].bottleneck_score] | add')
R7_PROF_BS_SUM_OK=$(echo "$R7_PROF_BS_SUM" | awk '{print (($1 > 0.99 && $1 < 1.01) || $1 == 0) ? "ok" : "fail"}')
if [ "$R7_PROF_BS_SUM_OK" = "ok" ]; then pass "profile: bottleneck_scores sum valid"; else fail "profile: bottleneck_scores sum valid (got $R7_PROF_BS_SUM)"; fi

# is_bottleneck is a boolean
if [ "$R7_PROF_SP0_IB" = "true" ] || [ "$R7_PROF_SP0_IB" = "false" ]; then
    pass "profile: is_bottleneck is boolean"
else
    fail "profile: is_bottleneck is boolean (got $R7_PROF_SP0_IB)"
fi

# --- Test R7-7: Profile parameter_sensitivity structure ---
R7_PROF_PS=$(echo "$R7_PROFILE_TS" | jq '.parameter_sensitivity')
R7_PROF_PS_KEYS=$(echo "$R7_PROF_PS" | jq 'keys | length')
if [ "$R7_PROF_PS_KEYS" = "2" ]; then pass "profile: parameter_sensitivity has 2 params"; else fail "profile: parameter_sensitivity has 2 params (got $R7_PROF_PS_KEYS)"; fi

# Keys should be sorted alphabetically: dropout, embedding_dim
R7_PROF_PS_KEY0=$(echo "$R7_PROF_PS" | jq -r 'keys[0]')
R7_PROF_PS_KEY1=$(echo "$R7_PROF_PS" | jq -r 'keys[1]')
if [ "$R7_PROF_PS_KEY0" = "dropout" ]; then pass "profile: param_sensitivity keys sorted"; else fail "profile: param_sensitivity keys sorted (got $R7_PROF_PS_KEY0)"; fi

# text_sentiment has objective metrics: corruption_rate (minimize), train_loss (minimize),
# train_accuracy (maximize), eval_accuracy (maximize), eval_f1 (maximize), eval_loss (minimize)
# Only num_samples is "report" and should be excluded → 6 objective metrics
R7_PROF_PS_DROPOUT=$(echo "$R7_PROF_PS" | jq '.dropout')
R7_PROF_PS_D_KEYS=$(echo "$R7_PROF_PS_DROPOUT" | jq 'keys | length')
# Should have 6 metrics (all except num_samples which is report)
if [ "$R7_PROF_PS_D_KEYS" = "6" ]; then
    pass "profile: param_sensitivity excludes report metrics"
else
    fail "profile: param_sensitivity excludes report metrics (got $R7_PROF_PS_D_KEYS keys)"
fi

# eta-squared values should be between 0 and 1
R7_PROF_ETA=$(echo "$R7_PROF_PS" | jq '.dropout.train_loss')
R7_PROF_ETA_OK=$(echo "$R7_PROF_ETA" | awk '{print ($1 >= 0 && $1 <= 1) ? "ok" : "fail"}')
if [ "$R7_PROF_ETA_OK" = "ok" ]; then pass "profile: eta_squared in [0,1]"; else fail "profile: eta_squared in [0,1] (got $R7_PROF_ETA)"; fi

# --- Test R7-8: Profile parallel_speedup structure ---
R7_PROF_SPEEDUP=$(echo "$R7_PROFILE_TS" | jq '.parallel_speedup')
R7_PROF_SEQ=$(echo "$R7_PROF_SPEEDUP" | jq '.sequential_mean_seconds')
R7_PROF_PAR=$(echo "$R7_PROF_SPEEDUP" | jq '.parallel_mean_seconds')
R7_PROF_MS=$(echo "$R7_PROF_SPEEDUP" | jq '.max_speedup')

# sequential_mean >= parallel_mean (sequential can't be less than critical path)
R7_PROF_SEQ_GE_PAR=$(echo "$R7_PROFILE_TS" | jq '.parallel_speedup.sequential_mean_seconds >= .parallel_speedup.parallel_mean_seconds')
if [ "$R7_PROF_SEQ_GE_PAR" = "true" ]; then pass "profile: sequential >= parallel"; else fail "profile: sequential >= parallel (seq=$R7_PROF_SEQ, par=$R7_PROF_PAR)"; fi

# For linear chain (text_sentiment), sequential == parallel (no parallel stages)
# So max_speedup should be 1.0
R7_PROF_MS_CHECK=$(echo "$R7_PROF_MS" | awk '{print ($1 >= 0.99 && $1 <= 1.01) ? "ok" : "fail"}')
if [ "$R7_PROF_MS_CHECK" = "ok" ]; then
    pass "profile: max_speedup ≈ 1.0 for linear chain"
else
    fail "profile: max_speedup ≈ 1.0 for linear chain (got $R7_PROF_MS)"
fi

# max_speedup >= 1.0 always
R7_PROF_MS_GE1=$(echo "$R7_PROF_MS" | awk '{print ($1 >= 0.99) ? "ok" : "fail"}')
if [ "$R7_PROF_MS_GE1" = "ok" ]; then pass "profile: max_speedup >= 1.0"; else fail "profile: max_speedup >= 1.0 (got $R7_PROF_MS)"; fi

# --- Test R7-9: Profile on image_classifier (has DAG with parallel stages) ---
rm -rf /app/.mlpipe /app/models /app/reports /app/data/validated /app/data/features.bin
./mlpipe run pipelines/image_classifier.yaml 2>/dev/null

R7_PROFILE_IC=$(./mlpipe profile pipelines/image_classifier.yaml 2>/dev/null)
R7_PROFILE_IC_EXIT=$?
if [ $R7_PROFILE_IC_EXIT -eq 0 ]; then pass "profile: image_classifier exits 0"; else fail "profile: image_classifier exits 0 (exit=$R7_PROFILE_IC_EXIT)"; fi

R7_PROF_IC_TOTAL=$(echo "$R7_PROFILE_IC" | jq '.total_experiments')
if [ "$R7_PROF_IC_TOTAL" = "12" ]; then pass "profile: IC total_experiments=12"; else fail "profile: IC total_experiments=12 (got $R7_PROF_IC_TOTAL)"; fi

R7_PROF_IC_SP_COUNT=$(echo "$R7_PROFILE_IC" | jq '.stage_profiles | length')
if [ "$R7_PROF_IC_SP_COUNT" = "5" ]; then pass "profile: IC has 5 stage profiles"; else fail "profile: IC has 5 stage profiles (got $R7_PROF_IC_SP_COUNT)"; fi

# IC has 3 params (batch_size, learning_rate, optimizer)
R7_PROF_IC_PS_KEYS=$(echo "$R7_PROFILE_IC" | jq '.parameter_sensitivity | keys | length')
if [ "$R7_PROF_IC_PS_KEYS" = "3" ]; then pass "profile: IC param_sensitivity has 3 params"; else fail "profile: IC param_sensitivity has 3 params (got $R7_PROF_IC_PS_KEYS)"; fi

# IC critical path should have at least 1 stage
R7_PROF_IC_CP_LEN=$(echo "$R7_PROFILE_IC" | jq '.critical_path.stages | length')
R7_PROF_IC_CP_OK=$(echo "$R7_PROF_IC_CP_LEN" | awk '{print ($1 >= 1) ? "ok" : "fail"}')
if [ "$R7_PROF_IC_CP_OK" = "ok" ]; then pass "profile: IC critical_path has stages"; else fail "profile: IC critical_path has stages (got $R7_PROF_IC_CP_LEN)"; fi

# --- Test R7-10: Profile with synthetic state (controlled durations) ---
rm -rf /app/.mlpipe

cat > /tmp/r7_profile_test.yaml << 'PROFEOF'
name: profile-test
version: "1.0"
parameters:
  alpha:
    type: grid
    values: [1, 2]
  beta:
    type: grid
    values: [a, b]
stages:
  - name: stage-a
    command: "echo done"
    metrics:
      - name: accuracy
        objective: maximize
  - name: stage-b
    command: "echo done"
    depends_on: ["stage-a"]
    metrics:
      - name: loss
        objective: minimize
  - name: stage-c
    command: "echo done"
    depends_on: ["stage-a"]
  - name: stage-d
    command: "echo done"
    depends_on: ["stage-b", "stage-c"]
    metrics:
      - name: accuracy
        objective: maximize
      - name: loss
        objective: minimize
PROFEOF

# Create 4 completed experiments with known durations
# stage-a: 10,8,12,10 → mean=10.0
# stage-b: 20,24,16,20 → mean=20.0
# stage-c: 12,16,14,18 → mean=15.0
# stage-d: 6,4,8,2     → mean=5.0
# DAG: a→b→d, a→c→d
# Critical path: a(10)→b(20)→d(5) = 35.0
# Sequential: 10+20+15+5 = 50.0

create_synth_stage() {
    local EXP=$1 STAGE=$2 DUR=$3 M1_NAME=$4 M1_VAL=$5 M2_NAME=$6 M2_VAL=$7
    local DIR="/app/.mlpipe/state/$EXP"
    mkdir -p "$DIR"
    local START="2026-01-01T00:00:00Z"
    local END="2026-01-01T00:00:${DUR}Z"
    local METRICS="[]"
    if [ -n "$M1_NAME" ] && [ -n "$M2_NAME" ]; then
        METRICS="[{\"metric\":\"$M1_NAME\",\"value\":$M1_VAL},{\"metric\":\"$M2_NAME\",\"value\":$M2_VAL}]"
    elif [ -n "$M1_NAME" ]; then
        METRICS="[{\"metric\":\"$M1_NAME\",\"value\":$M1_VAL}]"
    fi
    cat > "$DIR/$STAGE.json" << STEOF
{"name":"$STAGE","status":"completed","exit_code":0,"metrics":$METRICS,"start_time":"$START","end_time":"$END","retries":0}
STEOF
}

# Experiment: exp_alpha=1_beta=a
create_synth_stage "exp_alpha=1_beta=a" "stage-a" "10" "accuracy" "0.9" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-b" "20" "loss" "0.1" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-c" "12" "" "" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-d" "06" "accuracy" "0.9" "loss" "0.1"

# Experiment: exp_alpha=1_beta=b
create_synth_stage "exp_alpha=1_beta=b" "stage-a" "08" "accuracy" "0.8" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-b" "24" "loss" "0.2" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-c" "16" "" "" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-d" "04" "accuracy" "0.8" "loss" "0.2"

# Experiment: exp_alpha=2_beta=a
create_synth_stage "exp_alpha=2_beta=a" "stage-a" "12" "accuracy" "0.7" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-b" "16" "loss" "0.3" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-c" "14" "" "" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-d" "08" "accuracy" "0.7" "loss" "0.3"

# Experiment: exp_alpha=2_beta=b
create_synth_stage "exp_alpha=2_beta=b" "stage-a" "10" "accuracy" "0.6" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-b" "20" "loss" "0.4" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-c" "18" "" "" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-d" "02" "accuracy" "0.6" "loss" "0.4"

R7_PROF_SYNTH=$(./mlpipe profile /tmp/r7_profile_test.yaml 2>/dev/null)
R7_PROF_SYNTH_EXIT=$?
if [ $R7_PROF_SYNTH_EXIT -eq 0 ]; then pass "profile synthetic: exits 0"; else fail "profile synthetic: exits 0 (exit=$R7_PROF_SYNTH_EXIT)"; fi

# Check total and completed
R7_SYNTH_TOTAL=$(echo "$R7_PROF_SYNTH" | jq '.total_experiments')
R7_SYNTH_COMPLETED=$(echo "$R7_PROF_SYNTH" | jq '.completed_experiments')
if [ "$R7_SYNTH_TOTAL" = "4" ]; then pass "profile synthetic: total=4"; else fail "profile synthetic: total=4 (got $R7_SYNTH_TOTAL)"; fi
if [ "$R7_SYNTH_COMPLETED" = "4" ]; then pass "profile synthetic: completed=4"; else fail "profile synthetic: completed=4 (got $R7_SYNTH_COMPLETED)"; fi

# Check critical path: should be [stage-a, stage-b, stage-d]
# longest_to: a=10, b=30, c=25, d=35
R7_SYNTH_CP_STAGES=$(echo "$R7_PROF_SYNTH" | jq -r '.critical_path.stages | join(",")')
if [ "$R7_SYNTH_CP_STAGES" = "stage-a,stage-b,stage-d" ]; then
    pass "profile synthetic: critical path = a→b→d"
else
    fail "profile synthetic: critical path = a→b→d (got $R7_SYNTH_CP_STAGES)"
fi

# Critical path duration = 35.0
R7_SYNTH_CP_DUR=$(echo "$R7_PROF_SYNTH" | jq '.critical_path.mean_duration_seconds')
if [ "$R7_SYNTH_CP_DUR" = "35" ]; then
    pass "profile synthetic: critical path duration=35.0"
else
    fail "profile synthetic: critical path duration=35.0 (got $R7_SYNTH_CP_DUR)"
fi

# fraction_of_total = 35/50 = 0.7
R7_SYNTH_CP_FRAC=$(echo "$R7_PROF_SYNTH" | jq '.critical_path.fraction_of_total')
if [ "$R7_SYNTH_CP_FRAC" = "0.7" ]; then
    pass "profile synthetic: fraction_of_total=0.7"
else
    fail "profile synthetic: fraction_of_total=0.7 (got $R7_SYNTH_CP_FRAC)"
fi

# Check stage means: a=10, b=20, c=15, d=5
R7_SYNTH_SA_MEAN=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-a")][0].mean_duration_seconds')
R7_SYNTH_SB_MEAN=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-b")][0].mean_duration_seconds')
R7_SYNTH_SC_MEAN=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-c")][0].mean_duration_seconds')
R7_SYNTH_SD_MEAN=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-d")][0].mean_duration_seconds')
if [ "$R7_SYNTH_SA_MEAN" = "10" ]; then pass "profile synthetic: stage-a mean=10"; else fail "profile synthetic: stage-a mean=10 (got $R7_SYNTH_SA_MEAN)"; fi
if [ "$R7_SYNTH_SB_MEAN" = "20" ]; then pass "profile synthetic: stage-b mean=20"; else fail "profile synthetic: stage-b mean=20 (got $R7_SYNTH_SB_MEAN)"; fi
if [ "$R7_SYNTH_SC_MEAN" = "15" ]; then pass "profile synthetic: stage-c mean=15"; else fail "profile synthetic: stage-c mean=15 (got $R7_SYNTH_SC_MEAN)"; fi
if [ "$R7_SYNTH_SD_MEAN" = "5" ]; then pass "profile synthetic: stage-d mean=5"; else fail "profile synthetic: stage-d mean=5 (got $R7_SYNTH_SD_MEAN)"; fi

# Bottleneck: stage-b has bs=20/50=0.4, threshold=1/4=0.25 → is_bottleneck=true
R7_SYNTH_SB_IB=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-b")][0].is_bottleneck')
if [ "$R7_SYNTH_SB_IB" = "true" ]; then pass "profile synthetic: stage-b is bottleneck"; else fail "profile synthetic: stage-b is bottleneck (got $R7_SYNTH_SB_IB)"; fi

# stage-d has bs=5/50=0.1, threshold=0.25 → is_bottleneck=false
R7_SYNTH_SD_IB=$(echo "$R7_PROF_SYNTH" | jq '[.stage_profiles[] | select(.name=="stage-d")][0].is_bottleneck')
if [ "$R7_SYNTH_SD_IB" = "false" ]; then pass "profile synthetic: stage-d not bottleneck"; else fail "profile synthetic: stage-d not bottleneck (got $R7_SYNTH_SD_IB)"; fi

# Parallel speedup = 50/35 = 1.4286
R7_SYNTH_SEQ=$(echo "$R7_PROF_SYNTH" | jq '.parallel_speedup.sequential_mean_seconds')
R7_SYNTH_PAR=$(echo "$R7_PROF_SYNTH" | jq '.parallel_speedup.parallel_mean_seconds')
R7_SYNTH_MS=$(echo "$R7_PROF_SYNTH" | jq '.parallel_speedup.max_speedup')
if [ "$R7_SYNTH_SEQ" = "50" ]; then pass "profile synthetic: sequential=50"; else fail "profile synthetic: sequential=50 (got $R7_SYNTH_SEQ)"; fi
if [ "$R7_SYNTH_PAR" = "35" ]; then pass "profile synthetic: parallel=35"; else fail "profile synthetic: parallel=35 (got $R7_SYNTH_PAR)"; fi

R7_SYNTH_MS_CHECK=$(echo "$R7_SYNTH_MS" | awk '{diff=$1-1.4286; if(diff<0)diff=-diff; print (diff<0.001)?"ok":"fail"}')
if [ "$R7_SYNTH_MS_CHECK" = "ok" ]; then
    pass "profile synthetic: max_speedup ≈ 1.4286"
else
    fail "profile synthetic: max_speedup ≈ 1.4286 (got $R7_SYNTH_MS)"
fi

# --- Test R7-11: Parameter sensitivity with known values ---
# accuracy: [0.9, 0.8, 0.7, 0.6], alpha groups: {1:[0.9,0.8], 2:[0.7,0.6]}
# SS_total = 0.05, SS_between(alpha) = 0.04, eta = 0.8
# beta groups: {a:[0.9,0.7], b:[0.8,0.6]}
# SS_between(beta) = 0.01, eta = 0.2
R7_SYNTH_ETA_ALPHA_ACC=$(echo "$R7_PROF_SYNTH" | jq '.parameter_sensitivity.alpha.accuracy')
R7_SYNTH_ETA_BETA_ACC=$(echo "$R7_PROF_SYNTH" | jq '.parameter_sensitivity.beta.accuracy')
if [ "$R7_SYNTH_ETA_ALPHA_ACC" = "0.8" ]; then
    pass "profile synthetic: eta(alpha, accuracy) = 0.8"
else
    fail "profile synthetic: eta(alpha, accuracy) = 0.8 (got $R7_SYNTH_ETA_ALPHA_ACC)"
fi
if [ "$R7_SYNTH_ETA_BETA_ACC" = "0.2" ]; then
    pass "profile synthetic: eta(beta, accuracy) = 0.2"
else
    fail "profile synthetic: eta(beta, accuracy) = 0.2 (got $R7_SYNTH_ETA_BETA_ACC)"
fi

# loss: [0.1, 0.2, 0.3, 0.4], same eta values as accuracy (same variance structure)
R7_SYNTH_ETA_ALPHA_LOSS=$(echo "$R7_PROF_SYNTH" | jq '.parameter_sensitivity.alpha.loss')
R7_SYNTH_ETA_BETA_LOSS=$(echo "$R7_PROF_SYNTH" | jq '.parameter_sensitivity.beta.loss')
if [ "$R7_SYNTH_ETA_ALPHA_LOSS" = "0.8" ]; then
    pass "profile synthetic: eta(alpha, loss) = 0.8"
else
    fail "profile synthetic: eta(alpha, loss) = 0.8 (got $R7_SYNTH_ETA_ALPHA_LOSS)"
fi
if [ "$R7_SYNTH_ETA_BETA_LOSS" = "0.2" ]; then
    pass "profile synthetic: eta(beta, loss) = 0.2"
else
    fail "profile synthetic: eta(beta, loss) = 0.2 (got $R7_SYNTH_ETA_BETA_LOSS)"
fi

# Param sensitivity keys should be alphabetical: alpha before beta
R7_SYNTH_PS_KEY0=$(echo "$R7_PROF_SYNTH" | jq -r '.parameter_sensitivity | keys[0]')
if [ "$R7_SYNTH_PS_KEY0" = "alpha" ]; then pass "profile synthetic: param keys sorted"; else fail "profile synthetic: param keys sorted (got $R7_SYNTH_PS_KEY0)"; fi

# Metric keys within each param should be sorted: accuracy before loss
R7_SYNTH_PS_MKEY0=$(echo "$R7_PROF_SYNTH" | jq -r '.parameter_sensitivity.alpha | keys[0]')
if [ "$R7_SYNTH_PS_MKEY0" = "accuracy" ]; then pass "profile synthetic: metric keys sorted"; else fail "profile synthetic: metric keys sorted (got $R7_SYNTH_PS_MKEY0)"; fi

# --- Test R7-12: Profile error on unrun pipeline ---
rm -rf /app/.mlpipe
./mlpipe profile pipelines/text_sentiment.yaml 2>/dev/null
R7_PROF_EMPTY_EXIT=$?
if [ $R7_PROF_EMPTY_EXIT -ne 0 ]; then pass "profile: unrun pipeline exits non-zero"; else fail "profile: unrun pipeline exits non-zero"; fi

# --- Test R7-13: Profile error on broken pipeline ---
./mlpipe profile pipelines/broken_cycles.yaml 2>/dev/null
R7_PROF_BROKEN_EXIT=$?
if [ $R7_PROF_BROKEN_EXIT -ne 0 ]; then pass "profile: broken pipeline exits non-zero"; else fail "profile: broken pipeline exits non-zero"; fi

# --- Test R7-14: Stage profile std_duration_seconds ---
# stage-a durations: 10, 8, 12, 10. mean=10. std = sqrt(((0+4+4+0)/3)) = sqrt(8/3) ≈ 1.6330
rm -rf /app/.mlpipe
# Re-create synthetic data
create_synth_stage "exp_alpha=1_beta=a" "stage-a" "10" "accuracy" "0.9" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-b" "20" "loss" "0.1" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-c" "12" "" "" "" ""
create_synth_stage "exp_alpha=1_beta=a" "stage-d" "06" "accuracy" "0.9" "loss" "0.1"
create_synth_stage "exp_alpha=1_beta=b" "stage-a" "08" "accuracy" "0.8" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-b" "24" "loss" "0.2" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-c" "16" "" "" "" ""
create_synth_stage "exp_alpha=1_beta=b" "stage-d" "04" "accuracy" "0.8" "loss" "0.2"
create_synth_stage "exp_alpha=2_beta=a" "stage-a" "12" "accuracy" "0.7" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-b" "16" "loss" "0.3" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-c" "14" "" "" "" ""
create_synth_stage "exp_alpha=2_beta=a" "stage-d" "08" "accuracy" "0.7" "loss" "0.3"
create_synth_stage "exp_alpha=2_beta=b" "stage-a" "10" "accuracy" "0.6" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-b" "20" "loss" "0.4" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-c" "18" "" "" "" ""
create_synth_stage "exp_alpha=2_beta=b" "stage-d" "02" "accuracy" "0.6" "loss" "0.4"

R7_PROF_SYNTH2=$(./mlpipe profile /tmp/r7_profile_test.yaml 2>/dev/null)
R7_SYNTH_SA_STD=$(echo "$R7_PROF_SYNTH2" | jq '[.stage_profiles[] | select(.name=="stage-a")][0].std_duration_seconds')
# std should be sqrt(8/3) ≈ 1.6330
R7_SYNTH_SA_STD_CHECK=$(echo "$R7_SYNTH_SA_STD" | awk '{diff=$1-1.6330; if(diff<0)diff=-diff; print (diff<0.001)?"ok":"fail"}')
if [ "$R7_SYNTH_SA_STD_CHECK" = "ok" ]; then
    pass "profile synthetic: stage-a std ≈ 1.633"
else
    fail "profile synthetic: stage-a std ≈ 1.633 (got $R7_SYNTH_SA_STD)"
fi

# CV for stage-a: 1.633/10 = 0.1633
R7_SYNTH_SA_CV=$(echo "$R7_PROF_SYNTH2" | jq '[.stage_profiles[] | select(.name=="stage-a")][0].coefficient_of_variation')
R7_SYNTH_SA_CV_CHECK=$(echo "$R7_SYNTH_SA_CV" | awk '{diff=$1-0.1633; if(diff<0)diff=-diff; print (diff<0.001)?"ok":"fail"}')
if [ "$R7_SYNTH_SA_CV_CHECK" = "ok" ]; then
    pass "profile synthetic: stage-a cv ≈ 0.1633"
else
    fail "profile synthetic: stage-a cv ≈ 0.1633 (got $R7_SYNTH_SA_CV)"
fi

# Bottleneck score for stage-a: 10/50 = 0.2
R7_SYNTH_SA_BS=$(echo "$R7_PROF_SYNTH2" | jq '[.stage_profiles[] | select(.name=="stage-a")][0].bottleneck_score')
if [ "$R7_SYNTH_SA_BS" = "0.2" ]; then pass "profile synthetic: stage-a bs=0.2"; else fail "profile synthetic: stage-a bs=0.2 (got $R7_SYNTH_SA_BS)"; fi

# stage-a: bs=0.2 < threshold=0.25 → not bottleneck
R7_SYNTH_SA_IB=$(echo "$R7_PROF_SYNTH2" | jq '[.stage_profiles[] | select(.name=="stage-a")][0].is_bottleneck')
if [ "$R7_SYNTH_SA_IB" = "false" ]; then pass "profile synthetic: stage-a not bottleneck (0.2<0.25)"; else fail "profile synthetic: stage-a not bottleneck (got $R7_SYNTH_SA_IB)"; fi

# stage-c: bs=15/50=0.3, threshold=0.25 → is_bottleneck=true
R7_SYNTH_SC_IB=$(echo "$R7_PROF_SYNTH2" | jq '[.stage_profiles[] | select(.name=="stage-c")][0].is_bottleneck')
if [ "$R7_SYNTH_SC_IB" = "true" ]; then pass "profile synthetic: stage-c is bottleneck (0.3>0.25)"; else fail "profile synthetic: stage-c is bottleneck (got $R7_SYNTH_SC_IB)"; fi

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
