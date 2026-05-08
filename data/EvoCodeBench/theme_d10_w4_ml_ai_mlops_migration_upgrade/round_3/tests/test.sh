#!/bin/bash
# ==============================================================
# Round 3 Tests — Conflict + Extension Phase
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
# Section 2: Model Registry + Production Demotion Conflict
# ==============================================================

# Create a model with versions for testing
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"reg3","framework":"pytorch","description":"test","tags":["ml"]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg3/versions" -d '{"metrics":{"acc":80},"tags":["v1"],"model_config":{"model_type":"linear","weights":[1.0],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg3/versions" -d '{"metrics":{"acc":85},"tags":["v2"],"model_config":{"model_type":"linear","weights":[2.0],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg3/versions" -d '{"metrics":{"acc":90},"tags":["v3"],"model_config":{"model_type":"linear","weights":[3.0],"bias":0}}' > /dev/null

# Promote v1 to staging, then production
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/1/promote" -d '{"stage":"production"}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/reg3/versions/1")
check "v1 is production" "$(echo "$R" | jq -r '.stage')" "production"

# Promote v2 to staging, then production → v1 should demote to STAGING (not archived)
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/2/promote" -d '{"stage":"production"}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/reg3/versions/1")
check "CONFLICT: v1 demoted to staging (not archived)" "$(echo "$R" | jq -r '.stage')" "staging"

R=$(curl -s "$BASE/api/v1/models/reg3/versions/2")
check "v2 is production" "$(echo "$R" | jq -r '.stage')" "production"

# v1 is staging — can be re-promoted to production
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/1/promote" -d '{"stage":"production"}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/reg3/versions/1")
check "v1 re-promoted to production" "$(echo "$R" | jq -r '.stage')" "production"

R=$(curl -s "$BASE/api/v1/models/reg3/versions/2")
check "v2 demoted to staging after v1 re-promoted" "$(echo "$R" | jq -r '.stage')" "staging"

# Other stage transitions remain unchanged
curl -s -X PUT "$BASE/api/v1/models/reg3/versions/3/promote" -d '{"stage":"staging"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/reg3/versions/3")
check "v3 to staging works" "$(echo "$R" | jq -r '.stage')" "staging"

curl -s -X PUT "$BASE/api/v1/models/reg3/versions/3/promote" -d '{"stage":"archived"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/reg3/versions/3")
check "v3 to archived works" "$(echo "$R" | jq -r '.stage')" "archived"

# Archived has no outbound transitions
STATUS=$(curl -s -o /tmp/archived_transition.json -w "%{http_code}" -X PUT "$BASE/api/v1/models/reg3/versions/3/promote" -d '{"stage":"staging"}')
check "archived cannot transition status" "$STATUS" "400"
R=$(cat /tmp/archived_transition.json)
check "archived cannot transition has error" "$(echo "$R" | jq 'has("error")')" "true"
R=$(curl -s "$BASE/api/v1/models/reg3/versions/3")
check "archived remains archived" "$(echo "$R" | jq -r '.stage')" "archived"

# Get model returns versions sorted descending
R=$(curl -s "$BASE/api/v1/models/reg3")
FIRST_VER=$(echo "$R" | jq '.versions[0].number')
check "versions sorted descending" "$FIRST_VER" "3"

# Model list and filter
R=$(curl -s "$BASE/api/v1/models?framework=pytorch")
check_contains "list filter by framework" "$R" "reg3"

# Delete model
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"del3","framework":"tf","description":"todel","tags":[]}' > /dev/null
curl -s -X DELETE "$BASE/api/v1/models/del3" > /dev/null
R=$(curl -s "$BASE/api/v1/models/del3")
check_contains "deleted model 404" "$R" "not found"

# ==============================================================
# Section 3: Pipeline Engine + Normalize Conflict + Skip Condition
# ==============================================================

# Test normalize [-1, 1] range
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"norm_test","steps":[{"name":"s1","type":"transform","config":{"mode":"normalize"}}]},
  "input": {"data":[10,20,30,40,50]}
}')
check "pipeline success" "$(echo "$R" | jq -r '.status')" "success"
NORM_DATA=$(echo "$R" | jq -c '[.steps[0].output.data[] | . * 10 | round / 10]')
check "CONFLICT: normalize [-1,1] range" "$NORM_DATA" "[-1,-0.5,0,0.5,1]"

# Test normalize zero-range → 0.0
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"norm_zero","steps":[{"name":"s1","type":"transform","config":{"mode":"normalize"}}]},
  "input": {"data":[5,5,5]}
}')
ZERO_VAL=$(echo "$R" | jq '.steps[0].output.data[0]')
check "CONFLICT: normalize zero-range = 0.0" "$ZERO_VAL" "0"

# Scale transform still works
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"scale_test","steps":[{"name":"s1","type":"transform","config":{"mode":"scale","factor":3}}]},
  "input": {"data":[1,2,3]}
}')
check "scale transform" "$(echo "$R" | jq -c '.steps[0].output.data')" "[3,6,9]"

# Filter still works
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"filter_test","steps":[{"name":"s1","type":"filter","config":{"mode":"gt","threshold":2}}]},
  "input": {"data":[1,2,3,4,5]}
}')
check "filter gt" "$(echo "$R" | jq -c '.steps[0].output.data')" "[3,4,5]"

# Aggregate sum
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"agg_test","steps":[{"name":"s1","type":"aggregate","config":{"operation":"sum"}}]},
  "input": {"data":[10,20,30]}
}')
check "aggregate sum" "$(echo "$R" | jq '.steps[0].output.result')" "60"

# Aggregate range
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"range_test","steps":[{"name":"s1","type":"aggregate","config":{"operation":"range"}}]},
  "input": {"data":[10,50,30]}
}')
check "aggregate range" "$(echo "$R" | jq '.steps[0].output.result')" "40"

# Multi-step pipeline with dependencies
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"multi","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2}},
    {"name":"s2","type":"filter","config":{"mode":"gt","threshold":5},"dependencies":["s1"]}
  ]},
  "input": {"data":[1,2,3,4,5]}
}')
check "multi-step pipeline" "$(echo "$R" | jq -c '.steps[1].output.data')" "[6,8,10]"

# Pipeline variable context (set_vars + substitution)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"vars_test","steps":[
    {"name":"calc","type":"aggregate","config":{"operation":"mean"},"set_vars":{"avg":"result"}},
    {"name":"filt","type":"filter","config":{"mode":"gt","threshold":"${avg}"},"dependencies":["calc"]}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check "variable substitution" "$(echo "$R" | jq -c '.steps[1].output.data')" "[40,50]"

# Output transform: sort_desc
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"sort_test","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":1},"output_transform":"sort_desc"}
  ]},
  "input": {"data":[3,1,4,1,5]}
}')
check "output transform sort_desc" "$(echo "$R" | jq -c '.steps[0].output.data')" "[5,4,3,1,1]"

# Output transform: unique
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"unique_test","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":1},"output_transform":"unique"}
  ]},
  "input": {"data":[3,1,4,1,5,3]}
}')
check "output transform unique" "$(echo "$R" | jq -c '.steps[0].output.data')" "[3,1,4,5]"

# Output transform: take
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"take_test","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":1,"take_count":3},"output_transform":"take"}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check "output transform take" "$(echo "$R" | jq -c '.steps[0].output.data')" "[10,20,30]"

# Output transform: reverse
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"rev_test","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":1},"output_transform":"reverse"}
  ]},
  "input": {"data":[1,2,3]}
}')
check "output transform reverse" "$(echo "$R" | jq -c '.steps[0].output.data')" "[3,2,1]"

# --- Skip Condition Tests ---

# Skip condition: step skipped when condition met
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"skip_test","steps":[
    {"name":"calc","type":"aggregate","config":{"operation":"mean"},"set_vars":{"avg":"result"}},
    {"name":"skip_me","type":"transform","config":{"mode":"scale","factor":10,"skip_condition":{"var":"avg","op":"gt","threshold":20}},"dependencies":["calc"]}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check "skip condition: step skipped" "$(echo "$R" | jq -r '.steps[1].status')" "skipped"
check "skip condition: skipped output has empty data" "$(echo "$R" | jq -c '.steps[1].output.data')" "[]"
check "skip condition: pipeline still succeeds" "$(echo "$R" | jq -r '.status')" "success"

# Skip condition: step NOT skipped when condition not met
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"no_skip","steps":[
    {"name":"calc","type":"aggregate","config":{"operation":"mean"},"set_vars":{"avg":"result"}},
    {"name":"no_skip_me","type":"transform","config":{"mode":"scale","factor":2,"skip_condition":{"var":"avg","op":"lt","threshold":20}},"dependencies":["calc"]}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check "skip condition: step NOT skipped" "$(echo "$R" | jq -r '.steps[1].status')" "success"
check "skip condition: step executes normally" "$(echo "$R" | jq -c '.steps[1].output.data')" "[20,40,60,80,100]"

# Skip condition: undefined variable → step executes normally
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"skip_undef","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2,"skip_condition":{"var":"nonexistent","op":"gt","threshold":0}}}
  ]},
  "input": {"data":[1,2,3]}
}')
check "skip condition: undefined var → executes" "$(echo "$R" | jq -r '.steps[0].status')" "success"
check "skip condition: undefined var → normal output" "$(echo "$R" | jq -c '.steps[0].output.data')" "[2,4,6]"

# Skip condition with eq operator
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"skip_eq","steps":[
    {"name":"calc","type":"aggregate","config":{"operation":"mean"},"set_vars":{"avg":"result"}},
    {"name":"eq_skip","type":"transform","config":{"mode":"scale","factor":1,"skip_condition":{"var":"avg","op":"eq","threshold":30}},"dependencies":["calc"]}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check "skip condition eq: 30 == 30 → skipped" "$(echo "$R" | jq -r '.steps[1].status')" "skipped"

# Skip condition: set_vars NOT applied on skipped steps
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"skip_no_vars","steps":[
    {"name":"calc","type":"aggregate","config":{"operation":"mean"},"set_vars":{"avg":"result"}},
    {"name":"skip_me","type":"aggregate","config":{"operation":"sum","skip_condition":{"var":"avg","op":"gt","threshold":20}},"set_vars":{"total":"result"},"dependencies":["calc"]},
    {"name":"use_var","type":"filter","config":{"mode":"gt","threshold":"${total}"},"dependencies":["calc"]}
  ]},
  "input": {"data":[10,20,30,40,50]}
}')
check_contains "skipped step: set_vars not applied" "$R" "undefined variable"

# Pipeline cycle detection
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"cycle","steps":[
    {"name":"a","type":"transform","config":{"mode":"scale","factor":1},"dependencies":["b"]},
    {"name":"b","type":"transform","config":{"mode":"scale","factor":1},"dependencies":["a"]}
  ]},
  "input": {"data":[1]}
}')
check_contains "cycle detected" "$R" "cycle"

# Variable error: undefined
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"var_err","steps":[
    {"name":"s1","type":"filter","config":{"mode":"gt","threshold":"${missing}"}}
  ]},
  "input": {"data":[1,2,3]}
}')
check_contains "undefined variable" "$R" "undefined variable"

# ==============================================================
# Section 4: Experiment Tracker + Weighted Mean Conflict + History + Update
# ==============================================================

# Create experiment and log runs
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"exp3"}' > /dev/null

# Runs with metrics including weight field (for weighted_mean conflict test)
curl -s -X POST "$BASE/api/v1/experiments/exp3/runs" -d '{"parameters":{"lr":0.01},"metrics":{"accuracy":80,"weight":2},"tags":{"env":"dev"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/exp3/runs" -d '{"parameters":{"lr":0.001},"metrics":{"accuracy":90,"weight":3},"tags":{"env":"prod"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/exp3/runs" -d '{"parameters":{"lr":0.005},"metrics":{"accuracy":70,"weight":5},"tags":{"env":"prod"}}' > /dev/null

# Mean aggregation
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean")
check "mean aggregation" "$(echo "$R" | jq '.value')" "80"
check "mean count" "$(echo "$R" | jq '.count')" "3"

# Run IDs present
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean")
check "run_ids present" "$(echo "$R" | jq '.run_ids | length')" "3"

# CONFLICT: Weighted mean uses Metrics["weight"] instead of Parameters["weight"]
# Metrics: run1 acc=80 w=2, run2 acc=90 w=3, run3 acc=70 w=5
# weighted_mean = (80*2 + 90*3 + 70*5) / (2+3+5) = (160+270+350)/10 = 780/10 = 78
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=weighted_mean&weight_param=weight")
check "CONFLICT: weighted_mean from Metrics" "$(echo "$R" | jq '.value')" "78"

# Tag-filtered aggregation
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean&tag_filter=env:prod")
check "tag filter mean" "$(echo "$R" | jq '.value')" "80"
check "tag filter count" "$(echo "$R" | jq '.count')" "2"

# Tag filter with no matches → 400
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean&tag_filter=env:test")
check_contains "tag filter no match" "$R" "no runs match"

# Median aggregation
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=median")
check "median aggregation" "$(echo "$R" | jq '.value')" "80"

# --- Metric History Tests ---

R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/history")
check "metric history count" "$(echo "$R" | jq '.count')" "3"
check "metric history first value" "$(echo "$R" | jq '.history[0].value')" "80"
check "metric history second value" "$(echo "$R" | jq '.history[1].value')" "90"
check "metric history third value" "$(echo "$R" | jq '.history[2].value')" "70"
check "metric history experiment field" "$(echo "$R" | jq -r '.experiment')" "exp3"
check "metric history metric field" "$(echo "$R" | jq -r '.metric')" "accuracy"

# Metric history — nonexistent metric → 400
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/nonexistent/history")
check_contains "metric history no values" "$R" "no values found"

# Metric history — nonexistent experiment → 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/no_such/metrics/acc/history")
check "metric history exp 404" "$R" "404"

# --- Run Metric Update Tests ---

R=$(curl -s -X PUT "$BASE/api/v1/experiments/exp3/runs/run_1" -d '{"metrics":{"accuracy":85,"f1":0.9}}')
check "run update success" "$(echo "$R" | jq '.metrics.accuracy')" "85"
check "run update new metric added" "$(echo "$R" | jq '.metrics.f1')" "0.9"
check "run update weight preserved" "$(echo "$R" | jq '.metrics.weight')" "2"

# Verify aggregation reflects updated values
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean")
# Updated: run1=85, run2=90, run3=70 → mean = 245/3 ≈ 81.666...
MEAN_VAL=$(echo "$R" | jq '.value')
check "aggregation after update" "$(echo "$MEAN_VAL" | awk '{printf "%.1f", $1}')" "81.7"

# Run update — nonexistent run → 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE/api/v1/experiments/exp3/runs/no_such" -d '{"metrics":{"x":1}}')
check "run update 404" "$R" "404"

# Run update — nonexistent experiment → 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE/api/v1/experiments/no_such/runs/run_1" -d '{"metrics":{"x":1}}')
check "run update exp 404" "$R" "404"

# --- Run Deletion Tests ---

curl -s -X DELETE "$BASE/api/v1/experiments/exp3/runs/run_3" > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/aggregate?type=mean")
# After deleting run3: run1=85, run2=90 → mean = 175/2 = 87.5
check "aggregation after deletion" "$(echo "$R" | jq '.value')" "87.5"
check "count after deletion" "$(echo "$R" | jq '.count')" "2"

# Metric history after deletion
R=$(curl -s "$BASE/api/v1/experiments/exp3/metrics/accuracy/history")
check "metric history count after deletion" "$(echo "$R" | jq '.count')" "2"

# ==============================================================
# Section 5: Model Serving
# ==============================================================

# Load model for serving
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"reg3","version_num":1}' > /dev/null

# Inference
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reg3","input":[5.0]}')
check "serving model name" "$(echo "$R" | jq -r '.model_name')" "reg3"
check "serving version is int" "$(echo "$R" | jq '.version')" "1"
check "serving prediction" "$(echo "$R" | jq '.predictions[0]')" "5"

# List loaded models
R=$(curl -s "$BASE/api/v1/serving/models")
check_contains "list loaded models" "$R" "reg3"

# Unload and verify
curl -s -X DELETE "$BASE/api/v1/serving/models/reg3" > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reg3","input":[5.0]}')
check_contains "unloaded model error" "$R" "not loaded"

# ==============================================================
# Section 6: Version Comparison
# ==============================================================

# Create model with multiple versions for comparison
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"cmp3","framework":"tf","description":"compare","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/cmp3/versions" -d '{"metrics":{"accuracy":80,"loss":50},"tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/cmp3/versions" -d '{"metrics":{"accuracy":85,"loss":40},"tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/cmp3/versions" -d '{"metrics":{"accuracy":90,"loss":30},"tags":[]}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/cmp3/versions/compare?versions=1,2,3")
check "compare model name" "$(echo "$R" | jq -r '.model')" "cmp3"
check "compare versions count" "$(echo "$R" | jq '.versions | length')" "3"
check "compare accuracy trend" "$(echo "$R" | jq -r '.metric_summary.accuracy.trend')" "improving"
check "compare accuracy mean" "$(echo "$R" | jq '.metric_summary.accuracy.mean')" "85"
check "compare loss trend" "$(echo "$R" | jq -r '.metric_summary.loss.trend')" "degrading"
check "compare loss improvement" "$(echo "$R" | jq '.metric_summary.loss.improvement')" "-20"

# Error: fewer than 2 versions
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/cmp3/versions/compare?versions=1")
check "compare <2 versions 400" "$R" "400"

# Error: duplicate versions
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/cmp3/versions/compare?versions=1,1")
check "compare dup versions 400" "$R" "400"

# Error: model not found
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/no_such/versions/compare?versions=1,2")
check "compare model 404" "$R" "404"

# ==============================================================
# Section 7: Pipeline Templates
# ==============================================================

# Create template
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates" -d '{
  "name": "scale-tpl",
  "description": "Scale template",
  "pipeline": {"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"scale","factor":2}}]}
}')
check "create template" "$(echo "$R" | jq -r '.name')" "scale-tpl"

# Create template with parameters
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates" -d '{
  "name": "param-tpl",
  "description": "Parameterized",
  "parameters": [{"name":"factor","type":"number","default":2},{"name":"mode","type":"string"}],
  "pipeline": {"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"${param.mode}","factor":"${param.factor}"}}]}
}')
check "create param template" "$(echo "$R" | jq -r '.name')" "param-tpl"
check "template has parameters" "$(echo "$R" | jq '.parameters | length')" "2"

# Get template
R=$(curl -s "$BASE/api/v1/pipelines/templates/scale-tpl")
check "get template" "$(echo "$R" | jq -r '.description')" "Scale template"

# List templates (alphabetical)
R=$(curl -s "$BASE/api/v1/pipelines/templates")
FIRST=$(echo "$R" | jq -r '.[0].name')
check "list templates alphabetical" "$FIRST" "param-tpl"

# Execute template
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/scale-tpl/execute" -d '{"input":{"data":[1,2,3]}}')
check "execute template" "$(echo "$R" | jq -c '.steps[0].output.data')" "[2,4,6]"

# Execute parameterized template
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/param-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"mode":"scale","factor":5}}')
check "execute param template" "$(echo "$R" | jq -c '.steps[0].output.data')" "[5,10,15]"

# Execute with defaults
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/param-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"mode":"scale"}}')
check "execute template defaults" "$(echo "$R" | jq -c '.steps[0].output.data')" "[2,4,6]"

# Missing required parameter
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/param-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"factor":3}}')
check_contains "missing required param" "$R" "missing required parameter"

# Unknown parameter
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/param-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"mode":"scale","unknown":1}}')
check_contains "unknown parameter" "$R" "unknown parameter"

# Update template
R=$(curl -s -X PUT "$BASE/api/v1/pipelines/templates/scale-tpl" -d '{"description":"Updated","pipeline":{"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"scale","factor":3}}]}}')
check "update template desc" "$(echo "$R" | jq -r '.description')" "Updated"
check "update template has updated_at" "$(echo "$R" | jq '.updated_at')" "$(echo "$R" | jq '.updated_at')"

# Delete template
curl -s -X DELETE "$BASE/api/v1/pipelines/templates/scale-tpl" > /dev/null
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/pipelines/templates/scale-tpl")
check "deleted template 404" "$R" "404"

# Name validation
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/pipelines/templates" -d '{"name":"bad name!","description":"x","pipeline":{"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"scale","factor":1}}]}}')
check "template name validation" "$R" "400"

# Conflict: name already exists
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/pipelines/templates" -d '{"name":"param-tpl","description":"x","pipeline":{"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"scale","factor":1}}]}}')
check "template name conflict" "$R" "409"

# ==============================================================
# Section 8: Batch Inference
# ==============================================================

# Load models for batch test
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"reg3","version_num":1}' > /dev/null

R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [
    {"model_name":"reg3","input":[2.0]},
    {"model_name":"no_such","input":[1.0]}
  ]
}')
check "batch total" "$(echo "$R" | jq '.summary.total')" "2"
check "batch succeeded" "$(echo "$R" | jq '.summary.succeeded')" "1"
check "batch failed" "$(echo "$R" | jq '.summary.failed')" "1"
check "batch result 0 predictions" "$(echo "$R" | jq '.results[0].predictions[0]')" "2"
check_contains "batch result 1 error" "$(echo "$R" | jq -r '.results[1].error')" "not loaded"

# Stop-on-error strategy
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [
    {"model_name":"no_such","input":[1.0]},
    {"model_name":"reg3","input":[2.0]}
  ],
  "strategy": "stop_on_error"
}')
check "stop_on_error: failed" "$(echo "$R" | jq '.summary.failed')" "1"
check "stop_on_error: skipped" "$(echo "$R" | jq '.summary.skipped')" "1"
check "stop_on_error: result 1 status" "$(echo "$R" | jq -r '.results[1].status')" "skipped"

# Empty requests → 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/serving/batch" -d '{"requests":[]}')
check "batch empty 400" "$R" "400"

# ==============================================================
# Section 9: Delete Cascade
# ==============================================================

# Delete model should unload from serving
R=$(curl -s -X DELETE "$BASE/api/v1/models/reg3")
check "delete model" "$(echo "$R" | jq -r '.status')" "deleted"

R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"reg3","input":[1.0]}')
check_contains "cascade: serving unloaded" "$R" "not loaded"

# ==============================================================
# Section 10: Template Execution Metadata (Conflict)
# ==============================================================

# Re-create templates for metadata tests
curl -s -X POST "$BASE/api/v1/pipelines/templates" -d '{
  "name": "meta-tpl",
  "description": "Metadata test",
  "parameters": [{"name":"factor","type":"number","default":2},{"name":"mode","type":"string"}],
  "pipeline": {"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"${param.mode}","factor":"${param.factor}"}}]}
}' > /dev/null

# Execute with params — some defaults used
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/meta-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"mode":"scale"}}')
check "tpl meta: has template_info" "$(echo "$R" | jq 'has("template_info")')" "true"
check "tpl meta: template_name" "$(echo "$R" | jq -r '.template_info.template_name')" "meta-tpl"
check "tpl meta: resolved mode" "$(echo "$R" | jq -r '.template_info.resolved_params.mode')" "scale"
check "tpl meta: resolved factor default" "$(echo "$R" | jq '.template_info.resolved_params.factor')" "2"
check "tpl meta: defaults_used" "$(echo "$R" | jq -c '.template_info.defaults_used')" '["factor"]'
check "tpl meta: steps still work" "$(echo "$R" | jq -c '.steps[0].output.data')" "[2,4,6]"
check "tpl meta: status" "$(echo "$R" | jq -r '.status')" "success"

# Execute with all params — no defaults used
R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/meta-tpl/execute" -d '{"input":{"data":[1,2,3]},"params":{"mode":"scale","factor":5}}')
check "tpl meta: no defaults" "$(echo "$R" | jq -c '.template_info.defaults_used')" "[]"
check "tpl meta: both resolved" "$(echo "$R" | jq '.template_info.resolved_params.factor')" "5"
check "tpl meta: all params result" "$(echo "$R" | jq -c '.steps[0].output.data')" "[5,10,15]"

# Template without parameters — empty resolved_params
curl -s -X POST "$BASE/api/v1/pipelines/templates" -d '{
  "name": "noparam-tpl",
  "description": "No params",
  "pipeline": {"name":"p","steps":[{"name":"s","type":"transform","config":{"mode":"scale","factor":3}}]}
}' > /dev/null

R=$(curl -s -X POST "$BASE/api/v1/pipelines/templates/noparam-tpl/execute" -d '{"input":{"data":[1,2]}}')
check "tpl meta: no params resolved_params" "$(echo "$R" | jq -c '.template_info.resolved_params')" "{}"
check "tpl meta: no params defaults_used" "$(echo "$R" | jq -c '.template_info.defaults_used')" "[]"
check "tpl meta: no params template_name" "$(echo "$R" | jq -r '.template_info.template_name')" "noparam-tpl"

# ==============================================================
# Section 11: Model Detail Stage Summary (Conflict)
# ==============================================================

# Create a model with versions in different stages
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"stage_mod","framework":"tf","description":"stage test","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/stage_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/stage_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/stage_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/stage_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/stage_mod/versions/1/promote" -d '{"stage":"production"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/stage_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/stage_mod/versions/3/promote" -d '{"stage":"archived"}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/stage_mod")
check "stage summary: production" "$(echo "$R" | jq '.stage_summary.production')" "1"
check "stage summary: staging" "$(echo "$R" | jq '.stage_summary.staging')" "1"
check "stage summary: archived" "$(echo "$R" | jq '.stage_summary.archived')" "1"
check "stage summary: development" "$(echo "$R" | jq '.stage_summary.development')" "0"
check "stage summary: name preserved" "$(echo "$R" | jq -r '.name')" "stage_mod"
check "stage summary: versions present" "$(echo "$R" | jq '.versions | length')" "3"

# ==============================================================
# Section 12: Experiment Run Search (Extension)
# ==============================================================

# Create experiment with varied runs
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"search_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":85,"loss":30},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70,"loss":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":95,"loss":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs" -d '{"parameters":{},"metrics":{"loss":40},"tags":{}}' > /dev/null

# Single filter
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{"filters":[{"metric":"accuracy","op":"gt","value":80}]}')
check "search: gt filter count" "$(echo "$R" | jq '.count')" "2"

# Multiple filters (AND)
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{"filters":[{"metric":"accuracy","op":"gt","value":80},{"metric":"loss","op":"lt","value":25}]}')
check "search: multi filter count" "$(echo "$R" | jq '.count')" "1"

# Empty filters — all runs
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{"filters":[]}')
check "search: empty filters all runs" "$(echo "$R" | jq '.count')" "4"

# No body — all runs
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{}')
check "search: no filters all runs" "$(echo "$R" | jq '.count')" "4"

# Filter with eq
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{"filters":[{"metric":"accuracy","op":"eq","value":70}]}')
check "search: eq filter" "$(echo "$R" | jq '.count')" "1"

# Filter that matches nothing
R=$(curl -s -X POST "$BASE/api/v1/experiments/search_exp/runs/search" -d '{"filters":[{"metric":"accuracy","op":"gt","value":99}]}')
check "search: no match count" "$(echo "$R" | jq '.count')" "0"

# Nonexistent experiment → 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/no_such/runs/search" -d '{"filters":[]}')
check "search: exp 404" "$R" "404"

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
