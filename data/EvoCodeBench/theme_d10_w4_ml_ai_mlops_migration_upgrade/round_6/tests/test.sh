#!/bin/bash
# ==============================================================
# Round 6 Tests — Conflict + Extension (9 items)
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
  if [ "$actual" != "null" ] && [ "$actual" != "" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $desc"
    echo "  expected non-null, got: $actual"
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
# Section 2: CONFLICT — Trimmed Mean
# ==============================================================

curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"trim_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/trim_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/trim_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/trim_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":85},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/trim_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/trim_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":95},"tags":{}}' > /dev/null

# 5 values [70,80,85,90,95]: >= 4, trimmed mean drops 70 and 95 -> (80+85+90)/3 = 85
R=$(curl -s "$BASE/api/v1/experiments/trim_exp/metrics/accuracy/aggregate?type=mean")
check "CONFLICT: trimmed mean 5 values" "$(echo "$R" | jq '.value')" "85"
check "trimmed mean: count still 5" "$(echo "$R" | jq '.count')" "5"

# 3 values: fewer than 4, regular mean
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"small_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/small_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/small_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/small_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":90},"tags":{}}' > /dev/null

# 3 values [70,80,90]: < 4, regular mean = (70+80+90)/3 = 80
R=$(curl -s "$BASE/api/v1/experiments/small_exp/metrics/accuracy/aggregate?type=mean")
check "regular mean < 4 values" "$(echo "$R" | jq '.value')" "80"

# 4 values: exactly 4, should trim
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"four_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/four_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":60},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/four_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/four_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/four_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":90},"tags":{}}' > /dev/null

# 4 values [60,70,80,90]: >= 4, trimmed drops 60 and 90 -> (70+80)/2 = 75
R=$(curl -s "$BASE/api/v1/experiments/four_exp/metrics/accuracy/aggregate?type=mean")
check "CONFLICT: trimmed mean 4 values" "$(echo "$R" | jq '.value')" "75"
check "trimmed mean 4: count is 4" "$(echo "$R" | jq '.count')" "4"

# Trimmed mean with tag filter (still trims if >= 4 matching)
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"tag_trim"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tag_trim/runs" -d '{"parameters":{},"metrics":{"acc":10},"tags":{"g":"a"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tag_trim/runs" -d '{"parameters":{},"metrics":{"acc":20},"tags":{"g":"a"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tag_trim/runs" -d '{"parameters":{},"metrics":{"acc":30},"tags":{"g":"a"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tag_trim/runs" -d '{"parameters":{},"metrics":{"acc":40},"tags":{"g":"a"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tag_trim/runs" -d '{"parameters":{},"metrics":{"acc":100},"tags":{"g":"b"}}' > /dev/null

# Tag filter g:a gives 4 values [10,20,30,40], trim -> (20+30)/2 = 25
R=$(curl -s "$BASE/api/v1/experiments/tag_trim/metrics/acc/aggregate?type=mean&tag_filter=g:a")
check "trimmed mean with tag filter" "$(echo "$R" | jq '.value')" "25"
check "trimmed mean tag count" "$(echo "$R" | jq '.count')" "4"

# Median still works unchanged
R=$(curl -s "$BASE/api/v1/experiments/trim_exp/metrics/accuracy/aggregate?type=median")
check "median unchanged" "$(echo "$R" | jq '.value')" "85"

# 6 values: trim [55,60,70,80,90,95] -> drop 55,95 -> (60+70+80+90)/4 = 75
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"six_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":55},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":60},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":70},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/six_exp/runs" -d '{"parameters":{},"metrics":{"m":95},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/six_exp/metrics/m/aggregate?type=mean")
check "trimmed mean 6 values" "$(echo "$R" | jq '.value')" "75"
check "trimmed mean 6 count" "$(echo "$R" | jq '.count')" "6"

# ==============================================================
# Section 3: CONFLICT — CSV Export Header
# ==============================================================

R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"csv_test","steps":[
    {"name":"s1","type":"export","config":{"format":"csv"}}
  ]},
  "input": {"data":[10,20,30]}
}')
CSV_CONTENT=$(echo "$R" | jq -r '.steps[0].output.content')
check "CONFLICT: csv has header" "$(echo "$CSV_CONTENT" | head -c 11)" "index,value"
check_contains "csv has data rows" "$CSV_CONTENT" "0,10"
check_contains "csv has second row" "$CSV_CONTENT" "1,20"
check_contains "csv has third row" "$CSV_CONTENT" "2,30"

# Empty data csv — header only
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"csv_empty","steps":[
    {"name":"s1","type":"export","config":{"format":"csv"}}
  ]},
  "input": {"data":[]}
}')
CSV_EMPTY=$(echo "$R" | jq -r '.steps[0].output.content')
check "csv empty: header present" "$(echo "$CSV_EMPTY" | head -n 1)" "index,value"

# Single element csv
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"csv_single","steps":[
    {"name":"s1","type":"export","config":{"format":"csv"}}
  ]},
  "input": {"data":[42]}
}')
CSV_SINGLE=$(echo "$R" | jq -r '.steps[0].output.content')
check_contains "csv single: has header" "$CSV_SINGLE" "index,value"
check_contains "csv single: has data" "$CSV_SINGLE" "0,42"

# JSON export unchanged
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"json_test","steps":[
    {"name":"s1","type":"export","config":{"format":"json"}}
  ]},
  "input": {"data":[1,2,3]}
}')
check "json export unchanged" "$(echo "$R" | jq -r '.steps[0].output.format')" "json"

# Summary export unchanged
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"sum_test","steps":[
    {"name":"s1","type":"export","config":{"format":"summary"}}
  ]},
  "input": {"data":[1,2,3]}
}')
check "summary export unchanged" "$(echo "$R" | jq '.steps[0].output.count')" "3"

# ==============================================================
# Section 4: CONFLICT — Annotation Keys Case-Insensitive
# ==============================================================

curl -s -X POST "$BASE/api/v1/models" -d '{"name":"ann_mod","framework":"tf","description":"annotation test","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/ann_mod/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null

# Add annotation with mixed case — should be stored lowercase
R=$(curl -s -X POST "$BASE/api/v1/models/ann_mod/versions/1/annotations" -d '{"key":"Review_Status","value":"approved"}')
check "CONFLICT: annotation key lowered" "$(echo "$R" | jq -r '.key')" "review_status"
check "annotation value preserved" "$(echo "$R" | jq -r '.value')" "approved"

# Adding same key in different case should conflict
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/ann_mod/versions/1/annotations" -d '{"key":"review_status","value":"denied"}')
check "annotation case dup: 409" "$R" "409"

# Adding another case variant should also conflict
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/ann_mod/versions/1/annotations" -d '{"key":"REVIEW_STATUS","value":"pending"}')
check "annotation case dup uppercase: 409" "$R" "409"

# Add a second different annotation
curl -s -X POST "$BASE/api/v1/models/ann_mod/versions/1/annotations" -d '{"key":"Author_Name","value":"alice"}' > /dev/null

# Get annotations — all keys lowercase
R=$(curl -s "$BASE/api/v1/models/ann_mod/versions/1/annotations")
check "get annotations: count" "$(echo "$R" | jq '.count')" "2"
# Both keys should be lowercase
KEYS=$(echo "$R" | jq -r '[.annotations[].key] | sort | join(",")')
check "get annotations: keys lowercase" "$KEYS" "author_name,review_status"

# Delete with mixed case should work
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE/api/v1/models/ann_mod/versions/1/annotations/Review_Status")
check "delete annotation mixed case: 200" "$R" "200"

# Verify deletion
R=$(curl -s "$BASE/api/v1/models/ann_mod/versions/1/annotations")
check "after delete: count 1" "$(echo "$R" | jq '.count')" "1"
check "after delete: remaining key" "$(echo "$R" | jq -r '.annotations[0].key')" "author_name"

# ==============================================================
# Section 5: CONFLICT — Model Version Tags Dedup/Sort
# ==============================================================

curl -s -X POST "$BASE/api/v1/models" -d '{"name":"tag_mod","framework":"tf","description":"tag test","tags":[]}' > /dev/null

# Create version with duplicate and unsorted tags
R=$(curl -s -X POST "$BASE/api/v1/models/tag_mod/versions" -d '{"metrics":{"acc":80},"tags":["beta","alpha","beta","gamma","alpha"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}')
check "CONFLICT: tags deduped count" "$(echo "$R" | jq '.tags | length')" "3"
check "tags sorted first" "$(echo "$R" | jq -r '.tags[0]')" "alpha"
check "tags sorted second" "$(echo "$R" | jq -r '.tags[1]')" "beta"
check "tags sorted third" "$(echo "$R" | jq -r '.tags[2]')" "gamma"

# Create version with already unique sorted tags — no change
R=$(curl -s -X POST "$BASE/api/v1/models/tag_mod/versions" -d '{"metrics":{"acc":85},"tags":["aaa","bbb","ccc"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}')
check "tags unique stays same" "$(echo "$R" | jq '.tags | length')" "3"
check "tags already sorted" "$(echo "$R" | jq -r '.tags[0]')" "aaa"

# Create version with empty tags
R=$(curl -s -X POST "$BASE/api/v1/models/tag_mod/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}')
check "tags empty stays empty" "$(echo "$R" | jq '.tags | length')" "0"

# Create version with all dupes — should collapse to single tag
R=$(curl -s -X POST "$BASE/api/v1/models/tag_mod/versions" -d '{"metrics":{"acc":92},"tags":["dup","dup","dup"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}')
check "tags all dupes: count 1" "$(echo "$R" | jq '.tags | length')" "1"
check "tags all dupes: value" "$(echo "$R" | jq -r '.tags[0]')" "dup"

# Read back via version get to confirm persistence
R=$(curl -s "$BASE/api/v1/models/tag_mod/versions/1")
check "tags persist deduped" "$(echo "$R" | jq '.tags | length')" "3"
check "tags persist sorted" "$(echo "$R" | jq -r '.tags[0]')" "alpha"

# ==============================================================
# Section 6: EXTENSION — Model Version Diff
# ==============================================================

curl -s -X POST "$BASE/api/v1/models" -d '{"name":"diff_mod","framework":"pytorch","description":"diff test","tags":["ml"]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/diff_mod/versions" -d '{"metrics":{"accuracy":80,"loss":50},"tags":["v1"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/diff_mod/versions" -d '{"metrics":{"accuracy":90,"loss":40,"f1":0.95},"tags":["v2"],"model_config":{"model_type":"linear","weights":[2],"bias":1}}' > /dev/null

R=$(curl -s "$BASE/api/v1/models/diff_mod/versions/diff?v1=1&v2=2")
check "diff: model name" "$(echo "$R" | jq -r '.model')" "diff_mod"
check "diff: v1" "$(echo "$R" | jq '.v1')" "1"
check "diff: v2" "$(echo "$R" | jq '.v2')" "2"
check "diff: accuracy delta" "$(echo "$R" | jq '.metric_diff.accuracy.delta')" "10"
check "diff: accuracy v1" "$(echo "$R" | jq '.metric_diff.accuracy.v1')" "80"
check "diff: accuracy v2" "$(echo "$R" | jq '.metric_diff.accuracy.v2')" "90"
check "diff: loss delta" "$(echo "$R" | jq '.metric_diff.loss.delta')" "-10"

# f1 only in v2 — v1 should be null, delta null
check "diff: f1 v1 (missing)" "$(echo "$R" | jq '.metric_diff.f1.v1')" "null"
check "diff: f1 v2" "$(echo "$R" | jq '.metric_diff.f1.v2')" "0.95"
check "diff: f1 delta (null)" "$(echo "$R" | jq '.metric_diff.f1.delta')" "null"

check "diff: stage v1" "$(echo "$R" | jq -r '.stage_diff.v1')" "development"
check "diff: stage v2" "$(echo "$R" | jq -r '.stage_diff.v2')" "development"
check "diff: tags v1" "$(echo "$R" | jq -r '.tags_diff.v1[0]')" "v1"
check "diff: tags v2" "$(echo "$R" | jq -r '.tags_diff.v2[0]')" "v2"

# Add metric only in v1 for reverse test
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"diff_mod2","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/diff_mod2/versions" -d '{"metrics":{"special":99},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/diff_mod2/versions" -d '{"metrics":{"other":50},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/diff_mod2/versions/diff?v1=1&v2=2")
check "diff: v1-only metric v2 null" "$(echo "$R" | jq '.metric_diff.special.v2')" "null"
check "diff: v1-only metric v1 val" "$(echo "$R" | jq '.metric_diff.special.v1')" "99"
check "diff: v1-only metric delta null" "$(echo "$R" | jq '.metric_diff.special.delta')" "null"
check "diff: v2-only metric v1 null" "$(echo "$R" | jq '.metric_diff.other.v1')" "null"
check "diff: v2-only metric v2 val" "$(echo "$R" | jq '.metric_diff.other.v2')" "50"

# Missing v1 param -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/diff_mod/versions/diff?v2=2")
check "diff: missing v1 400" "$R" "400"

# Same version -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/diff_mod/versions/diff?v1=1&v2=1")
check "diff: same version 400" "$R" "400"

# Nonexistent model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/no_such/versions/diff?v1=1&v2=2")
check "diff: model 404" "$R" "404"

# Nonexistent version -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/diff_mod/versions/diff?v1=1&v2=99")
check "diff: version 404" "$R" "404"

# ==============================================================
# Section 7: EXTENSION — Serving Health Check
# ==============================================================

# Load a model
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"diff_mod","version_num":1}' > /dev/null

# Health check - should be healthy (stage matches)
R=$(curl -s "$BASE/api/v1/serving/models/diff_mod/health")
check "health: status healthy" "$(echo "$R" | jq -r '.status')" "healthy"
check "health: model name" "$(echo "$R" | jq -r '.model_name')" "diff_mod"
check "health: loaded version" "$(echo "$R" | jq '.loaded_version')" "1"
check "health: stage match" "$(echo "$R" | jq '.stage_match')" "true"
check "health: loaded stage" "$(echo "$R" | jq -r '.loaded_stage')" "development"
check "health: registry stage" "$(echo "$R" | jq -r '.registry_stage')" "development"

# Promote version in registry -> health check should be stale
curl -s -X PUT "$BASE/api/v1/models/diff_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/diff_mod/health")
check "health: stale after promote" "$(echo "$R" | jq -r '.status')" "stale"
check "health: stage mismatch" "$(echo "$R" | jq '.stage_match')" "false"
check "health: loaded still dev" "$(echo "$R" | jq -r '.loaded_stage')" "development"
check "health: registry now staging" "$(echo "$R" | jq -r '.registry_stage')" "staging"

# Not loaded model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/serving/models/not_loaded/health")
check "health: not loaded 404" "$R" "404"

# ==============================================================
# Section 8: EXTENSION — Experiment Metric Correlation
# ==============================================================

curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_exp"}' > /dev/null
# Perfect negative correlation: as accuracy goes up, loss goes down
curl -s -X POST "$BASE/api/v1/experiments/corr_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70,"loss":60},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":80,"loss":50},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":90,"loss":40},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":100,"loss":30},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/corr_exp/correlation?metrics=accuracy,loss")
check "correlation: experiment" "$(echo "$R" | jq -r '.experiment')" "corr_exp"
check "correlation: metric_x" "$(echo "$R" | jq -r '.metric_x')" "accuracy"
check "correlation: metric_y" "$(echo "$R" | jq -r '.metric_y')" "loss"
check "correlation: r is -1" "$(echo "$R" | jq '.r')" "-1"
check "correlation: count" "$(echo "$R" | jq '.count')" "4"

# Perfect positive correlation
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_pos"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_pos/runs" -d '{"parameters":{},"metrics":{"x":10,"y":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_pos/runs" -d '{"parameters":{},"metrics":{"x":20,"y":40},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_pos/runs" -d '{"parameters":{},"metrics":{"x":30,"y":60},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/corr_pos/correlation?metrics=x,y")
check "correlation positive: r is 1" "$(echo "$R" | jq '.r')" "1"
check "correlation positive: count" "$(echo "$R" | jq '.count')" "3"

# Zero correlation (constant metric)
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_zero"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_zero/runs" -d '{"parameters":{},"metrics":{"x":5,"y":10},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_zero/runs" -d '{"parameters":{},"metrics":{"x":5,"y":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_zero/runs" -d '{"parameters":{},"metrics":{"x":5,"y":30},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/corr_zero/correlation?metrics=x,y")
check "correlation zero stddev: r is 0" "$(echo "$R" | jq '.r')" "0"

# Only 1 run has both metrics -> 400
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_few"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_few/runs" -d '{"parameters":{},"metrics":{"x":10,"y":20},"tags":{}}' > /dev/null
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/corr_few/correlation?metrics=x,y")
check "correlation: too few runs 400" "$R" "400"

# Missing metrics param -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/corr_exp/correlation")
check "correlation: missing param 400" "$R" "400"

# Wrong number of metrics -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/corr_exp/correlation?metrics=accuracy")
check "correlation: single metric 400" "$R" "400"

# Three metrics -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/corr_exp/correlation?metrics=a,b,c")
check "correlation: three metrics 400" "$R" "400"

# Nonexistent experiment -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/no_such/correlation?metrics=x,y")
check "correlation: exp 404" "$R" "404"

# Runs with partial metrics — only matching counted
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_partial"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_partial/runs" -d '{"parameters":{},"metrics":{"x":10,"y":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_partial/runs" -d '{"parameters":{},"metrics":{"x":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_partial/runs" -d '{"parameters":{},"metrics":{"x":30,"y":60},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/corr_partial/correlation?metrics=x,y")
check "correlation partial: count 2" "$(echo "$R" | jq '.count')" "2"
check "correlation partial: r is 1" "$(echo "$R" | jq '.r')" "1"

# ==============================================================
# Section 9: EXTENSION — Pipeline Execution History
# ==============================================================

# Record a history entry
R=$(curl -s -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"pipe1","status":"success","total_time_ms":123.45,"step_count":3}')
check "history record: id" "$(echo "$R" | jq '.id')" "1"
check "history record: name" "$(echo "$R" | jq -r '.pipeline_name')" "pipe1"
check "history record: status" "$(echo "$R" | jq -r '.status')" "success"
check "history record: time" "$(echo "$R" | jq '.total_time_ms')" "123.45"
check "history record: steps" "$(echo "$R" | jq '.step_count')" "3"
check_not_null "history record: has timestamp" "$(echo "$R" | jq -r '.recorded_at')"

# Record more entries
curl -s -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"pipe2","status":"failed","total_time_ms":50,"step_count":2}' > /dev/null
curl -s -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"pipe3","status":"success","total_time_ms":200,"step_count":5}' > /dev/null

# List — default limit 10
R=$(curl -s "$BASE/api/v1/pipelines/history")
check "history list: total" "$(echo "$R" | jq '.total')" "3"
check "history list: returned" "$(echo "$R" | jq '.returned')" "3"
# Most recent first
check "history list: first is pipe3" "$(echo "$R" | jq -r '.records[0].pipeline_name')" "pipe3"
check "history list: last is pipe1" "$(echo "$R" | jq -r '.records[2].pipeline_name')" "pipe1"

# List with limit
R=$(curl -s "$BASE/api/v1/pipelines/history?limit=2")
check "history list limited: returned" "$(echo "$R" | jq '.returned')" "2"
check "history list limited: total still 3" "$(echo "$R" | jq '.total')" "3"
check "history list limited: most recent" "$(echo "$R" | jq -r '.records[0].pipeline_name')" "pipe3"

# Record with empty name -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"","status":"success","total_time_ms":10,"step_count":1}')
check "history record: empty name 400" "$R" "400"

# Sequential IDs
R=$(curl -s -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"pipe4","status":"success","total_time_ms":100,"step_count":1}')
check "history record: sequential id" "$(echo "$R" | jq '.id')" "4"

# ==============================================================
# Section 10: EXTENSION — Model Version Rollback
# ==============================================================

curl -s -X POST "$BASE/api/v1/models" -d '{"name":"rb_mod","framework":"tf","description":"rollback test","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/rb_mod/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null

# Promote to staging then production
curl -s -X PUT "$BASE/api/v1/models/rb_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/rb_mod/versions/1/promote" -d '{"stage":"production"}' > /dev/null

# Verify it's in production
R=$(curl -s "$BASE/api/v1/models/rb_mod/versions/1")
check "rollback: pre-rollback stage" "$(echo "$R" | jq -r '.stage')" "production"

# Check lineage has records
R=$(curl -s "$BASE/api/v1/models/rb_mod/lineage")
PROMO_COUNT=$(echo "$R" | jq '.versions[0].promotions | length')
check "rollback: pre-rollback has lineage" "$([ "$PROMO_COUNT" -gt 0 ] && echo "yes" || echo "no")" "yes"

# Rollback
R=$(curl -s -X POST "$BASE/api/v1/models/rb_mod/versions/1/rollback")
check "rollback: status" "$(echo "$R" | jq -r '.status')" "rolled_back"
check "rollback: model" "$(echo "$R" | jq -r '.model')" "rb_mod"
check "rollback: version" "$(echo "$R" | jq '.version')" "1"
check "rollback: stage is development" "$(echo "$R" | jq -r '.stage')" "development"

# Verify version is back to development
R=$(curl -s "$BASE/api/v1/models/rb_mod/versions/1")
check "rollback: verify stage" "$(echo "$R" | jq -r '.stage')" "development"

# Verify lineage is cleared
R=$(curl -s "$BASE/api/v1/models/rb_mod/lineage")
check "rollback: lineage cleared" "$(echo "$R" | jq '.versions[0].promotions | length')" "0"

# Rollback preserves annotations
curl -s -X POST "$BASE/api/v1/models/rb_mod/versions/1/annotations" -d '{"key":"note","value":"important"}' > /dev/null
# Promote and rollback again
curl -s -X PUT "$BASE/api/v1/models/rb_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/rb_mod/versions/1/rollback" > /dev/null
R=$(curl -s "$BASE/api/v1/models/rb_mod/versions/1/annotations")
check "rollback: annotations preserved" "$(echo "$R" | jq '.count')" "1"
check "rollback: annotation key" "$(echo "$R" | jq -r '.annotations[0].key')" "note"

# Rollback nonexistent model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/no_such/versions/1/rollback")
check "rollback: model 404" "$R" "404"

# Rollback nonexistent version -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/rb_mod/versions/99/rollback")
check "rollback: version 404" "$R" "404"

# Rollback idempotent — already in development
R=$(curl -s -X POST "$BASE/api/v1/models/rb_mod/versions/1/rollback")
check "rollback: idempotent" "$(echo "$R" | jq -r '.stage')" "development"

# ==============================================================
# Section 12: Cross-Feature Interactions (R6 vs R6, R6 vs R5)
# ==============================================================

# --- Cross 1: Rollback then Diff ---
# rb_mod v1 was rolled back to development in Section 10. Create v2 for diff.
curl -s -X POST "$BASE/api/v1/models/rb_mod/versions" -d '{"metrics":{"acc":95},"tags":["new"],"model_config":{"model_type":"linear","weights":[2],"bias":1}}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/rb_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/rb_mod/versions/diff?v1=1&v2=2")
check "cross: rollback+diff stage v1 dev" "$(echo "$R" | jq -r '.stage_diff.v1')" "development"
check "cross: rollback+diff stage v2 stag" "$(echo "$R" | jq -r '.stage_diff.v2')" "staging"
check "cross: rollback+diff acc delta" "$(echo "$R" | jq '.metric_diff.acc.delta')" "15"

# --- Cross 2: Health check lifecycle with rollback ---
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"rb_mod","version_num":1}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/rb_mod/health")
check "cross: health after rollback: healthy" "$(echo "$R" | jq -r '.status')" "healthy"
check "cross: health after rollback: stage dev" "$(echo "$R" | jq -r '.loaded_stage')" "development"
# Promote v1 -> stale health
curl -s -X PUT "$BASE/api/v1/models/rb_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/rb_mod/health")
check "cross: health stale after re-promote" "$(echo "$R" | jq -r '.status')" "stale"
# Rollback -> healthy again
curl -s -X POST "$BASE/api/v1/models/rb_mod/versions/1/rollback" > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/rb_mod/health")
check "cross: health healthy after re-rollback" "$(echo "$R" | jq -r '.status')" "healthy"

# --- Cross 3: Deduped tags visible through diff ---
# tag_mod v1=[alpha,beta,gamma], v2=[aaa,bbb,ccc]
R=$(curl -s "$BASE/api/v1/models/tag_mod/versions/diff?v1=1&v2=2")
check "cross: diff deduped tags v1[0]" "$(echo "$R" | jq -r '.tags_diff.v1[0]')" "alpha"
check "cross: diff deduped tags v1 len" "$(echo "$R" | jq '.tags_diff.v1 | length')" "3"
check "cross: diff deduped tags v2[0]" "$(echo "$R" | jq -r '.tags_diff.v2[0]')" "aaa"

# --- Cross 4: CSV export with negative and zero values ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"csv_neg","steps":[
    {"name":"s1","type":"export","config":{"format":"csv"}}
  ]},
  "input": {"data":[-5,0,5]}
}')
CSV_NEG=$(echo "$R" | jq -r '.steps[0].output.content')
check_contains "cross: csv neg has header" "$CSV_NEG" "index,value"
check_contains "cross: csv neg first val" "$CSV_NEG" "0,-5"
check_contains "cross: csv neg zero val" "$CSV_NEG" "1,0"

# --- Cross 5: Trimmed mean on cloned experiment ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"tm_src"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_src/runs" -d '{"parameters":{},"metrics":{"val":10},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_src/runs" -d '{"parameters":{},"metrics":{"val":20},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_src/runs" -d '{"parameters":{},"metrics":{"val":30},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_src/runs" -d '{"parameters":{},"metrics":{"val":40},"tags":{}}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/experiments/tm_src/clone" -d '{"new_name":"tm_clone"}')
check "cross: clone has 4 runs" "$(echo "$R" | jq '.runs | length')" "4"
# Trimmed mean on clone: [10,20,30,40] -> drop 10,40 -> (20+30)/2 = 25
R=$(curl -s "$BASE/api/v1/experiments/tm_clone/metrics/val/aggregate?type=mean")
check "cross: trimmed mean on clone" "$(echo "$R" | jq '.value')" "25"

# --- Cross 6: Correlation on cloned experiment ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"corr_src"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_src/runs" -d '{"parameters":{},"metrics":{"a":1,"b":2},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_src/runs" -d '{"parameters":{},"metrics":{"a":2,"b":4},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/corr_src/runs" -d '{"parameters":{},"metrics":{"a":3,"b":6},"tags":{}}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/experiments/corr_src/clone" -d '{"new_name":"corr_clone"}')
check "cross: corr clone runs" "$(echo "$R" | jq '.runs | length')" "3"
R=$(curl -s "$BASE/api/v1/experiments/corr_clone/correlation?metrics=a,b")
check "cross: correlation on clone" "$(echo "$R" | jq '.r')" "1"
check "cross: correlation on clone count" "$(echo "$R" | jq '.count')" "3"

# --- Cross 7: Annotation case-insensitive survives rollback ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"ann_rb","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/ann_rb/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/ann_rb/versions/1/annotations" -d '{"key":"Deploy_Env","value":"prod"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/ann_rb/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/ann_rb/versions/1/rollback" > /dev/null
R=$(curl -s "$BASE/api/v1/models/ann_rb/versions/1/annotations")
check "cross: rollback preserves ann count" "$(echo "$R" | jq '.count')" "1"
check "cross: rollback ann key lowercase" "$(echo "$R" | jq -r '.annotations[0].key')" "deploy_env"
# Case dup check still works after rollback
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/ann_rb/versions/1/annotations" -d '{"key":"DEPLOY_ENV","value":"staging"}')
check "cross: case dup after rollback 409" "$R" "409"

# --- Cross 8: Pipeline history ordering with new record ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/history/record" -d '{"pipeline_name":"cross_pipe","status":"success","total_time_ms":77.7,"step_count":1}')
check "cross: history new record id=5" "$(echo "$R" | jq '.id')" "5"
# Verify this new record appears first in list (most recent)
R=$(curl -s "$BASE/api/v1/pipelines/history?limit=1")
check "cross: history limit=1 returns 1" "$(echo "$R" | jq '.returned')" "1"
check "cross: history limit=1 most recent" "$(echo "$R" | jq -r '.records[0].pipeline_name')" "cross_pipe"
check "cross: history limit=1 total=5" "$(echo "$R" | jq '.total')" "5"

# --- Cross 9: Diff with zero metrics (both versions empty) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"empty_diff","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/empty_diff/versions" -d '{"metrics":{},"tags":["x"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/empty_diff/versions" -d '{"metrics":{},"tags":["y"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/empty_diff/versions/diff?v1=1&v2=2")
check "cross: diff empty metrics len" "$(echo "$R" | jq '.metric_diff | length')" "0"
check "cross: diff empty tags v1" "$(echo "$R" | jq -r '.tags_diff.v1[0]')" "x"
check "cross: diff empty tags v2" "$(echo "$R" | jq -r '.tags_diff.v2[0]')" "y"

# --- Cross 10: Health check with deduped-tag model ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"h_tag","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/h_tag/versions" -d '{"metrics":{},"tags":["b","a","b"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"h_tag","version_num":1}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/models/h_tag/health")
check "cross: health on deduped-tag model" "$(echo "$R" | jq -r '.status')" "healthy"
R=$(curl -s "$BASE/api/v1/models/h_tag/versions/1")
check "cross: deduped tags len on served" "$(echo "$R" | jq '.tags | length')" "2"
check "cross: served model tags sorted" "$(echo "$R" | jq -r '.tags[0]')" "a"

# --- Cross 11: Trimmed mean with float values ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"tm_float"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_float/runs" -d '{"parameters":{},"metrics":{"v":1.5},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_float/runs" -d '{"parameters":{},"metrics":{"v":2.5},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_float/runs" -d '{"parameters":{},"metrics":{"v":3.5},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/tm_float/runs" -d '{"parameters":{},"metrics":{"v":4.5},"tags":{}}' > /dev/null
# Trimmed: drop 1.5 and 4.5 -> (2.5+3.5)/2 = 3
R=$(curl -s "$BASE/api/v1/experiments/tm_float/metrics/v/aggregate?type=mean")
check "cross: trimmed mean float vals" "$(echo "$R" | jq '.value')" "3"

# ==============================================================
# Section 11: Regression Tests (Round 5 Features)
# ==============================================================

# --- Experiment Cloning (R5) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"reg_src"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_src/runs" -d '{"parameters":{},"metrics":{"acc":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_src/runs" -d '{"parameters":{},"metrics":{"acc":90},"tags":{}}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/experiments/reg_src/clone" -d '{"new_name":"reg_clone"}')
check "R5 regression: clone works" "$(echo "$R" | jq '.runs | length')" "2"
check "R5 regression: clone name" "$(echo "$R" | jq -r '.name')" "reg_clone"

# --- Version Filtering (R5) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"reg_vf","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg_vf/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/reg_vf/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[2],"bias":0}}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/reg_vf/versions?min_metric=acc:85")
check "R5 regression: version filter" "$(echo "$R" | jq '.count')" "1"

# --- Pipeline validate empty name (R5) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"t","steps":[{"name":"","type":"transform","config":{}}]},
  "input": {"data":[1]}
}')
check "R5 regression: empty name invalid" "$(echo "$R" | jq '.valid')" "false"

# --- Batch strategy echo (R5) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"batch_reg","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/batch_reg/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"batch_reg","version_num":1}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{"requests":[{"model_name":"batch_reg","input":[3.0]}]}')
check "R5 regression: strategy echo" "$(echo "$R" | jq -r '.strategy')" "independent"

# --- Normalize [-1,1] (R3) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"norm","steps":[{"name":"s1","type":"transform","config":{"mode":"normalize"}}]},
  "input": {"data":[10,20,30,40,50]}
}')
NORM_DATA=$(echo "$R" | jq -c '[.steps[0].output.data[] | . * 10 | round / 10]')
check "R3 regression: normalize [-1,1]" "$NORM_DATA" "[-1,-0.5,0,0.5,1]"

# --- Serving version is int (R1) ---
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_reg","input":[2.0]}')
check "R1 regression: version is int" "$(echo "$R" | jq '.version')" "1"

# --- Serving stats (R4) ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_reg","input":[1.0]}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/stats")
check "R4 regression: stats count" "$(echo "$R" | jq '.total_requests')" "1"

# --- Production demotion to staging (R3) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"demote_r6","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_r6/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_r6/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r6/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r6/versions/1/promote" -d '{"stage":"production"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r6/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_r6/versions/2/promote" -d '{"stage":"production"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/demote_r6/versions/1")
check "R3 regression: demotion to staging" "$(echo "$R" | jq -r '.stage')" "staging"

# --- Lineage tracking (R5) ---
R=$(curl -s "$BASE/api/v1/models/demote_r6/lineage")
check "R5 regression: lineage exists" "$(echo "$R" | jq '.versions | length')" "2"

# --- Model dependency (R5) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_a","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_b","framework":"tf","description":"","tags":[]}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/models/dep_a/dependencies" -d '{"depends_on":["dep_b"]}')
check "R5 regression: dependency" "$(echo "$R" | jq -r '.dependencies[0]')" "dep_b"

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
