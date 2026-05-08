#!/bin/bash
# test.sh for Round 9 - Metadata envelope on all command outputs
# Cumulative tests for rounds 1-9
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
# Test: ingest command (R1, R9-metadata)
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

val=$(echo "$INGEST" | jq '.artifacts.checkpoints | length')
check $([ "$val" = "3" ] && echo 0 || echo 1) "ingest: checkpoint array length 3" "got $val"

val=$(echo "$INGEST" | jq -r '.artifacts.checkpoints[0].file_hash' | wc -c)
check $([ "$val" -gt "60" ] && echo 0 || echo 1) "ingest: file_hash is 64-char hex" "length $val"

# R9: metadata
val=$(echo "$INGEST" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "ingest: has metadata" "missing"

val=$(echo "$INGEST" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "ingest: metadata.tool=mlforge" "got $val"

val=$(echo "$INGEST" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "ingest: metadata.version=1.0" "got $val"

val=$(echo "$INGEST" | jq -r '.metadata.command')
check $([ "$val" = "ingest" ] && echo 0 || echo 1) "ingest: metadata.command=ingest" "got $val"

val=$(echo "$INGEST" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "ingest: metadata.evidence_dir present" "got $val"

########################################
# Test: timeline command (R1, R4, R9-metadata)
########################################
echo "=== Testing timeline ==="
TIMELINE=$(/app/mlforge timeline "$EVIDENCE" 2>&1)

val=$(echo "$TIMELINE" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "timeline: status ok" "got $val"

val=$(echo "$TIMELINE" | jq '.total_entries')
check $([ "$val" -gt "200" ] && echo 0 || echo 1) "timeline: >200 entries" "got $val"

val=$(echo "$TIMELINE" | jq '.total_epochs')
check $([ "$val" = "2" ] && echo 0 || echo 1) "timeline: 2 epochs (0 and 1)" "got $val"

val=$(echo "$TIMELINE" | jq '.conflicts_resolved')
check $([ "$val" -gt "0" ] && echo 0 || echo 1) "timeline: conflicts resolved > 0" "got $val"

val=$(echo "$TIMELINE" | jq '.gaps | length')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "timeline: at least 1 gap" "got $val"

gap_epoch=$(echo "$TIMELINE" | jq '.gaps[0].epoch')
check $([ "$gap_epoch" = "1" ] && echo 0 || echo 1) "timeline: gap in epoch 1" "got epoch $gap_epoch"

gap_steps=$(echo "$TIMELINE" | jq '.gaps[0].gap_steps')
check $([ "$gap_steps" -gt "100" ] && echo 0 || echo 1) "timeline: gap > 100 steps" "got $gap_steps"

first_epoch=$(echo "$TIMELINE" | jq '.entries[0].epoch')
first_step=$(echo "$TIMELINE" | jq '.entries[0].step')
check $([ "$first_epoch" = "0" ] && [ "$first_step" = "0" ] && echo 0 || echo 1) \
    "timeline: first entry is epoch 0 step 0" "got epoch=$first_epoch step=$first_step"

conflict_entry=$(echo "$TIMELINE" | jq '[.entries[] | select(.epoch==0 and .step==85 and .conflict==true)] | length')
check $([ "$conflict_entry" -ge "1" ] && echo 0 || echo 1) "timeline: step 85 is conflict" "got $conflict_entry"

# R9: metadata
val=$(echo "$TIMELINE" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "timeline: has metadata" "missing"

val=$(echo "$TIMELINE" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "timeline: metadata.tool=mlforge" "got $val"

val=$(echo "$TIMELINE" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "timeline: metadata.version=1.0" "got $val"

val=$(echo "$TIMELINE" | jq -r '.metadata.command')
check $([ "$val" = "timeline" ] && echo 0 || echo 1) "timeline: metadata.command=timeline" "got $val"

val=$(echo "$TIMELINE" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "timeline: metadata.evidence_dir present" "got $val"

########################################
# Test: verify command (R1, R2, R9-metadata)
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

issue_type=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch3.mlck")] | .[0].issues[0].type // .[0].issues[0]' 2>/dev/null)
check $(echo "$issue_type" | grep -q "tensor_checksum_mismatch" && echo 0 || echo 1) \
    "verify: tensor checksum mismatch detected" "got $issue_type"

valid1=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch1.mlck")] | .[0].valid')
check $([ "$valid1" = "true" ] && echo 0 || echo 1) "verify: model_epoch1 is valid" "got $valid1"

valid2=$(echo "$VERIFY" | jq -r '[.checkpoints[] | select(.file=="model_epoch2.mlck")] | .[0].valid')
check $([ "$valid2" = "true" ] && echo 0 || echo 1) "verify: model_epoch2 is valid" "got $valid2"

# R9: metadata
val=$(echo "$VERIFY" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "verify: has metadata" "missing"

val=$(echo "$VERIFY" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "verify: metadata.tool=mlforge" "got $val"

val=$(echo "$VERIFY" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "verify: metadata.version=1.0" "got $val"

val=$(echo "$VERIFY" | jq -r '.metadata.command')
check $([ "$val" = "verify" ] && echo 0 || echo 1) "verify: metadata.command=verify" "got $val"

val=$(echo "$VERIFY" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "verify: metadata.evidence_dir present" "got $val"

########################################
# Test: detect command (R1, R3, R5, R7, R8, R9-metadata)
########################################
echo "=== Testing detect ==="
DETECT=$(/app/mlforge detect "$EVIDENCE" 2>&1)

val=$(echo "$DETECT" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "detect: status ok" "got $val"

val=$(echo "$DETECT" | jq '.summary.total')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "detect: at least 2 anomalies" "got $val"

# Gradient spike detection (R8: EWMA)
gs=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | length')
check $([ "$gs" -ge "1" ] && echo 0 || echo 1) "detect: gradient spike found" "got $gs"

gs_zscore=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].details.z_score')
check $([ "$gs_zscore" != "null" ] && [ -n "$gs_zscore" ] && echo 0 || echo 1) \
    "detect: gradient spike has z_score" "got $gs_zscore"

gs_ewma_mean=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].details.ewma_mean')
check $([ "$gs_ewma_mean" != "null" ] && [ -n "$gs_ewma_mean" ] && echo 0 || echo 1) \
    "detect: gradient spike has ewma_mean" "got $gs_ewma_mean"

gs_ewma_sd=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="gradient_spike")] | .[0].details.ewma_stddev')
check $([ "$gs_ewma_sd" != "null" ] && [ -n "$gs_ewma_sd" ] && echo 0 || echo 1) \
    "detect: gradient spike has ewma_stddev" "got $gs_ewma_sd"

# Tensor checksum mismatch
tcm=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | length')
check $([ "$tcm" -ge "1" ] && echo 0 || echo 1) "detect: tensor checksum mismatch found" "got $tcm"

sev=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].severity')
check $([ "$sev" = "critical" ] && echo 0 || echo 1) "detect: tensor mismatch severity is critical" "got $sev"

# Training gap
tg=$(echo "$DETECT" | jq '[.anomalies[] | select(.type=="training_gap")] | length')
check $([ "$tg" -ge "1" ] && echo 0 || echo 1) "detect: training gap found" "got $tg"

tg_sev=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="training_gap")] | .[0].severity')
check $([ "$tg_sev" = "info" ] && echo 0 || echo 1) "detect: training gap severity is info" "got $tg_sev"

# Sort order (R7)
first_sev=$(echo "$DETECT" | jq -r '.anomalies[0].severity')
check $([ "$first_sev" = "critical" ] && echo 0 || echo 1) \
    "detect: first anomaly is critical" "got $first_sev"

byt=$(echo "$DETECT" | jq '.summary.by_type | keys | length')
check $([ "$byt" -ge "2" ] && echo 0 || echo 1) "detect: by_type has multiple types" "got $byt"

# R3: checkpoint field
tcm_cp=$(echo "$DETECT" | jq -r '[.anomalies[] | select(.type=="tensor_checksum_mismatch")] | .[0].checkpoint // empty')
check $([ -n "$tcm_cp" ] && echo 0 || echo 1) "detect: tensor mismatch has checkpoint field" "got '$tcm_cp'"

# R5: CSV format
CSV=$(/app/mlforge detect "$EVIDENCE" --format csv 2>&1)
check $(echo "$CSV" | head -1 | grep -q "id" && echo 0 || echo 1) "detect-csv: has header" "no header"
csv_lines=$(echo "$CSV" | wc -l)
check $([ "$csv_lines" -ge "3" ] && echo 0 || echo 1) "detect-csv: has data rows" "got $csv_lines lines"

# R5: filter-severity
DETECT_CRIT=$(/app/mlforge detect "$EVIDENCE" --filter-severity critical 2>&1)
all_crit=$(echo "$DETECT_CRIT" | jq '[.anomalies[] | select(.severity != "critical")] | length')
check $([ "$all_crit" = "0" ] && echo 0 || echo 1) "detect-filter: only critical anomalies" "non-critical found: $all_crit"

# R8: anomaly count reasonable
anom_total=$(echo "$DETECT" | jq '.summary.total')
check $([ "$anom_total" -ge "2" ] && echo 0 || echo 1) "detect R8: anomaly count >= 2" "got $anom_total"

# R9: metadata
val=$(echo "$DETECT" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "detect: has metadata" "missing"

val=$(echo "$DETECT" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "detect: metadata.tool=mlforge" "got $val"

val=$(echo "$DETECT" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "detect: metadata.version=1.0" "got $val"

val=$(echo "$DETECT" | jq -r '.metadata.command')
check $([ "$val" = "detect" ] && echo 0 || echo 1) "detect: metadata.command=detect" "got $val"

val=$(echo "$DETECT" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "detect: metadata.evidence_dir present" "got $val"

########################################
# Test: lineage command (R1, R9-metadata)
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

first_node=$(echo "$LINEAGE" | jq -r '.nodes[0].file')
check $([ "$first_node" = "model_epoch1.mlck" ] && echo 0 || echo 1) \
    "lineage: first node is epoch1 (earliest)" "got $first_node"

# R9: metadata
val=$(echo "$LINEAGE" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "lineage: has metadata" "missing"

val=$(echo "$LINEAGE" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "lineage: metadata.tool=mlforge" "got $val"

val=$(echo "$LINEAGE" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "lineage: metadata.version=1.0" "got $val"

val=$(echo "$LINEAGE" | jq -r '.metadata.command')
check $([ "$val" = "lineage" ] && echo 0 || echo 1) "lineage: metadata.command=lineage" "got $val"

val=$(echo "$LINEAGE" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "lineage: metadata.evidence_dir present" "got $val"

########################################
# Test: query command (R1, R6, R9-metadata)
########################################
echo "=== Testing query ==="
QUERY1=$(/app/mlforge query "$EVIDENCE" "epoch == 0 AND step < 5" 2>&1)

val=$(echo "$QUERY1" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "query1: status ok" "got $val"

val=$(echo "$QUERY1" | jq '.matches')
check $([ "$val" = "5" ] && echo 0 || echo 1) "query1: 5 matches for step<5 epoch==0" "got $val"

QUERY2=$(/app/mlforge query "$EVIDENCE" "grad_norm > 10.0" 2>&1)
val=$(echo "$QUERY2" | jq '.matches')
check $([ "$val" -ge "1" ] && echo 0 || echo 1) "query2: found entries with grad_norm>10" "got $val"

spike_step=$(echo "$QUERY2" | jq '.entries[0].step')
check $([ "$spike_step" = "75" ] && echo 0 || echo 1) "query2: spike at step 75" "got step $spike_step"

spike_epoch=$(echo "$QUERY2" | jq '.entries[0].epoch')
check $([ "$spike_epoch" = "1" ] && echo 0 || echo 1) "query2: spike in epoch 1" "got epoch $spike_epoch"

QUERY3=$(/app/mlforge query "$EVIDENCE" "step == 0 OR step == 1" 2>&1)
val=$(echo "$QUERY3" | jq '.matches')
check $([ "$val" -ge "2" ] && echo 0 || echo 1) "query3: OR query returns multiple" "got $val"

# R6: NOT and parentheses
QUERY_NOT=$(/app/mlforge query "$EVIDENCE" "epoch == 0 AND NOT step > 5" 2>&1)
val=$(echo "$QUERY_NOT" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "query-NOT: status ok" "got $val"

QUERY_PAREN=$(/app/mlforge query "$EVIDENCE" "(epoch == 0 AND step < 5) OR (epoch == 1 AND step < 5)" 2>&1)
val=$(echo "$QUERY_PAREN" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "query-paren: status ok" "got $val"
val=$(echo "$QUERY_PAREN" | jq '.matches')
check $([ "$val" -ge "5" ] && echo 0 || echo 1) "query-paren: returns results" "got $val"

# R9: metadata
val=$(echo "$QUERY1" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "query: has metadata" "missing"

val=$(echo "$QUERY1" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "query: metadata.tool=mlforge" "got $val"

val=$(echo "$QUERY1" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "query: metadata.version=1.0" "got $val"

val=$(echo "$QUERY1" | jq -r '.metadata.command')
check $([ "$val" = "query" ] && echo 0 || echo 1) "query: metadata.command=query" "got $val"

val=$(echo "$QUERY1" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "query: metadata.evidence_dir present" "got $val"

########################################
# Test: diff command (R7, R9-metadata)
########################################
echo "=== Testing diff ==="
DIFF=$(/app/mlforge diff "$EVIDENCE" model_epoch1.mlck model_epoch2.mlck 2>&1)
val=$(echo "$DIFF" | jq -r '.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "diff: status ok" "got $val"

if true; then

    # R9: metadata
    val=$(echo "$DIFF" | jq 'has("metadata")')
    check $([ "$val" = "true" ] && echo 0 || echo 1) "diff: has metadata" "missing"

    val=$(echo "$DIFF" | jq -r '.metadata.tool')
    check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "diff: metadata.tool=mlforge" "got $val"

    val=$(echo "$DIFF" | jq -r '.metadata.version')
    check $([ "$val" = "1.0" ] && echo 0 || echo 1) "diff: metadata.version=1.0" "got $val"

    val=$(echo "$DIFF" | jq -r '.metadata.command')
    check $([ "$val" = "diff" ] && echo 0 || echo 1) "diff: metadata.command=diff" "got $val"
else
    check 1 "diff: checkpoint files found" "missing checkpoint files"
fi

########################################
# Test: report command (R1, R9-metadata)
########################################
echo "=== Testing report ==="
REPORT=$(/app/mlforge report "$EVIDENCE" 2>&1)

val=$(echo "$REPORT" | jq -r '.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "report: version 1.0" "got $val"

val=$(echo "$REPORT" | jq 'has("ingest")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has ingest section" "missing"

val=$(echo "$REPORT" | jq 'has("timeline")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has timeline section" "missing"

val=$(echo "$REPORT" | jq 'has("verify")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has verify section" "missing"

val=$(echo "$REPORT" | jq 'has("detect")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has detect section" "missing"

val=$(echo "$REPORT" | jq 'has("lineage")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has lineage section" "missing"

val=$(echo "$REPORT" | jq -r '.ingest.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "report: ingest status ok" "got $val"

val=$(echo "$REPORT" | jq -r '.detect.status')
check $([ "$val" = "ok" ] && echo 0 || echo 1) "report: detect status ok" "got $val"

# R9: metadata for report
val=$(echo "$REPORT" | jq 'has("metadata")')
check $([ "$val" = "true" ] && echo 0 || echo 1) "report: has metadata" "missing"

val=$(echo "$REPORT" | jq -r '.metadata.tool')
check $([ "$val" = "mlforge" ] && echo 0 || echo 1) "report: metadata.tool=mlforge" "got $val"

val=$(echo "$REPORT" | jq -r '.metadata.version')
check $([ "$val" = "1.0" ] && echo 0 || echo 1) "report: metadata.version=1.0" "got $val"

val=$(echo "$REPORT" | jq -r '.metadata.command')
check $([ "$val" = "report" ] && echo 0 || echo 1) "report: metadata.command=report" "got $val"

val=$(echo "$REPORT" | jq -r '.metadata.evidence_dir')
check $([ -n "$val" ] && [ "$val" != "null" ] && echo 0 || echo 1) "report: metadata.evidence_dir present" "got $val"

########################################
# Test: error handling (R1)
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
