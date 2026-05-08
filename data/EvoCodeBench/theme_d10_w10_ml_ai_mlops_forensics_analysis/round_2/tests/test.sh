#!/bin/bash
# test.sh for Round 2 - mlforge ML Model Forensics Engine
# Cumulative: all round 1 tests + round 2 threshold tests
# Do NOT use set -e; run all tests and summarize at the end.

PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    if [ "$1" = "0" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $2"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $2 -- $3"
    fi
}

EVIDENCE=/tmp/test_evidence
mkdir -p /logs/verifier

########################################
# Setup: create fixtures and build
########################################
echo "=== Creating test fixtures ==="
python3 /tests/create_fixtures.py "$EVIDENCE"
check $? "create_fixtures" "fixture generation failed"

echo "=== Building mlforge ==="
cd /app && go build -o mlforge ./cmd/mlforge 2>&1
check $? "build" "go build failed"

if [ ! -f /app/mlforge ]; then
    echo "FATAL: mlforge binary not found, cannot continue tests"
    echo "0" > /logs/verifier/reward.txt
    exit 0
fi

########################################
# Test: ingest command
########################################
echo "=== Testing ingest ==="
INGEST=$(/app/mlforge ingest "$EVIDENCE" 2>&1)

val=$(echo "$INGEST" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "ingest: status ok" "got $val"

val=$(echo "$INGEST" | jq '.totals.checkpoints')
check $([ "$val" = "3" ] && echo 0 || echo 1) "ingest: 3 checkpoints" "got $val"

val=$(echo "$INGEST" | jq '.totals.log_shards')
check $([ "$val" = "3" ] && echo 0 || echo 1) "ingest: 3 log shards" "got $val"

val=$(echo "$INGEST" | jq '.totals.configs')
check $([ "$val" = "1" ] && echo 0 || echo 1) "ingest: 1 config" "got $val"

# Check checkpoint details
val=$(echo "$INGEST" | jq -r '.artifacts.checkpoints[0].provenance.framework')
check $([ "$val" = "PyTorch" ] && echo 0 || echo 1) "ingest: framework is PyTorch" "got $val"

val=$(echo "$INGEST" | jq '.artifacts.checkpoints | length')
check $([ "$val" = "3" ] && echo 0 || echo 1) "ingest: checkpoint array length 3" "got $val"

# Check file_hash is non-empty hex
val=$(echo "$INGEST" | jq -r '.artifacts.checkpoints[0].file_hash' | wc -c)
check $([ "$val" -gt "60" ] && echo 0 || echo 1) "ingest: file_hash is 64-char hex" "length $val"

########################################
# Test: timeline command
########################################
echo "=== Testing timeline ==="
TIMELINE=$(/app/mlforge timeline "$EVIDENCE" 2>&1)

val=$(echo "$TIMELINE" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "timeline: status ok" "got $val"

# Should have entries from all shards merged
val=$(echo "$TIMELINE" | jq '.total_entries')
check $([ "$val" -gt "200" ] && echo 0 || echo 1) "timeline: >200 entries" "got $val"

val=$(echo "$TIMELINE" | jq '.total_epochs')
check $([ "$val" = "2" ] && echo 0 || echo 1) "timeline: 2 epochs (0 and 1)" "got $val"

# Conflicts should exist (epoch 0 steps 80-99 between shard_001 and shard_002)
val=$(echo "$TIMELINE" | jq '.conflicts_resolved')
check $([ "$val" -gt "0" ] && echo 0 || echo 1) "timeline: conflicts resolved > 0" "got $val"

# Gap should exist (epoch 1, step 80 to 200)
val=$(echo "$TIMELINE" | jq '.gaps | length')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "timeline: at least 1 gap" "got $val"

gap_epoch=$(echo "$TIMELINE" | jq '.gaps[0].epoch')
check $([ "$gap_epoch" = "1" ] && echo 0 || echo 1) "timeline: gap in epoch 1" "got epoch $gap_epoch"

gap_steps=$(echo "$TIMELINE" | jq '.gaps[0].gap_steps')
check $([ "$gap_steps" -gt "50" ] && echo 0 || echo 1) "timeline: gap > 50 steps (R2 threshold)" "got $gap_steps"

# Check entries are sorted by (epoch, step)
first_epoch=$(echo "$TIMELINE" | jq '.entries[0].epoch')
first_step=$(echo "$TIMELINE" | jq '.entries[0].step')
check $([ "$first_epoch" = "0" ] && [ "$first_step" = "0" ] && echo 0 || echo 1) \
    "timeline: first entry is epoch 0 step 0" "got epoch=$first_epoch step=$first_step"

# Check a conflict entry has sources from multiple shards
conflict_entry=$(echo "$TIMELINE" | jq '[.entries[] | select(.epoch==0 and .step==85 and .conflict==true)] | length')
check $([ "$conflict_entry" -ge "1" ] && echo 0 || echo 1) "timeline: step 85 is conflict" "got $conflict_entry"

########################################
# R2 NEW: verify gap threshold change (>50 instead of >100)
########################################
echo "=== R2: Testing gap threshold ==="
# The gap between step 80 and 200 in epoch 1 is 120 steps, which is >50 (new threshold)
gap_steps_val=$(echo "$TIMELINE" | jq '[.gaps[] | select(.epoch==1)] | .[0].gap_steps')
check $([ "$gap_steps_val" -gt "50" ] && echo 0 || echo 1) \
    "R2: gap in epoch 1 still detected with new threshold (>50)" "got $gap_steps_val"

########################################
# Test: verify command
########################################
echo "=== Testing verify ==="
VERIFY=$(/app/mlforge verify "$EVIDENCE" 2>&1)

val=$(echo "$VERIFY" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "verify: status ok" "got $val"

val=$(echo "$VERIFY" | jq '.summary.total')
check $([ "$val" = "3" ] && echo 0 || echo 1) "verify: 3 total checkpoints" "got $val"

val=$(echo "$VERIFY" | jq '.summary.invalid')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "verify: at least 1 invalid" "got $val"

# model_epoch3.mlck should be invalid
invalid_file=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.valid==false)] | .[0].file')
check $([ "$invalid_file" = "model_epoch3.mlck" ] && echo 0 || echo 1) \
    "verify: model_epoch3 is invalid" "got $invalid_file"

# Check tensor checksum issue
issue=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch3.mlck")] | .[0].issues[0]')
check $(echo "$issue" | grep -q "tensor_checksum_mismatch" && echo 0 || echo 1) \
    "verify: tensor checksum mismatch detected" "got $issue"

# model_epoch1.mlck should be valid
valid1=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch1.mlck")] | .[0].valid')
check $([ "$valid1" = "true" ] && echo 0 || echo 1) "verify: model_epoch1 is valid" "got $valid1"

valid2=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch2.mlck")] | .[0].valid')
check $([ "$valid2" = "true" ] && echo 0 || echo 1) "verify: model_epoch2 is valid" "got $valid2"

########################################
# Test: detect command
########################################
echo "=== Testing detect ==="
DETECT=$(/app/mlforge detect "$EVIDENCE" 2>&1)

val=$(echo "$DETECT" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "detect: status ok" "got $val"

val=$(echo "$DETECT" | jq '.summary.total')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "detect: at least 2 anomalies" "got $val"

# Check gradient spike detected
gs=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | length')
check $([ "$gs" -ge "1" ] && echo 0 || echo 1) "detect: gradient spike found" "got $gs"

# Check tensor checksum mismatch detected
tcm=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | length')
check $([ "$tcm" -ge "1" ] && echo 0 || echo 1) "detect: tensor checksum mismatch found" "got $tcm"

# Check tensor_checksum_mismatch severity is critical
sev=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].severity')
check $([ "$sev" = "critical" ] && echo 0 || echo 1) "detect: tensor mismatch severity is critical" "got $sev"

# Check training gap detected
tg=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="training_gap")] | length')
check $([ "$tg" -ge "1" ] && echo 0 || echo 1) "detect: training gap found" "got $tg"

# Anomalies sorted by severity (critical first)
first_sev=$(echo "$DETECT" | jq -r '.anomalies[0].severity')
check $([ "$first_sev" = "critical" ] && echo 0 || echo 1) \
    "detect: first anomaly is critical" "got $first_sev"

# Check by_type summary
byt=$(echo "$DETECT" | jq '.summary.by_type | keys | length')
check $([ "$byt" -ge "2" ] && echo 0 || echo 1) "detect: by_type has multiple types" "got $byt"

########################################
# R2 NEW: verify training gap detection with 3600s threshold
########################################
echo "=== R2: Testing training gap 3600s threshold ==="
tg_gap=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="training_gap")] | .[0].details.gap_seconds')
check $(echo "$tg_gap" | awk '{print ($1 > 3600) ? 0 : 1}') \
    "R2: training gap > 3600s (new threshold)" "got $tg_gap seconds"

########################################
# R2 NEW: gradient spike still detected with z>2.5 window=30
########################################
echo "=== R2: Testing gradient spike with new thresholds ==="
gs_zscore=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].details.z_score')
check $(echo "$gs_zscore" | awk '{print ($1 > 2.5) ? 0 : 1}') \
    "R2: gradient spike z_score > 2.5 (new threshold)" "got z=$gs_zscore"

########################################
# Test: lineage command
########################################
echo "=== Testing lineage ==="
LINEAGE=$(/app/mlforge lineage "$EVIDENCE" 2>&1)

val=$(echo "$LINEAGE" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "lineage: status ok" "got $val"

val=$(echo "$LINEAGE" | jq '.nodes | length')
check $([ "$val" = "3" ] && echo 0 || echo 1) "lineage: 3 nodes" "got $val"

val=$(echo "$LINEAGE" | jq '.edges | length')
check $([ "$val" = "2" ] && echo 0 || echo 1) "lineage: 2 edges" "got $val"

val=$(echo "$LINEAGE" | jq '.roots | length')
check $([ "$val" = "1" ] && echo 0 || echo 1) "lineage: 1 root" "got $val"

val=$(echo "$LINEAGE" | jq '.orphans | length')
check $([ "$val" = "0" ] && echo 0 || echo 1) "lineage: 0 orphans" "got $val"

val=$(echo "$LINEAGE" | jq '.cycles | length')
check $([ "$val" = "0" ] && echo 0 || echo 1) "lineage: 0 cycles" "got $val"

val=$(echo "$LINEAGE" | jq '.topological_order | length')
check $([ "$val" = "3" ] && echo 0 || echo 1) "lineage: topo order has 3" "got $val"

# Root should be model_epoch1
root_hash=$(echo "$LINEAGE" | jq -r '.roots[0]')
root_file=$(echo "$LINEAGE" | jq -r --arg h "$root_hash" '[.nodes[] | select(.file_hash==$h)] | .[0].file')
check $([ "$root_file" = "model_epoch1.mlck" ] && echo 0 || echo 1) \
    "lineage: root is model_epoch1" "got $root_file"

# Nodes sorted by creation_timestamp
first_node=$(echo "$LINEAGE" | jq -r '.nodes[0].file')
check $([ "$first_node" = "model_epoch1.mlck" ] && echo 0 || echo 1) \
    "lineage: first node is epoch1 (earliest)" "got $first_node"

########################################
# Test: query command
########################################
echo "=== Testing query ==="
QUERY1=$(/app/mlforge query "$EVIDENCE" "epoch == 0 AND step < 5" 2>&1)

val=$(echo "$QUERY1" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "query1: status ok" "got $val"

val=$(echo "$QUERY1" | jq '.matches')
check $([ "$val" = "5" ] && echo 0 || echo 1) "query1: 5 matches for step<5 epoch==0" "got $val"

# Query for gradient spike
QUERY2=$(/app/mlforge query "$EVIDENCE" "grad_norm > 10.0" 2>&1)
val=$(echo "$QUERY2" | jq '.matches')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "query2: found entries with grad_norm>10" "got $val"

spike_step=$(echo "$QUERY2" | jq '.entries[0].step')
check $([ "$spike_step" = "75" ] && echo 0 || echo 1) "query2: spike at step 75" "got step $spike_step"

spike_epoch=$(echo "$QUERY2" | jq '.entries[0].epoch')
check $([ "$spike_epoch" = "1" ] && echo 0 || echo 1) "query2: spike in epoch 1" "got epoch $spike_epoch"

# Query with OR
QUERY3=$(/app/mlforge query "$EVIDENCE" "step == 0 OR step == 1" 2>&1)
val=$(echo "$QUERY3" | jq '.matches')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "query3: OR query returns multiple" "got $val"

########################################
# Test: report command
########################################
echo "=== Testing report ==="
REPORT=$(/app/mlforge report "$EVIDENCE" 2>&1)

val=$(echo "$REPORT" | jq -r '.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "report: version 1.0" "got $val"

val=$(echo "$REPORT" | jq 'has("ingest")' )
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has ingest section" "missing"

val=$(echo "$REPORT" | jq 'has("timeline")' )
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has timeline section" "missing"

val=$(echo "$REPORT" | jq 'has("verify")' )
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has verify section" "missing"

val=$(echo "$REPORT" | jq 'has("detect")' )
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has detect section" "missing"

val=$(echo "$REPORT" | jq 'has("lineage")' )
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has lineage section" "missing"

val=$(echo "$REPORT" | jq -r '.ingest.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "report: ingest status ok" "got $val"

val=$(echo "$REPORT" | jq -r '.detect.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "report: detect status ok" "got $val"

########################################
# Test: error handling
########################################
echo "=== Testing error handling ==="
/app/mlforge ingest /nonexistent/path 2>/dev/null
check $([ "$?" != "0" ] && echo 0 || echo 1) "error: nonexistent dir returns non-zero" "exit 0"

/app/mlforge query "$EVIDENCE" "invalid_field > 5" 2>/dev/null
check $([ "$?" != "0" ] && echo 0 || echo 1) "error: invalid query field returns non-zero" "exit 0"

/app/mlforge badcommand "$EVIDENCE" 2>/dev/null
check $([ "$?" != "0" ] && echo 0 || echo 1) "error: unknown command returns non-zero" "exit 0"

########################################
# Summary
########################################
echo ""
echo "========================================="
echo "Test Results: $PASS/$TOTAL passed, $FAIL failed"
echo "========================================="

if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
    echo "ALL TESTS PASSED"
else
    echo "0" > /logs/verifier/reward.txt
    echo "SOME TESTS FAILED"
fi
