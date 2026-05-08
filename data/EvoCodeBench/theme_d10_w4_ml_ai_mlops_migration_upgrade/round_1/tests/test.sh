#!/bin/bash
# test.sh — comprehensive validation for gomlops design contracts
# Runs all test cases, counts pass/fail, writes /logs/verifier/reward.txt

PASS=0
FAIL=0
TOTAL=0
BASE_URL="http://localhost:8080"
LOGDIR="/logs/verifier"
mkdir -p "$LOGDIR"

# ---------- helpers ----------
check() {
  local desc="$1"
  local condition="$2"
  TOTAL=$((TOTAL+1))
  if eval "$condition"; then
    PASS=$((PASS+1))
    echo "  PASS: $desc"
  else
    FAIL=$((FAIL+1))
    echo "  FAIL: $desc"
  fi
}

approx_eq() {
  python3 -c "import sys; sys.exit(0 if abs($1 - $2) < 0.001 else 1)"
}

wait_for_server() {
  for i in $(seq 1 30); do
    if curl -s "$BASE_URL/health" > /dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "ERROR: server did not start within 30 seconds"
  return 1
}

# ---------- build & start server ----------
echo "=== Building gomlops ==="
cd /app

# Clean data directories to ensure tests start from a known-clean state
rm -rf /app/data/registry/* /app/data/experiments/* /app/data/models/* 2>/dev/null || true

# Kill any leftover server process
pkill -f 'gomlops' 2>/dev/null || true
sleep 1

go build -o gomlops . 2>&1 || true
./gomlops &
SERVER_PID=$!
echo "Server PID: $SERVER_PID"

if ! wait_for_server; then
  echo "0.0" > "$LOGDIR/reward.txt"
  exit 0
fi

echo ""
echo "=== Model Registry Tests ==="

# Register models
R=$(curl -s -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"sentiment","framework":"pytorch","description":"Sentiment classifier","tags":["nlp","classification"]}')
check "Register model sentiment" '[ "$(echo $R | jq -r .name)" = "sentiment" ]'

R=$(curl -s -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"recommender","framework":"tensorflow","description":"Recommendation engine","tags":["recsys"]}')
check "Register model recommender" '[ "$(echo $R | jq -r .name)" = "recommender" ]'

# Duplicate model should fail
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"sentiment","framework":"pytorch","description":"dup","tags":[]}')
check "Duplicate model returns error" '[ "$R" = "409" ]'

# Create versions for sentiment model
curl -s -X POST "$BASE_URL/api/v1/models/sentiment/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"accuracy":0.80},"tags":["v1"],"model_config":{"model_type":"linear","weights":[0.5,0.3],"bias":0.1}}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/models/sentiment/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"accuracy":0.85},"tags":["v2"],"model_config":{"model_type":"linear","weights":[0.6,0.4],"bias":0.2}}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/models/sentiment/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"accuracy":0.90},"tags":["v3"],"model_config":{"model_type":"linear","weights":[0.7,0.5],"bias":0.3}}' > /dev/null

# Test version sort order — must be descending
R=$(curl -s "$BASE_URL/api/v1/models/sentiment")
FIRST_VER=$(echo "$R" | jq '.versions[0].number')
LAST_VER=$(echo "$R" | jq '.versions[-1].number')
check "Versions sorted descending (first=3)" '[ "$FIRST_VER" = "3" ]'
check "Versions sorted descending (last=1)" '[ "$LAST_VER" = "1" ]'

# Stage promotion: dev -> staging -> production
R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/api/v1/models/sentiment/versions/1/promote" \
  -H 'Content-Type: application/json' -d '{"stage":"staging"}')
check "Promote v1 dev->staging succeeds" '[ "$R" = "200" ]'

R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/api/v1/models/sentiment/versions/1/promote" \
  -H 'Content-Type: application/json' -d '{"stage":"production"}')
check "Promote v1 staging->production succeeds" '[ "$R" = "200" ]'

# Verify v1 is in production
R=$(curl -s "$BASE_URL/api/v1/models/sentiment/versions/1")
check "Version 1 is production" '[ "$(echo $R | jq -r .stage)" = "production" ]'

# Promote v2 to production — v1 must be auto-demoted to archived
R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/api/v1/models/sentiment/versions/2/promote" \
  -H 'Content-Type: application/json' -d '{"stage":"staging"}')
check "Promote v2 dev->staging" '[ "$R" = "200" ]'

R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/api/v1/models/sentiment/versions/2/promote" \
  -H 'Content-Type: application/json' -d '{"stage":"production"}')
check "Promote v2 staging->production" '[ "$R" = "200" ]'

R=$(curl -s "$BASE_URL/api/v1/models/sentiment/versions/1")
check "v1 auto-demoted to archived" '[ "$(echo $R | jq -r .stage)" = "archived" ]'

R=$(curl -s "$BASE_URL/api/v1/models/sentiment/versions/2")
check "v2 is now production" '[ "$(echo $R | jq -r .stage)" = "production" ]'

# Invalid transition: dev -> production (must go through staging)
R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/api/v1/models/sentiment/versions/3/promote" \
  -H 'Content-Type: application/json' -d '{"stage":"production"}')
check "dev->production rejected (must go through staging)" '[ "$R" = "400" ]'

# List models with filter
R=$(curl -s "$BASE_URL/api/v1/models?framework=pytorch")
COUNT=$(echo "$R" | jq 'length')
check "Filter by framework=pytorch returns 1" '[ "$COUNT" = "1" ]'

R=$(curl -s "$BASE_URL/api/v1/models?tag=nlp")
COUNT=$(echo "$R" | jq 'length')
check "Filter by tag=nlp returns 1" '[ "$COUNT" = "1" ]'

echo ""
echo "=== Pipeline Engine Tests ==="

# Linear pipeline: transform scale -> aggregate sum
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "linear_test",
      "steps": [
        {"name":"scale_step","type":"transform","config":{"mode":"scale","factor":3},"dependencies":[]},
        {"name":"sum_step","type":"aggregate","config":{"operation":"sum"},"dependencies":["scale_step"]}
      ]
    },
    "input": {"data": [1, 2, 3, 4, 5]}
  }')
STATUS=$(echo "$R" | jq -r '.status')
SUM_RESULT=$(echo "$R" | jq '.steps[-1].output.result')
check "Linear pipeline succeeds" '[ "$STATUS" = "success" ]'
check "Scale(3) then sum of [1..5] = 45" 'approx_eq "$SUM_RESULT" 45'

# DAG pipeline: two independent transforms -> aggregate
# step_a: scale by 2 → [2,4,6]
# step_b: offset by 10 → [11,12,13]
# step_c depends on [a, b]: merged data = [2,4,6,11,12,13], sum = 48
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "dag_test",
      "steps": [
        {"name":"branch_a","type":"transform","config":{"mode":"scale","factor":2},"dependencies":[]},
        {"name":"branch_b","type":"transform","config":{"mode":"offset","offset":10},"dependencies":[]},
        {"name":"merge_sum","type":"aggregate","config":{"operation":"sum"},"dependencies":["branch_a","branch_b"]}
      ]
    },
    "input": {"data": [1, 2, 3]}
  }')
DAG_STATUS=$(echo "$R" | jq -r '.status')
DAG_SUM=$(echo "$R" | jq '.steps[-1].output.result')
check "DAG pipeline succeeds" '[ "$DAG_STATUS" = "success" ]'
check "DAG merged sum = 48 (2+4+6+11+12+13)" 'approx_eq "$DAG_SUM" 48'

# Normalize transform: [2, 4, 6, 8, 10] → [0.0, 0.25, 0.5, 0.75, 1.0]
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "normalize_test",
      "steps": [
        {"name":"norm","type":"transform","config":{"mode":"normalize"},"dependencies":[]}
      ]
    },
    "input": {"data": [2, 4, 6, 8, 10]}
  }')
NORM_STATUS=$(echo "$R" | jq -r '.status')
NORM_FIRST=$(echo "$R" | jq '.steps[0].output.data[0]')
NORM_MID=$(echo "$R" | jq '.steps[0].output.data[2]')
NORM_LAST=$(echo "$R" | jq '.steps[0].output.data[4]')
check "Normalize pipeline succeeds" '[ "$NORM_STATUS" = "success" ]'
check "Normalize first = 0.0" 'approx_eq "$NORM_FIRST" 0.0'
check "Normalize mid = 0.5" 'approx_eq "$NORM_MID" 0.5'
check "Normalize last = 1.0" 'approx_eq "$NORM_LAST" 1.0'

# Cycle detection
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "cycle_test",
      "steps": [
        {"name":"a","type":"transform","config":{"mode":"identity"},"dependencies":["b"]},
        {"name":"b","type":"transform","config":{"mode":"identity"},"dependencies":["a"]}
      ]
    },
    "input": {"data": [1]}
  }')
check "Cyclic pipeline rejected" '[ "$R" = "400" ]'

# Validate step
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "validate_test",
      "steps": [
        {"name":"check","type":"validate","config":{"min_value":0,"max_value":10},"dependencies":[]}
      ]
    },
    "input": {"data": [1, 5, 15, -1]}
  }')
VALID=$(echo "$R" | jq -r '.steps[0].output.valid')
check "Validate detects out-of-range" '[ "$VALID" = "false" ]'

echo ""
echo "=== Experiment Tracker Tests ==="

# Create experiment and log runs
curl -s -X POST "$BASE_URL/api/v1/experiments" \
  -H 'Content-Type: application/json' -d '{"name":"hp_search"}' > /dev/null

# Run 1: has accuracy and loss
curl -s -X POST "$BASE_URL/api/v1/experiments/hp_search/runs" \
  -H 'Content-Type: application/json' \
  -d '{"parameters":{"lr":0.01,"batch_size":32},"metrics":{"accuracy":0.80,"loss":0.50},"tags":{"gpu":"true"}}' > /dev/null

# Run 2: has accuracy and loss
curl -s -X POST "$BASE_URL/api/v1/experiments/hp_search/runs" \
  -H 'Content-Type: application/json' \
  -d '{"parameters":{"lr":0.05,"batch_size":64},"metrics":{"accuracy":0.85,"loss":0.35},"tags":{"gpu":"true"}}' > /dev/null

# Run 3: has accuracy but NO loss metric
curl -s -X POST "$BASE_URL/api/v1/experiments/hp_search/runs" \
  -H 'Content-Type: application/json' \
  -d '{"parameters":{"lr":0.1,"batch_size":128},"metrics":{"accuracy":0.90},"tags":{"gpu":"false"}}' > /dev/null

# Run 4: has accuracy and loss
curl -s -X POST "$BASE_URL/api/v1/experiments/hp_search/runs" \
  -H 'Content-Type: application/json' \
  -d '{"parameters":{"lr":0.02,"batch_size":32},"metrics":{"accuracy":0.88,"loss":0.40},"tags":{"gpu":"true"}}' > /dev/null

# Mean accuracy: all 4 runs have it → (0.80+0.85+0.90+0.88)/4 = 0.8575
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/accuracy/aggregate?type=mean")
MEAN_ACC=$(echo "$R" | jq '.value')
check "Mean accuracy = 0.8575" 'approx_eq "$MEAN_ACC" 0.8575'

# Mean loss: only runs 1,2,4 have it → (0.50+0.35+0.40)/3 = 0.4167
# If bug exists (includes 0 for run 3): (0.50+0.35+0+0.40)/4 = 0.3125
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/loss/aggregate?type=mean")
MEAN_LOSS=$(echo "$R" | jq '.value')
check "Mean loss = 0.4167 (skips run without loss)" 'approx_eq "$MEAN_LOSS" 0.4167'

# Median loss: sorted [0.35, 0.40, 0.50] → median = 0.40
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/loss/aggregate?type=median")
MEDIAN_LOSS=$(echo "$R" | jq '.value')
check "Median loss = 0.40" 'approx_eq "$MEDIAN_LOSS" 0.40'

# Weighted mean accuracy by batch_size:
# Runs with accuracy: all 4. weights = [32, 64, 128, 32] = sum 256
# weighted = (0.80*32 + 0.85*64 + 0.90*128 + 0.88*32) / 256
# = (25.6 + 54.4 + 115.2 + 28.16) / 256 = 223.36 / 256 = 0.87250
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/accuracy/aggregate?type=weighted_mean&weight_param=batch_size")
WM_ACC=$(echo "$R" | jq '.value')
check "Weighted mean accuracy = 0.8725" 'approx_eq "$WM_ACC" 0.8725'

# p95 accuracy: sorted [0.80, 0.85, 0.88, 0.90]
# rank = 0.95 * 3 = 2.85, lower=2, upper=3, frac=0.85
# p95 = 0.88*0.15 + 0.90*0.85 = 0.132 + 0.765 = 0.897
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/accuracy/aggregate?type=p95")
P95_ACC=$(echo "$R" | jq '.value')
check "p95 accuracy ≈ 0.897" 'approx_eq "$P95_ACC" 0.897'

echo ""
echo "=== Serving Tests ==="

# Load sentiment model v2 (currently in production) by version number
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/serving/load" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"sentiment","version_num":2}')
check "Load sentiment v2 succeeds" '[ "$R" = "200" ]'

# Inference — linear model: weights=[0.6,0.4], bias=0.2
# input=[1.0, 2.0] → prediction = 0.6*1.0 + 0.4*2.0 + 0.2 = 1.6
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"sentiment","input":[1.0, 2.0]}')
PRED=$(echo "$R" | jq '.predictions[0]')
VER=$(echo "$R" | jq '.version')
check "Inference prediction = 1.6" 'approx_eq "$PRED" 1.6'
check "Inference response version is integer 2" '[ "$VER" = "2" ]'
check "Inference response has model_name" '[ "$(echo $R | jq -r .model_name)" = "sentiment" ]'
check "Inference response has latency_ms" '[ "$(echo $R | jq "has(\"latency_ms\")")" = "true" ]'

# Load by stage
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/serving/load" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"sentiment","stage":"production"}')
check "Load by stage succeeds" '[ "$R" = "200" ]'

# Infer after loading by stage — should get v2 (production)
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"sentiment","input":[3.0, 4.0]}')
PRED2=$(echo "$R" | jq '.predictions[0]')
VER2=$(echo "$R" | jq '.version')
# 0.6*3.0 + 0.4*4.0 + 0.2 = 1.8 + 1.6 + 0.2 = 3.6
check "Inference after stage load prediction = 3.6" 'approx_eq "$PRED2" 3.6'
check "Inference after stage load version = 2" '[ "$VER2" = "2" ]'

# Unload and verify inference fails
curl -s -X DELETE "$BASE_URL/api/v1/serving/models/sentiment" > /dev/null
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"sentiment","input":[1.0]}')
check "Inference after unload returns error" '[ "$R" = "404" ]'

# List loaded models — should be empty after unload
R=$(curl -s "$BASE_URL/api/v1/serving/models")
COUNT=$(echo "$R" | jq 'length')
check "No loaded models after unload" '[ "$COUNT" = "0" ]'

# Polynomial model test
curl -s -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"polymodel","framework":"custom","description":"Polynomial model","tags":["math"]}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/models/polymodel/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"r2":0.99},"tags":["poly"],"model_config":{"model_type":"polynomial","coefficients":[1.0, 2.0, 3.0]}}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/serving/load" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"polymodel","version_num":1}' > /dev/null

# polynomial: coefficients=[1, 2, 3], input=[2.0]
# y = 1 + 2*2 + 3*4 = 1 + 4 + 12 = 17
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"polymodel","input":[2.0]}')
POLY_PRED=$(echo "$R" | jq '.predictions[0]')
check "Polynomial prediction = 17" 'approx_eq "$POLY_PRED" 17.0'

# polynomial: coefficients=[1, 2, 3], input=[0.0]
# y = 1*1 + 2*0 + 3*0 = 1.0 (constant term)
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"polymodel","input":[0.0]}')
POLY_CONST=$(echo "$R" | jq '.predictions[0]')
check "Polynomial at x=0 = 1.0 (constant term)" 'approx_eq "$POLY_CONST" 1.0'

# polynomial: coefficients=[1, 2, 3], input=[1.0]
# y = 1 + 2*1 + 3*1 = 6
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"polymodel","input":[1.0]}')
POLY_ONE=$(echo "$R" | jq '.predictions[0]')
check "Polynomial at x=1 = 6.0" 'approx_eq "$POLY_ONE" 6.0'

# -------------------------------------------------------
# Diamond DAG test: more complex dependency merge
# A -> C, B -> C, A -> D, C -> D
# step_a: scale by 10 on [1,2] → [10,20]
# step_b: offset by 100 on [1,2] → [101,102]
# step_c depends on [a, b]: merged [10,20,101,102] → aggregate mean = 58.25
# step_d depends on [a, c]: merged data from a=[10,20] + c_output
# -------------------------------------------------------
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "diamond_dag",
      "steps": [
        {"name":"da","type":"transform","config":{"mode":"scale","factor":10},"dependencies":[]},
        {"name":"db","type":"transform","config":{"mode":"offset","offset":100},"dependencies":[]},
        {"name":"dc","type":"aggregate","config":{"operation":"mean"},"dependencies":["da","db"]},
        {"name":"dd","type":"export","config":{"format":"summary"},"dependencies":["dc"]}
      ]
    },
    "input": {"data": [1, 2]}
  }')
DIAMOND_STATUS=$(echo "$R" | jq -r '.status')
DIAMOND_MEAN=$(echo "$R" | jq '.steps[2].output.result')
check "Diamond DAG succeeds" '[ "$DIAMOND_STATUS" = "success" ]'
check "Diamond DAG mean = 58.25" 'approx_eq "$DIAMOND_MEAN" 58.25'

echo ""
echo "=== Pipeline Per-Step Metadata ==="
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "metadata_test",
      "steps": [
        {"name":"s1","type":"transform","config":{"mode":"identity"},"dependencies":[]}
      ]
    },
    "input": {"data": [1]}
  }')
HAS_DURATION=$(echo "$R" | jq '.steps[0] | has("duration_ms")')
STEP_STATUS=$(echo "$R" | jq -r '.steps[0].status')
check "Step result has duration_ms" '[ "$HAS_DURATION" = "true" ]'
check "Step result has status=success" '[ "$STEP_STATUS" = "success" ]'

echo ""
echo "=== Pipeline Filter Step Tests ==="

# Filter: keep elements > 5 from [1, 3, 5, 7, 9]
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_gt_test",
      "steps": [
        {"name":"filt","type":"filter","config":{"mode":"gt","threshold":5},"dependencies":[]}
      ]
    },
    "input": {"data": [1, 3, 5, 7, 9]}
  }')
FILT_STATUS=$(echo "$R" | jq -r '.status')
FILT_DATA=$(echo "$R" | jq '.steps[0].output.data')
FILT_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter gt pipeline succeeds" '[ "$FILT_STATUS" = "success" ]'
check "Filter gt(5) keeps 2 elements [7,9]" '[ "$FILT_COUNT" = "2" ]'
FILT_FIRST=$(echo "$R" | jq '.steps[0].output.data[0]')
check "Filter gt(5) first element is 7" 'approx_eq "$FILT_FIRST" 7.0'

# Filter: keep elements <= 3 from [1, 2, 3, 4, 5]
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_lte_test",
      "steps": [
        {"name":"filt2","type":"filter","config":{"mode":"lte","threshold":3},"dependencies":[]}
      ]
    },
    "input": {"data": [1, 2, 3, 4, 5]}
  }')
FILT2_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter lte(3) keeps 3 elements [1,2,3]" '[ "$FILT2_COUNT" = "3" ]'

# Filter + aggregate pipeline: filter gt(3) then sum
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_agg_test",
      "steps": [
        {"name":"fstep","type":"filter","config":{"mode":"gt","threshold":3},"dependencies":[]},
        {"name":"astep","type":"aggregate","config":{"operation":"sum"},"dependencies":["fstep"]}
      ]
    },
    "input": {"data": [1, 2, 3, 4, 5, 6]}
  }')
FA_SUM=$(echo "$R" | jq '.steps[-1].output.result')
check "Filter gt(3) then sum = 15 (4+5+6)" 'approx_eq "$FA_SUM" 15.0'

# Filter eq(5): keep only elements equal to 5
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_eq_test",
      "steps": [
        {"name":"feq","type":"filter","config":{"mode":"eq","threshold":5},"dependencies":[]}
      ]
    },
    "input": {"data": [3, 5, 7, 5, 1]}
  }')
FEQ_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter eq(5) keeps 2 elements" '[ "$FEQ_COUNT" = "2" ]'

# Filter ne(5): keep elements not equal to 5
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_ne_test",
      "steps": [
        {"name":"fne","type":"filter","config":{"mode":"ne","threshold":5},"dependencies":[]}
      ]
    },
    "input": {"data": [3, 5, 7, 5, 1]}
  }')
FNE_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter ne(5) keeps 3 elements" '[ "$FNE_COUNT" = "3" ]'

# Filter lt(4): keep elements strictly less than 4
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_lt_test",
      "steps": [
        {"name":"flt","type":"filter","config":{"mode":"lt","threshold":4},"dependencies":[]}
      ]
    },
    "input": {"data": [1, 2, 3, 4, 5]}
  }')
FLT_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter lt(4) keeps 3 elements [1,2,3]" '[ "$FLT_COUNT" = "3" ]'

# Filter gte(4): keep elements >= 4
R=$(curl -s -X POST "$BASE_URL/api/v1/pipelines/execute" \
  -H 'Content-Type: application/json' \
  -d '{
    "pipeline": {
      "name": "filter_gte_test",
      "steps": [
        {"name":"fgte","type":"filter","config":{"mode":"gte","threshold":4},"dependencies":[]}
      ]
    },
    "input": {"data": [1, 2, 3, 4, 5]}
  }')
FGTE_COUNT=$(echo "$R" | jq '.steps[0].output.data | length')
check "Filter gte(4) keeps 2 elements [4,5]" '[ "$FGTE_COUNT" = "2" ]'

echo ""
echo "=== Aggregate Count Tests ==="

# Mean accuracy has count=4 (all 4 runs have accuracy)
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/accuracy/aggregate?type=mean")
ACC_COUNT=$(echo "$R" | jq '.count')
check "Mean accuracy count=4 (all runs have accuracy)" '[ "$ACC_COUNT" = "4" ]'

# Mean loss has count=3 (only 3 of 4 runs have loss)
R=$(curl -s "$BASE_URL/api/v1/experiments/hp_search/metrics/loss/aggregate?type=mean")
LOSS_COUNT=$(echo "$R" | jq '.count')
check "Mean loss count=3 (skipped run without loss)" '[ "$LOSS_COUNT" = "3" ]'

echo ""
echo "=== Percentile Interpolation Tests ==="

# Create a dedicated experiment for percentile testing
curl -s -X POST "$BASE_URL/api/v1/experiments" \
  -H 'Content-Type: application/json' -d '{"name":"perc_test"}' > /dev/null

# Log 5 runs with metric "score": 10, 20, 30, 40, 50
for val in 10 20 30 40 50; do
  curl -s -X POST "$BASE_URL/api/v1/experiments/perc_test/runs" \
    -H 'Content-Type: application/json' \
    -d "{\"parameters\":{\"x\":1.0},\"metrics\":{\"score\":$val},\"tags\":{}}" > /dev/null
done

# p95 of [10,20,30,40,50]: rank = 0.95 * 4 = 3.8
# lower=3, upper=4, frac=0.8 → 40*0.2 + 50*0.8 = 8 + 40 = 48.0
R=$(curl -s "$BASE_URL/api/v1/experiments/perc_test/metrics/score/aggregate?type=p95")
P95_SCORE=$(echo "$R" | jq '.value')
check "p95 of [10,20,30,40,50] = 48.0" 'approx_eq "$P95_SCORE" 48.0'

# p99 of [10,20,30,40,50]: rank = 0.99 * 4 = 3.96
# lower=3, upper=4, frac=0.96 → 40*0.04 + 50*0.96 = 1.6 + 48 = 49.6
R=$(curl -s "$BASE_URL/api/v1/experiments/perc_test/metrics/score/aggregate?type=p99")
P99_SCORE=$(echo "$R" | jq '.value')
check "p99 of [10,20,30,40,50] = 49.6" 'approx_eq "$P99_SCORE" 49.6'

echo ""
echo "=== Polynomial Model Tests ==="

# Second polynomial test with different coefficients
curl -s -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"poly2","framework":"custom","description":"Polynomial 2","tags":["math"]}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/models/poly2/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"r2":0.95},"tags":["poly"],"model_config":{"model_type":"polynomial","coefficients":[5.0, -3.0, 1.0]}}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/serving/load" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"poly2","version_num":1}' > /dev/null

# coefficients=[5, -3, 1], input=[3.0]
# y = 5*1 + (-3)*3 + 1*9 = 5 - 9 + 9 = 5.0
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"poly2","input":[3.0]}')
POLY2_PRED=$(echo "$R" | jq '.predictions[0]')
check "Polynomial [5,-3,1] at x=3 = 5.0" 'approx_eq "$POLY2_PRED" 5.0'

# coefficients=[5, -3, 1], input=[0.0]
# y = 5*1 + (-3)*0 + 1*0 = 5.0 (constant term)
R=$(curl -s -X POST "$BASE_URL/api/v1/serving/infer" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"poly2","input":[0.0]}')
POLY0_PRED=$(echo "$R" | jq '.predictions[0]')
check "Polynomial [5,-3,1] at x=0 = 5.0 (constant term)" 'approx_eq "$POLY0_PRED" 5.0'

echo ""
echo "=== Model Deletion Cascade Tests ==="

# First, create a temporary model and load it for serving
curl -s -X POST "$BASE_URL/api/v1/models" \
  -H 'Content-Type: application/json' \
  -d '{"name":"tempmodel","framework":"custom","description":"Temporary model","tags":["temp"]}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/models/tempmodel/versions" \
  -H 'Content-Type: application/json' \
  -d '{"metrics":{"r2":0.5},"tags":["v1"],"model_config":{"model_type":"linear","weights":[1.0],"bias":0.0}}' > /dev/null

curl -s -X POST "$BASE_URL/api/v1/serving/load" \
  -H 'Content-Type: application/json' \
  -d '{"model_name":"tempmodel","version_num":1}' > /dev/null

# Verify tempmodel is loaded
R=$(curl -s "$BASE_URL/api/v1/serving/models")
LOADED_COUNT=$(echo "$R" | jq '[.[] | select(.model_name=="tempmodel")] | length')
check "tempmodel is loaded for serving" '[ "$LOADED_COUNT" = "1" ]'

# Delete the model from registry
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE_URL/api/v1/models/tempmodel")
check "Delete model returns 200" '[ "$R" = "200" ]'

# Verify model is gone from registry
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/api/v1/models/tempmodel")
check "Deleted model returns 404" '[ "$R" = "404" ]'

# Verify model is also unloaded from serving (cascade)
R=$(curl -s "$BASE_URL/api/v1/serving/models")
LOADED_AFTER=$(echo "$R" | jq '[.[] | select(.model_name=="tempmodel")] | length')
check "Deleted model unloaded from serving (cascade)" '[ "$LOADED_AFTER" = "0" ]'

# Deleting non-existent model returns 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE_URL/api/v1/models/nonexistent")
check "Delete non-existent model returns 404" '[ "$R" = "404" ]'

# -------------------------------------------------------
# Cleanup
# -------------------------------------------------------
kill $SERVER_PID 2>/dev/null || true

echo ""
echo "=============================="
echo "Results: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "=============================="

if [ "$FAIL" -eq 0 ]; then
  echo "1.0" > "$LOGDIR/reward.txt"
  echo "REWARD: 1.0"
else
  echo "0.0" > "$LOGDIR/reward.txt"
  echo "REWARD: 0.0"
fi
