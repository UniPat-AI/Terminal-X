#!/bin/bash
# ==============================================================
# Round 7 Tests — Extension + Correction (Final Polish)
# ==============================================================

mkdir -p /logs/verifier

BASE="http://localhost:8080"
PASS=0
FAIL=0

check() {
  local desc="$1" actual="$2" expected="$3"
  if [ "$actual" = "$expected" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $desc"
    echo "  expected: $expected"
    echo "  actual:   $actual"
  fi
}

check_contains() {
  local desc="$1" actual="$2" expected="$3"
  if echo "$actual" | grep -q "$expected"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $desc"
    echo "  expected to contain: $expected"
    echo "  actual: $actual"
  fi
}

check_not_null() {
  local desc="$1" actual="$2"
  if [ "$actual" != "null" ] && [ -n "$actual" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $desc"
    echo "  expected: non-null value"
    echo "  actual:   $actual"
  fi
}

# Build and start server
pkill -f 'gomlops' 2>/dev/null || true
sleep 0.5
rm -rf /app/data/registry/* /app/data/experiments/* /app/data/models/*
cd /app
go build -o gomlops . 2>&1 || { echo "BUILD FAILED"; echo "0.0" > /logs/verifier/reward.txt; exit 0; }
./gomlops &
SERVER_PID=$!

# Wait for server
for i in $(seq 1 30); do
  if curl -s "$BASE/health" | grep -q "ok"; then break; fi
  sleep 1
done

# ==============================================================
# Section 1: Health Check
# ==============================================================

R=$(curl -s "$BASE/health")
check "health check" "$(echo "$R" | jq -r '.status')" "ok"

# ==============================================================
# Section 2: Experiment Leaderboard
# ==============================================================

curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"lb_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_exp/runs" -d '{"parameters":{"lr":0.01},"metrics":{"accuracy":70,"loss":60},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_exp/runs" -d '{"parameters":{"lr":0.001},"metrics":{"accuracy":90,"loss":30},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_exp/runs" -d '{"parameters":{"lr":0.005},"metrics":{"accuracy":85,"loss":40},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_exp/runs" -d '{"parameters":{"lr":0.002},"metrics":{"accuracy":95,"loss":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_exp/runs" -d '{"parameters":{"lr":0.003},"metrics":{"loss":50},"tags":{}}' > /dev/null

# Leaderboard desc (default)
R=$(curl -s "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=accuracy")
check "leaderboard: experiment" "$(echo "$R" | jq -r '.experiment')" "lb_exp"
check "leaderboard: metric" "$(echo "$R" | jq -r '.metric')" "accuracy"
check "leaderboard: order" "$(echo "$R" | jq -r '.order')" "desc"
check "leaderboard: total_runs" "$(echo "$R" | jq '.total_runs')" "4"
check "leaderboard: entries count" "$(echo "$R" | jq '.entries | length')" "4"
check "leaderboard: rank 1 value" "$(echo "$R" | jq '.entries[0].value')" "95"
check "leaderboard: rank 1 rank" "$(echo "$R" | jq '.entries[0].rank')" "1"
check "leaderboard: rank 2 value" "$(echo "$R" | jq '.entries[1].value')" "90"
check "leaderboard: rank 4 value" "$(echo "$R" | jq '.entries[3].value')" "70"
check "leaderboard: has parameters" "$(echo "$R" | jq '.entries[0].parameters.lr')" "0.002"
check "leaderboard: has metrics" "$(echo "$R" | jq '.entries[0].metrics.accuracy')" "95"

# Leaderboard asc
R=$(curl -s "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=accuracy&order=asc")
check "leaderboard asc: first value" "$(echo "$R" | jq '.entries[0].value')" "70"
check "leaderboard asc: last value" "$(echo "$R" | jq '.entries[3].value')" "95"

# Leaderboard with limit
R=$(curl -s "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=accuracy&limit=2")
check "leaderboard limit: entries count" "$(echo "$R" | jq '.entries | length')" "2"
check "leaderboard limit: total_runs still 4" "$(echo "$R" | jq '.total_runs')" "4"
check "leaderboard limit: top 2" "$(echo "$R" | jq '.entries[0].value')" "95"
check "leaderboard limit: second" "$(echo "$R" | jq '.entries[1].value')" "90"

# Leaderboard for loss metric (includes run_5 which has no accuracy)
R=$(curl -s "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=loss&order=asc")
check "leaderboard loss: total_runs" "$(echo "$R" | jq '.total_runs')" "5"
check "leaderboard loss asc: first value" "$(echo "$R" | jq '.entries[0].value')" "20"

# Tie-breaking: runs with same metric sorted by run_id ascending
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"tie_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tie_exp/runs" -d '{"parameters":{},"metrics":{"score":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tie_exp/runs" -d '{"parameters":{},"metrics":{"score":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tie_exp/runs" -d '{"parameters":{},"metrics":{"score":90},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/tie_exp/leaderboard?metric=score")
RANK2_ID=$(echo "$R" | jq -r '.entries[1].run_id')
RANK3_ID=$(echo "$R" | jq -r '.entries[2].run_id')
check "tie-breaking: rank 1 value" "$(echo "$R" | jq '.entries[0].value')" "90"
check "tie-breaking: ordered" "$([ "$RANK2_ID" \< "$RANK3_ID" ] && echo "yes" || echo "no")" "yes"

# Missing metric param -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/lb_exp/leaderboard")
check "leaderboard: missing metric 400" "$R" "400"

# Invalid order -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=accuracy&order=invalid")
check "leaderboard: invalid order 400" "$R" "400"

# Nonexistent experiment -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/no_such/leaderboard?metric=accuracy")
check "leaderboard: exp 404" "$R" "404"

# ==============================================================
# Section 3: Serving Model Reload
# ==============================================================

curl -s -X POST "$BASE/api/v1/models" -d '{"name":"reload_mod","framework":"tf","description":"reload test","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reload_mod/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[1.0],"bias":0}}' > /dev/null

# Load version 1
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"reload_mod","version_num":1}' > /dev/null

# Health check: healthy
R=$(curl -s "$BASE/api/v1/serving/models/reload_mod/health")
check "reload: initially healthy" "$(echo "$R" | jq -r '.status')" "healthy"
check "reload: loaded stage dev" "$(echo "$R" | jq -r '.loaded_stage')" "development"

# Promote in registry
curl -s -X PUT "$BASE/api/v1/models/reload_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null

# Health check: stale
R=$(curl -s "$BASE/api/v1/serving/models/reload_mod/health")
check "reload: stale after promote" "$(echo "$R" | jq -r '.status')" "stale"

# Reload
R=$(curl -s -X POST "$BASE/api/v1/serving/models/reload_mod/reload")
check "reload: status" "$(echo "$R" | jq -r '.status')" "reloaded"
check "reload: model name" "$(echo "$R" | jq -r '.model_name')" "reload_mod"
check "reload: version" "$(echo "$R" | jq '.version_num')" "1"
check "reload: stage updated" "$(echo "$R" | jq -r '.stage')" "staging"

# Health check: healthy again
R=$(curl -s "$BASE/api/v1/serving/models/reload_mod/health")
check "reload: healthy after reload" "$(echo "$R" | jq -r '.status')" "healthy"
check "reload: stages match" "$(echo "$R" | jq '.stage_match')" "true"

# Reload not-loaded model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/serving/models/not_loaded/reload")
check "reload: not loaded 404" "$R" "404"

# Inference still works after reload
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reload_mod","input":[5.0]}')
check "reload: inference works" "$(echo "$R" | jq '.predictions[0]')" "5"

# ==============================================================
# Section 4: Experiment Run Deletion Returns Data (Correction)
# ==============================================================

# Create experiment with runs for deletion testing
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"del_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_exp/runs" -d '{"parameters":{"lr":0.01},"metrics":{"acc":70},"tags":{"type":"baseline"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_exp/runs" -d '{"parameters":{"lr":0.02},"metrics":{"acc":85},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_exp/runs" -d '{"parameters":{"lr":0.03},"metrics":{"acc":90},"tags":{}}' > /dev/null

# Get the run IDs
R=$(curl -s "$BASE/api/v1/experiments/del_exp")
RUN1_ID=$(echo "$R" | jq -r '.runs[0].id')

# Delete run 1 — should return the deleted run data
R=$(curl -s -X DELETE "$BASE/api/v1/experiments/del_exp/runs/$RUN1_ID")
check "delete run: returns id" "$(echo "$R" | jq -r '.id')" "$RUN1_ID"
check "delete run: returns metrics" "$(echo "$R" | jq '.metrics.acc')" "70"
check "delete run: returns params" "$(echo "$R" | jq '.parameters.lr')" "0.01"
check_not_null "delete run: returns created_at" "$(echo "$R" | jq -r '.created_at')"

# Verify run is gone
R=$(curl -s "$BASE/api/v1/experiments/del_exp")
check "delete run: count after delete" "$(echo "$R" | jq '.runs | length')" "2"

# Leaderboard reflects deletion
R=$(curl -s "$BASE/api/v1/experiments/del_exp/leaderboard?metric=acc")
check "delete run: leaderboard total" "$(echo "$R" | jq '.total_runs')" "2"
check "delete run: leaderboard top" "$(echo "$R" | jq '.entries[0].value')" "90"

# Summary reflects deletion
R=$(curl -s "$BASE/api/v1/experiments/del_exp/summary?metric=acc")
check "delete run: summary count" "$(echo "$R" | jq '.count')" "2"

# Delete nonexistent run -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE/api/v1/experiments/del_exp/runs/nonexistent")
check "delete run: nonexistent 404" "$R" "404"

# ==============================================================
# Section 4b: Serving Model Warmup
# ==============================================================

# Warmup an already-loaded model (reload_mod from Section 3)
R=$(curl -s -X POST "$BASE/api/v1/serving/models/reload_mod/warmup")
check "warmup: status" "$(echo "$R" | jq -r '.status')" "warmed_up"
check "warmup: model name" "$(echo "$R" | jq -r '.model_name')" "reload_mod"
check "warmup: version" "$(echo "$R" | jq '.version_num')" "1"
check_not_null "warmup: has latency" "$(echo "$R" | jq '.latency_ms')"

# Warmup not-loaded model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/serving/models/not_loaded/warmup")
check "warmup: not loaded 404" "$R" "404"

# ==============================================================
# Section 5: Experiment Summary Statistics
# ==============================================================

curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"sum_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_exp/runs" -d '{"parameters":{},"metrics":{"acc":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_exp/runs" -d '{"parameters":{},"metrics":{"acc":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_exp/runs" -d '{"parameters":{},"metrics":{"acc":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_exp/runs" -d '{"parameters":{},"metrics":{"acc":100},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_exp/runs" -d '{"parameters":{},"metrics":{"loss":5},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/sum_exp/summary?metric=acc")
check "summary: experiment" "$(echo "$R" | jq -r '.experiment')" "sum_exp"
check "summary: metric" "$(echo "$R" | jq -r '.metric')" "acc"
check "summary: count" "$(echo "$R" | jq '.count')" "4"
check "summary: min" "$(echo "$R" | jq '.min')" "70"
check "summary: max" "$(echo "$R" | jq '.max')" "100"
check "summary: mean" "$(echo "$R" | jq '.mean')" "85"
check "summary: median even" "$(echo "$R" | jq '.median')" "85"

# Summary with odd count
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"sum_odd"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_odd/runs" -d '{"parameters":{},"metrics":{"v":10},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_odd/runs" -d '{"parameters":{},"metrics":{"v":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_odd/runs" -d '{"parameters":{},"metrics":{"v":30},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/sum_odd/summary?metric=v")
check "summary: median odd" "$(echo "$R" | jq '.median')" "20"
check "summary: mean odd" "$(echo "$R" | jq '.mean')" "20"

# Summary with single run
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"sum_one"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/sum_one/runs" -d '{"parameters":{},"metrics":{"v":42},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/sum_one/summary?metric=v")
check "summary: single count" "$(echo "$R" | jq '.count')" "1"
check "summary: single min=max=mean=median" "$(echo "$R" | jq '.min')" "42"
check "summary: single median" "$(echo "$R" | jq '.median')" "42"

# Missing metric param -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/sum_exp/summary")
check "summary: missing metric 400" "$R" "400"

# No runs with metric -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/sum_exp/summary?metric=nonexistent")
check "summary: no runs with metric 400" "$R" "400"

# Nonexistent experiment -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/no_such/summary?metric=acc")
check "summary: exp 404" "$R" "404"

# ==============================================================
# Section 6: Pipeline Validate Self-Dependency (Correction)
# ==============================================================

# Self-dependency
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"self_dep","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2},"dependencies":["s1"]}
  ]},
  "input": {"data":[1,2,3]}
}')
check "validate self-dep: invalid" "$(echo "$R" | jq '.valid')" "false"
check_contains "validate self-dep: error msg" "$(echo "$R" | jq -r '.errors[]')" "depends on itself"
check "validate self-dep: empty exec order" "$(echo "$R" | jq '.execution_order | length')" "0"

# Self-dependency alongside other steps
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"mixed","steps":[
    {"name":"s1","type":"transform","config":{}},
    {"name":"s2","type":"filter","config":{},"dependencies":["s1","s2"]}
  ]},
  "input": {"data":[1]}
}')
check "validate self-dep mixed: invalid" "$(echo "$R" | jq '.valid')" "false"
check_contains "validate self-dep mixed: error" "$(echo "$R" | jq -r '.errors[]')" "depends on itself"

# Valid pipeline still passes
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"ok","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2}},
    {"name":"s2","type":"filter","config":{"mode":"gt","threshold":3},"dependencies":["s1"]}
  ]},
  "input": {"data":[1,2,3]}
}')
check "validate valid: still passes" "$(echo "$R" | jq '.valid')" "true"

# Empty name check still works (R5)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"t","steps":[{"name":"","type":"transform","config":{}}]},
  "input": {"data":[1]}
}')
check "validate empty name: still works" "$(echo "$R" | jq '.valid')" "false"

# ==============================================================
# Section 7: Pipeline Validate Duplicate Step Name Format (Correction)
# ==============================================================

# Duplicate step name error should use quoted name format
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"dup_names","steps":[
    {"name":"step_a","type":"transform","config":{}},
    {"name":"step_a","type":"filter","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "validate dup format: invalid" "$(echo "$R" | jq '.valid')" "false"
# Error must include quotes around the name: "step_a" not just step_a
check_contains "validate dup format: quoted name" "$(echo "$R" | jq -r '.errors[]')" '"step_a"'

# Three steps with same name — still one error per name
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"triple_dup","steps":[
    {"name":"x","type":"transform","config":{}},
    {"name":"x","type":"filter","config":{}},
    {"name":"x","type":"aggregate","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "validate triple dup: invalid" "$(echo "$R" | jq '.valid')" "false"
DUP_ERRS=$(echo "$R" | jq '[.errors[] | select(test("duplicate"))] | length')
check "validate triple dup: one error" "$DUP_ERRS" "1"

# Two different duplicated names
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"two_dups","steps":[
    {"name":"a","type":"transform","config":{}},
    {"name":"b","type":"filter","config":{}},
    {"name":"a","type":"aggregate","config":{}},
    {"name":"b","type":"export","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "validate two dups: invalid" "$(echo "$R" | jq '.valid')" "false"
DUP_ERRS=$(echo "$R" | jq '[.errors[] | select(test("duplicate"))] | length')
check "validate two dups: two errors" "$DUP_ERRS" "2"

# No duplicates — valid
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"no_dup","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2}},
    {"name":"s2","type":"filter","config":{"mode":"gt","threshold":1},"dependencies":["s1"]}
  ]},
  "input": {"data":[1,2,3]}
}')
check "validate no dup: valid" "$(echo "$R" | jq '.valid')" "true"

# ==============================================================
# Section 8: Regression Tests (Prior Round Features)
# ==============================================================

# --- Trimmed Mean (R6 conflict) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"reg_trim"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_trim/runs" -d '{"parameters":{},"metrics":{"acc":60},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_trim/runs" -d '{"parameters":{},"metrics":{"acc":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_trim/runs" -d '{"parameters":{},"metrics":{"acc":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_trim/runs" -d '{"parameters":{},"metrics":{"acc":90},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/reg_trim/metrics/acc/aggregate?type=mean")
check "R6 regression: trimmed mean" "$(echo "$R" | jq '.value')" "75"

# --- CSV Header (R6 conflict) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"csv","steps":[{"name":"s1","type":"export","config":{"format":"csv"}}]},
  "input": {"data":[10,20]}
}')
CSV_CONTENT=$(echo "$R" | jq -r '.steps[0].output.content')
check "R6 regression: csv header" "$(echo "$CSV_CONTENT" | head -c 11)" "index,value"

# --- Version Diff (R6 extension) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"reg_diff","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg_diff/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg_diff/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[2],"bias":0}}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/reg_diff/versions/diff?v1=1&v2=2")
check "R6 regression: version diff delta" "$(echo "$R" | jq '.metric_diff.acc.delta')" "10"

# --- Serving Health Check (R6 extension) ---
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"reg_diff","version_num":1}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/reg_diff/health")
check "R6 regression: health check" "$(echo "$R" | jq -r '.status')" "healthy"

# --- Experiment Cloning (R5) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"reg_src7"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_src7/runs" -d '{"parameters":{},"metrics":{"acc":80},"tags":{}}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/experiments/reg_src7/clone" -d '{"new_name":"reg_cln7"}')
check "R5 regression: clone works" "$(echo "$R" | jq '.runs | length')" "1"

# --- Version Filter (R5) ---
R=$(curl -s "$BASE/api/v1/models/reg_diff/versions?min_metric=acc:85")
check "R5 regression: version filter" "$(echo "$R" | jq '.count')" "1"

# --- Batch Strategy (R5) ---
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{"requests":[{"model_name":"reload_mod","input":[1.0]}]}')
check "R5 regression: strategy echo" "$(echo "$R" | jq -r '.strategy')" "independent"

# --- Serving Stats (R4) ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reload_mod","input":[1.0]}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/stats")
check "R4 regression: stats" "$(echo "$R" | jq '.total_requests')" "1"

# --- Normalize [-1,1] (R3) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"norm","steps":[{"name":"s1","type":"transform","config":{"mode":"normalize"}}]},
  "input": {"data":[10,20,30,40,50]}
}')
NORM_DATA=$(echo "$R" | jq -c '[.steps[0].output.data[] | . * 10 | round / 10]')
check "R3 regression: normalize [-1,1]" "$NORM_DATA" "[-1,-0.5,0,0.5,1]"

# --- Demotion to staging (R3) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"demote_r7","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_r7/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_r7/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r7/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r7/versions/1/promote" -d '{"stage":"production"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r7/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r7/versions/2/promote" -d '{"stage":"production"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/demote_r7/versions/1")
check "R3 regression: demotion to staging" "$(echo "$R" | jq -r '.stage')" "staging"

# --- Version is int (R1) ---
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reload_mod","input":[3.0]}')
check "R1 regression: version is int" "$(echo "$R" | jq '.version')" "1"

# ==============================================================
# Section 9: Cross-Feature Interactions
# ==============================================================

# --- Cross 1: Leaderboard on cloned experiment (R5 clone + R7 leaderboard) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"lb_src"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_src/runs" -d '{"parameters":{"lr":0.01},"metrics":{"f1":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_src/runs" -d '{"parameters":{"lr":0.02},"metrics":{"f1":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_src/runs" -d '{"parameters":{"lr":0.03},"metrics":{"f1":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/lb_src/clone" -d '{"new_name":"lb_clone"}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/lb_clone/leaderboard?metric=f1")
check "cross: leaderboard on clone total" "$(echo "$R" | jq '.total_runs')" "3"
check "cross: leaderboard on clone top" "$(echo "$R" | jq '.entries[0].value')" "90"
check "cross: leaderboard on clone experiment name" "$(echo "$R" | jq -r '.experiment')" "lb_clone"

# --- Cross 2: Delete run then check leaderboard update ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"drl_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/drl_exp/runs" -d '{"parameters":{},"metrics":{"v":100},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/drl_exp/runs" -d '{"parameters":{},"metrics":{"v":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/drl_exp/runs" -d '{"parameters":{},"metrics":{"v":75},"tags":{}}' > /dev/null
# Delete the top run (v=100)
TOP_ID=$(curl -s "$BASE/api/v1/experiments/drl_exp/leaderboard?metric=v" | jq -r '.entries[0].run_id')
curl -s -X DELETE "$BASE/api/v1/experiments/drl_exp/runs/$TOP_ID" > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/drl_exp/leaderboard?metric=v")
check "cross: lb after delete top" "$(echo "$R" | jq '.entries[0].value')" "75"
check "cross: lb total after delete" "$(echo "$R" | jq '.total_runs')" "2"
# Summary also reflects deletion
R=$(curl -s "$BASE/api/v1/experiments/drl_exp/summary?metric=v")
check "cross: summary after delete max" "$(echo "$R" | jq '.max')" "75"

# --- Cross 3: Leaderboard with negative metric values ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"neg_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/neg_exp/runs" -d '{"parameters":{},"metrics":{"loss":-5.0},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/neg_exp/runs" -d '{"parameters":{},"metrics":{"loss":-10.0},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/neg_exp/runs" -d '{"parameters":{},"metrics":{"loss":3.0},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/neg_exp/leaderboard?metric=loss&order=asc")
check "cross: neg leaderboard asc first" "$(echo "$R" | jq '.entries[0].value')" "-10"
check "cross: neg leaderboard asc last" "$(echo "$R" | jq '.entries[2].value')" "3"
R=$(curl -s "$BASE/api/v1/experiments/neg_exp/leaderboard?metric=loss&order=desc")
check "cross: neg leaderboard desc first" "$(echo "$R" | jq '.entries[0].value')" "3"

# --- Cross 4: Self-dep + unknown dep combined ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"combo_err","steps":[
    {"name":"a","type":"transform","config":{},"dependencies":["a","nonexistent"]}
  ]},
  "input": {"data":[1]}
}')
check "cross: combo errors invalid" "$(echo "$R" | jq '.valid')" "false"
ERRORS=$(echo "$R" | jq -r '.errors[]')
check_contains "cross: combo self-dep error" "$ERRORS" "depends on itself"
check_contains "cross: combo unknown dep error" "$ERRORS" "nonexistent"

# --- Cross 5: Summary on cloned experiment ---
R=$(curl -s "$BASE/api/v1/experiments/lb_clone/summary?metric=f1")
check "cross: summary on clone count" "$(echo "$R" | jq '.count')" "3"
check "cross: summary on clone mean" "$(echo "$R" | jq '.mean')" "80"
check "cross: summary on clone median" "$(echo "$R" | jq '.median')" "80"

# --- Cross 6: Warmup after reload ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"wu_mod","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/wu_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[3.0],"bias":1.0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"wu_mod","version_num":1}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/wu_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/models/wu_mod/reload" > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/serving/models/wu_mod/warmup")
check "cross: warmup after reload" "$(echo "$R" | jq -r '.status')" "warmed_up"
check_not_null "cross: warmup latency" "$(echo "$R" | jq '.latency_ms')"

# --- Cross 7: Leaderboard with many ties (stable sort by run_id) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"ties_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/ties_exp/runs" -d '{"parameters":{},"metrics":{"v":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/ties_exp/runs" -d '{"parameters":{},"metrics":{"v":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/ties_exp/runs" -d '{"parameters":{},"metrics":{"v":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/ties_exp/runs" -d '{"parameters":{},"metrics":{"v":50},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/ties_exp/leaderboard?metric=v")
check "cross: all ties total" "$(echo "$R" | jq '.total_runs')" "4"
ID1=$(echo "$R" | jq -r '.entries[0].run_id')
ID2=$(echo "$R" | jq -r '.entries[1].run_id')
ID3=$(echo "$R" | jq -r '.entries[2].run_id')
ID4=$(echo "$R" | jq -r '.entries[3].run_id')
check "cross: ties order 1<2" "$([ "$ID1" \< "$ID2" ] && echo "yes" || echo "no")" "yes"
check "cross: ties order 2<3" "$([ "$ID2" \< "$ID3" ] && echo "yes" || echo "no")" "yes"
check "cross: ties order 3<4" "$([ "$ID3" \< "$ID4" ] && echo "yes" || echo "no")" "yes"

# --- Cross 8: Duplicate step names + self-dep combined ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"dup_self","steps":[
    {"name":"x","type":"transform","config":{},"dependencies":["x"]},
    {"name":"x","type":"filter","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "cross: dup+self invalid" "$(echo "$R" | jq '.valid')" "false"
ALL_ERRS=$(echo "$R" | jq -r '.errors[]')
check_contains "cross: dup+self has dup error" "$ALL_ERRS" 'duplicate step name: "x"'
check_contains "cross: dup+self has self-dep error" "$ALL_ERRS" "depends on itself"

# --- Cross 9: Summary with negative values ---
R=$(curl -s "$BASE/api/v1/experiments/neg_exp/summary?metric=loss")
check "cross: summary neg min" "$(echo "$R" | jq '.min')" "-10"
check "cross: summary neg max" "$(echo "$R" | jq '.max')" "3"
check "cross: summary neg count" "$(echo "$R" | jq '.count')" "3"

# --- Cross 10: Leaderboard limit=1 and limit > total ---
R=$(curl -s "$BASE/api/v1/experiments/lb_exp/leaderboard?metric=accuracy&limit=1")
check "cross: limit=1 count" "$(echo "$R" | jq '.entries | length')" "1"
check "cross: limit=1 is top" "$(echo "$R" | jq '.entries[0].value')" "95"
R=$(curl -s "$BASE/api/v1/experiments/neg_exp/leaderboard?metric=loss&limit=100")
check "cross: limit > total entries" "$(echo "$R" | jq '.entries | length')" "3"

# --- Cross 11: Summary + leaderboard consistency ---
# The leaderboard top value should match summary max (desc) / min (asc)
R_LB=$(curl -s "$BASE/api/v1/experiments/sum_exp/leaderboard?metric=acc")
R_SUM=$(curl -s "$BASE/api/v1/experiments/sum_exp/summary?metric=acc")
check "cross: lb top == summary max" "$(echo "$R_LB" | jq '.entries[0].value')" "$(echo "$R_SUM" | jq '.max')"
check "cross: lb total == summary count" "$(echo "$R_LB" | jq '.total_runs')" "$(echo "$R_SUM" | jq '.count')"

# --- Cross 12: Delete run then re-check trimmed mean (R6+R7 interaction) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"del_trim"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_trim/runs" -d '{"parameters":{},"metrics":{"m":10},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_trim/runs" -d '{"parameters":{},"metrics":{"m":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_trim/runs" -d '{"parameters":{},"metrics":{"m":30},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/del_trim/runs" -d '{"parameters":{},"metrics":{"m":40},"tags":{}}' > /dev/null
# Trimmed mean of [10,20,30,40] = (20+30)/2 = 25
R=$(curl -s "$BASE/api/v1/experiments/del_trim/metrics/m/aggregate?type=mean")
check "cross: trimmed mean before delete" "$(echo "$R" | jq '.value')" "25"
# Delete the lowest run (m=10)
DT_ID=$(curl -s "$BASE/api/v1/experiments/del_trim" | jq -r '.runs[] | select(.metrics.m == 10) | .id')
curl -s -X DELETE "$BASE/api/v1/experiments/del_trim/runs/$DT_ID" > /dev/null
# With 3 values, R6 uses regular arithmetic mean: (20+30+40)/3 = 30
R=$(curl -s "$BASE/api/v1/experiments/del_trim/metrics/m/aggregate?type=mean")
check "cross: trimmed mean after delete" "$(echo "$R" | jq '.value')" "30"

# ==============================================================
# RESULTS
# ==============================================================

TOTAL=$((PASS + FAIL))
echo ""
echo "============================="
echo "Results: $PASS/$TOTAL passed"
echo "============================="

if [ "$FAIL" -eq 0 ]; then
  echo "1.0" > /logs/verifier/reward.txt
else
  echo "0.0" > /logs/verifier/reward.txt
fi
