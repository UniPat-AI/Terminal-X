#!/bin/bash
# test.sh for Round 6 - Cumulative tests (rounds 1-6)
# Tests the full system state after round 6 changes.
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
# Test: ingest command (round 1)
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

val=$(echo "$INGEST" | jq -r '.artifacts.checkpoints[0].provenance.framework')
check $([ "$val" = "PyTorch" ] && echo 0 || echo 1) "ingest: framework is PyTorch" "got $val"

########################################
# Test: timeline command (rounds 1+2+4)
########################################
echo "=== Testing timeline ==="
TIMELINE=$(/app/mlforge timeline "$EVIDENCE" 2>&1)

val=$(echo "$TIMELINE" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "timeline: status ok" "got $val"

val=$(echo "$TIMELINE" | jq '.total_entries')
check $([ "$val" -gt "200" ] && echo 0 || echo 1) "timeline: >200 entries" "got $val"

val=$(echo "$TIMELINE" | jq '.total_epochs')
check $([ "$val" = "2" ] && echo 0 || echo 1) "timeline: 2 epochs" "got $val"

val=$(echo "$TIMELINE" | jq '.conflicts_resolved')
check $([ "$val" -gt "0" ] && echo 0 || echo 1) "timeline: conflicts resolved > 0" "got $val"

val=$(echo "$TIMELINE" | jq '.gaps | length')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "timeline: at least 1 gap" "got $val"

gap_steps=$(echo "$TIMELINE" | jq '.gaps[0].gap_steps')
check $([ "$gap_steps" -gt "50" ] && echo 0 || echo 1) "timeline: gap > 50 steps (R2)" "got $gap_steps"

first_epoch=$(echo "$TIMELINE" | jq '.entries[0].epoch')
first_step=$(echo "$TIMELINE" | jq '.entries[0].step')
check $([ "$first_epoch" = "0" ] && [ "$first_step" = "0" ] && echo 0 || echo 1) \
    "timeline: first entry is epoch 0 step 0" "got epoch=$first_epoch step=$first_step"

conflict_entry=$(echo "$TIMELINE" | jq '[.entries[] | select(.epoch==0 and .step==85 and .conflict==true)] | length')
check $([ "$conflict_entry" -ge "1" ] && echo 0 || echo 1) "timeline: step 85 is conflict" "got $conflict_entry"

# R4: earliest timestamp wins
conflict_loss=$(echo "$TIMELINE" | jq '[.entries[] | select(.epoch==0 and .step==85)] | .[0].loss')
check $(echo "$conflict_loss" | awk '{if ($1 > 0.85 && $1 < 1.0) print 0; else print 1}') \
    "timeline: conflict resolved with earliest ts (R4)" "loss=$conflict_loss"

########################################
# Test: verify command (rounds 1+3)
########################################
echo "=== Testing verify ==="
VERIFY=$(/app/mlforge verify "$EVIDENCE" 2>&1)

val=$(echo "$VERIFY" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "verify: status ok" "got $val"

val=$(echo "$VERIFY" | jq '.summary.total')
check $([ "$val" = "3" ] && echo 0 || echo 1) "verify: 3 total checkpoints" "got $val"

val=$(echo "$VERIFY" | jq '.summary.invalid')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "verify: at least 1 invalid" "got $val"

invalid_file=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.valid==false)] | .[0].file')
check $([ "$invalid_file" = "model_epoch3.mlck" ] && echo 0 || echo 1) \
    "verify: model_epoch3 is invalid" "got $invalid_file"

# R3: issues as objects
issue_type=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch3.mlck")] | .[0].issues[0].type')
check $([ "$issue_type" = "tensor_checksum_mismatch" ] && echo 0 || echo 1) \
    "verify: issue has type field (R3)" "got $issue_type"

issue_detail=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch3.mlck")] | .[0].issues[0].detail')
check $(echo "$issue_detail" | grep -q "layer1.weight" && echo 0 || echo 1) \
    "verify: issue detail mentions tensor (R3)" "got $issue_detail"

valid1=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch1.mlck")] | .[0].valid')
check $([ "$valid1" = "true" ] && echo 0 || echo 1) "verify: model_epoch1 is valid" "got $valid1"

########################################
# Test: detect command (rounds 1+2+3+6)
########################################
echo "=== Testing detect ==="
DETECT=$(/app/mlforge detect "$EVIDENCE" 2>&1)

val=$(echo "$DETECT" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "detect: status ok" "got $val"

val=$(echo "$DETECT" | jq '.summary.total')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "detect: at least 2 anomalies" "got $val"

# Gradient spike
gs=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | length')
check $([ "$gs" -ge "1" ] && echo 0 || echo 1) "detect: gradient spike found" "got $gs"

# Tensor checksum mismatch
tcm=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | length')
check $([ "$tcm" -ge "1" ] && echo 0 || echo 1) "detect: tensor checksum mismatch found" "got $tcm"

sev=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].severity')
check $([ "$sev" = "critical" ] && echo 0 || echo 1) "detect: tensor mismatch severity is critical" "got $sev"

# Training gap
tg=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="training_gap")] | length')
check $([ "$tg" -ge "1" ] && echo 0 || echo 1) "detect: training gap found" "got $tg"

# First anomaly is critical
first_sev=$(echo "$DETECT" | jq -r '.anomalies[0].severity')
check $([ "$first_sev" = "critical" ] && echo 0 || echo 1) \
    "detect: first anomaly is critical" "got $first_sev"

# R3: checkpoint field
cp_field=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].checkpoint')
check $([ "$cp_field" != "null" ] && [ -n "$cp_field" ] && echo 0 || echo 1) \
    "detect: checkpoint field on tensor anomaly (R3)" "got $cp_field"

# R6: evidence field exists on gradient_spike
gs_evidence=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].evidence')
check $([ "$gs_evidence" != "null" ] && echo 0 || echo 1) \
    "detect: evidence field exists on gradient_spike (R6)" "got $gs_evidence"

# R6: evidence.window_values is array with length > 0 for gradient_spike
gs_wv_len=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].evidence.window_values | length')
check $([ "$gs_wv_len" -gt "0" ] && echo 0 || echo 1) \
    "detect: evidence.window_values has entries for gradient_spike (R6)" "got len=$gs_wv_len"

# R6: checkpoint anomalies have empty evidence object
tcm_evidence=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].evidence')
check $([ "$tcm_evidence" = "{}" ] && echo 0 || echo 1) \
    "detect: checkpoint anomaly has empty evidence (R6)" "got $tcm_evidence"

########################################
# Test: detect --filter-severity (round 6)
########################################
echo "=== Testing detect --filter-severity (R6) ==="

# --filter-severity critical: only critical anomalies
DETECT_CRIT=$(/app/mlforge detect "$EVIDENCE" --filter-severity critical 2>&1)
crit_total=$(echo "$DETECT_CRIT" | jq '.summary.total')
crit_all=$(echo "$DETECT_CRIT" | jq '[.anomalies[] | select(.severity != "critical")] | length')
check $([ "$crit_total" -ge "1" ] && echo 0 || echo 1) \
    "detect-filter: critical returns at least 1" "got $crit_total"
check $([ "$crit_all" = "0" ] && echo 0 || echo 1) \
    "detect-filter: critical only returns critical" "non-critical=$crit_all"

# --filter-severity high: critical and high anomalies
DETECT_HIGH=$(/app/mlforge detect "$EVIDENCE" --filter-severity high 2>&1)
high_total=$(echo "$DETECT_HIGH" | jq '.summary.total')
high_bad=$(echo "$DETECT_HIGH" | jq '[.anomalies[] | select(.severity != "critical" and .severity != "high")] | length')
check $([ "$high_total" -ge "1" ] && echo 0 || echo 1) \
    "detect-filter: high returns at least 1" "got $high_total"
check $([ "$high_bad" = "0" ] && echo 0 || echo 1) \
    "detect-filter: high only returns critical+high" "bad=$high_bad"

########################################
# Test: detect --format csv (round 6)
########################################
echo "=== Testing detect --format csv (R6) ==="

DETECT_CSV=$(/app/mlforge detect "$EVIDENCE" --format csv 2>&1)
csv_header=$(echo "$DETECT_CSV" | head -1)
check $([ "$csv_header" = "id,type,severity,epoch,step,source,checkpoint" ] && echo 0 || echo 1) \
    "detect-csv: header line correct (R6)" "got: $csv_header"

csv_lines=$(echo "$DETECT_CSV" | wc -l)
check $([ "$csv_lines" -ge "3" ] && echo 0 || echo 1) \
    "detect-csv: has header + data lines (R6)" "total lines=$csv_lines"

# Check that data lines have 7 comma-separated fields
csv_data_line=$(echo "$DETECT_CSV" | sed -n '2p')
csv_fields=$(echo "$csv_data_line" | awk -F',' '{print NF}')
check $([ "$csv_fields" = "7" ] && echo 0 || echo 1) \
    "detect-csv: data line has 7 fields (R6)" "fields=$csv_fields"

########################################
# Test: lineage command (round 1)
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

root_hash=$(echo "$LINEAGE" | jq -r '.roots[0]')
root_file=$(echo "$LINEAGE" | jq -r --arg h "$root_hash" '[.nodes[] | select(.file_hash==$h)] | .[0].file')
check $([ "$root_file" = "model_epoch1.mlck" ] && echo 0 || echo 1) \
    "lineage: root is model_epoch1" "got $root_file"

########################################
# Test: query (rounds 1+5)
########################################
echo "=== Testing query ==="
QUERY1=$(/app/mlforge query "$EVIDENCE" "epoch == 0 AND step < 5" 2>&1)
val=$(echo "$QUERY1" | jq '.matches')
check $([ "$val" = "5" ] && echo 0 || echo 1) "query1: 5 matches for step<5 epoch==0" "got $val"

QUERY2=$(/app/mlforge query "$EVIDENCE" "grad_norm > 10.0" 2>&1)
spike_step=$(echo "$QUERY2" | jq '.entries[0].step')
check $([ "$spike_step" = "75" ] && echo 0 || echo 1) "query2: spike at step 75" "got $spike_step"

QUERY3=$(/app/mlforge query "$EVIDENCE" "step == 0 OR step == 1" 2>&1)
val=$(echo "$QUERY3" | jq '.matches')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "query3: OR query returns multiple" "got $val"

# R5: NOT operator
QNOT1=$(/app/mlforge query "$EVIDENCE" "NOT epoch == 0" 2>&1)
not1_epochs=$(echo "$QNOT1" | jq -c '[.entries[].epoch] | unique')
check $([ "$not1_epochs" = "[1]" ] && echo 0 || echo 1) \
    "query-not1: NOT epoch==0 returns only epoch 1 (R5)" "got $not1_epochs"

# R5: parentheses
QPAREN1=$(/app/mlforge query "$EVIDENCE" "(step < 5 OR step > 95) AND epoch == 0" 2>&1)
paren1_count=$(echo "$QPAREN1" | jq '.matches')
check $([ "$paren1_count" -gt "0" ] && echo 0 || echo 1) \
    "query-paren1: returns results (R5)" "got $paren1_count"

bad_entries=$(echo "$QPAREN1" | jq '[.entries[] | select(.epoch != 0 or (.step >= 5 and .step <= 95))] | length')
check $([ "$bad_entries" = "0" ] && echo 0 || echo 1) \
    "query-paren1: all results correct (R5)" "bad=$bad_entries"

# R5: NOT with parentheses
QNOT2=$(/app/mlforge query "$EVIDENCE" "NOT (step >= 5 AND step <= 95)" 2>&1)
bad_not2=$(echo "$QNOT2" | jq '[.entries[] | select(.step >= 5 and .step <= 95)] | length')
check $([ "$bad_not2" = "0" ] && echo 0 || echo 1) \
    "query-not2: NOT (step>=5 AND step<=95) correct (R5)" "bad=$bad_not2"

# R5: error handling for malformed parens
/app/mlforge query "$EVIDENCE" "(step < 5" 2>/dev/null
check $([ "$?" != "0" ] && echo 0 || echo 1) "query-err: unclosed paren returns non-zero (R5)" "exit 0"

########################################
# Test: diff command (round 4)
########################################
echo "=== Testing diff command (R4) ==="
DIFF=$(/app/mlforge diff "$EVIDENCE" model_epoch1.mlck model_epoch2.mlck 2>&1)
val=$(echo "$DIFF" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "diff: status ok" "got $val"

########################################
# Test: report command (round 1)
########################################
echo "=== Testing report ==="
REPORT=$(/app/mlforge report "$EVIDENCE" 2>&1)

val=$(echo "$REPORT" | jq -r '.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "report: version 1.0" "got $val"

val=$(echo "$REPORT" | jq 'has("ingest")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has ingest" "missing"

val=$(echo "$REPORT" | jq 'has("detect")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has detect" "missing"

########################################
# Test: error handling (round 1)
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
