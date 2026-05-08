#!/usr/bin/env bash
##############################################################################
# Round 4 Test Suite — repro-verify engine
# Includes ALL Round 1 tests (T01-T48), Round 2 tests (T49-T61),
# Round 3 tests (T62-T71): corrections + summary subcommand,
# Round 4 tests (T72-T81): trend subcommand.
##############################################################################

PASS=0
FAIL=0
TOTAL=0

pass() { PASS=$((PASS+1)); TOTAL=$((TOTAL+1)); echo "PASS: $1"; }
fail() { FAIL=$((FAIL+1)); TOTAL=$((TOTAL+1)); echo "FAIL: $1 — $2"; }

TOOL="/app/repro-verify"
WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

# ---- Prerequisite: tool must exist and be executable ----
if [ ! -x "$TOOL" ]; then
  cd /app && go build -o repro-verify ./cmd/repro-verify 2>/dev/null
fi
if [ ! -x "$TOOL" ]; then
  echo "FAIL: repro-verify binary not found"
  mkdir -p /logs/verifier
  echo "0.0" > /logs/verifier/reward.txt
  exit 0
fi

##############################################################################
# TEST 1: fingerprint subcommand — sha256
##############################################################################
echo "hello world" > "$WORKDIR/hello.txt"
EXPECTED_SHA=$(sha256sum "$WORKDIR/hello.txt" | awk '{print $1}')
GOT=$($TOOL fingerprint "$WORKDIR/hello.txt" --algorithm sha256 2>/dev/null)
if [ "$GOT" = "sha256:$EXPECTED_SHA" ]; then
  pass "T01: fingerprint sha256"
else
  fail "T01: fingerprint sha256" "expected sha256:$EXPECTED_SHA got $GOT"
fi

##############################################################################
# TEST 2: fingerprint subcommand — blake2b (truncated sha512)
##############################################################################
EXPECTED_B2=$(sha512sum "$WORKDIR/hello.txt" | awk '{print substr($1,1,64)}')
GOT=$($TOOL fingerprint "$WORKDIR/hello.txt" --algorithm blake2b 2>/dev/null)
if [ "$GOT" = "blake2b:$EXPECTED_B2" ]; then
  pass "T02: fingerprint blake2b"
else
  fail "T02: fingerprint blake2b" "expected blake2b:$EXPECTED_B2 got $GOT"
fi

##############################################################################
# TEST 3: fingerprint — missing file exits 2
##############################################################################
$TOOL fingerprint "$WORKDIR/nonexistent.txt" 2>/dev/null
if [ $? -eq 2 ]; then
  pass "T03: fingerprint missing file exit 2"
else
  fail "T03: fingerprint missing file exit 2" "got exit $?"
fi

##############################################################################
# TEST 4: Simple deterministic pipeline — full mode, 2 passes
##############################################################################
PIPE1="$WORKDIR/pipe1"
mkdir -p "$PIPE1"
echo "source data" > "$PIPE1/input.txt"
# Step script: deterministic transformation
cat > "$PIPE1/transform.sh" << 'EOF'
#!/bin/sh
tr 'a-z' 'A-Z' < input.txt > output.txt
EOF
chmod +x "$PIPE1/transform.sh"

# Compute expected fingerprint
cd "$PIPE1" && sh transform.sh && cd - >/dev/null
EXPECTED_OUT_FP=$($TOOL fingerprint "$PIPE1/output.txt" --algorithm sha256 2>/dev/null)
rm -f "$PIPE1/output.txt"

cat > "$PIPE1/manifest.json" << MEOF
{
  "name": "simple-pipe",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {
      "id": "transform",
      "command": "sh transform.sh",
      "inputs": ["input.txt"],
      "outputs": ["output.txt"],
      "depends_on": []
    }
  ],
  "references": {"output.txt": "$EXPECTED_OUT_FP"}
}
MEOF

REPORT=$($TOOL verify "$PIPE1/manifest.json" --pipeline-root "$PIPE1" 2>/dev/null)
EXIT_CODE=$?
if [ $EXIT_CODE -eq 0 ]; then
  pass "T04: simple deterministic pipeline exits 0"
else
  fail "T04: simple deterministic pipeline exits 0" "exit $EXIT_CODE"
fi

##############################################################################
# TEST 5: Report overall_status is PASS for deterministic pipeline
##############################################################################
STATUS=$(echo "$REPORT" | jq -r '.overall_status' 2>/dev/null)
if [ "$STATUS" = "PASS" ]; then
  pass "T05: report overall_status PASS"
else
  fail "T05: report overall_status PASS" "got $STATUS"
fi

##############################################################################
# TEST 6: Report cross_pass_consistent is true
##############################################################################
CONSISTENT=$(echo "$REPORT" | jq -r '.steps[0].outputs[0].cross_pass_consistent' 2>/dev/null)
if [ "$CONSISTENT" = "true" ]; then
  pass "T06: cross_pass_consistent true"
else
  fail "T06: cross_pass_consistent true" "got $CONSISTENT"
fi

##############################################################################
# TEST 7: Report reference_match is true
##############################################################################
REF_MATCH=$(echo "$REPORT" | jq -r '.steps[0].outputs[0].reference_match' 2>/dev/null)
if [ "$REF_MATCH" = "true" ]; then
  pass "T07: reference_match true"
else
  fail "T07: reference_match true" "got $REF_MATCH"
fi

##############################################################################
# TEST 8: Report contains 2 fingerprints (2 passes)
##############################################################################
FP_COUNT=$(echo "$REPORT" | jq -r '.steps[0].outputs[0].fingerprints | length' 2>/dev/null)
if [ "$FP_COUNT" = "2" ]; then
  pass "T08: 2 fingerprints for 2 passes"
else
  fail "T08: 2 fingerprints for 2 passes" "got $FP_COUNT"
fi

##############################################################################
# TEST 9: Non-deterministic pipeline — detects inconsistency
##############################################################################
PIPE2="$WORKDIR/pipe2"
mkdir -p "$PIPE2"
cat > "$PIPE2/gen.sh" << 'GENEOF'
#!/bin/sh
date +%s%N > output.txt
GENEOF
chmod +x "$PIPE2/gen.sh"

cat > "$PIPE2/manifest.json" << 'MEOF'
{
  "name": "nondet-pipe",
  "version": "1.0.0",
  "verification": {"passes": 3, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {
      "id": "gen-random",
      "command": "sh gen.sh",
      "outputs": ["output.txt"]
    }
  ]
}
MEOF

REPORT2=$($TOOL verify "$PIPE2/manifest.json" --pipeline-root "$PIPE2" 2>/dev/null)
EXIT2=$?
if [ $EXIT2 -eq 1 ]; then
  pass "T09: non-deterministic pipeline exits 1"
else
  fail "T09: non-deterministic pipeline exits 1" "exit $EXIT2"
fi

##############################################################################
# TEST 10: Non-deterministic report shows FAIL status
##############################################################################
STATUS2=$(echo "$REPORT2" | jq -r '.overall_status' 2>/dev/null)
if [ "$STATUS2" = "FAIL" ]; then
  pass "T10: non-det report overall_status FAIL"
else
  fail "T10: non-det report overall_status FAIL" "got $STATUS2"
fi

##############################################################################
# TEST 11: Non-deterministic report shows cross_pass_consistent false
##############################################################################
CONS2=$(echo "$REPORT2" | jq -r '.steps[0].outputs[0].cross_pass_consistent' 2>/dev/null)
if [ "$CONS2" = "false" ]; then
  pass "T11: non-det cross_pass_consistent false"
else
  fail "T11: non-det cross_pass_consistent false" "got $CONS2"
fi

##############################################################################
# TEST 12: Multi-step dependency pipeline with topological ordering
##############################################################################
PIPE3="$WORKDIR/pipe3"
mkdir -p "$PIPE3"
echo "raw" > "$PIPE3/raw.txt"
cat > "$PIPE3/step_a.sh" << 'EOF'
#!/bin/sh
cat raw.txt | tr 'a-z' 'A-Z' > mid_a.txt
EOF
cat > "$PIPE3/step_b.sh" << 'EOF'
#!/bin/sh
cat raw.txt | wc -c | tr -d ' ' > mid_b.txt
EOF
cat > "$PIPE3/step_c.sh" << 'EOF'
#!/bin/sh
cat mid_a.txt mid_b.txt > final.txt
EOF
chmod +x "$PIPE3"/*.sh

cat > "$PIPE3/manifest.json" << 'MEOF'
{
  "name": "multi-step",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "step-a", "command": "sh step_a.sh", "inputs": ["raw.txt"], "outputs": ["mid_a.txt"]},
    {"id": "step-b", "command": "sh step_b.sh", "inputs": ["raw.txt"], "outputs": ["mid_b.txt"]},
    {"id": "step-c", "command": "sh step_c.sh", "inputs": ["mid_a.txt", "mid_b.txt"], "outputs": ["final.txt"], "depends_on": ["step-a", "step-b"]}
  ]
}
MEOF

REPORT3=$($TOOL verify "$PIPE3/manifest.json" --pipeline-root "$PIPE3" 2>/dev/null)
EXIT3=$?
if [ $EXIT3 -eq 0 ]; then
  pass "T12: multi-step pipeline passes"
else
  fail "T12: multi-step pipeline passes" "exit $EXIT3"
fi

##############################################################################
# TEST 13: Topological order respects dependencies — step-c after step-a, step-b
##############################################################################
TOPO_LAST=$(echo "$REPORT3" | jq -r '.dependency_analysis.topological_order[-1]' 2>/dev/null)
if [ "$TOPO_LAST" = "step-c" ]; then
  pass "T13: step-c last in topological order"
else
  fail "T13: step-c last in topological order" "got $TOPO_LAST"
fi

##############################################################################
# TEST 14: Topological order alphabetical tie-breaking — step-a before step-b
##############################################################################
TOPO_FIRST=$(echo "$REPORT3" | jq -r '.dependency_analysis.topological_order[0]' 2>/dev/null)
if [ "$TOPO_FIRST" = "step-a" ]; then
  pass "T14: alphabetical tie-break step-a first"
else
  fail "T14: alphabetical tie-break step-a first" "got $TOPO_FIRST"
fi

##############################################################################
# TEST 15: Parallel groups — step-a and step-b in group 0, step-c in group 1
##############################################################################
PG0=$(echo "$REPORT3" | jq -r '.dependency_analysis.parallel_groups[0] | sort | join(",")' 2>/dev/null)
PG1=$(echo "$REPORT3" | jq -r '.dependency_analysis.parallel_groups[1] | join(",")' 2>/dev/null)
if [ "$PG0" = "step-a,step-b" ] && [ "$PG1" = "step-c" ]; then
  pass "T15: parallel groups correct"
else
  fail "T15: parallel groups correct" "group0=$PG0 group1=$PG1"
fi

##############################################################################
# TEST 16: Critical path length = 2 (step-a -> step-c)
##############################################################################
CP_LEN=$(echo "$REPORT3" | jq -r '.dependency_analysis.critical_path | length' 2>/dev/null)
CP_FIRST=$(echo "$REPORT3" | jq -r '.dependency_analysis.critical_path[0]' 2>/dev/null)
CP_LAST=$(echo "$REPORT3" | jq -r '.dependency_analysis.critical_path[-1]' 2>/dev/null)
if [ "$CP_LEN" = "2" ] && [ "$CP_LAST" = "step-c" ]; then
  pass "T16: critical path length 2 ending at step-c"
else
  fail "T16: critical path length 2 ending at step-c" "len=$CP_LEN first=$CP_FIRST last=$CP_LAST"
fi

##############################################################################
# TEST 17: Graph subcommand — JSON format
##############################################################################
GRAPH_JSON=$($TOOL graph "$PIPE3/manifest.json" --format json 2>/dev/null)
G_NODES=$(echo "$GRAPH_JSON" | jq -r '.nodes | join(",")' 2>/dev/null)
if [ "$G_NODES" = "step-a,step-b,step-c" ]; then
  pass "T17: graph JSON nodes sorted"
else
  fail "T17: graph JSON nodes sorted" "got $G_NODES"
fi

##############################################################################
# TEST 18: Graph subcommand — edges
##############################################################################
EDGE_COUNT=$(echo "$GRAPH_JSON" | jq -r '.edges | length' 2>/dev/null)
if [ "$EDGE_COUNT" = "2" ]; then
  pass "T18: graph JSON 2 edges"
else
  fail "T18: graph JSON 2 edges" "got $EDGE_COUNT"
fi

##############################################################################
# TEST 19: Graph subcommand — DOT format
##############################################################################
GRAPH_DOT=$($TOOL graph "$PIPE3/manifest.json" --format dot 2>/dev/null)
if echo "$GRAPH_DOT" | grep -q 'digraph "multi-step"'; then
  pass "T19: graph DOT format header"
else
  fail "T19: graph DOT format header" "missing digraph header"
fi

##############################################################################
# TEST 20: Graph subcommand — DOT contains edges
##############################################################################
if echo "$GRAPH_DOT" | grep -q '"step-a" -> "step-c"'; then
  pass "T20: graph DOT contains edge step-a -> step-c"
else
  fail "T20: graph DOT contains edge step-a -> step-c" "edge not found"
fi

##############################################################################
# TEST 21: Cycle detection
##############################################################################
PIPE4="$WORKDIR/pipe4"
mkdir -p "$PIPE4"
cat > "$PIPE4/manifest.json" << 'MEOF'
{
  "name": "cycle-test",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "alpha", "command": "echo a", "depends_on": ["gamma"]},
    {"id": "beta", "command": "echo b", "depends_on": ["alpha"]},
    {"id": "gamma", "command": "echo c", "depends_on": ["beta"]}
  ]
}
MEOF

CYCLE_ERR=$($TOOL verify "$PIPE4/manifest.json" --pipeline-root "$PIPE4" 2>&1 >/dev/null)
CYCLE_EXIT=$?
if [ $CYCLE_EXIT -eq 2 ]; then
  pass "T21: cycle detection exits 2"
else
  fail "T21: cycle detection exits 2" "exit $CYCLE_EXIT"
fi

##############################################################################
# TEST 22: Cycle error message format
##############################################################################
if echo "$CYCLE_ERR" | grep -q "error: cycle detected:"; then
  pass "T22: cycle error message format"
else
  fail "T22: cycle error message format" "got: $CYCLE_ERR"
fi

##############################################################################
# TEST 23: Invalid manifest — missing name
##############################################################################
cat > "$WORKDIR/bad1.json" << 'MEOF'
{
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {},
  "steps": [{"id": "a", "command": "echo hi"}]
}
MEOF

BAD1_ERR=$($TOOL verify "$WORKDIR/bad1.json" 2>&1 >/dev/null)
BAD1_EXIT=$?
if [ $BAD1_EXIT -eq 2 ]; then
  pass "T23: invalid manifest missing name exits 2"
else
  fail "T23: invalid manifest missing name exits 2" "exit $BAD1_EXIT"
fi

##############################################################################
# TEST 24: Invalid algorithm
##############################################################################
cat > "$WORKDIR/bad2.json" << 'MEOF'
{
  "name": "bad-algo",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "md5", "mode": "full"},
  "environment": {},
  "steps": [{"id": "a", "command": "echo hi"}]
}
MEOF

BAD2_ERR=$($TOOL verify "$WORKDIR/bad2.json" 2>&1 >/dev/null)
if echo "$BAD2_ERR" | grep -q 'error: invalid algorithm'; then
  pass "T24: invalid algorithm error"
else
  fail "T24: invalid algorithm error" "got: $BAD2_ERR"
fi

##############################################################################
# TEST 25: Duplicate step IDs
##############################################################################
cat > "$WORKDIR/bad3.json" << 'MEOF'
{
  "name": "dup-ids",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {},
  "steps": [
    {"id": "same", "command": "echo a"},
    {"id": "same", "command": "echo b"}
  ]
}
MEOF

BAD3_ERR=$($TOOL verify "$WORKDIR/bad3.json" 2>&1 >/dev/null)
if echo "$BAD3_ERR" | grep -q 'error: duplicate step id'; then
  pass "T25: duplicate step id error"
else
  fail "T25: duplicate step id error" "got: $BAD3_ERR"
fi

##############################################################################
# TEST 26: Unknown dependency reference
##############################################################################
cat > "$WORKDIR/bad4.json" << 'MEOF'
{
  "name": "unknown-dep",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {},
  "steps": [
    {"id": "step-a", "command": "echo a", "depends_on": ["nonexistent"]}
  ]
}
MEOF

BAD4_ERR=$($TOOL verify "$WORKDIR/bad4.json" 2>&1 >/dev/null)
if echo "$BAD4_ERR" | grep -q 'error: unknown dependency'; then
  pass "T26: unknown dependency error"
else
  fail "T26: unknown dependency error" "got: $BAD4_ERR"
fi

##############################################################################
# TEST 27: Step failure — command exits non-zero
##############################################################################
PIPE5="$WORKDIR/pipe5"
mkdir -p "$PIPE5"
cat > "$PIPE5/manifest.json" << 'MEOF'
{
  "name": "fail-step",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "bad-step", "command": "exit 1", "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT5=$($TOOL verify "$PIPE5/manifest.json" --pipeline-root "$PIPE5" 2>/dev/null)
EXIT5=$?
STATUS5=$(echo "$REPORT5" | jq -r '.steps[0].status' 2>/dev/null)
if [ $EXIT5 -eq 2 ] && [ "$STATUS5" = "ERROR" ]; then
  pass "T27: failed step status ERROR, exit 2"
else
  fail "T27: failed step status ERROR, exit 2" "exit=$EXIT5 status=$STATUS5"
fi

##############################################################################
# TEST 28: Cascading failure — dependent step errors when dep fails
##############################################################################
PIPE6="$WORKDIR/pipe6"
mkdir -p "$PIPE6"
cat > "$PIPE6/manifest.json" << 'MEOF'
{
  "name": "cascade-fail",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "step-fail", "command": "exit 1"},
    {"id": "step-dep", "command": "echo ok", "depends_on": ["step-fail"], "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT6=$($TOOL verify "$PIPE6/manifest.json" --pipeline-root "$PIPE6" 2>/dev/null)
STATUS6_DEP=$(echo "$REPORT6" | jq -r '.steps[] | select(.id=="step-dep") | .status' 2>/dev/null)
ERR6_DEP=$(echo "$REPORT6" | jq -r '.steps[] | select(.id=="step-dep") | .error_message' 2>/dev/null)
if [ "$STATUS6_DEP" = "ERROR" ] && echo "$ERR6_DEP" | grep -q "dependency failed"; then
  pass "T28: cascading failure propagates"
else
  fail "T28: cascading failure propagates" "status=$STATUS6_DEP err=$ERR6_DEP"
fi

##############################################################################
# TEST 29: Independent branch continues after failure
##############################################################################
PIPE7="$WORKDIR/pipe7"
mkdir -p "$PIPE7"
cat > "$PIPE7/manifest.json" << 'MEOF'
{
  "name": "independent-branch",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "fail-branch", "command": "exit 1"},
    {"id": "ok-branch", "command": "echo success > out.txt", "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT7=$($TOOL verify "$PIPE7/manifest.json" --pipeline-root "$PIPE7" 2>/dev/null)
STATUS7_OK=$(echo "$REPORT7" | jq -r '.steps[] | select(.id=="ok-branch") | .status' 2>/dev/null)
# ok-branch should still have run (it doesn't depend on fail-branch)
if [ "$STATUS7_OK" != "ERROR" ] && [ "$STATUS7_OK" != "SKIPPED" ]; then
  pass "T29: independent branch continues"
else
  fail "T29: independent branch continues" "status=$STATUS7_OK"
fi

##############################################################################
# TEST 30: Report summary fields present
##############################################################################
TOTAL_OUT=$(echo "$REPORT3" | jq -r '.summary.total_outputs' 2>/dev/null)
CONSISTENT_OUT=$(echo "$REPORT3" | jq -r '.summary.consistent_outputs' 2>/dev/null)
STEPS_PASSED=$(echo "$REPORT3" | jq -r '.summary.steps_passed' 2>/dev/null)
if [ "$TOTAL_OUT" = "3" ] && [ "$CONSISTENT_OUT" = "3" ] && [ "$STEPS_PASSED" = "3" ]; then
  pass "T30: report summary fields correct"
else
  fail "T30: report summary fields correct" "total=$TOTAL_OUT consistent=$CONSISTENT_OUT passed=$STEPS_PASSED"
fi

##############################################################################
# TEST 31: Environment normalization — seed, locale, timezone
##############################################################################
PIPE8="$WORKDIR/pipe8"
mkdir -p "$PIPE8"
cat > "$PIPE8/check_env.sh" << 'EOF'
#!/bin/sh
echo "LOCALE=$LC_ALL" > env_out.txt
echo "TZ=$TZ" >> env_out.txt
echo "SEED=$REPRO_SEED" >> env_out.txt
echo "SDE=$SOURCE_DATE_EPOCH" >> env_out.txt
EOF
chmod +x "$PIPE8/check_env.sh"

cat > "$PIPE8/manifest.json" << 'MEOF'
{
  "name": "env-check",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {
    "locale": "C",
    "timezone": "UTC",
    "seed": 42,
    "normalize_timestamps": true
  },
  "steps": [
    {"id": "check-env", "command": "sh check_env.sh", "outputs": ["env_out.txt"]}
  ]
}
MEOF

$TOOL verify "$PIPE8/manifest.json" --pipeline-root "$PIPE8" >/dev/null 2>/dev/null
# The step runs in a temp dir, so we can't directly read the output. Instead, let's create
# a step that writes to a known location and verify via report fingerprint consistency.
# Actually, if environment is set correctly, the output will be deterministic.
REPORT8=$($TOOL verify "$PIPE8/manifest.json" --pipeline-root "$PIPE8" 2>/dev/null)
STATUS8=$(echo "$REPORT8" | jq -r '.overall_status' 2>/dev/null)
if [ "$STATUS8" = "PASS" ]; then
  pass "T31: environment normalization pipeline passes"
else
  fail "T31: environment normalization pipeline passes" "status=$STATUS8"
fi

##############################################################################
# TEST 32: Blocked env vars are unset
##############################################################################
PIPE9="$WORKDIR/pipe9"
mkdir -p "$PIPE9"
cat > "$PIPE9/check_blocked.sh" << 'EOF'
#!/bin/sh
if [ -z "$HOME" ]; then
  echo "HOME_BLOCKED" > result.txt
else
  echo "HOME_NOT_BLOCKED" > result.txt
fi
EOF
chmod +x "$PIPE9/check_blocked.sh"

cat > "$PIPE9/manifest.json" << 'MEOF'
{
  "name": "blocked-env",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {
    "locale": "C",
    "timezone": "UTC",
    "blocked_env_vars": ["HOME"]
  },
  "steps": [
    {"id": "check-blocked", "command": "sh check_blocked.sh", "outputs": ["result.txt"]}
  ]
}
MEOF

REPORT9=$($TOOL verify "$PIPE9/manifest.json" --pipeline-root "$PIPE9" 2>/dev/null)
STATUS9=$(echo "$REPORT9" | jq -r '.overall_status' 2>/dev/null)
CONS9=$(echo "$REPORT9" | jq -r '.steps[0].outputs[0].cross_pass_consistent' 2>/dev/null)
if [ "$STATUS9" = "PASS" ] && [ "$CONS9" = "true" ]; then
  pass "T32: blocked env vars produces consistent output"
else
  fail "T32: blocked env vars produces consistent output" "status=$STATUS9 consistent=$CONS9"
fi

##############################################################################
# TEST 33: Reference mismatch detection
##############################################################################
PIPE10="$WORKDIR/pipe10"
mkdir -p "$PIPE10"
echo "data" > "$PIPE10/input.txt"
cat > "$PIPE10/copy.sh" << 'EOF'
#!/bin/sh
cp input.txt output.txt
EOF
chmod +x "$PIPE10/copy.sh"

cat > "$PIPE10/manifest.json" << 'MEOF'
{
  "name": "ref-mismatch",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "copy", "command": "sh copy.sh", "inputs": ["input.txt"], "outputs": ["output.txt"]}
  ],
  "references": {"output.txt": "sha256:0000000000000000000000000000000000000000000000000000000000000000"}
}
MEOF

REPORT10=$($TOOL verify "$PIPE10/manifest.json" --pipeline-root "$PIPE10" 2>/dev/null)
EXIT10=$?
STATUS10=$(echo "$REPORT10" | jq -r '.overall_status' 2>/dev/null)
REF10=$(echo "$REPORT10" | jq -r '.steps[0].outputs[0].reference_match' 2>/dev/null)
if [ $EXIT10 -eq 1 ] && [ "$STATUS10" = "FAIL" ] && [ "$REF10" = "false" ]; then
  pass "T33: reference mismatch detected"
else
  fail "T33: reference mismatch detected" "exit=$EXIT10 status=$STATUS10 ref_match=$REF10"
fi

##############################################################################
# TEST 34: Targeted mode — only target steps verified
##############################################################################
PIPE11="$WORKDIR/pipe11"
mkdir -p "$PIPE11"
echo "data" > "$PIPE11/input.txt"
cat > "$PIPE11/step_x.sh" << 'EOF'
#!/bin/sh
cat input.txt > mid.txt
EOF
cat > "$PIPE11/step_y.sh" << 'EOF'
#!/bin/sh
cat mid.txt > final.txt
EOF
chmod +x "$PIPE11"/*.sh

cat > "$PIPE11/manifest.json" << 'MEOF'
{
  "name": "targeted-test",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "targeted"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "step-x", "command": "sh step_x.sh", "inputs": ["input.txt"], "outputs": ["mid.txt"]},
    {"id": "step-y", "command": "sh step_y.sh", "inputs": ["mid.txt"], "outputs": ["final.txt"], "depends_on": ["step-x"]},
    {"id": "step-z", "command": "echo isolated > iso.txt", "outputs": ["iso.txt"]}
  ]
}
MEOF

REPORT11=$($TOOL verify "$PIPE11/manifest.json" --pipeline-root "$PIPE11" --steps step-y 2>/dev/null)
# step-z should be SKIPPED (not in target or its deps)
STATUS_Z=$(echo "$REPORT11" | jq -r '.steps[] | select(.id=="step-z") | .status' 2>/dev/null)
if [ "$STATUS_Z" = "SKIPPED" ]; then
  pass "T34: targeted mode skips unrelated steps"
else
  fail "T34: targeted mode skips unrelated steps" "step-z status=$STATUS_Z"
fi

##############################################################################
# TEST 35: Targeted mode — dependency step executed but target verified
##############################################################################
STATUS_X=$(echo "$REPORT11" | jq -r '.steps[] | select(.id=="step-x") | .status' 2>/dev/null)
STATUS_Y=$(echo "$REPORT11" | jq -r '.steps[] | select(.id=="step-y") | .status' 2>/dev/null)
# step-x is a dependency of step-y, should be executed
if [ "$STATUS_X" = "PASS" ] && [ "$STATUS_Y" = "PASS" ]; then
  pass "T35: targeted mode — dep executed, target verified"
else
  fail "T35: targeted mode — dep executed, target verified" "step-x=$STATUS_X step-y=$STATUS_Y"
fi

##############################################################################
# TEST 36: Transitive dependencies in graph
##############################################################################
PIPE12="$WORKDIR/pipe12"
mkdir -p "$PIPE12"
cat > "$PIPE12/manifest.json" << 'MEOF'
{
  "name": "trans-deps",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "a", "command": "echo a"},
    {"id": "b", "command": "echo b", "depends_on": ["a"]},
    {"id": "c", "command": "echo c", "depends_on": ["b"]},
    {"id": "d", "command": "echo d", "depends_on": ["a", "c"]}
  ]
}
MEOF

GRAPH12=$($TOOL graph "$PIPE12/manifest.json" --format json 2>/dev/null)
TRANS_D=$(echo "$GRAPH12" | jq -r '.transitive_deps.d | sort | join(",")' 2>/dev/null)
if [ "$TRANS_D" = "a,b,c" ]; then
  pass "T36: transitive deps of d = a,b,c"
else
  fail "T36: transitive deps of d = a,b,c" "got $TRANS_D"
fi

##############################################################################
# TEST 37: Critical path in linear chain
##############################################################################
CP12=$(echo "$GRAPH12" | jq -r '.critical_path | join(",")' 2>/dev/null)
if [ "$CP12" = "a,b,c,d" ]; then
  pass "T37: critical path a->b->c->d"
else
  fail "T37: critical path a->b->c->d" "got $CP12"
fi

##############################################################################
# TEST 38: Manifest not found error
##############################################################################
NF_ERR=$($TOOL verify "/nonexistent/manifest.json" 2>&1 >/dev/null)
NF_EXIT=$?
if [ $NF_EXIT -eq 2 ] && echo "$NF_ERR" | grep -q "error: manifest not found"; then
  pass "T38: manifest not found error"
else
  fail "T38: manifest not found error" "exit=$NF_EXIT err=$NF_ERR"
fi

##############################################################################
# TEST 39: Invalid JSON error
##############################################################################
echo "not json" > "$WORKDIR/bad.json"
BAD_ERR=$($TOOL verify "$WORKDIR/bad.json" 2>&1 >/dev/null)
BAD_EXIT=$?
if [ $BAD_EXIT -eq 2 ] && echo "$BAD_ERR" | grep -q "error: invalid manifest JSON"; then
  pass "T39: invalid JSON error"
else
  fail "T39: invalid JSON error" "exit=$BAD_EXIT"
fi

##############################################################################
# TEST 40: Report manifest_name and manifest_version present
##############################################################################
MN=$(echo "$REPORT3" | jq -r '.manifest_name' 2>/dev/null)
MV=$(echo "$REPORT3" | jq -r '.manifest_version' 2>/dev/null)
if [ "$MN" = "multi-step" ] && [ "$MV" = "1.0.0" ]; then
  pass "T40: report contains manifest_name and manifest_version"
else
  fail "T40: report contains manifest_name and manifest_version" "name=$MN ver=$MV"
fi

##############################################################################
# TEST 41: Report max_parallelism correct
##############################################################################
MAX_PAR=$(echo "$REPORT3" | jq -r '.dependency_analysis.max_parallelism' 2>/dev/null)
if [ "$MAX_PAR" = "2" ]; then
  pass "T41: max_parallelism = 2"
else
  fail "T41: max_parallelism = 2" "got $MAX_PAR"
fi

##############################################################################
# TEST 42: Step timeout handling
##############################################################################
PIPE13="$WORKDIR/pipe13"
mkdir -p "$PIPE13"
cat > "$PIPE13/manifest.json" << 'MEOF'
{
  "name": "timeout-test",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "slow-step", "command": "sleep 60", "timeout_seconds": 2, "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT13=$($TOOL verify "$PIPE13/manifest.json" --pipeline-root "$PIPE13" 2>/dev/null)
STATUS13=$(echo "$REPORT13" | jq -r '.steps[0].status' 2>/dev/null)
if [ "$STATUS13" = "TIMEOUT" ]; then
  pass "T42: step timeout detected"
else
  fail "T42: step timeout detected" "status=$STATUS13"
fi

##############################################################################
# TEST 43: Report has non_determinism_hints for inconsistent output
##############################################################################
HINT_COUNT=$(echo "$REPORT2" | jq -r '.non_determinism_hints | length' 2>/dev/null)
if [ "$HINT_COUNT" -ge 1 ] 2>/dev/null; then
  pass "T43: non_determinism_hints present for inconsistent output"
else
  fail "T43: non_determinism_hints present for inconsistent output" "count=$HINT_COUNT"
fi

##############################################################################
# TEST 44: Single-pass verification — cross_pass_consistent always true
##############################################################################
PIPE14="$WORKDIR/pipe14"
mkdir -p "$PIPE14"
cat > "$PIPE14/manifest.json" << 'MEOF'
{
  "name": "single-pass",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "gen", "command": "date +%s%N > out.txt", "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT14=$($TOOL verify "$PIPE14/manifest.json" --pipeline-root "$PIPE14" 2>/dev/null)
CONS14=$(echo "$REPORT14" | jq -r '.steps[0].outputs[0].cross_pass_consistent' 2>/dev/null)
if [ "$CONS14" = "true" ]; then
  pass "T44: single-pass cross_pass_consistent always true"
else
  fail "T44: single-pass cross_pass_consistent always true" "got $CONS14"
fi

##############################################################################
# TEST 45: Complex DAG — parallel groups and critical path with diamond
##############################################################################
PIPE15="$WORKDIR/pipe15"
mkdir -p "$PIPE15"
cat > "$PIPE15/manifest.json" << 'MEOF'
{
  "name": "diamond-dag",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "root", "command": "echo root"},
    {"id": "left", "command": "echo left", "depends_on": ["root"]},
    {"id": "mid", "command": "echo mid", "depends_on": ["root"]},
    {"id": "right", "command": "echo right", "depends_on": ["root"]},
    {"id": "merge", "command": "echo merge", "depends_on": ["left", "mid", "right"]}
  ]
}
MEOF

GRAPH15=$($TOOL graph "$PIPE15/manifest.json" --format json 2>/dev/null)
PG15_0=$(echo "$GRAPH15" | jq -r '.parallel_groups[0] | join(",")' 2>/dev/null)
PG15_1=$(echo "$GRAPH15" | jq -r '.parallel_groups[1] | sort | join(",")' 2>/dev/null)
PG15_2=$(echo "$GRAPH15" | jq -r '.parallel_groups[2] | join(",")' 2>/dev/null)
CP15=$(echo "$GRAPH15" | jq -r '.critical_path | join(",")' 2>/dev/null)

if [ "$PG15_0" = "root" ] && [ "$PG15_1" = "left,mid,right" ] && [ "$PG15_2" = "merge" ]; then
  pass "T45a: diamond parallel groups correct"
else
  fail "T45a: diamond parallel groups correct" "g0=$PG15_0 g1=$PG15_1 g2=$PG15_2"
fi

# Critical path: root -> left -> merge (alphabetically smallest)
if [ "$CP15" = "root,left,merge" ]; then
  pass "T45b: diamond critical path correct (lex smallest)"
else
  fail "T45b: diamond critical path correct (lex smallest)" "got $CP15"
fi

##############################################################################
# TEST 46: Env overrides per step
##############################################################################
PIPE16="$WORKDIR/pipe16"
mkdir -p "$PIPE16"
cat > "$PIPE16/check_override.sh" << 'EOF'
#!/bin/sh
echo "$MY_VAR" > out.txt
EOF
chmod +x "$PIPE16/check_override.sh"

cat > "$PIPE16/manifest.json" << 'MEOF'
{
  "name": "env-override",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC", "env_vars": {"MY_VAR": "global"}},
  "steps": [
    {"id": "with-override", "command": "sh check_override.sh", "outputs": ["out.txt"], "env_overrides": {"MY_VAR": "local"}}
  ]
}
MEOF

REPORT16=$($TOOL verify "$PIPE16/manifest.json" --pipeline-root "$PIPE16" 2>/dev/null)
STATUS16=$(echo "$REPORT16" | jq -r '.overall_status' 2>/dev/null)
CONS16=$(echo "$REPORT16" | jq -r '.steps[0].outputs[0].cross_pass_consistent' 2>/dev/null)
if [ "$STATUS16" = "PASS" ] && [ "$CONS16" = "true" ]; then
  pass "T46: env overrides produce consistent output"
else
  fail "T46: env overrides produce consistent output" "status=$STATUS16 cons=$CONS16"
fi

##############################################################################
# TEST 47: Missing output file after step execution
##############################################################################
PIPE17="$WORKDIR/pipe17"
mkdir -p "$PIPE17"
cat > "$PIPE17/manifest.json" << 'MEOF'
{
  "name": "missing-output",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "no-output", "command": "echo hello", "outputs": ["nonexistent.txt"]}
  ]
}
MEOF

REPORT17=$($TOOL verify "$PIPE17/manifest.json" --pipeline-root "$PIPE17" 2>/dev/null)
STATUS17=$(echo "$REPORT17" | jq -r '.steps[0].status' 2>/dev/null)
ERR17=$(echo "$REPORT17" | jq -r '.steps[0].error_message' 2>/dev/null)
if [ "$STATUS17" = "ERROR" ] && echo "$ERR17" | grep -q "missing output"; then
  pass "T47: missing output after step detected"
else
  fail "T47: missing output after step detected" "status=$STATUS17 err=$ERR17"
fi

##############################################################################
# TEST 48: No references — only cross-pass consistency checked
##############################################################################
PIPE18="$WORKDIR/pipe18"
mkdir -p "$PIPE18"
echo "stable" > "$PIPE18/data.txt"
cat > "$PIPE18/manifest.json" << 'MEOF'
{
  "name": "no-refs",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "copy", "command": "cp data.txt out.txt", "inputs": ["data.txt"], "outputs": ["out.txt"]}
  ]
}
MEOF

REPORT18=$($TOOL verify "$PIPE18/manifest.json" --pipeline-root "$PIPE18" 2>/dev/null)
REF18=$(echo "$REPORT18" | jq -r '.steps[0].outputs[0].reference' 2>/dev/null)
MATCH18=$(echo "$REPORT18" | jq -r '.steps[0].outputs[0].reference_match' 2>/dev/null)
if [ "$REF18" = "null" ] && [ "$MATCH18" = "null" ]; then
  pass "T48: no references — reference fields null"
else
  fail "T48: no references — reference fields null" "ref=$REF18 match=$MATCH18"
fi

##############################################################################
##############################################################################
##                                                                          ##
##            ROUND 2 TESTS — Policy Engine + Diff Subcommand              ##
##                                                                          ##
##############################################################################
##############################################################################

##############################################################################
# TEST 49: Manifest with policy section parses without error (exits 0)
##############################################################################
PIPE49="$WORKDIR/pipe49"
mkdir -p "$PIPE49"
echo "data" > "$PIPE49/input.txt"
cat > "$PIPE49/copy.sh" << 'EOF'
#!/bin/sh
cp input.txt output.txt
EOF
chmod +x "$PIPE49/copy.sh"

cat > "$PIPE49/manifest.json" << 'MEOF'
{
  "name": "policy-basic",
  "version": "1.0.0",
  "verification": {"passes": 2, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "copy-step", "command": "sh copy.sh", "inputs": ["input.txt"], "outputs": ["output.txt"]}
  ],
  "policy": {
    "default_action": "strict",
    "rules": [
      {
        "id": "allow-out",
        "type": "allow_variance",
        "params": {"output_pattern": "*.log"},
        "action": "allow"
      }
    ]
  }
}
MEOF

REPORT49=$($TOOL verify "$PIPE49/manifest.json" --pipeline-root "$PIPE49" 2>/dev/null)
EXIT49=$?
if [ $EXIT49 -eq 0 ]; then
  pass "T49: manifest with policy section parses and exits 0"
else
  fail "T49: manifest with policy section parses and exits 0" "exit=$EXIT49"
fi

##############################################################################
# TEST 50: allow_variance rule -> exit 0 for non-deterministic output
#   Pipeline with non-deterministic output matching the allow_variance pattern
#   should exit 0 (policy overrides the would-be failure)
##############################################################################
PIPE50="$WORKDIR/pipe50"
mkdir -p "$PIPE50"
cat > "$PIPE50/gen.sh" << 'GENEOF'
#!/bin/sh
date +%s%N > output.log
GENEOF
chmod +x "$PIPE50/gen.sh"

cat > "$PIPE50/manifest.json" << 'MEOF'
{
  "name": "policy-allow-variance",
  "version": "1.0.0",
  "verification": {"passes": 3, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "gen-nondet", "command": "sh gen.sh", "outputs": ["output.log"]}
  ],
  "policy": {
    "default_action": "strict",
    "rules": [
      {
        "id": "allow-logs",
        "type": "allow_variance",
        "params": {"output_pattern": "*.log"},
        "action": "allow"
      }
    ]
  }
}
MEOF

REPORT50=$($TOOL verify "$PIPE50/manifest.json" --pipeline-root "$PIPE50" 2>/dev/null)
EXIT50=$?
if [ $EXIT50 -eq 0 ]; then
  pass "T50: allow_variance policy -> exit 0 for non-deterministic output"
else
  fail "T50: allow_variance policy -> exit 0 for non-deterministic output" "exit=$EXIT50"
fi

##############################################################################
# TEST 51: policy_evaluation section present in report when policy defined
##############################################################################
PE_PRESENT=$(echo "$REPORT50" | jq 'has("policy_evaluation")' 2>/dev/null)
if [ "$PE_PRESENT" = "true" ]; then
  pass "T51: policy_evaluation section present in report when policy defined"
else
  fail "T51: policy_evaluation section present in report when policy defined" "has=$PE_PRESENT"
fi

##############################################################################
# TEST 52: policy_evaluation contains policy_overall_status field
##############################################################################
POS52=$(echo "$REPORT50" | jq -r '.policy_evaluation.policy_overall_status // "MISSING"' 2>/dev/null)
if [ "$POS52" != "null" ] && [ "$POS52" != "MISSING" ] && [ -n "$POS52" ]; then
  pass "T52: policy_evaluation contains policy_overall_status"
else
  fail "T52: policy_evaluation contains policy_overall_status" "value=$POS52"
fi

##############################################################################
# TEST 53: No policy section -> no policy_evaluation field in report
##############################################################################
# Use a Round 1-style pipeline with no policy
PIPE53="$WORKDIR/pipe53"
mkdir -p "$PIPE53"
echo "hello" > "$PIPE53/input.txt"
cat > "$PIPE53/run.sh" << 'EOF'
#!/bin/sh
cp input.txt output.txt
EOF
chmod +x "$PIPE53/run.sh"
cat > "$PIPE53/manifest.json" << 'MEOF'
{
  "name": "no-policy",
  "version": "1.0.0",
  "verification": {"passes": 1, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "copy", "command": "sh run.sh", "inputs": ["input.txt"], "outputs": ["output.txt"]}
  ]
}
MEOF

REPORT53=$($TOOL verify "$PIPE53/manifest.json" --pipeline-root "$PIPE53" 2>/dev/null)
PE_ABSENT=$(echo "$REPORT53" | jq 'has("policy_evaluation")' 2>/dev/null)
PE_VAL=$(echo "$REPORT53" | jq -r '.policy_evaluation' 2>/dev/null)
if [ "$PE_ABSENT" = "false" ]; then
  pass "T53: no policy section -> no policy_evaluation field"
else
  if [ "$PE_VAL" = "null" ]; then
    pass "T53: no policy section -> no policy_evaluation field"
  else
    fail "T53: no policy section -> no policy_evaluation field" "has=$PE_ABSENT val=$PE_VAL"
  fi
fi

##############################################################################
##############################################################################
##              DIFF SUBCOMMAND TESTS (T54-T61)                            ##
##############################################################################
##############################################################################

# Helper: create report JSON files for diff testing
DIFF_DIR="$WORKDIR/diff_tests"
mkdir -p "$DIFF_DIR"

##############################################################################
# TEST 54: Basic diff of two identical reports -> no regressions, exit 0
##############################################################################
cat > "$DIFF_DIR/baseline_identical.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {
          "path": "output.txt",
          "fingerprints": ["sha256:abc123"],
          "cross_pass_consistent": true,
          "reference_match": true
        }
      ]
    }
  ]
}
JEOF
cp "$DIFF_DIR/baseline_identical.json" "$DIFF_DIR/current_identical.json"

DIFF54=$($TOOL diff "$DIFF_DIR/baseline_identical.json" "$DIFF_DIR/current_identical.json" 2>/dev/null)
EXIT54=$?
REG54=$(echo "$DIFF54" | jq -r '.summary.regressions' 2>/dev/null)
if [ $EXIT54 -eq 0 ] && [ "$REG54" = "0" ]; then
  pass "T54: diff of identical reports -> no regressions, exit 0"
else
  fail "T54: diff of identical reports -> no regressions, exit 0" "exit=$EXIT54 regressions=$REG54"
fi

##############################################################################
# TEST 55: Diff detecting regression (PASS->FAIL) -> regressions >= 1
##############################################################################
cat > "$DIFF_DIR/baseline_regression.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {
          "path": "output.txt",
          "fingerprints": ["sha256:abc123"],
          "cross_pass_consistent": true,
          "reference_match": true
        }
      ]
    }
  ]
}
JEOF

cat > "$DIFF_DIR/current_regression.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "FAIL",
      "outputs": [
        {
          "path": "output.txt",
          "fingerprints": ["sha256:def456"],
          "cross_pass_consistent": false,
          "reference_match": false
        }
      ]
    }
  ]
}
JEOF

DIFF55=$($TOOL diff "$DIFF_DIR/baseline_regression.json" "$DIFF_DIR/current_regression.json" 2>/dev/null)
EXIT55=$?
REG55=$(echo "$DIFF55" | jq -r '.summary.regressions' 2>/dev/null)
if [ "$REG55" -ge 1 ] 2>/dev/null; then
  pass "T55: diff detecting regression PASS->FAIL -> regressions >= 1"
else
  fail "T55: diff detecting regression PASS->FAIL -> regressions >= 1" "exit=$EXIT55 reg=$REG55"
fi

##############################################################################
# TEST 56: Diff detecting improvement (FAIL->PASS) -> exit 0, improvements >= 1
##############################################################################
cat > "$DIFF_DIR/baseline_improve.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "FAIL",
      "outputs": [
        {
          "path": "output.txt",
          "fingerprints": ["sha256:abc123"],
          "cross_pass_consistent": false,
          "reference_match": false
        }
      ]
    }
  ]
}
JEOF

cat > "$DIFF_DIR/current_improve.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {
          "path": "output.txt",
          "fingerprints": ["sha256:def456"],
          "cross_pass_consistent": true,
          "reference_match": true
        }
      ]
    }
  ]
}
JEOF

DIFF56=$($TOOL diff "$DIFF_DIR/baseline_improve.json" "$DIFF_DIR/current_improve.json" 2>/dev/null)
EXIT56=$?
IMP56=$(echo "$DIFF56" | jq -r '.summary.improvements' 2>/dev/null)
if [ $EXIT56 -eq 0 ] && [ "$IMP56" -ge 1 ] 2>/dev/null; then
  pass "T56: diff detecting improvement FAIL->PASS -> exit 0, improvements >= 1"
else
  fail "T56: diff detecting improvement FAIL->PASS -> exit 0, improvements >= 1" "exit=$EXIT56 imp=$IMP56"
fi

##############################################################################
# TEST 57: Diff with added step -> step_changes shows "added"
##############################################################################
cat > "$DIFF_DIR/baseline_added.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {"path": "a.txt", "fingerprints": ["sha256:aaa"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

cat > "$DIFF_DIR/current_added.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {"path": "a.txt", "fingerprints": ["sha256:aaa"], "cross_pass_consistent": true}
      ]
    },
    {
      "id": "step-b",
      "status": "PASS",
      "outputs": [
        {"path": "b.txt", "fingerprints": ["sha256:bbb"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

DIFF57=$($TOOL diff "$DIFF_DIR/baseline_added.json" "$DIFF_DIR/current_added.json" 2>/dev/null)
CHANGE57=$(echo "$DIFF57" | jq -r '.step_changes[] | select(.step_id=="step-b") | .change_type' 2>/dev/null)
if [ "$CHANGE57" = "added" ]; then
  pass "T57: diff with added step shows 'added'"
else
  fail "T57: diff with added step shows 'added'" "change_type=$CHANGE57"
fi

##############################################################################
# TEST 58: Diff with removed step -> step_changes shows "removed"
##############################################################################
cat > "$DIFF_DIR/baseline_removed.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {"path": "a.txt", "fingerprints": ["sha256:aaa"], "cross_pass_consistent": true}
      ]
    },
    {
      "id": "step-b",
      "status": "PASS",
      "outputs": [
        {"path": "b.txt", "fingerprints": ["sha256:bbb"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

cat > "$DIFF_DIR/current_removed.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {
      "id": "step-a",
      "status": "PASS",
      "outputs": [
        {"path": "a.txt", "fingerprints": ["sha256:aaa"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

DIFF58=$($TOOL diff "$DIFF_DIR/baseline_removed.json" "$DIFF_DIR/current_removed.json" 2>/dev/null)
CHANGE58=$(echo "$DIFF58" | jq -r '.step_changes[] | select(.step_id=="step-b") | .change_type' 2>/dev/null)
if [ "$CHANGE58" = "removed" ]; then
  pass "T58: diff with removed step shows 'removed'"
else
  fail "T58: diff with removed step shows 'removed'" "change_type=$CHANGE58"
fi

##############################################################################
# TEST 59: Diff summary counts — steps_added and steps_removed correct
#   1 added, 1 removed, 1 modified (regression), 1 unchanged
##############################################################################
cat > "$DIFF_DIR/baseline_counts.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {
      "id": "alpha",
      "status": "PASS",
      "outputs": [
        {"path": "alpha.txt", "fingerprints": ["sha256:a1"], "cross_pass_consistent": true}
      ]
    },
    {
      "id": "beta",
      "status": "PASS",
      "outputs": [
        {"path": "beta.txt", "fingerprints": ["sha256:b1"], "cross_pass_consistent": true}
      ]
    },
    {
      "id": "gamma",
      "status": "PASS",
      "outputs": [
        {"path": "gamma.txt", "fingerprints": ["sha256:g1"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

cat > "$DIFF_DIR/current_counts.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {
      "id": "alpha",
      "status": "PASS",
      "outputs": [
        {"path": "alpha.txt", "fingerprints": ["sha256:a1"], "cross_pass_consistent": true}
      ]
    },
    {
      "id": "beta",
      "status": "FAIL",
      "outputs": [
        {"path": "beta.txt", "fingerprints": ["sha256:b2"], "cross_pass_consistent": false}
      ]
    },
    {
      "id": "delta",
      "status": "PASS",
      "outputs": [
        {"path": "delta.txt", "fingerprints": ["sha256:d1"], "cross_pass_consistent": true}
      ]
    }
  ]
}
JEOF

DIFF59=$($TOOL diff "$DIFF_DIR/baseline_counts.json" "$DIFF_DIR/current_counts.json" 2>/dev/null)
SA59=$(echo "$DIFF59" | jq -r '.summary.steps_added' 2>/dev/null)
SR59=$(echo "$DIFF59" | jq -r '.summary.steps_removed' 2>/dev/null)
REG59=$(echo "$DIFF59" | jq -r '.summary.regressions' 2>/dev/null)
# alpha: unchanged, beta: modified (PASS->FAIL = regression), gamma: removed, delta: added
if [ "$SA59" = "1" ] && [ "$SR59" = "1" ] && [ "$REG59" -ge 1 ] 2>/dev/null; then
  pass "T59: diff summary counts correct (added=1, removed=1, regressions>=1)"
else
  fail "T59: diff summary counts correct" "added=$SA59 removed=$SR59 reg=$REG59"
fi

##############################################################################
# TEST 60: Diff with missing baseline file -> exit 2 with error
##############################################################################
DIFF60_ERR=$($TOOL diff "/nonexistent/baseline.json" "$DIFF_DIR/current_identical.json" 2>&1 >/dev/null)
DIFF60_EXIT=$?
if [ $DIFF60_EXIT -eq 2 ] && echo "$DIFF60_ERR" | grep -qi "error"; then
  pass "T60: diff with missing baseline file -> exit 2 with error"
else
  fail "T60: diff with missing baseline file -> exit 2 with error" "exit=$DIFF60_EXIT err=$DIFF60_ERR"
fi

##############################################################################
# TEST 61: step_changes sorted alphabetically by step_id
##############################################################################
cat > "$DIFF_DIR/baseline_sorted.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "zebra", "status": "PASS", "outputs": []},
    {"id": "alpha", "status": "PASS", "outputs": []},
    {"id": "mango", "status": "PASS", "outputs": []}
  ]
}
JEOF

cat > "$DIFF_DIR/current_sorted.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.1.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "zebra", "status": "PASS", "outputs": []},
    {"id": "alpha", "status": "PASS", "outputs": []},
    {"id": "mango", "status": "PASS", "outputs": []}
  ]
}
JEOF

DIFF61=$($TOOL diff "$DIFF_DIR/baseline_sorted.json" "$DIFF_DIR/current_sorted.json" 2>/dev/null)
STEP_IDS61=$(echo "$DIFF61" | jq -r '[.step_changes[].step_id] | join(",")' 2>/dev/null)
if [ "$STEP_IDS61" = "alpha,mango,zebra" ]; then
  pass "T61: step_changes sorted alphabetically by step_id"
else
  fail "T61: step_changes sorted alphabetically by step_id" "order=$STEP_IDS61"
fi

##############################################################################
##############################################################################
##                                                                          ##
##     ROUND 3 TESTS — Corrections + Summary Subcommand (T62-T71)         ##
##                                                                          ##
##############################################################################
##############################################################################

##############################################################################
# TEST 62: CORRECTION — policy engine preserves raw overall_status=FAIL
#   Non-deterministic pipeline with allow_variance policy:
#   raw overall_status MUST be FAIL, exit code 0 (from policy)
##############################################################################
PIPE62="$WORKDIR/pipe62"
mkdir -p "$PIPE62"
cat > "$PIPE62/gen.sh" << 'GENEOF'
#!/bin/sh
date +%s%N > output.log
GENEOF
chmod +x "$PIPE62/gen.sh"

cat > "$PIPE62/manifest.json" << 'MEOF'
{
  "name": "correction-raw-status",
  "version": "1.0.0",
  "verification": {"passes": 3, "algorithm": "sha256", "mode": "full"},
  "environment": {"locale": "C", "timezone": "UTC"},
  "steps": [
    {"id": "gen-nondet", "command": "sh gen.sh", "outputs": ["output.log"]}
  ],
  "policy": {
    "default_action": "strict",
    "rules": [
      {
        "id": "allow-logs",
        "type": "allow_variance",
        "params": {"output_pattern": "*.log"},
        "action": "allow"
      }
    ]
  }
}
MEOF

REPORT62=$($TOOL verify "$PIPE62/manifest.json" --pipeline-root "$PIPE62" 2>/dev/null)
EXIT62=$?
RAW62=$(echo "$REPORT62" | jq -r '.overall_status' 2>/dev/null)
if [ $EXIT62 -eq 0 ] && [ "$RAW62" = "FAIL" ]; then
  pass "T62: correction — raw overall_status=FAIL preserved despite policy exit 0"
else
  fail "T62: correction — raw overall_status=FAIL preserved despite policy exit 0" "exit=$EXIT62 raw=$RAW62"
fi

##############################################################################
# TEST 63: CORRECTION — diff exit code 1 when regressions detected
##############################################################################
DIFF63=$($TOOL diff "$DIFF_DIR/baseline_regression.json" "$DIFF_DIR/current_regression.json" 2>/dev/null)
EXIT63=$?
REG63=$(echo "$DIFF63" | jq -r '.summary.regressions' 2>/dev/null)
if [ $EXIT63 -eq 1 ] && [ "$REG63" -ge 1 ] 2>/dev/null; then
  pass "T63: correction — diff exit code 1 when regressions detected"
else
  fail "T63: correction — diff exit code 1 when regressions detected" "exit=$EXIT63 reg=$REG63"
fi

##############################################################################
# TEST 64: summary of single PASS report -> exit 0, correct stats
##############################################################################
SUMDIR="$WORKDIR/summary_tests"
mkdir -p "$SUMDIR"

# Create a PASS report
cat > "$SUMDIR/pass_report.json" << 'JEOF'
{
  "manifest_name": "my-pipeline",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "step-a", "status": "PASS", "outputs": []},
    {"id": "step-b", "status": "PASS", "outputs": []}
  ]
}
JEOF

SUM64=$($TOOL summary "$SUMDIR/pass_report.json" 2>/dev/null)
EXIT64=$?
RL64=$(echo "$SUM64" | jq '.reports | length' 2>/dev/null)
RS64=$(echo "$SUM64" | jq -r '.reports[0].overall_status' 2>/dev/null)
AP64=$(echo "$SUM64" | jq -r '.aggregate.all_passing' 2>/dev/null)
if [ $EXIT64 -eq 0 ] && [ "$RL64" = "1" ] && [ "$RS64" = "PASS" ] && [ "$AP64" = "true" ]; then
  pass "T64: summary of single PASS report -> correct stats, exit 0"
else
  fail "T64: summary of single PASS report -> correct stats, exit 0" "exit=$EXIT64 len=$RL64 status=$RS64 all_passing=$AP64"
fi

##############################################################################
# TEST 65: summary of single FAIL report -> exit 1
##############################################################################
cat > "$SUMDIR/fail_report.json" << 'JEOF'
{
  "manifest_name": "failing-pipe",
  "manifest_version": "2.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "step-a", "status": "PASS", "outputs": []},
    {"id": "step-b", "status": "FAIL", "outputs": []},
    {"id": "step-c", "status": "ERROR", "outputs": []}
  ]
}
JEOF

SUM65=$($TOOL summary "$SUMDIR/fail_report.json" 2>/dev/null)
EXIT65=$?
RS65=$(echo "$SUM65" | jq -r '.reports[0].overall_status' 2>/dev/null)
AP65=$(echo "$SUM65" | jq -r '.aggregate.all_passing' 2>/dev/null)
if [ $EXIT65 -eq 1 ] && [ "$RS65" = "FAIL" ] && [ "$AP65" = "false" ]; then
  pass "T65: summary of FAIL report -> exit 1, correct fail_count"
else
  fail "T65: summary of FAIL report -> exit 1, correct fail_count" "exit=$EXIT65 status=$RS65 all_passing=$AP65"
fi

##############################################################################
# TEST 66: summary with multiple reports -> aggregate stats correct
##############################################################################
SUM66=$($TOOL summary "$SUMDIR/pass_report.json" "$SUMDIR/fail_report.json" 2>/dev/null)
EXIT66=$?
TR66=$(echo "$SUM66" | jq -r '.aggregate.total_reports' 2>/dev/null)
TS66=$(echo "$SUM66" | jq -r '.aggregate.total_steps' 2>/dev/null)
# 2 reports: pass_report has 2 PASS steps, fail_report has 1 PASS + 2 non-PASS
# total_steps=5, total_reports=2
if [ $EXIT66 -eq 1 ] && [ "$TR66" = "2" ] && [ "$TS66" = "5" ]; then
  pass "T66: summary with multiple reports -> correct aggregate stats"
else
  fail "T66: summary with multiple reports -> correct aggregate stats" "exit=$EXIT66 reports=$TR66 steps=$TS66"
fi

##############################################################################
# TEST 67: summary text format has correct structure
##############################################################################
SUM67=$($TOOL summary "$SUMDIR/pass_report.json" --format text 2>/dev/null)
HAS_NAME67=$(echo "$SUM67" | grep -c 'my-pipeline')
HAS_STATUS67=$(echo "$SUM67" | grep -c 'PASS')
HAS_SEP67=$(echo "$SUM67" | grep -c '\-\-\-')
if [ "$HAS_NAME67" -ge 1 ] && [ "$HAS_STATUS67" -ge 1 ] && [ "$HAS_SEP67" -ge 1 ]; then
  pass "T67: summary text format has correct structure"
else
  fail "T67: summary text format has correct structure" "name=$HAS_NAME67 status=$HAS_STATUS67 sep=$HAS_SEP67"
fi

##############################################################################
# TEST 68: summary with missing file -> exit 2
##############################################################################
SUM68_ERR=$($TOOL summary "/nonexistent/report.json" 2>&1 >/dev/null)
SUM68_EXIT=$?
if [ $SUM68_EXIT -eq 2 ] && echo "$SUM68_ERR" | grep -qi "error"; then
  pass "T68: summary with missing file -> exit 2 with error"
else
  fail "T68: summary with missing file -> exit 2 with error" "exit=$SUM68_EXIT err=$SUM68_ERR"
fi

##############################################################################
# TEST 69: summary with no arguments -> exit 2
##############################################################################
SUM69_ERR=$($TOOL summary 2>&1 >/dev/null)
SUM69_EXIT=$?
if [ $SUM69_EXIT -eq 2 ]; then
  pass "T69: summary with no arguments -> exit 2"
else
  fail "T69: summary with no arguments -> exit 2" "exit=$SUM69_EXIT"
fi

##############################################################################
# TEST 70: summary total_pass and total_fail in aggregate
##############################################################################
TP70=$(echo "$SUM66" | jq -r '.aggregate.total_pass' 2>/dev/null)
TF70=$(echo "$SUM66" | jq -r '.aggregate.total_fail' 2>/dev/null)
# pass_report: 2 PASS. fail_report: 1 PASS + 2 non-PASS. total_pass=3, total_fail=2
if [ "$TP70" = "3" ] && [ "$TF70" = "2" ]; then
  pass "T70: summary aggregate total_pass and total_fail"
else
  fail "T70: summary aggregate total_pass and total_fail" "total_pass=$TP70 total_fail=$TF70"
fi

##############################################################################
# TEST 71: summary reports ordered by input order
##############################################################################
N0_71=$(echo "$SUM66" | jq -r '.reports[0].manifest_name' 2>/dev/null)
N1_71=$(echo "$SUM66" | jq -r '.reports[1].manifest_name' 2>/dev/null)
if [ "$N0_71" = "my-pipeline" ] && [ "$N1_71" = "failing-pipe" ]; then
  pass "T71: summary reports ordered by input order"
else
  fail "T71: summary reports ordered by input order" "r0=$N0_71 r1=$N1_71"
fi

##############################################################################
##############################################################################
##                                                                          ##
##     ROUND 4 TESTS — Trend Subcommand (T72-T81)                         ##
##                                                                          ##
##############################################################################
##############################################################################

TRENDDIR="$WORKDIR/trend_tests"
mkdir -p "$TRENDDIR"

# Create 3 reports for trend analysis
cat > "$TRENDDIR/r1.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "build", "status": "PASS", "outputs": []},
    {"id": "test", "status": "PASS", "outputs": []},
    {"id": "deploy", "status": "PASS", "outputs": []}
  ]
}
JEOF

cat > "$TRENDDIR/r2.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "build", "status": "PASS", "outputs": []},
    {"id": "test", "status": "FAIL", "outputs": []},
    {"id": "deploy", "status": "PASS", "outputs": []}
  ]
}
JEOF

cat > "$TRENDDIR/r3.json" << 'JEOF'
{
  "manifest_name": "test-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-03T00:00:00Z",
  "steps": [
    {"id": "build", "status": "PASS", "outputs": []},
    {"id": "test", "status": "PASS", "outputs": []},
    {"id": "deploy", "status": "FAIL", "outputs": []}
  ]
}
JEOF

##############################################################################
# TEST 72: trend — output contains "stable" classification
##############################################################################
TREND72=$($TOOL trend "$TRENDDIR/r1.json" "$TRENDDIR/r2.json" "$TRENDDIR/r3.json" 2>/dev/null)
EXIT72=$?
HAS_STABLE72=$(echo "$TREND72" | grep -c '"stable"')
if [ "$HAS_STABLE72" -ge 1 ]; then
  pass "T72: trend — stable step classified correctly"
else
  fail "T72: trend — stable step classified correctly" "has_stable=$HAS_STABLE72"
fi

##############################################################################
# TEST 73: trend — output contains "flaky" classification
##############################################################################
# "test" goes PASS->FAIL->PASS = 2 changes = flaky
HAS_FLAKY73=$(echo "$TREND72" | grep -c '"flaky"')
if [ "$HAS_FLAKY73" -ge 1 ]; then
  pass "T73: trend — flaky step classified correctly"
else
  fail "T73: trend — flaky step classified correctly" "has_flaky=$HAS_FLAKY73"
fi

##############################################################################
# TEST 74: trend — output contains "degrading" classification
##############################################################################
# "deploy" goes PASS->PASS->FAIL = 1 change, last(FAIL=3) < first(PASS=4) = degrading
HAS_DEG74=$(echo "$TREND72" | grep -c '"degrading"')
if [ "$HAS_DEG74" -ge 1 ]; then
  pass "T74: trend — degrading step classified correctly"
else
  fail "T74: trend — degrading step classified correctly" "has_degrading=$HAS_DEG74"
fi

##############################################################################
# TEST 75: trend — improving step (FAIL->FAIL->PASS)
##############################################################################
cat > "$TRENDDIR/i1.json" << 'JEOF'
{
  "manifest_name": "imp-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "alpha", "status": "FAIL", "outputs": []}
  ]
}
JEOF
cat > "$TRENDDIR/i2.json" << 'JEOF'
{
  "manifest_name": "imp-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "alpha", "status": "FAIL", "outputs": []}
  ]
}
JEOF
cat > "$TRENDDIR/i3.json" << 'JEOF'
{
  "manifest_name": "imp-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-03T00:00:00Z",
  "steps": [
    {"id": "alpha", "status": "PASS", "outputs": []}
  ]
}
JEOF
TREND75=$($TOOL trend "$TRENDDIR/i1.json" "$TRENDDIR/i2.json" "$TRENDDIR/i3.json" 2>/dev/null)
IC75=$(echo "$TREND75" | jq -r '.aggregate.improving_count' 2>/dev/null)
if [ "$IC75" = "1" ]; then
  pass "T75: trend — improving step classified correctly"
else
  fail "T75: trend — improving step classified correctly" "improving_count=$IC75"
fi

##############################################################################
# TEST 76: trend — aggregate counts correct
##############################################################################
# From TREND72: build=stable, test=flaky, deploy=degrading
AGG_TOTAL=$(echo "$TREND72" | jq -r '.aggregate.total_steps_tracked' 2>/dev/null)
AGG_STABLE=$(echo "$TREND72" | jq -r '.aggregate.stable_count' 2>/dev/null)
AGG_FLAKY=$(echo "$TREND72" | jq -r '.aggregate.flaky_count' 2>/dev/null)
AGG_DEG=$(echo "$TREND72" | jq -r '.aggregate.degrading_count' 2>/dev/null)
if [ "$AGG_TOTAL" = "3" ] && [ "$AGG_STABLE" = "1" ] && [ "$AGG_FLAKY" = "1" ] && [ "$AGG_DEG" = "1" ]; then
  pass "T76: trend — aggregate counts correct"
else
  fail "T76: trend — aggregate counts correct" "total=$AGG_TOTAL stable=$AGG_STABLE flaky=$AGG_FLAKY deg=$AGG_DEG"
fi

##############################################################################
# TEST 77: trend — exit 1 when flaky/degrading steps exist
##############################################################################
if [ $EXIT72 -eq 1 ]; then
  pass "T77: trend — exit 1 when flaky or degrading steps exist"
else
  fail "T77: trend — exit 1 when flaky or degrading steps exist" "exit=$EXIT72"
fi

##############################################################################
# TEST 78: trend — exit 0 when only stable/improving
##############################################################################
TREND78=$($TOOL trend "$TRENDDIR/i1.json" "$TRENDDIR/i2.json" "$TRENDDIR/i3.json" 2>/dev/null)
EXIT78=$?
# i1->i2->i3: alpha goes FAIL->FAIL->PASS = improving (not degrading/flaky)
if [ $EXIT78 -eq 0 ]; then
  pass "T78: trend — exit 0 when only stable or improving"
else
  fail "T78: trend — exit 0 when only stable or improving" "exit=$EXIT78"
fi

##############################################################################
# TEST 79: trend — overall_stability is valid number
##############################################################################
OS79=$(echo "$TREND72" | jq -r '.aggregate.overall_stability' 2>/dev/null)
VALID79=$(echo "$OS79" | awk '{if ($1 >= 0.0 && $1 <= 1.0) print "yes"; else print "no"}')
if [ "$VALID79" = "yes" ]; then
  pass "T79: trend — overall_stability is valid number"
else
  fail "T79: trend — overall_stability is valid number" "overall_stability=$OS79"
fi

##############################################################################
# TEST 80: trend — fewer than 2 reports -> exit 2
##############################################################################
TREND80_ERR=$($TOOL trend "$TRENDDIR/r1.json" 2>&1 >/dev/null)
EXIT80=$?
if [ $EXIT80 -eq 2 ]; then
  pass "T80: trend — fewer than 2 reports exits 2"
else
  fail "T80: trend — fewer than 2 reports exits 2" "exit=$EXIT80"
fi

##############################################################################
# TEST 81: trend — step not in all reports has null in statuses
##############################################################################
cat > "$TRENDDIR/partial1.json" << 'JEOF'
{
  "manifest_name": "partial-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "step-x", "status": "PASS", "outputs": []}
  ]
}
JEOF
cat > "$TRENDDIR/partial2.json" << 'JEOF'
{
  "manifest_name": "partial-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "step-y", "status": "PASS", "outputs": []}
  ]
}
JEOF
TREND81=$($TOOL trend "$TRENDDIR/partial1.json" "$TRENDDIR/partial2.json" 2>/dev/null)
# partial reports: 2 steps total, each appearing in only 1 of 2 reports
TST81=$(echo "$TREND81" | jq -r '.aggregate.total_steps_tracked' 2>/dev/null)
if [ "$TST81" = "2" ]; then
  pass "T81: trend — step absent from report has null in statuses"
else
  fail "T81: trend — step absent from report has null in statuses" "total_steps=$TST81"
fi


##############################################################################
##############################################################################
##                                                                          ##
##     ROUND 5 TESTS — Trend Rank Correction + Slice Subcommand (T82-T91) ##
##                                                                          ##
##############################################################################
##############################################################################

##############################################################################
# TEST 82: trend — TIMEOUT->FAIL is "degrading" under corrected ranks
##############################################################################
R5TDIR="$WORKDIR/r5_trend"
mkdir -p "$R5TDIR"
cat > "$R5TDIR/tf1.json" << 'JEOF'
{
  "manifest_name": "rank-test",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "alpha", "status": "TIMEOUT", "outputs": []}
  ]
}
JEOF
cat > "$R5TDIR/tf2.json" << 'JEOF'
{
  "manifest_name": "rank-test",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "alpha", "status": "FAIL", "outputs": []}
  ]
}
JEOF
TREND82=$($TOOL trend "$R5TDIR/tf1.json" "$R5TDIR/tf2.json" 2>/dev/null)
HAS_DEG82=$(echo "$TREND82" | grep -c '"degrading"')
if [ "$HAS_DEG82" -ge 1 ]; then
  pass "T82: trend — TIMEOUT to FAIL classified as degrading"
else
  fail "T82: trend — TIMEOUT to FAIL classified as degrading" "has_degrading=$HAS_DEG82"
fi

##############################################################################
# TEST 83: trend — FAIL->TIMEOUT is "improving" under corrected ranks
##############################################################################
cat > "$R5TDIR/ft1.json" << 'JEOF'
{
  "manifest_name": "rank-test2",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "beta", "status": "FAIL", "outputs": []}
  ]
}
JEOF
cat > "$R5TDIR/ft2.json" << 'JEOF'
{
  "manifest_name": "rank-test2",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "beta", "status": "TIMEOUT", "outputs": []}
  ]
}
JEOF
TREND83=$($TOOL trend "$R5TDIR/ft1.json" "$R5TDIR/ft2.json" 2>/dev/null)
HAS_IMP83=$(echo "$TREND83" | grep -c '"improving"')
if [ "$HAS_IMP83" -ge 1 ]; then
  pass "T83: trend — FAIL to TIMEOUT classified as improving"
else
  fail "T83: trend — FAIL to TIMEOUT classified as improving" "has_improving=$HAS_IMP83"
fi

##############################################################################
# Create a report for slice testing
##############################################################################
R5SDIR="$WORKDIR/r5_slice"
mkdir -p "$R5SDIR"
cat > "$R5SDIR/report.json" << 'JEOF'
{
  "manifest_name": "slice-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "build", "status": "PASS", "outputs": []},
    {"id": "test", "status": "FAIL", "outputs": []},
    {"id": "lint", "status": "PASS", "outputs": []},
    {"id": "deploy", "status": "ERROR", "outputs": []},
    {"id": "notify", "status": "PASS", "outputs": []}
  ]
}
JEOF

##############################################################################
# TEST 84: slice — filter PASS steps, exit 0
##############################################################################
SLICE84=$($TOOL slice "$R5SDIR/report.json" --status PASS 2>/dev/null)
EXIT84=$?
MC84=$(echo "$SLICE84" | jq -r '.matched_count' 2>/dev/null)
if [ $EXIT84 -eq 0 ] && [ "$MC84" = "3" ]; then
  pass "T84: slice — PASS filter returns 3 matches"
else
  fail "T84: slice — PASS filter returns 3 matches" "exit=$EXIT84 matched_count=$MC84"
fi

##############################################################################
# TEST 85: slice — filter FAIL steps contains FAIL in output
##############################################################################
SLICE85=$($TOOL slice "$R5SDIR/report.json" --status FAIL 2>/dev/null)
EXIT85=$?
HAS_FAIL85=$(echo "$SLICE85" | grep -c '"FAIL"')
MC85=$(echo "$SLICE85" | jq -r '.matched_count' 2>/dev/null)
if [ $EXIT85 -eq 0 ] && [ "$MC85" = "1" ] && [ "$HAS_FAIL85" -ge 1 ]; then
  pass "T85: slice — FAIL filter returns 1 match"
else
  fail "T85: slice — FAIL filter returns 1 match" "exit=$EXIT85 matched=$MC85 has_fail=$HAS_FAIL85"
fi

##############################################################################
# TEST 86: slice — filter SKIPPED (no matches) -> exit 1
##############################################################################
$TOOL slice "$R5SDIR/report.json" --status SKIPPED >/dev/null 2>/dev/null
EXIT86=$?
if [ $EXIT86 -eq 1 ]; then
  pass "T86: slice — no matches exits 1"
else
  fail "T86: slice — no matches exits 1" "exit=$EXIT86"
fi

##############################################################################
# TEST 87: slice — non-existent file -> exit 2
##############################################################################
$TOOL slice "$R5SDIR/nope.json" --status PASS >/dev/null 2>/dev/null
EXIT87=$?
if [ $EXIT87 -eq 2 ]; then
  pass "T87: slice — missing file exits 2"
else
  fail "T87: slice — missing file exits 2" "exit=$EXIT87"
fi

##############################################################################
# TEST 88: slice — multiple --status flags (PASS + ERROR)
##############################################################################
SLICE88=$($TOOL slice "$R5SDIR/report.json" --status PASS --status ERROR 2>/dev/null)
MC88=$(echo "$SLICE88" | jq -r '.matched_count' 2>/dev/null)
if [ "$MC88" = "4" ]; then
  pass "T88: slice — multiple status flags match 4 steps"
else
  fail "T88: slice — multiple status flags match 4 steps" "matched_count=$MC88"
fi

##############################################################################
# TEST 89: slice — total_steps matches source report
##############################################################################
TS89=$(echo "$SLICE84" | jq -r '.total_steps' 2>/dev/null)
if [ "$TS89" = "5" ]; then
  pass "T89: slice — total_steps is 5"
else
  fail "T89: slice — total_steps is 5" "total_steps=$TS89"
fi

##############################################################################
# TEST 90: slice — manifest_name matches source report
##############################################################################
MN90=$(echo "$SLICE84" | jq -r '.manifest_name' 2>/dev/null)
if [ "$MN90" = "slice-pipe" ]; then
  pass "T90: slice — manifest_name is slice-pipe"
else
  fail "T90: slice — manifest_name is slice-pipe" "manifest_name=$MN90"
fi

##############################################################################
# TEST 91: slice — no --status flag -> exit 2
##############################################################################
$TOOL slice "$R5SDIR/report.json" >/dev/null 2>/dev/null
EXIT91=$?
if [ $EXIT91 -eq 2 ]; then
  pass "T91: slice — no status flag exits 2"
else
  fail "T91: slice — no status flag exits 2" "exit=$EXIT91"
fi

##############################################################################
##############################################################################
##                                                                          ##
##     ROUND 6 TESTS — Export Subcommand (T92-T101)                        ##
##                                                                          ##
##############################################################################
##############################################################################

R6DIR="$WORKDIR/r6_export"
mkdir -p "$R6DIR"

# Create a report for export testing (with outputs arrays)
cat > "$R6DIR/report.json" << 'JEOF'
{
  "manifest_name": "export-pipe",
  "manifest_version": "2.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-03-01T00:00:00Z",
  "steps": [
    {"id": "build", "status": "PASS", "outputs": [{"path": "out1.txt"}, {"path": "out2.txt"}]},
    {"id": "test", "status": "FAIL", "outputs": [{"path": "result.xml"}]},
    {"id": "lint", "status": "PASS", "outputs": []},
    {"id": "deploy", "status": "ERROR", "outputs": [{"path": "log.txt"}, {"path": "err.txt"}, {"path": "state.json"}]}
  ]
}
JEOF

##############################################################################
# TEST 92: export — exit 0 with valid report
##############################################################################
EXPORT92=$($TOOL export "$R6DIR/report.json" 2>/dev/null)
EXIT92=$?
if [ $EXIT92 -eq 0 ]; then
  pass "T92: export — exit 0 with valid report"
else
  fail "T92: export — exit 0 with valid report" "exit=$EXIT92"
fi

##############################################################################
# TEST 93: export — first line contains step_id and status
##############################################################################
HEADER93=$(echo "$EXPORT92" | head -1)
if echo "$HEADER93" | grep -q "step_id" && echo "$HEADER93" | grep -q "status"; then
  pass "T93: export — header contains step_id and status"
else
  fail "T93: export — header contains step_id and status" "header=$HEADER93"
fi

##############################################################################
# TEST 94: export — correct number of data lines (4 steps + 1 header = 5)
##############################################################################
LINES94=$(echo "$EXPORT92" | wc -l)
if [ "$LINES94" -eq 5 ]; then
  pass "T94: export — 5 total lines (header + 4 data)"
else
  fail "T94: export — 5 total lines (header + 4 data)" "lines=$LINES94"
fi

##############################################################################
# TEST 95: export — contains build,PASS
##############################################################################
if echo "$EXPORT92" | grep -q "build,PASS"; then
  pass "T95: export — contains build,PASS"
else
  fail "T95: export — contains build,PASS" "output=$EXPORT92"
fi

##############################################################################
# TEST 96: export — contains deploy,ERROR
##############################################################################
if echo "$EXPORT92" | grep -q "deploy,ERROR"; then
  pass "T96: export — contains deploy,ERROR"
else
  fail "T96: export — contains deploy,ERROR" "output=$EXPORT92"
fi

##############################################################################
# TEST 97: export — non-existent file exits 2
##############################################################################
$TOOL export "$R6DIR/nope.json" >/dev/null 2>/dev/null
EXIT97=$?
if [ $EXIT97 -eq 2 ]; then
  pass "T97: export — missing file exits 2"
else
  fail "T97: export — missing file exits 2" "exit=$EXIT97"
fi

##############################################################################
# TEST 98: export — no arguments exits 2
##############################################################################
$TOOL export >/dev/null 2>/dev/null
EXIT98=$?
if [ $EXIT98 -eq 2 ]; then
  pass "T98: export — no arguments exits 2"
else
  fail "T98: export — no arguments exits 2" "exit=$EXIT98"
fi

##############################################################################
# TEST 99: export — output_count for build is 2
##############################################################################
if echo "$EXPORT92" | grep -q "build,PASS,2"; then
  pass "T99: export — build output_count is 2"
else
  fail "T99: export — build output_count is 2" "output=$(echo "$EXPORT92" | grep build)"
fi

##############################################################################
# TEST 100: export — empty steps produces just header
##############################################################################
cat > "$R6DIR/empty.json" << 'JEOF'
{
  "manifest_name": "empty-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": []
}
JEOF
EXPORT100=$($TOOL export "$R6DIR/empty.json" 2>/dev/null)
EXIT100=$?
LINES100=$(echo "$EXPORT100" | wc -l)
if [ $EXIT100 -eq 0 ] && [ "$LINES100" -eq 1 ]; then
  pass "T100: export — empty steps produces header only"
else
  fail "T100: export — empty steps produces header only" "exit=$EXIT100 lines=$LINES100"
fi

##############################################################################
# TEST 101: export — lint has output_count 0
##############################################################################
if echo "$EXPORT92" | grep -q "lint,PASS,0"; then
  pass "T101: export — lint output_count is 0"
else
  fail "T101: export — lint output_count is 0" "output=$(echo "$EXPORT92" | grep lint)"
fi

##############################################################################
##############################################################################
##                                                                          ##
##     ROUND 7 TESTS — Trend Overall Stability Correction (T102-T103)     ##
##                                                                          ##
##############################################################################
##############################################################################

R7TDIR="$WORKDIR/r7_trend"
mkdir -p "$R7TDIR"

##############################################################################
# TEST 102: trend overall_stability excludes single-appearance steps
##############################################################################
# step-a: appears in all 3 reports, PASS->FAIL->PASS (flaky, stability=0.0)
# step-b: appears only in report 1 (stability=1.0, should be EXCLUDED)
cat > "$R7TDIR/c1.json" << 'JEOF'
{
  "manifest_name": "corr-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "step-a", "status": "PASS", "outputs": []},
    {"id": "step-b", "status": "PASS", "outputs": []}
  ]
}
JEOF
cat > "$R7TDIR/c2.json" << 'JEOF'
{
  "manifest_name": "corr-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "step-a", "status": "FAIL", "outputs": []}
  ]
}
JEOF
cat > "$R7TDIR/c3.json" << 'JEOF'
{
  "manifest_name": "corr-pipe",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-03T00:00:00Z",
  "steps": [
    {"id": "step-a", "status": "PASS", "outputs": []}
  ]
}
JEOF
TREND102=$($TOOL trend "$R7TDIR/c1.json" "$R7TDIR/c2.json" "$R7TDIR/c3.json" 2>/dev/null)
OS102=$(echo "$TREND102" | jq -r '.aggregate.overall_stability' 2>/dev/null)
# step-a: stability=0.0 (flaky), step-b: stability=1.0 (single appearance, excluded)
# Corrected overall_stability = 0.0 (only step-a), NOT 0.5
ROUNDED102=$(echo "$OS102" | awk '{printf "%.1f", $1}')
if [ "$ROUNDED102" = "0.0" ]; then
  pass "T102: trend — overall_stability excludes single-appearance steps"
else
  fail "T102: trend — overall_stability excludes single-appearance steps" "overall_stability=$OS102 rounded=$ROUNDED102"
fi

##############################################################################
# TEST 103: trend overall_stability correct with mixed appearances
##############################################################################
# step-x: all 3 reports, PASS->FAIL (degrading, stability=0.5, appearances=3, changes=1)
# Actually: PASS->PASS->FAIL (1 change / 2 transitions = 0.5)
# step-y: only report 2 (stability=1.0, excluded)
cat > "$R7TDIR/d1.json" << 'JEOF'
{
  "manifest_name": "corr-pipe2",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-01T00:00:00Z",
  "steps": [
    {"id": "step-x", "status": "PASS", "outputs": []}
  ]
}
JEOF
cat > "$R7TDIR/d2.json" << 'JEOF'
{
  "manifest_name": "corr-pipe2",
  "manifest_version": "1.0.0",
  "overall_status": "PASS",
  "timestamp": "2025-01-02T00:00:00Z",
  "steps": [
    {"id": "step-x", "status": "PASS", "outputs": []},
    {"id": "step-y", "status": "PASS", "outputs": []}
  ]
}
JEOF
cat > "$R7TDIR/d3.json" << 'JEOF'
{
  "manifest_name": "corr-pipe2",
  "manifest_version": "1.0.0",
  "overall_status": "FAIL",
  "timestamp": "2025-01-03T00:00:00Z",
  "steps": [
    {"id": "step-x", "status": "FAIL", "outputs": []}
  ]
}
JEOF
TREND103=$($TOOL trend "$R7TDIR/d1.json" "$R7TDIR/d2.json" "$R7TDIR/d3.json" 2>/dev/null)
OS103=$(echo "$TREND103" | jq -r '.aggregate.overall_stability' 2>/dev/null)
# step-x: PASS->PASS->FAIL, 1 change / 2 = stability 0.5 (multi-appearance, included)
# step-y: only in d2, stability=1.0 (single appearance, excluded)
# Corrected overall_stability = 0.5, NOT (0.5+1.0)/2 = 0.75
ROUNDED103=$(echo "$OS103" | awk '{printf "%.1f", $1}')
if [ "$ROUNDED103" = "0.5" ]; then
  pass "T103: trend — overall_stability 0.5 with mixed appearances"
else
  fail "T103: trend — overall_stability 0.5 with mixed appearances" "overall_stability=$OS103 rounded=$ROUNDED103"
fi

##############################################################################
# Summary
##############################################################################
echo ""
echo "=========================================="
echo "Results: $PASS passed, $FAIL failed, $TOTAL total"
echo "=========================================="

mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
  echo "1.0" > /logs/verifier/reward.txt
else
  echo "0.0" > /logs/verifier/reward.txt
fi
