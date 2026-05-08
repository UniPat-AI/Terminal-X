#!/bin/bash
# test.sh for Round 7 - Cumulative tests (rounds 1-7)
# Tests the full system state after round 7 changes.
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

valid1=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch1.mlck")] | .[0].valid')
check $([ "$valid1" = "true" ] && echo 0 || echo 1) "verify: model_epoch1 is valid" "got $valid1"

########################################
# Test: detect command (rounds 1+2+3+6+7)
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

# First anomaly is still critical
first_sev=$(echo "$DETECT" | jq -r '.anomalies[0].severity')
check $([ "$first_sev" = "critical" ] && echo 0 || echo 1) \
    "detect: first anomaly is critical" "got $first_sev"

# R3: checkpoint field
cp_field=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].checkpoint')
check $([ "$cp_field" != "null" ] && [ -n "$cp_field" ] && echo 0 || echo 1) \
    "detect: checkpoint field on tensor anomaly (R3)" "got $cp_field"

# R6: evidence field
gs_evidence=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].evidence')
check $([ "$gs_evidence" != "null" ] && echo 0 || echo 1) \
    "detect: evidence field exists on gradient_spike (R6)" "got $gs_evidence"

gs_wv_len=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].evidence.window_values | length')
check $([ "$gs_wv_len" -gt "0" ] && echo 0 || echo 1) \
    "detect: evidence.window_values has entries (R6)" "got len=$gs_wv_len"

# R7: training_gap severity is now "info" (was "low")
tg_sev=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="training_gap")] | .[0].severity')
check $([ "$tg_sev" = "info" ] && echo 0 || echo 1) \
    "detect: training_gap severity is info (R7)" "got $tg_sev"

# R7: by_severity summary includes "info" key
info_count=$(echo "$DETECT" | jq '.summary.by_severity.info // 0')
check $([ "$info_count" -ge "1" ] && echo 0 || echo 1) \
    "detect: by_severity includes info (R7)" "info_count=$info_count"

# R7: Sort order - critical first, then by type alphabetically
# tensor_checksum_mismatch is critical - should be first
first_type=$(echo "$DETECT" | jq -r '.anomalies[0].type')
check $([ "$first_sev" = "critical" ] && echo 0 || echo 1) \
    "detect: first anomaly severity is critical (R7 sort)" "got $first_sev"

# R7: Verify sort order: severity, then type, then epoch, then step
# Dump severities and types for inspection
all_sevs=$(echo "$DETECT" | jq -r '[.anomalies[].severity] | join(",")')
echo "DEBUG: anomaly severities: $all_sevs"
all_types=$(echo "$DETECT" | jq -r '[.anomalies[].type] | join(",")')
echo "DEBUG: anomaly types: $all_types"

# Verify no lower severity appears before higher severity
sorted_ok=0
prev_sev_rank=-1
while IFS= read -r line; do
    case "$line" in
        critical) cur_rank=0 ;;
        high) cur_rank=1 ;;
        medium) cur_rank=2 ;;
        low) cur_rank=3 ;;
        info) cur_rank=4 ;;
        *) cur_rank=99 ;;
    esac
    if [ "$cur_rank" -lt "$prev_sev_rank" ]; then
        sorted_ok=1
        break
    fi
    prev_sev_rank=$cur_rank
done < <(echo "$DETECT" | jq -r '.anomalies[].severity')
check "$sorted_ok" "detect: anomalies sorted by severity (R7)" "severity ordering violated"

########################################
# Test: detect --filter-severity with new levels (R6+R7)
########################################
echo "=== Testing detect --filter-severity (R6+R7) ==="

# --filter-severity critical: only critical
DETECT_CRIT=$(/app/mlforge detect "$EVIDENCE" --filter-severity critical 2>&1)
crit_total=$(echo "$DETECT_CRIT" | jq '.summary.total')
crit_bad=$(echo "$DETECT_CRIT" | jq '[.anomalies[] | select(.severity != "critical")] | length')
check $([ "$crit_total" -ge "1" ] && echo 0 || echo 1) \
    "detect-filter: critical returns at least 1" "got $crit_total"
check $([ "$crit_bad" = "0" ] && echo 0 || echo 1) \
    "detect-filter: critical only returns critical" "non-critical=$crit_bad"

# --filter-severity high: critical and high (excludes medium, low, info)
DETECT_HIGH=$(/app/mlforge detect "$EVIDENCE" --filter-severity high 2>&1)
high_bad=$(echo "$DETECT_HIGH" | jq '[.anomalies[] | select(.severity != "critical" and .severity != "high")] | length')
check $([ "$high_bad" = "0" ] && echo 0 || echo 1) \
    "detect-filter: high excludes medium/low/info (R7)" "bad=$high_bad"

# R7: --filter-severity medium: should include critical, high, medium but not low/info
DETECT_MED=$(/app/mlforge detect "$EVIDENCE" --filter-severity medium 2>&1)
med_bad=$(echo "$DETECT_MED" | jq '[.anomalies[] | select(.severity == "low" or .severity == "info")] | length')
check $([ "$med_bad" = "0" ] && echo 0 || echo 1) \
    "detect-filter: medium excludes low/info (R7)" "bad=$med_bad"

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

val=$(echo "$LINEAGE" | jq '.topological_order | length')
check $([ "$val" = "3" ] && echo 0 || echo 1) "lineage: topo order has 3" "got $val"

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

# R5: NOT operator
QNOT1=$(/app/mlforge query "$EVIDENCE" "NOT epoch == 0" 2>&1)
not1_epochs=$(echo "$QNOT1" | jq -c '[.entries[].epoch] | unique')
check $([ "$not1_epochs" = "[1]" ] && echo 0 || echo 1) \
    "query-not1: NOT epoch==0 returns only epoch 1 (R5)" "got $not1_epochs"

# R5: parentheses
QPAREN1=$(/app/mlforge query "$EVIDENCE" "(step < 5 OR step > 95) AND epoch == 0" 2>&1)
bad_entries=$(echo "$QPAREN1" | jq '[.entries[] | select(.epoch != 0 or (.step >= 5 and .step <= 95))] | length')
check $([ "$bad_entries" = "0" ] && echo 0 || echo 1) \
    "query-paren1: all results correct (R5)" "bad=$bad_entries"

# R5: NOT with parentheses
QNOT2=$(/app/mlforge query "$EVIDENCE" "NOT (step >= 5 AND step <= 95)" 2>&1)
bad_not2=$(echo "$QNOT2" | jq '[.entries[] | select(.step >= 5 and .step <= 95)] | length')
check $([ "$bad_not2" = "0" ] && echo 0 || echo 1) \
    "query-not2: NOT (step>=5 AND step<=95) correct (R5)" "bad=$bad_not2"

# R5: error on malformed parens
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
