#!/bin/bash
# ==============================================================
# Round 5 Tests — Extension + Correction (11 items, ~180 tests)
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

check_not_contains() {
  local desc="$1" actual="$2" unexpected="$3"
  if echo "$actual" | grep -q "$unexpected"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: $desc"
    echo "  should NOT contain: $unexpected"
    echo "  actual: $actual"
  else
    PASS=$((PASS + 1))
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
# Section 2: Experiment Cloning (18 tests)
# ==============================================================

# Create source experiment with runs
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"src_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/src_exp/runs" -d '{"parameters":{"lr":0.01},"metrics":{"accuracy":80,"loss":50},"tags":{"env":"dev"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/src_exp/runs" -d '{"parameters":{"lr":0.001},"metrics":{"accuracy":90,"loss":40},"tags":{"env":"prod"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/src_exp/runs" -d '{"parameters":{"lr":0.005},"metrics":{"accuracy":85,"loss":45},"tags":{"env":"staging"}}' > /dev/null

# Clone experiment
R=$(curl -s -X POST "$BASE/api/v1/experiments/src_exp/clone" -d '{"new_name":"cloned_exp"}')
check "clone: new name" "$(echo "$R" | jq -r '.name')" "cloned_exp"
check "clone: runs count" "$(echo "$R" | jq '.runs | length')" "3"
check "clone: accuracy metrics preserved" "$(echo "$R" | jq -c '[.runs[].metrics.accuracy] | sort')" "[80,85,90]"
check "clone: tags preserved" "$(echo "$R" | jq -c '[.runs[].tags.env] | sort')" '["dev","prod","staging"]'
check "clone: params preserved" "$(echo "$R" | jq -c '[.runs[].parameters.lr] | sort')" "[0.001,0.005,0.01]"

# Cloned runs have new IDs
SRC_IDS=$(curl -s "$BASE/api/v1/experiments/src_exp" | jq -c '[.runs[].id]')
CLN_IDS=$(echo "$R" | jq -c '[.runs[].id]')
ID_OVERLAP=$(jq -n --argjson src "$SRC_IDS" --argjson cln "$CLN_IDS" '[$src[] | select(. as $id | $cln | index($id))] | length')
check "clone: new run IDs no overlap" "$ID_OVERLAP" "0"

# Clone is independent - modify source should not affect clone
curl -s -X POST "$BASE/api/v1/experiments/src_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":99},"tags":{}}' > /dev/null
R=$(curl -s "$BASE/api/v1/experiments/cloned_exp")
check "clone: independent (3 runs)" "$(echo "$R" | jq '.runs | length')" "3"

# Clone nonexistent experiment -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/no_such/clone" -d '{"new_name":"x"}')
check "clone: source 404" "$R" "404"

# Clone to existing name -> 409
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/src_exp/clone" -d '{"new_name":"cloned_exp"}')
check "clone: dup name 409" "$R" "409"

# Clone with empty name -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/src_exp/clone" -d '{"new_name":""}')
check "clone: empty name 400" "$R" "400"

# --- Cross-feature: Clone with 0 runs (edge case) ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"empty_exp"}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/experiments/empty_exp/clone" -d '{"new_name":"cloned_empty"}')
check "clone: empty exp name" "$(echo "$R" | jq -r '.name')" "cloned_empty"
check "clone: empty exp runs is array" "$(echo "$R" | jq -r '.runs | type')" "array"
check "clone: empty exp runs length 0" "$(echo "$R" | jq '.runs | length')" "0"
# Verify empty runs is [] not null
check "clone: empty exp runs not null" "$(echo "$R" | jq -c '.runs')" "[]"

# --- Cross-feature: Deep copy isolation (modify clone tags, check original unchanged) ---
# Bulk-tag a run in cloned_exp, verify src_exp run is unaffected
CLONED_RUN1=$(curl -s "$BASE/api/v1/experiments/cloned_exp" | jq -r '.runs[0].id')
curl -s -X POST "$BASE/api/v1/experiments/cloned_exp/runs/bulk-tag" -d "{\"run_ids\":[\"$CLONED_RUN1\"],\"tags\":{\"modified\":\"yes\"}}" > /dev/null
SRC_RUN1_TAGS=$(curl -s "$BASE/api/v1/experiments/src_exp" | jq -r '.runs[0].tags.modified')
check "clone: deep copy isolation (source unmodified)" "$SRC_RUN1_TAGS" "null"

# --- Cross-feature: Clone then aggregate on cloned experiment ---
R=$(curl -s "$BASE/api/v1/experiments/cloned_exp/metrics/accuracy/aggregate?type=mean")
check "clone: aggregation on cloned works" "$(echo "$R" | jq '.value')" "85"

# ==============================================================
# Section 3: Model Version Filtering (17 tests)
# ==============================================================

# Create model with multiple versions in different stages
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"filter_mod","framework":"pytorch","description":"filter test","tags":["ml"]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/filter_mod/versions" -d '{"metrics":{"accuracy":70,"loss":60},"tags":["v1"],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/filter_mod/versions" -d '{"metrics":{"accuracy":80,"loss":50},"tags":["v2"],"model_config":{"model_type":"linear","weights":[2],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/filter_mod/versions" -d '{"metrics":{"accuracy":90,"loss":30},"tags":["v3"],"model_config":{"model_type":"linear","weights":[3],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/filter_mod/versions" -d '{"metrics":{"accuracy":85,"loss":40},"tags":["v4"],"model_config":{"model_type":"linear","weights":[4],"bias":0}}' > /dev/null

# Promote some versions
curl -s -X PUT "$BASE/api/v1/models/filter_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/filter_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/filter_mod/versions/2/promote" -d '{"stage":"production"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/filter_mod/versions/3/promote" -d '{"stage":"archived"}' > /dev/null

# List all versions (no filter)
R=$(curl -s "$BASE/api/v1/models/filter_mod/versions")
check "versions: all count" "$(echo "$R" | jq '.count')" "4"
check "versions: model name" "$(echo "$R" | jq -r '.model')" "filter_mod"
check "versions: sorted desc first" "$(echo "$R" | jq '.versions[0].number')" "4"
check "versions: sorted desc last" "$(echo "$R" | jq '.versions[3].number')" "1"

# Filter by stage
R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?stage=staging")
check "versions: staging count" "$(echo "$R" | jq '.count')" "1"
check "versions: staging version" "$(echo "$R" | jq '.versions[0].number')" "1"

R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?stage=development")
check "versions: development count" "$(echo "$R" | jq '.count')" "1"
check "versions: development version" "$(echo "$R" | jq '.versions[0].number')" "4"

R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?stage=production")
check "versions: production count" "$(echo "$R" | jq '.count')" "1"
check "versions: production version" "$(echo "$R" | jq '.versions[0].number')" "2"

# Filter by min_metric
R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?min_metric=accuracy:85")
check "versions: min_metric count" "$(echo "$R" | jq '.count')" "2"

# Combined filter (stage + metric simultaneously)
R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?stage=development&min_metric=accuracy:80")
check "versions: combined filter count" "$(echo "$R" | jq '.count')" "1"
check "versions: combined filter version" "$(echo "$R" | jq '.versions[0].number')" "4"

# Invalid min_metric format -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/filter_mod/versions?min_metric=invalid")
check "versions: invalid format 400" "$R" "400"

# --- Edge: Filter returns empty list, verify empty array not null ---
R=$(curl -s "$BASE/api/v1/models/filter_mod/versions?stage=production&min_metric=accuracy:999")
check "versions: empty filter result is array" "$(echo "$R" | jq -r '.versions | type')" "array"
check "versions: empty filter result count 0" "$(echo "$R" | jq '.count')" "0"
check "versions: empty filter result is []" "$(echo "$R" | jq -c '.versions')" "[]"

# ==============================================================
# Section 4: Model Lineage Tracking (22 tests)
# ==============================================================

# Create a model and versions for lineage testing
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"lineage_mod","framework":"tf","description":"lineage test","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/lineage_mod/versions" -d '{"metrics":{"acc":70},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/lineage_mod/versions" -d '{"metrics":{"acc":80},"tags":[],"model_config":{"model_type":"linear","weights":[2],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/lineage_mod/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[3],"bias":0}}' > /dev/null

# Promote version 1 through stages
curl -s -X PUT "$BASE/api/v1/models/lineage_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/lineage_mod/versions/1/promote" -d '{"stage":"production"}' > /dev/null

# Promote version 2 to production (should auto-demote v1 to staging)
curl -s -X PUT "$BASE/api/v1/models/lineage_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/lineage_mod/versions/2/promote" -d '{"stage":"production"}' > /dev/null

# Get lineage
R=$(curl -s "$BASE/api/v1/models/lineage_mod/lineage")
check "lineage: model name" "$(echo "$R" | jq -r '.model')" "lineage_mod"
check "lineage: version count" "$(echo "$R" | jq '.versions | length')" "3"

# Version 1 lineage - promoted dev->staging, staging->production, then demoted production->staging
V1=$(echo "$R" | jq '.versions[0]')
check "lineage: v1 number" "$(echo "$V1" | jq '.version')" "1"
check "lineage: v1 current stage" "$(echo "$V1" | jq -r '.current_stage')" "staging"
check "lineage: v1 promotions count" "$(echo "$V1" | jq '.promotions | length')" "3"
check "lineage: v1 first promotion from" "$(echo "$V1" | jq -r '.promotions[0].from_stage')" "development"
check "lineage: v1 first promotion to" "$(echo "$V1" | jq -r '.promotions[0].to_stage')" "staging"
check "lineage: v1 second promotion to" "$(echo "$V1" | jq -r '.promotions[1].to_stage')" "production"
check "lineage: v1 demotion from" "$(echo "$V1" | jq -r '.promotions[2].from_stage')" "production"
check "lineage: v1 demotion to" "$(echo "$V1" | jq -r '.promotions[2].to_stage')" "staging"
check "lineage: v1 demoted_by" "$(echo "$V1" | jq '.demoted_by')" "2"

# Version 2 lineage
V2=$(echo "$R" | jq '.versions[1]')
check "lineage: v2 current stage" "$(echo "$V2" | jq -r '.current_stage')" "production"
check "lineage: v2 promotions count" "$(echo "$V2" | jq '.promotions | length')" "2"

# Version 3 has no promotions
V3=$(echo "$R" | jq '.versions[2]')
check "lineage: v3 promotions empty" "$(echo "$V3" | jq '.promotions | length')" "0"
check "lineage: v3 no demoted_by" "$(echo "$V3" | jq 'has("demoted_by")')" "false"

# Lineage for nonexistent model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/no_such/lineage")
check "lineage: model 404" "$R" "404"

# --- Lineage record field precision: each promotion has exactly from_stage, to_stage, timestamp ---
check "lineage: v1 promo[0] has timestamp" "$(echo "$V1" | jq '.promotions[0] | has("timestamp")')" "true"
check "lineage: v1 promo[0] timestamp not empty" "$(echo "$V1" | jq -r '.promotions[0].timestamp' | grep -c 'T')" "1"
check "lineage: v1 promo[2] (demotion) has timestamp" "$(echo "$V1" | jq '.promotions[2] | has("timestamp")')" "true"

# --- Sequential multi-promotion lineage: v1->prod, v2->prod demotes v1, v3->prod demotes v2 ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"chain_mod","framework":"tf","description":"chain","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/chain_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/chain_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/chain_mod/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null

# v1 -> staging -> production
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/1/promote" -d '{"stage":"production"}' > /dev/null
# v2 -> staging -> production (demotes v1)
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/2/promote" -d '{"stage":"production"}' > /dev/null
# v3 -> staging -> production (demotes v2)
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/3/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/chain_mod/versions/3/promote" -d '{"stage":"production"}' > /dev/null

CL=$(curl -s "$BASE/api/v1/models/chain_mod/lineage")
CV1=$(echo "$CL" | jq '.versions[0]')
CV2=$(echo "$CL" | jq '.versions[1]')
CV3=$(echo "$CL" | jq '.versions[2]')
check "chain: v1 demoted_by is 2" "$(echo "$CV1" | jq '.demoted_by')" "2"
check "chain: v1 current_stage staging" "$(echo "$CV1" | jq -r '.current_stage')" "staging"
check "chain: v2 demoted_by is 3" "$(echo "$CV2" | jq '.demoted_by')" "3"
check "chain: v2 current_stage staging" "$(echo "$CV2" | jq -r '.current_stage')" "staging"
check "chain: v3 current_stage production" "$(echo "$CV3" | jq -r '.current_stage')" "production"
check "chain: v3 no demoted_by" "$(echo "$CV3" | jq 'has("demoted_by")')" "false"
# v2 should have 3 lineage entries: dev->staging, staging->prod, prod->staging(demotion)
check "chain: v2 promotions count 3" "$(echo "$CV2" | jq '.promotions | length')" "3"

# --- Cross-feature: Annotations preserved after demotion ---
# Annotate chain_mod v1 BEFORE it was demoted (it was already demoted above, add annotation now)
curl -s -X POST "$BASE/api/v1/models/chain_mod/versions/1/annotations" -d '{"key":"author","value":"alice"}' > /dev/null
# Verify annotation on the demoted version
ANNS=$(curl -s "$BASE/api/v1/models/chain_mod/versions/1/annotations")
check "chain: annotation preserved after demotion" "$(echo "$ANNS" | jq '.count')" "1"
check "chain: annotation key correct" "$(echo "$ANNS" | jq -r '.annotations[0].key')" "author"

# ==============================================================
# Section 5: Experiment Run Bulk Tagging (13 tests)
# ==============================================================

# Create experiment with runs for bulk tagging
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"bulk_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs" -d '{"parameters":{},"metrics":{"acc":80},"tags":{"env":"dev"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs" -d '{"parameters":{},"metrics":{"acc":85},"tags":{"env":"staging"}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs" -d '{"parameters":{},"metrics":{"acc":90},"tags":{"env":"prod"}}' > /dev/null

# Get run IDs
RUNS=$(curl -s "$BASE/api/v1/experiments/bulk_exp")
RUN1=$(echo "$RUNS" | jq -r '.runs[0].id')
RUN2=$(echo "$RUNS" | jq -r '.runs[1].id')
RUN3=$(echo "$RUNS" | jq -r '.runs[2].id')

# Bulk tag two runs
R=$(curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs/bulk-tag" -d "{\"run_ids\":[\"$RUN1\",\"$RUN2\"],\"tags\":{\"approved\":\"true\",\"reviewer\":\"alice\"}}")
check "bulk-tag: updated count" "$(echo "$R" | jq '.updated')" "2"
check "bulk-tag: not_found empty" "$(echo "$R" | jq '.not_found | length')" "0"
check "bulk-tag: tags_applied" "$(echo "$R" | jq -r '.tags_applied.approved')" "true"

# Verify tags were applied
R=$(curl -s "$BASE/api/v1/experiments/bulk_exp")
check "bulk-tag: run1 has new tag" "$(echo "$R" | jq -r --arg id "$RUN1" '.runs[] | select(.id==$id) | .tags.approved')" "true"
check "bulk-tag: run1 kept old tag" "$(echo "$R" | jq -r --arg id "$RUN1" '.runs[] | select(.id==$id) | .tags.env')" "dev"
check "bulk-tag: run3 no new tag" "$(echo "$R" | jq -r --arg id "$RUN3" '.runs[] | select(.id==$id) | .tags.approved')" "null"

# Bulk tag with nonexistent run IDs
R=$(curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs/bulk-tag" -d "{\"run_ids\":[\"$RUN3\",\"run_999\"],\"tags\":{\"flag\":\"yes\"}}")
check "bulk-tag: partial not_found" "$(echo "$R" | jq '.not_found | length')" "1"
check "bulk-tag: partial updated" "$(echo "$R" | jq '.updated')" "1"

# Nonexistent experiment -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/no_such/runs/bulk-tag" -d '{"run_ids":["x"],"tags":{"a":"b"}}')
check "bulk-tag: exp 404" "$R" "404"

# Empty run_ids -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/experiments/bulk_exp/runs/bulk-tag" -d '{"run_ids":[],"tags":{"a":"b"}}')
check "bulk-tag: empty run_ids 400" "$R" "400"

# --- Edge: ALL run_ids not found ---
R=$(curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs/bulk-tag" -d '{"run_ids":["fake_1","fake_2","fake_3"],"tags":{"x":"y"}}')
check "bulk-tag: all not_found count" "$(echo "$R" | jq '.not_found | length')" "3"
check "bulk-tag: all not_found updated 0" "$(echo "$R" | jq '.updated')" "0"
# not_found should be an array, not null
check "bulk-tag: not_found is array type" "$(echo "$R" | jq -r '.not_found | type')" "array"

# ==============================================================
# Section 6: Pipeline Validate Empty Step Names (5 tests)
# ==============================================================

# Empty step name should be invalid
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"empty_name","steps":[
    {"name":"","type":"transform","config":{"mode":"scale","factor":2}}
  ]},
  "input": {"data":[1,2,3]}
}')
check "validate empty name: invalid" "$(echo "$R" | jq '.valid')" "false"
check_contains "validate empty name: error msg" "$(echo "$R" | jq -r '.errors[0]')" "empty name"
check "validate empty name: empty exec order" "$(echo "$R" | jq '.execution_order | length')" "0"

# Multiple empty names
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"multi_empty","steps":[
    {"name":"","type":"transform","config":{}},
    {"name":"ok","type":"filter","config":{}},
    {"name":"","type":"aggregate","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "validate multi empty: invalid" "$(echo "$R" | jq '.valid')" "false"
ERRS=$(echo "$R" | jq '.errors | length')
check "validate multi empty: 2 errors" "$([ "$ERRS" -ge 2 ] && echo "yes" || echo "no")" "yes"

# ==============================================================
# Section 7: Batch Inference Strategy Echo (8 tests)
# ==============================================================

# Set up model for batch test
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"batch_mod","framework":"tf","description":"batch","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/batch_mod/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[1.0],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"batch_mod","version_num":1}' > /dev/null

# Batch with default strategy
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [{"model_name":"batch_mod","input":[5.0]}]
}')
check "batch default strategy echo" "$(echo "$R" | jq -r '.strategy')" "independent"

# Batch with explicit independent
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [{"model_name":"batch_mod","input":[5.0]}],
  "strategy": "independent"
}')
check "batch explicit independent" "$(echo "$R" | jq -r '.strategy')" "independent"

# Batch with stop_on_error
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [
    {"model_name":"no_such","input":[1.0]},
    {"model_name":"batch_mod","input":[5.0]}
  ],
  "strategy": "stop_on_error"
}')
check "batch stop_on_error echo" "$(echo "$R" | jq -r '.strategy')" "stop_on_error"
check "batch stop_on_error: skipped" "$(echo "$R" | jq '.summary.skipped')" "1"

# --- Cross-feature: Batch with skip increments stats for non-skipped ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [
    {"model_name":"no_such","input":[1.0]},
    {"model_name":"batch_mod","input":[3.0]},
    {"model_name":"batch_mod","input":[7.0]}
  ],
  "strategy": "stop_on_error"
}')
# stop_on_error: first fails, rest are skipped. Only the first (fail) should be recorded
STATS=$(curl -s "$BASE/api/v1/serving/stats")
check "batch skip stats: failed recorded" "$(echo "$STATS" | jq '.failed')" "1"
# skipped items should NOT be counted in stats
check "batch skip stats: total is 1 (only the failed)" "$(echo "$STATS" | jq '.total_requests')" "1"
check "batch skip stats: successful 0" "$(echo "$STATS" | jq '.successful')" "0"

# batch with all success (independent strategy)
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/serving/batch" -d '{
  "requests": [
    {"model_name":"batch_mod","input":[2.0]},
    {"model_name":"batch_mod","input":[4.0]}
  ],
  "strategy": "independent"
}' > /dev/null
STATS=$(curl -s "$BASE/api/v1/serving/stats")
check "batch all success stats: total 2" "$(echo "$STATS" | jq '.total_requests')" "2"

# ==============================================================
# Section 8: Serving Stats Zero-Division + Success Rate (14 tests)
# ==============================================================

# Reset stats for clean test
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null

# Generate only failures (infer on unloaded model)
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"nonexistent_model_xyz","input":[1.0]}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"nonexistent_model_xyz","input":[2.0]}' > /dev/null

R=$(curl -s "$BASE/api/v1/serving/stats")
check "stats: global avg_latency zero when no success" "$(echo "$R" | jq '.avg_latency_ms')" "0"
check "stats: global failed" "$(echo "$R" | jq '.failed')" "2"
check "stats: global successful" "$(echo "$R" | jq '.successful')" "0"

# Check per-model stats for the failed model
MODEL_STATS=$(echo "$R" | jq '.models.nonexistent_model_xyz')
check "stats: model avg_latency zero" "$(echo "$MODEL_STATS" | jq '.avg_latency_ms')" "0"
check "stats: model success_rate zero" "$(echo "$MODEL_STATS" | jq '.success_rate')" "0"
check "stats: model failed" "$(echo "$MODEL_STATS" | jq '.failed')" "2"

# Now do a success and check mixed stats
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[3.0]}' > /dev/null

R=$(curl -s "$BASE/api/v1/serving/stats")
check "stats: global successful after mixed" "$(echo "$R" | jq '.successful')" "1"
check "stats: global total after mixed" "$(echo "$R" | jq '.total_requests')" "3"

# batch_mod should have 100% success rate
BATCH_STATS=$(echo "$R" | jq '.models.batch_mod')
check "stats: batch_mod success_rate" "$(echo "$BATCH_STATS" | jq '.success_rate')" "1"

# nonexistent_model_xyz should have 0% success rate
NONEX_STATS=$(echo "$R" | jq '.models.nonexistent_model_xyz')
check "stats: nonex success_rate" "$(echo "$NONEX_STATS" | jq '.success_rate')" "0"

# --- Precision: Multiple successes, verify avg_latency_ms is non-negative number ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[1.0]}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[2.0]}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[3.0]}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/stats")
# avg_latency_ms must be a number >= 0 (not NaN, not null)
AVG_LAT=$(echo "$R" | jq '.avg_latency_ms >= 0')
check "stats: avg_latency is non-negative number" "$AVG_LAT" "true"
check "stats: 3 successes total" "$(echo "$R" | jq '.successful')" "3"

# ==============================================================
# Section 9: Pipeline Step Retry (13 tests)
# ==============================================================

# Test retry on a step that fails due to invalid config
# A transform step with an invalid mode will fail — retry should exhaust and still fail
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"retry_fail","steps":[
    {"name":"bad_step","type":"transform","config":{"mode":"nonexistent_mode"},"retry":2}
  ]},
  "input": {"data":[1,2,3]}
}')
check "retry: failed step status" "$(echo "$R" | jq -r '.steps[0].status')" "failed"
check "retry: retries recorded on failure" "$(echo "$R" | jq '.steps[0].retries')" "2"
check "retry: pipeline status failed" "$(echo "$R" | jq -r '.status')" "failed"

# Test retry=0 (no retry, normal behavior)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"no_retry","steps":[
    {"name":"bad_step2","type":"transform","config":{"mode":"nonexistent_mode"},"retry":0}
  ]},
  "input": {"data":[1,2,3]}
}')
check "retry: zero retry retries field is 0" "$(echo "$R" | jq '.steps[0].retries')" "0"

# Test that a successful step with retry shows retries=0
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"retry_ok","steps":[
    {"name":"ok_step","type":"transform","config":{"mode":"scale","factor":2},"retry":3}
  ]},
  "input": {"data":[1,2,3]}
}')
check "retry: success retries is 0" "$(echo "$R" | jq '.steps[0].retries')" "0"
check "retry: success output correct" "$(echo "$R" | jq -c '.steps[0].output.data')" "[2,4,6]"

# Test retry with a filter that removes all data, then aggregate fails on empty
# filter gt:1000 removes everything, then aggregate on empty should fail with retry
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"retry_chain","steps":[
    {"name":"filter_all","type":"filter","config":{"mode":"gt","threshold":1000}},
    {"name":"agg_fail","type":"aggregate","config":{"operation":"sum"},"dependencies":["filter_all"],"retry":1}
  ]},
  "input": {"data":[1,2,3]}
}')
check "retry: chain filter step ok" "$(echo "$R" | jq -r '.steps[0].status')" "success"
# Aggregate on empty data fails
check "retry: chain agg fails" "$(echo "$R" | jq -r '.steps[1].status')" "failed"
check "retry: chain agg retries" "$(echo "$R" | jq '.steps[1].retries')" "1"

# Verify retry field appears in step result JSON
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"retry_visible","steps":[
    {"name":"fail_vis","type":"transform","config":{"mode":"invalid_xyz"},"retry":1}
  ]},
  "input": {"data":[1]}
}')
check "retry: visible in response" "$(echo "$R" | jq 'has("steps") and (.steps[0] | has("retries"))')" "true"

# --- Precision: retry=0 on successful step, retries field is exactly 0 (not absent) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"retry_zero_ok","steps":[
    {"name":"good_step","type":"transform","config":{"mode":"scale","factor":3}}
  ]},
  "input": {"data":[10]}
}')
check "retry: no retry config still has retries field" "$(echo "$R" | jq '.steps[0] | has("retries")')" "true"
check "retry: no retry config retries is 0" "$(echo "$R" | jq '.steps[0].retries')" "0"
check "retry: no retry config output" "$(echo "$R" | jq -c '.steps[0].output.data')" "[30]"

# ==============================================================
# Section 10: Pipeline Step Timeout + Sleep Step (12 tests)
# ==============================================================

# Test sleep step basic functionality (short sleep, no timeout)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"sleep_basic","steps":[
    {"name":"nap","type":"sleep","config":{"duration_ms":10}}
  ]},
  "input": {"data":[1,2,3]}
}')
check "sleep: basic status success" "$(echo "$R" | jq -r '.steps[0].status')" "success"
check "sleep: passthrough data" "$(echo "$R" | jq -c '.steps[0].output.data')" "[1,2,3]"
check "sleep: pipeline success" "$(echo "$R" | jq -r '.status')" "success"

# Test sleep step missing duration_ms -> fails
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"sleep_noconfig","steps":[
    {"name":"nap_bad","type":"sleep","config":{}}
  ]},
  "input": {"data":[1]}
}')
check "sleep: missing config fails" "$(echo "$R" | jq -r '.steps[0].status')" "failed"
check "sleep: missing config has error" "$(echo "$R" | jq '.steps[0] | has("error")')" "true"

# Test timeout on a sleep step that takes too long
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"timeout_test","steps":[
    {"name":"long_nap","type":"sleep","config":{"duration_ms":3000},"timeout_ms":50}
  ]},
  "input": {"data":[1,2,3]}
}')
check "timeout: timed out status" "$(echo "$R" | jq -r '.steps[0].status')" "timed_out"
check_contains "timeout: error message" "$(echo "$R" | jq -r '.steps[0].error')" "timed out"
check "timeout: pipeline failed" "$(echo "$R" | jq -r '.status')" "failed"

# Test timeout with a fast step (should not time out)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"timeout_ok","steps":[
    {"name":"quick","type":"transform","config":{"mode":"scale","factor":5},"timeout_ms":5000}
  ]},
  "input": {"data":[2]}
}')
check "timeout: fast step succeeds" "$(echo "$R" | jq -r '.steps[0].status')" "success"
check "timeout: fast step output" "$(echo "$R" | jq -c '.steps[0].output.data')" "[10]"

# Test timeout=0 means no timeout (normal execution)
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"no_timeout","steps":[
    {"name":"normal","type":"sleep","config":{"duration_ms":10},"timeout_ms":0}
  ]},
  "input": {"data":[7]}
}')
check "timeout: zero means no limit" "$(echo "$R" | jq -r '.steps[0].status')" "success"

# Test sleep step validates in pipeline validation
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"sleep_validate","steps":[
    {"name":"nap","type":"sleep","config":{"duration_ms":10}}
  ]},
  "input": {"data":[1]}
}')
check "sleep: validates as known type" "$(echo "$R" | jq '.valid')" "true"

# ==============================================================
# Section 11: Model Dependency Graph (15 tests)
# ==============================================================

# Create models for dependency testing
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_a","framework":"tf","description":"dep a","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_b","framework":"tf","description":"dep b","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_c","framework":"tf","description":"dep c","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"dep_d","framework":"tf","description":"dep d","tags":[]}' > /dev/null

# Add dep_a depends on dep_b
R=$(curl -s -X POST "$BASE/api/v1/models/dep_a/dependencies" -d '{"depends_on":["dep_b"]}')
check "deps: add dep_b to dep_a" "$(echo "$R" | jq -r '.model')" "dep_a"
check_contains "deps: dep_b in list" "$(echo "$R" | jq -c '.dependencies')" "dep_b"

# Add dep_b depends on dep_c (transitive: dep_a -> dep_b -> dep_c)
R=$(curl -s -X POST "$BASE/api/v1/models/dep_b/dependencies" -d '{"depends_on":["dep_c"]}')
check "deps: add dep_c to dep_b" "$(echo "$R" | jq -r '.model')" "dep_b"

# Get dep_a dependencies — should show transitive dep_c
R=$(curl -s "$BASE/api/v1/models/dep_a/dependencies")
check "deps: direct is dep_b" "$(echo "$R" | jq -c '.direct')" '["dep_b"]'
# Transitive should include both dep_b and dep_c
TRANS_COUNT=$(echo "$R" | jq '.transitive | length')
check "deps: transitive count 2" "$TRANS_COUNT" "2"
check_contains "deps: transitive has dep_c" "$(echo "$R" | jq -c '.transitive')" "dep_c"
check_contains "deps: transitive has dep_b" "$(echo "$R" | jq -c '.transitive')" "dep_b"

# Test self-dependency -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/dep_a/dependencies" -d '{"depends_on":["dep_a"]}')
check "deps: self-dep 400" "$R" "400"

# Test circular dependency -> 400 (dep_c cannot depend on dep_a since dep_a -> dep_b -> dep_c)
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/dep_c/dependencies" -d '{"depends_on":["dep_a"]}')
check "deps: circular 400" "$R" "400"

# Test dep on nonexistent model -> 400
R=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/api/v1/models/dep_a/dependencies" -d '{"depends_on":["no_such_model"]}')
check "deps: nonexistent dep 400" "$R" "400"

# Test nonexistent model -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/models/no_such/dependencies")
check "deps: nonexistent model 404" "$R" "404"

# Remove dependency
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE/api/v1/models/dep_a/dependencies/dep_b")
check "deps: remove returns 200" "$R" "200"

# Verify removal
R=$(curl -s "$BASE/api/v1/models/dep_a/dependencies")
check "deps: after removal direct empty" "$(echo "$R" | jq -c '.direct')" "[]"
check "deps: after removal transitive empty" "$(echo "$R" | jq -c '.transitive')" "[]"

# Remove nonexistent dep -> 404
R=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE/api/v1/models/dep_a/dependencies/dep_b")
check "deps: remove nonexistent dep 404" "$R" "404"

# Idempotent add: add dep_d twice
curl -s -X POST "$BASE/api/v1/models/dep_d/dependencies" -d '{"depends_on":["dep_c"]}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/models/dep_d/dependencies" -d '{"depends_on":["dep_c"]}')
check "deps: idempotent add count 1" "$(echo "$R" | jq '.dependencies | length')" "1"

# ==============================================================
# Section 12: Experiment Comparison Single-Experiment (8 tests)
# ==============================================================

# Create experiment with runs for comparison
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"single_exp"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/single_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/single_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/single_exp/runs" -d '{"parameters":{},"metrics":{"accuracy":70},"tags":{}}' > /dev/null

# Single experiment comparison
R=$(curl -s "$BASE/api/v1/experiments/compare?experiments=single_exp&metric=accuracy")
check "single compare: best is single_exp" "$(echo "$R" | jq -r '.best')" "single_exp"
check "single compare: spread is 0" "$(echo "$R" | jq '.summary.spread')" "0"
check "single compare: experiment_count is 1" "$(echo "$R" | jq '.summary.experiment_count')" "1"
check "single compare: total_runs is 3" "$(echo "$R" | jq '.summary.total_runs')" "3"
check "single compare: experiments array has 1" "$(echo "$R" | jq '.experiments | length')" "1"
check "single compare: mean is 80" "$(echo "$R" | jq '.experiments[0].mean')" "80"

# 0 experiments still returns 400
R=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/v1/experiments/compare?experiments=&metric=accuracy")
check "single compare: empty experiments 400" "$R" "400"

# 2 experiments still works (regression)
R=$(curl -s "$BASE/api/v1/experiments/compare?experiments=single_exp,src_exp&metric=accuracy")
check "single compare: two still works" "$(echo "$R" | jq '.summary.experiment_count')" "2"

# ==============================================================
# Section 13: Regression Tests (Round 4 Features) (14 tests)
# ==============================================================

# --- Experiment Comparison (R4) with 2 experiments ---
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"reg_a"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_a/runs" -d '{"parameters":{},"metrics":{"accuracy":80},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_a/runs" -d '{"parameters":{},"metrics":{"accuracy":90},"tags":{}}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments" -d '{"name":"reg_b"}' > /dev/null
curl -s -X POST "$BASE/api/v1/experiments/reg_b/runs" -d '{"parameters":{},"metrics":{"accuracy":60},"tags":{}}' > /dev/null

R=$(curl -s "$BASE/api/v1/experiments/compare?experiments=reg_a,reg_b&metric=accuracy")
check "R4 regression: compare best" "$(echo "$R" | jq -r '.best')" "reg_a"
check "R4 regression: compare exp count" "$(echo "$R" | jq '.summary.experiment_count')" "2"

# --- Model Annotations (R4) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"ann_reg","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/ann_reg/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
R=$(curl -s -X POST "$BASE/api/v1/models/ann_reg/versions/1/annotations" -d '{"key":"status","value":"ok"}')
check "R4 regression: annotation key" "$(echo "$R" | jq -r '.key')" "status"

R=$(curl -s "$BASE/api/v1/models/ann_reg/versions/1/annotations")
check "R4 regression: annotation count" "$(echo "$R" | jq '.count')" "1"

# --- Pipeline Validation (R4 + valid pipeline) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/validate" -d '{
  "pipeline": {"name":"reg","steps":[
    {"name":"s1","type":"transform","config":{"mode":"scale","factor":2}}
  ]},
  "input": {"data":[1]}
}')
check "R4 regression: validate valid" "$(echo "$R" | jq '.valid')" "true"

# --- Serving Stats (R4) ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[3.0]}' > /dev/null
R=$(curl -s "$BASE/api/v1/serving/stats")
check "R4 regression: stats total" "$(echo "$R" | jq '.total_requests')" "1"
check "R4 regression: stats successful" "$(echo "$R" | jq '.successful')" "1"

# --- Normalize [-1,1] (R3) ---
R=$(curl -s -X POST "$BASE/api/v1/pipelines/execute" -d '{
  "pipeline": {"name":"norm","steps":[{"name":"s1","type":"transform","config":{"mode":"normalize"}}]},
  "input": {"data":[10,20,30,40,50]}
}')
NORM_DATA=$(echo "$R" | jq -c '[.steps[0].output.data[] | . * 10 | round / 10]')
check "R3 regression: normalize [-1,1]" "$NORM_DATA" "[-1,-0.5,0,0.5,1]"

# --- Production demotion to staging (R3) ---
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"demote_reg","framework":"tf","description":"","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_reg/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/demote_reg/versions" -d '{"metrics":{},"tags":[],"model_config":{"model_type":"linear","weights":[1],"bias":0}}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_reg/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_reg/versions/1/promote" -d '{"stage":"production"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_reg/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/demote_reg/versions/2/promote" -d '{"stage":"production"}' > /dev/null
R=$(curl -s "$BASE/api/v1/models/demote_reg/versions/1")
check "R3 regression: demotion to staging" "$(echo "$R" | jq -r '.stage')" "staging"

# --- Serving version is int (R1) ---
R=$(curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"batch_mod","input":[2.0]}')
check "R1 regression: version is int" "$(echo "$R" | jq '.version')" "1"
check "R1 regression: prediction" "$(echo "$R" | jq '.predictions[0]')" "2"

# --- Stage summary in model detail (R3) ---
R=$(curl -s "$BASE/api/v1/models/filter_mod")
check "R3 regression: stage_summary exists" "$(echo "$R" | jq 'has("stage_summary")')" "true"
check "R3 regression: stage_summary production" "$(echo "$R" | jq '.stage_summary.production')" "1"

# --- Cloned experiment aggregation works ---
R=$(curl -s "$BASE/api/v1/experiments/cloned_exp/metrics/accuracy/aggregate?type=mean")
check "clone regression: aggregation works" "$(echo "$R" | jq '.value')" "85"

# ==============================================================
# Section 14: Cross-Feature Interaction Tests (12 tests)
# ==============================================================

# --- Load model, infer, then check lineage + stats together ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
curl -s -X POST "$BASE/api/v1/models" -d '{"name":"xf_mod","framework":"tf","description":"cross-feature","tags":[]}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/xf_mod/versions" -d '{"metrics":{"acc":70},"tags":[],"model_config":{"model_type":"linear","weights":[2.0],"bias":1.0}}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/xf_mod/versions" -d '{"metrics":{"acc":90},"tags":[],"model_config":{"model_type":"linear","weights":[3.0],"bias":0}}' > /dev/null

# Promote v1 -> staging -> production
curl -s -X PUT "$BASE/api/v1/models/xf_mod/versions/1/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/xf_mod/versions/1/promote" -d '{"stage":"production"}' > /dev/null

# Load and infer on v1
curl -s -X POST "$BASE/api/v1/serving/load" -d '{"model_name":"xf_mod","version_num":1}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"xf_mod","input":[5.0]}' > /dev/null
curl -s -X POST "$BASE/api/v1/serving/infer" -d '{"model_name":"xf_mod","input":[10.0]}' > /dev/null

# Now promote v2 to production (demotes v1)
curl -s -X PUT "$BASE/api/v1/models/xf_mod/versions/2/promote" -d '{"stage":"staging"}' > /dev/null
curl -s -X PUT "$BASE/api/v1/models/xf_mod/versions/2/promote" -d '{"stage":"production"}' > /dev/null

# Check lineage after promotion chain
XF_LIN=$(curl -s "$BASE/api/v1/models/xf_mod/lineage")
check "xf: v1 was demoted" "$(echo "$XF_LIN" | jq -r '.versions[0].current_stage')" "staging"
check "xf: v1 demoted_by v2" "$(echo "$XF_LIN" | jq '.versions[0].demoted_by')" "2"
check "xf: v2 is production" "$(echo "$XF_LIN" | jq -r '.versions[1].current_stage')" "production"

# Check stats were tracked during infers (before demotion)
XF_STATS=$(curl -s "$BASE/api/v1/serving/stats")
check "xf: stats 2 successes" "$(echo "$XF_STATS" | jq '.successful')" "2"
check "xf: xf_mod model stats" "$(echo "$XF_STATS" | jq '.models.xf_mod.successful')" "2"
check "xf: xf_mod success_rate 1" "$(echo "$XF_STATS" | jq '.models.xf_mod.success_rate')" "1"

# --- Version filter on model with lineage changes ---
VF=$(curl -s "$BASE/api/v1/models/xf_mod/versions?stage=staging")
check "xf: filter staging after demotion count" "$(echo "$VF" | jq '.count')" "1"
check "xf: filter staging version is 1" "$(echo "$VF" | jq '.versions[0].number')" "1"

VF=$(curl -s "$BASE/api/v1/models/xf_mod/versions?stage=production")
check "xf: filter production version is 2" "$(echo "$VF" | jq '.versions[0].number')" "2"

# --- Annotations on multiple versions, verify sorted by key ---
curl -s -X POST "$BASE/api/v1/models/xf_mod/versions/1/annotations" -d '{"key":"zebra","value":"z"}' > /dev/null
curl -s -X POST "$BASE/api/v1/models/xf_mod/versions/1/annotations" -d '{"key":"alpha","value":"a"}' > /dev/null
ANNS=$(curl -s "$BASE/api/v1/models/xf_mod/versions/1/annotations")
check "xf: annotations sorted by key (first)" "$(echo "$ANNS" | jq -r '.annotations[0].key')" "alpha"
check "xf: annotations sorted by key (second)" "$(echo "$ANNS" | jq -r '.annotations[1].key')" "zebra"

# ==============================================================
# Section 15: Response Format Precision Tests (8 tests)
# ==============================================================

# --- Lineage promotions[] is array type even when empty ---
LIN_V3=$(curl -s "$BASE/api/v1/models/lineage_mod/lineage" | jq '.versions[2]')
check "format: empty promotions is array" "$(echo "$LIN_V3" | jq -r '.promotions | type')" "array"

# --- Lineage: versions sorted ascending (first < last) ---
LIN=$(curl -s "$BASE/api/v1/models/lineage_mod/lineage")
FIRST_V=$(echo "$LIN" | jq '.versions[0].version')
LAST_V=$(echo "$LIN" | jq '.versions[2].version')
check "format: lineage versions ascending" "$([ "$FIRST_V" -lt "$LAST_V" ] && echo "asc" || echo "not_asc")" "asc"

# --- Version filter: sorted descending (first > last) ---
ALL_V=$(curl -s "$BASE/api/v1/models/filter_mod/versions")
FIRST_VN=$(echo "$ALL_V" | jq '.versions[0].number')
LAST_VN=$(echo "$ALL_V" | jq '.versions[3].number')
check "format: version filter sorted desc" "$([ "$FIRST_VN" -gt "$LAST_VN" ] && echo "desc" || echo "not_desc")" "desc"

# --- Bulk-tag not_found is [] (empty JSON array literal) when all found ---
R=$(curl -s -X POST "$BASE/api/v1/experiments/bulk_exp/runs/bulk-tag" -d "{\"run_ids\":[\"$RUN1\"],\"tags\":{\"final\":\"yes\"}}")
check "format: not_found is empty array" "$(echo "$R" | jq -c '.not_found')" "[]"

# --- Stats models map exists even with no requests ---
curl -s -X POST "$BASE/api/v1/serving/stats/reset" > /dev/null
R=$(curl -s "$BASE/api/v1/serving/stats")
check "format: models is object after reset" "$(echo "$R" | jq -r '.models | type')" "object"
check "format: total_requests 0 after reset" "$(echo "$R" | jq '.total_requests')" "0"
check "format: avg_latency_ms 0 after reset" "$(echo "$R" | jq '.avg_latency_ms')" "0"

# --- Lineage: each promotion record has exactly 3 fields ---
PROMO_KEYS=$(curl -s "$BASE/api/v1/models/lineage_mod/lineage" | jq '[.versions[0].promotions[0] | keys[]] | length')
check "format: promotion record has 3 fields" "$PROMO_KEYS" "3"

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
