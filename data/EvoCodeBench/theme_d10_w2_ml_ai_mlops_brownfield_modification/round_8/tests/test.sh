#!/bin/bash

########################################
# Round 3 Tests (cumulative): allow_failure, step status refs,
# succeeded_with_warnings + all Round 1 & 2 regression
########################################

PASS=0
TOTAL=0

check() {
    local name="$1"
    local ok="$2"
    local detail="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$ok" = "1" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $name"
    else
        echo "FAIL: $name -- $detail"
    fi
}

# Build
cd /app
BUILD_OUT=$(go build -o /usr/local/bin/nexus . 2>&1)
if [ $? -ne 0 ]; then
    echo "BUILD FAILED: $BUILD_OUT"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi
check "T01 project builds" "1"

clean_state() {
    rm -rf /tmp/nexus
    rm -rf /tmp/test_*.json
    rm -f /tmp/nexus_order.txt /tmp/nexus_diamond.txt /tmp/nexus_retry_count /tmp/nexus_resume_flag /tmp/nexus_resume_log.txt
}

########################################
# ROUND 1 REGRESSION TESTS (12 tests)
########################################

# T02 -- nexus --help exits 0 or shows usage
OUTPUT=$(nexus 2>&1; true)
if echo "$OUTPUT" | grep -qi "nexus\|command\|usage\|pipeline"; then
    check "T02 help/usage text available" "1"
else
    check "T02 help/usage text available" "0" "got: $OUTPUT"
fi

# T03 -- basic single-step pipeline succeeds
clean_state
cat > /tmp/test_r1_basic.json << 'EOF'
{
  "name": "r1-basic",
  "steps": [
    {"name": "hello", "type": "shell", "command": "echo hello-pipeline"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_basic.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
if [ "$STATUS" = "succeeded" ]; then
    check "T03 basic pipeline run succeeds" "1"
else
    check "T03 basic pipeline run succeeds" "0" "status=$STATUS"
fi

# T04 -- cycle detection
clean_state
cat > /tmp/test_r1_cycle.json << 'EOF'
{
  "name": "cycle-test",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "depends_on": ["b"]},
    {"name": "b", "type": "shell", "command": "echo b", "depends_on": ["a"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_r1_cycle.json 2>&1)
EC=$?
if [ $EC -ne 0 ] && echo "$OUTPUT" | grep -qi "cycle"; then
    check "T04 cycle detection" "1"
else
    check "T04 cycle detection" "0" "ec=$EC out=$OUTPUT"
fi

# T05 -- parameter substitution
clean_state
cat > /tmp/test_r1_params.json << 'EOF'
{
  "name": "param-test",
  "parameters": {"greeting": "default-hi"},
  "steps": [
    {"name": "greet", "type": "shell", "command": "echo ${greeting}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_params.json --param greeting=custom-hi 2>&1)
STEP_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null)
if echo "$STEP_OUT" | grep -q "custom-hi"; then
    check "T05 parameter substitution" "1"
else
    check "T05 parameter substitution" "0" "output=$STEP_OUT"
fi

# T06 -- diamond DAG ordering (A -> B,C -> D)
clean_state
cat > /tmp/test_r1_diamond.json << 'EOF'
{
  "name": "diamond",
  "max_parallel": 4,
  "steps": [
    {"name": "root", "type": "shell", "command": "echo root >> /tmp/nexus_diamond.txt; sleep 0.1"},
    {"name": "left", "type": "shell", "command": "echo left >> /tmp/nexus_diamond.txt; sleep 0.1", "depends_on": ["root"]},
    {"name": "right", "type": "shell", "command": "echo right >> /tmp/nexus_diamond.txt; sleep 0.1", "depends_on": ["root"]},
    {"name": "join", "type": "shell", "command": "echo join >> /tmp/nexus_diamond.txt", "depends_on": ["left", "right"]}
  ]
}
EOF
rm -f /tmp/nexus_diamond.txt
OUTPUT=$(nexus pipeline run /tmp/test_r1_diamond.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
if [ "$STATUS" = "succeeded" ]; then
    FIRST=$(head -1 /tmp/nexus_diamond.txt 2>/dev/null)
    LAST=$(tail -1 /tmp/nexus_diamond.txt 2>/dev/null)
    if [ "$FIRST" = "root" ] && [ "$LAST" = "join" ]; then
        check "T06 diamond DAG ordering" "1"
    else
        check "T06 diamond DAG ordering" "0" "first=$FIRST last=$LAST"
    fi
else
    check "T06 diamond DAG ordering" "0" "status=$STATUS"
fi

# T07 -- failure propagation
clean_state
cat > /tmp/test_r1_fail.json << 'EOF'
{
  "name": "fail-pipe",
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"},
    {"name": "after", "type": "shell", "command": "echo ok", "depends_on": ["bad"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_fail.json 2>&1; true)
OVERALL=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
AFTER_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="after") | .status' 2>/dev/null)
if [ "$OVERALL" = "failed" ] && echo "$AFTER_STATUS" | grep -qi "fail"; then
    check "T07 failure propagation" "1"
else
    check "T07 failure propagation" "0" "overall=$OVERALL after=$AFTER_STATUS"
fi

# T08 -- step timeout
clean_state
cat > /tmp/test_r1_timeout.json << 'EOF'
{
  "name": "timeout-pipe",
  "steps": [
    {"name": "slow", "type": "shell", "command": "sleep 30", "timeout_seconds": 2}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_timeout.json 2>&1; true)
SLOW_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status' 2>/dev/null)
SLOW_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].error' 2>/dev/null)
if [ "$SLOW_STATUS" = "failed" ] && echo "$SLOW_ERR" | grep -qiE "timed|timeout|killed|signal|deadline"; then
    check "T08 step timeout" "1"
else
    check "T08 step timeout" "0" "status=$SLOW_STATUS error=$SLOW_ERR"
fi

# T09 -- conditional step skipped when false
clean_state
cat > /tmp/test_r1_cond.json << 'EOF'
{
  "name": "cond-pipe",
  "parameters": {"mode": "test"},
  "steps": [
    {"name": "always", "type": "shell", "command": "echo always"},
    {"name": "prod-only", "type": "shell", "command": "echo prod", "condition": "${mode} == production"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_cond.json 2>&1)
PROD_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="prod-only") | .status' 2>/dev/null)
if [ "$PROD_STATUS" = "skipped" ]; then
    check "T09 conditional step skipped" "1"
else
    check "T09 conditional step skipped" "0" "status=$PROD_STATUS"
fi

# T10 -- pipeline status command
clean_state
cat > /tmp/test_r1_status.json << 'EOF'
{
  "name": "status-pipe",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo done"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_status.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id' 2>/dev/null)
STATUS_OUTPUT=$(nexus pipeline status "$RUN_ID" 2>&1)
if echo "$STATUS_OUTPUT" | jq -e '.id and .status == "succeeded"' > /dev/null 2>&1; then
    check "T10 pipeline status command" "1"
else
    check "T10 pipeline status command" "0" "got: $STATUS_OUTPUT"
fi

# T11 -- train step creates experiment
clean_state
cat > /tmp/test_r1_train.json << 'EOF'
{
  "name": "train-pipe",
  "steps": [
    {
      "name": "train-model",
      "type": "train",
      "command": "echo 'accuracy=0.95' && echo 'loss=0.05'",
      "experiment_config": {"name": "pipeline-training", "params": {"lr": "0.001"}},
      "outputs": ["trained-model"]
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_train.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
EXP_ID=$(echo "$OUTPUT" | jq -r '.steps[0].experiment_id' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ -n "$EXP_ID" ] && [ "$EXP_ID" != "null" ]; then
    EXP_LIST=$(nexus experiment list 2>&1)
    if echo "$EXP_LIST" | jq -e --arg eid "$EXP_ID" '.[] | select(.id == $eid)' > /dev/null 2>&1; then
        check "T11 train step creates experiment" "1"
    else
        check "T11 train step creates experiment" "0" "experiment not in list"
    fi
else
    check "T11 train step creates experiment" "0" "status=$STATUS exp=$EXP_ID"
fi

# T12 -- retry with backoff
clean_state
rm -f /tmp/nexus_retry_count
cat > /tmp/test_r1_retry.json << 'EOF'
{
  "name": "retry-pipe",
  "steps": [
    {
      "name": "flaky",
      "type": "shell",
      "command": "CF=/tmp/nexus_retry_count; if [ ! -f $CF ]; then echo 0 > $CF; fi; C=$(cat $CF); C=$((C+1)); echo $C > $CF; if [ $C -lt 3 ]; then exit 1; fi; echo success",
      "retry": {"max_retries": 3, "backoff_base_seconds": 1}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_retry.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
RETRIES=$(echo "$OUTPUT" | jq -r '.steps[0].retries // .steps[0].retry_count // 0' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$RETRIES" -ge 1 ] 2>/dev/null; then
    check "T12 retry with backoff" "1"
else
    check "T12 retry with backoff" "0" "status=$STATUS retries=$RETRIES"
fi

# T13 -- evaluate step runs and produces metrics artifact
clean_state
cat > /tmp/test_r1_eval.json << 'EOF'
{
  "name": "eval-pipe",
  "steps": [
    {"name": "eval", "type": "evaluate", "command": "echo 'f1=0.88'", "outputs": ["eval-metrics"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_r1_eval.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
ART_TYPE=$(echo "$OUTPUT" | jq -r '.steps[0].artifacts[0].type' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$ART_TYPE" = "metrics" ]; then
    check "T13 evaluate step produces metrics artifact" "1"
else
    check "T13 evaluate step produces metrics artifact" "0" "status=$STATUS art_type=$ART_TYPE"
fi

########################################
# ROUND 2 NEW FEATURES
########################################

########################################
# Capture Output (simple form) -- 4 tests
########################################

# T14 -- basic output capture stores stdout in variable
clean_state
cat > /tmp/test_capture_basic.json << 'EOF'
{
  "name": "cap-basic",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo captured-value", "capture_output": "result"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_capture_basic.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
VAR_RESULT=$(echo "$OUTPUT" | jq -r '.variables.result' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$VAR_RESULT" = "captured-value" ]; then
    check "T14 basic output capture" "1"
else
    check "T14 basic output capture" "0" "status=$STATUS var=$VAR_RESULT"
fi

# T15 -- captured var used in downstream step
clean_state
cat > /tmp/test_capture_downstream.json << 'EOF'
{
  "name": "cap-downstream",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo world", "capture_output": "result"},
    {"name": "use", "type": "shell", "command": "echo got-${result}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_capture_downstream.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "got-world"; then
    check "T15 captured var used in downstream step" "1"
else
    check "T15 captured var used in downstream step" "0" "status=$STATUS use_out=$USE_OUT"
fi

# T16 -- captured var overrides parameter
clean_state
cat > /tmp/test_capture_override.json << 'EOF'
{
  "name": "cap-override",
  "parameters": {"val": "from-param"},
  "steps": [
    {"name": "setter", "type": "shell", "command": "echo from-capture", "capture_output": "val"},
    {"name": "reader", "type": "shell", "command": "echo ${val}", "depends_on": ["setter"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_capture_override.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
READER_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="reader") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$READER_OUT" | grep -q "from-capture"; then
    check "T16 captured var overrides parameter" "1"
else
    check "T16 captured var overrides parameter" "0" "status=$STATUS out=$READER_OUT"
fi

# T17 -- regex capture extracts group via object form
clean_state
cat > /tmp/test_regex_obj.json << 'EOF'
{
  "name": "regex-obj",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo 'version=42 build=100'", "capture_output": {"name": "ver", "regex": "version=(\\d+)"}},
    {"name": "use", "type": "shell", "command": "echo v${ver}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_regex_obj.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "v42"; then
    check "T17 regex capture extracts group (object form)" "1"
else
    check "T17 regex capture extracts group (object form)" "0" "status=$STATUS out=$USE_OUT"
fi

########################################
# Capture Output (regex form) -- 3 tests
########################################

# T18 -- regex capture with different pattern (object form)
clean_state
cat > /tmp/test_regex_basic.json << 'EOF'
{
  "name": "regex-basic",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo 'host=myserver port=8080'", "capture_output": {"name": "port", "regex": "port=(\\d+)"}},
    {"name": "use", "type": "shell", "command": "echo p${port}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_regex_basic.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "p8080"; then
    check "T18 regex capture with different pattern (object form)" "1"
else
    check "T18 regex capture with different pattern (object form)" "0" "status=$STATUS out=$USE_OUT"
fi

# T19 -- capture propagates through chain
clean_state
cat > /tmp/test_cap_chain.json << 'EOF'
{
  "name": "cap-chain",
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo alpha", "capture_output": "v1"},
    {"name": "s2", "type": "shell", "command": "echo ${v1}-beta", "depends_on": ["s1"], "capture_output": "v2"},
    {"name": "s3", "type": "shell", "command": "echo ${v2}-gamma", "depends_on": ["s2"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_cap_chain.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S3_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="s3") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S3_OUT" | grep -q "alpha-beta-gamma"; then
    check "T19 capture propagates through chain" "1"
else
    check "T19 capture propagates through chain" "0" "status=$STATUS out=$S3_OUT"
fi

# T20 -- unset capture var in downstream fails
clean_state
cat > /tmp/test_cap_nomatch.json << 'EOF'
{
  "name": "cap-nomatch",
  "steps": [
    {"name": "gen", "type": "shell", "command": "exit 1", "capture_output": "val"},
    {"name": "use", "type": "shell", "command": "echo ${val}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_cap_nomatch.json 2>&1; true)
USE_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .status' 2>/dev/null)
if echo "$USE_STATUS" | grep -qi "fail"; then
    check "T20 failed capture step causes dependent failure" "1"
else
    check "T20 failed capture step causes dependent failure" "0" "use_status=$USE_STATUS"
fi

########################################
# Unresolved Variables -- 2 tests
########################################

# T21 -- unresolved variable fails step
clean_state
cat > /tmp/test_unresolved.json << 'EOF'
{
  "name": "unresolved-test",
  "steps": [
    {"name": "broken", "type": "shell", "command": "echo ${undefined_var_xyz}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_unresolved.json 2>&1; true)
STEP_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status' 2>/dev/null)
STEP_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].error' 2>/dev/null)
if [ "$STEP_STATUS" = "failed" ] && echo "$STEP_ERR" | grep -qi "unresolved"; then
    check "T21 unresolved variable fails step" "1"
else
    check "T21 unresolved variable fails step" "0" "status=$STEP_STATUS error=$STEP_ERR"
fi

# T22 -- variables map in run output has params and captures
clean_state
cat > /tmp/test_varmap.json << 'EOF'
{
  "name": "varmap-test",
  "parameters": {"p1": "param-val"},
  "steps": [
    {"name": "cap", "type": "shell", "command": "echo cap-val", "capture_output": "c1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_varmap.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
P1_VAL=$(echo "$OUTPUT" | jq -r '.variables.p1' 2>/dev/null)
C1_VAL=$(echo "$OUTPUT" | jq -r '.variables.c1' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$P1_VAL" = "param-val" ] && [ "$C1_VAL" = "cap-val" ]; then
    check "T22 variables map in run output" "1"
else
    check "T22 variables map in run output" "0" "status=$STATUS p1=$P1_VAL c1=$C1_VAL"
fi

########################################
# Variable Defaults -- 4 tests
########################################

# T23 -- default used when var not set
clean_state
cat > /tmp/test_default_used.json << 'EOF'
{
  "name": "default-used",
  "parameters": {},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${missing:-fallback_value}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_used.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "fallback_value"; then
    check "T23 default used when var not set" "1"
else
    check "T23 default used when var not set" "0" "status=$STATUS out=$S1_OUT"
fi

# T24 -- default NOT used when var is set
clean_state
cat > /tmp/test_default_notused.json << 'EOF'
{
  "name": "default-notused",
  "parameters": {"myparam": "default-val"},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${myparam:-fallback}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_notused.json --param myparam=actual 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "actual"; then
    check "T24 default NOT used when var is set" "1"
else
    check "T24 default NOT used when var is set" "0" "status=$STATUS out=$S1_OUT"
fi

# T25 -- default with capture interaction
# Test that captured variable overrides parameter (already tested in T16,
# but this verifies the variable resolution order more thoroughly)
clean_state
cat > /tmp/test_default_capture.json << 'EOF'
{
  "name": "default-cap",
  "parameters": {"cvar": "param-val"},
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo real-value", "capture_output": "cvar"},
    {"name": "use", "type": "shell", "command": "echo ${cvar}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_capture.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "real-value"; then
    check "T25 default with capture interaction" "1"
else
    check "T25 default with capture interaction" "0" "status=$STATUS out=$USE_OUT"
fi

# T26 -- remaining unresolved after defaults still fails
clean_state
cat > /tmp/test_default_unresolved.json << 'EOF'
{
  "name": "default-unresolved",
  "parameters": {},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${unknown}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_unresolved.json 2>&1; true)
STEP_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status' 2>/dev/null)
if [ "$STEP_STATUS" = "failed" ]; then
    check "T26 unresolved var without default still fails" "1"
else
    check "T26 unresolved var without default still fails" "0" "status=$STEP_STATUS"
fi

########################################
# Dry-Run Mode -- 5 tests
########################################

# T27 -- dry-run outputs plan JSON
clean_state
cat > /tmp/test_dryrun.json << 'EOF'
{
  "name": "dryrun-pipe",
  "parameters": {"msg": "hello"},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${msg}"},
    {"name": "s2", "type": "shell", "command": "echo step2", "depends_on": ["s1"]}
  ]
}
EOF
DRYRUN_OUT=$(nexus pipeline run --dry-run /tmp/test_dryrun.json --param msg=hello 2>&1)
DRYRUN_EC=$?
STEP_COUNT=$(echo "$DRYRUN_OUT" | jq '.steps | length' 2>/dev/null)
if [ "$DRYRUN_EC" -eq 0 ] && [ "$STEP_COUNT" = "2" ]; then
    check "T27 dry-run outputs plan JSON" "1"
else
    check "T27 dry-run outputs plan JSON" "0" "ec=$DRYRUN_EC steps=$STEP_COUNT"
fi

# T28 -- dry-run resolves static params
RESOLVED=$(echo "$DRYRUN_OUT" | jq -r '.steps[0].resolved_command' 2>/dev/null)
if echo "$RESOLVED" | grep -q "hello"; then
    check "T28 dry-run resolves static params" "1"
else
    check "T28 dry-run resolves static params" "0" "resolved=$RESOLVED"
fi

# T29 -- dry-run shows skipped for false condition
clean_state
cat > /tmp/test_dryrun_skip.json << 'EOF'
{
  "name": "dryrun-skip",
  "parameters": {"mode": "test"},
  "steps": [
    {"name": "always", "type": "shell", "command": "echo a"},
    {"name": "prod-only", "type": "shell", "command": "echo p", "condition": "${mode} == production"}
  ]
}
EOF
DRYRUN_OUT2=$(nexus pipeline run --dry-run /tmp/test_dryrun_skip.json 2>&1)
SKIP_STATUS=$(echo "$DRYRUN_OUT2" | jq -r '.steps[] | select(.name=="prod-only") | .status' 2>/dev/null)
if [ "$SKIP_STATUS" = "skipped" ]; then
    check "T29 dry-run shows skipped for false condition" "1"
else
    check "T29 dry-run shows skipped for false condition" "0" "status=$SKIP_STATUS"
fi

# T30 -- dry-run does not execute commands
clean_state
cat > /tmp/test_dryrun_noexec.json << 'EOF'
{
  "name": "dryrun-noexec",
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo no-exec-marker"}
  ]
}
EOF
PRE_LIST=$(nexus pipeline list 2>&1)
PRE_COUNT=$(echo "$PRE_LIST" | jq 'if type == "array" then length else 0 end' 2>/dev/null)
nexus pipeline run --dry-run /tmp/test_dryrun_noexec.json > /dev/null 2>&1
POST_LIST=$(nexus pipeline list 2>&1)
POST_COUNT=$(echo "$POST_LIST" | jq 'if type == "array" then length else 0 end' 2>/dev/null)
if [ "$PRE_COUNT" = "$POST_COUNT" ]; then
    check "T30 dry-run does not execute commands" "1"
else
    check "T30 dry-run does not execute commands" "0" "pre=$PRE_COUNT post=$POST_COUNT"
fi

# T31 -- dry-run invalid config returns exit 1
clean_state
cat > /tmp/test_dryrun_bad.json << 'EOF'
{
  "name": "dryrun-bad",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "depends_on": ["b"]},
    {"name": "b", "type": "shell", "command": "echo b", "depends_on": ["a"]}
  ]
}
EOF
nexus pipeline run --dry-run /tmp/test_dryrun_bad.json 2>&1
DRYRUN_EC=$?
if [ $DRYRUN_EC -ne 0 ]; then
    check "T31 dry-run invalid config returns exit 1" "1"
else
    check "T31 dry-run invalid config returns exit 1" "0" "ec=$DRYRUN_EC"
fi

########################################
# Graph with Levels -- 4 tests
########################################

# T32 -- graph shows correct node and edge count
clean_state
cat > /tmp/test_graph.json << 'EOF'
{
  "name": "graph-test",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a"},
    {"name": "b", "type": "shell", "command": "echo b", "depends_on": ["a"]},
    {"name": "c", "type": "shell", "command": "echo c", "depends_on": ["a"]},
    {"name": "d", "type": "shell", "command": "echo d", "depends_on": ["b", "c"]}
  ]
}
EOF
GRAPH_OUT=$(nexus pipeline graph /tmp/test_graph.json 2>&1)
GRAPH_EC=$?
NODE_COUNT=$(echo "$GRAPH_OUT" | jq '.nodes | length' 2>/dev/null)
EDGE_COUNT=$(echo "$GRAPH_OUT" | jq '.edges | length' 2>/dev/null)
if [ $GRAPH_EC -eq 0 ] && [ "$NODE_COUNT" = "4" ] && [ "$EDGE_COUNT" -ge 4 ] 2>/dev/null; then
    check "T32 graph shows nodes and edges" "1"
else
    check "T32 graph shows nodes and edges" "0" "ec=$GRAPH_EC nodes=$NODE_COUNT edges=$EDGE_COUNT"
fi

# T33 -- graph nodes include type field
HAS_TYPE=$(echo "$GRAPH_OUT" | jq -r '.nodes[0].type' 2>/dev/null)
if [ -n "$HAS_TYPE" ] && [ "$HAS_TYPE" != "null" ]; then
    check "T33 graph nodes include type" "1"
else
    check "T33 graph nodes include type" "0" "type=$HAS_TYPE"
fi

# T34 -- graph invalid config returns error
cat > /tmp/test_graph_bad.json << 'EOF'
{
  "name": "bad-graph",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "depends_on": ["b"]},
    {"name": "b", "type": "shell", "command": "echo b", "depends_on": ["a"]}
  ]
}
EOF
nexus pipeline graph /tmp/test_graph_bad.json 2>&1
GRAPH_EC=$?
if [ $GRAPH_EC -ne 0 ]; then
    check "T34 graph invalid config returns error" "1"
else
    check "T34 graph invalid config returns error" "0" "ec=$GRAPH_EC"
fi

# T35 -- graph includes levels
clean_state
cat > /tmp/test_graph_levels.json << 'EOF'
{
  "name": "level-test",
  "steps": [
    {"name": "A", "type": "shell", "command": "echo a"},
    {"name": "B", "type": "shell", "command": "echo b", "depends_on": ["A"]},
    {"name": "C", "type": "shell", "command": "echo c", "depends_on": ["B"]}
  ]
}
EOF
GRAPH_OUT=$(nexus pipeline graph /tmp/test_graph_levels.json 2>&1)
GRAPH_EC=$?
LEVELS=$(echo "$GRAPH_OUT" | jq '.levels' 2>/dev/null)
LEVELS_LEN=$(echo "$GRAPH_OUT" | jq '.levels | length' 2>/dev/null)
L0=$(echo "$GRAPH_OUT" | jq -r '.levels[0][]' 2>/dev/null)
if [ $GRAPH_EC -eq 0 ] && [ "$LEVELS_LEN" = "3" ] && echo "$L0" | grep -q "A"; then
    check "T35 graph includes levels" "1"
else
    check "T35 graph includes levels" "0" "ec=$GRAPH_EC levels_len=$LEVELS_LEN L0=$L0"
fi

########################################
# History with Duration and Status Filter -- 4 tests
########################################

# Set up: run two pipelines for history testing
clean_state
cat > /tmp/test_history_ok.json << 'EOF'
{
  "name": "hist-pipe",
  "steps": [
    {"name": "ok", "type": "shell", "command": "echo success-run"}
  ]
}
EOF
cat > /tmp/test_history_fail.json << 'EOF'
{
  "name": "hist-pipe",
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"}
  ]
}
EOF
nexus pipeline run /tmp/test_history_ok.json > /dev/null 2>&1
sleep 0.5
nexus pipeline run /tmp/test_history_ok.json > /dev/null 2>&1
sleep 0.5
nexus pipeline run /tmp/test_history_fail.json 2>&1; true

# T36 -- history lists runs
HIST_OUT=$(nexus pipeline history hist-pipe 2>&1)
HIST_EC=$?
HIST_COUNT=$(echo "$HIST_OUT" | jq '. | length' 2>/dev/null)
if [ $HIST_EC -eq 0 ] && [ "$HIST_COUNT" -ge 2 ] 2>/dev/null; then
    check "T36 history lists runs" "1"
else
    check "T36 history lists runs" "0" "ec=$HIST_EC count=$HIST_COUNT"
fi

# T37 -- history includes duration_seconds
DURATION=$(echo "$HIST_OUT" | jq -r '.[0].duration_seconds' 2>/dev/null)
if [ -n "$DURATION" ] && [ "$DURATION" != "null" ]; then
    check "T37 history includes duration_seconds" "1"
else
    check "T37 history includes duration_seconds" "0" "duration=$DURATION"
fi

# T38 -- history --status filter
FILT_OUT=$(nexus pipeline history hist-pipe --status succeeded 2>&1)
FILT_EC=$?
FILT_COUNT=$(echo "$FILT_OUT" | jq '. | length' 2>/dev/null)
ALL_SUCCEEDED=true
for s in $(echo "$FILT_OUT" | jq -r '.[].status' 2>/dev/null); do
    if [ "$s" != "succeeded" ]; then
        ALL_SUCCEEDED=false
    fi
done
if [ $FILT_EC -eq 0 ] && [ "$FILT_COUNT" -ge 1 ] 2>/dev/null && [ "$ALL_SUCCEEDED" = "true" ] && [ "$FILT_COUNT" -lt "$HIST_COUNT" ]; then
    check "T38 history --status filter" "1"
else
    check "T38 history --status filter" "0" "ec=$FILT_EC count=$FILT_COUNT all_succ=$ALL_SUCCEEDED hist_total=$HIST_COUNT"
fi

# T39 -- history sorted descending
HIST_OUT2=$(nexus pipeline history hist-pipe 2>&1)
TIMES=$(echo "$HIST_OUT2" | jq -r '.[].start_time' 2>/dev/null)
SORTED_DESC=$(echo "$TIMES" | sort -r)
if [ "$TIMES" = "$SORTED_DESC" ]; then
    check "T39 history sorted descending" "1"
else
    check "T39 history sorted descending" "0" "times not descending"
fi

########################################
# Environment Variables -- 4 tests
########################################

# T40 -- custom env vars passed to step
clean_state
cat > /tmp/test_env_custom.json << 'EOF'
{
  "name": "env-custom",
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo $MY_VAR", "env": {"MY_VAR": "hello-env"}}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_env_custom.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "hello-env"; then
    check "T40 custom env vars passed to step" "1"
else
    check "T40 custom env vars passed to step" "0" "status=$STATUS out=$S1_OUT"
fi

# T41 -- NEXUS_PARAM_ prefix for parameters
clean_state
cat > /tmp/test_env_param.json << 'EOF'
{
  "name": "env-param",
  "parameters": {"foo": "bar"},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo $NEXUS_PARAM_foo"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_env_param.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "bar"; then
    check "T41 NEXUS_PARAM_ prefix for parameters" "1"
else
    check "T41 NEXUS_PARAM_ prefix for parameters" "0" "status=$STATUS out=$S1_OUT"
fi

# T42 -- NEXUS_PARAM_ for captured vars
clean_state
cat > /tmp/test_env_capture.json << 'EOF'
{
  "name": "env-capture",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo cap-val", "capture_output": "cap_var"},
    {"name": "reader", "type": "shell", "command": "echo $NEXUS_PARAM_cap_var", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_env_capture.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
READER_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="reader") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$READER_OUT" | grep -q "cap-val"; then
    check "T42 NEXUS_PARAM_ for captured vars" "1"
else
    check "T42 NEXUS_PARAM_ for captured vars" "0" "status=$STATUS out=$READER_OUT"
fi

# T43 -- env value substitution (${param} in env value)
clean_state
cat > /tmp/test_env_subst.json << 'EOF'
{
  "name": "env-subst",
  "parameters": {"base": "world"},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo $GREETING", "env": {"GREETING": "hello-${base}"}}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_env_subst.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "hello-world"; then
    check "T43 env value substitution" "1"
else
    check "T43 env value substitution" "0" "status=$STATUS out=$S1_OUT"
fi

########################################
# Multi-step Chain -- 1 test
########################################

# T44 -- three steps chained capture propagation
clean_state
cat > /tmp/test_chain3.json << 'EOF'
{
  "name": "chain3",
  "steps": [
    {"name": "step1", "type": "shell", "command": "echo first", "capture_output": "v1"},
    {"name": "step2", "type": "shell", "command": "echo ${v1}-second", "depends_on": ["step1"], "capture_output": "v2"},
    {"name": "step3", "type": "shell", "command": "echo ${v2}-third", "depends_on": ["step2"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_chain3.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S3_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="step3") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S3_OUT" | grep -q "first-second-third"; then
    check "T44 multi-step chained capture propagation" "1"
else
    check "T44 multi-step chained capture propagation" "0" "status=$STATUS out=$S3_OUT"
fi

########################################
# Experiment Regression -- 1 test
########################################

# T45 -- experiment created by train step appears in experiment list
clean_state
cat > /tmp/test_exp_train.json << 'EOF'
{
  "name": "exp-train",
  "steps": [
    {
      "name": "train",
      "type": "train",
      "command": "echo 'accuracy=0.90'",
      "experiment_config": {"name": "exp-from-train", "params": {"epochs": "10"}}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_exp_train.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
EXP_ID=$(echo "$OUTPUT" | jq -r '.steps[0].experiment_id' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ -n "$EXP_ID" ] && [ "$EXP_ID" != "null" ]; then
    EXP_LIST=$(nexus experiment list 2>&1)
    if echo "$EXP_LIST" | jq -e --arg eid "$EXP_ID" '.[] | select(.id == $eid)' > /dev/null 2>&1; then
        check "T45 experiment created by train step is listed" "1"
    else
        check "T45 experiment created by train step is listed" "0" "exp not in list"
    fi
else
    check "T45 experiment created by train step is listed" "0" "status=$STATUS exp=$EXP_ID"
fi

########################################
# Advanced interaction tests -- 7 tests
########################################

# T46 -- regex capture no-match leaves var unset, downstream fails
clean_state
cat > /tmp/test_regex_nomatch.json << 'EOF'
{
  "name": "regex-nomatch",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo 'no match here'", "capture_output": {"name": "extracted", "regex": "version=(\\d+)"}},
    {"name": "use", "type": "shell", "command": "echo ${extracted}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_regex_nomatch.json 2>&1; true)
RUN_STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .status' 2>/dev/null)
USE_ERR=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .error' 2>/dev/null)
if [ "$RUN_STATUS" = "failed" ] && echo "$USE_ERR" | grep -qi "unresolved"; then
    check "T46 regex no-match causes unresolved downstream" "1"
else
    check "T46 regex no-match causes unresolved downstream" "0" "run=$RUN_STATUS use=$USE_STATUS err=$USE_ERR"
fi

# T47 -- default syntax with captured variable override
# If a captured var has the same name as a default reference, captured wins
clean_state
cat > /tmp/test_default_override.json << 'EOF'
{
  "name": "default-override",
  "parameters": {},
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo captured-val", "capture_output": "myvar"},
    {"name": "use", "type": "shell", "command": "echo ${myvar:-fallback}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_override.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "captured-val"; then
    check "T47 captured var overrides default value" "1"
else
    check "T47 captured var overrides default value" "0" "status=$STATUS out=$USE_OUT"
fi

# T48 -- dry-run preserves capture_output var references as unresolved
clean_state
cat > /tmp/test_dryrun_capture.json << 'EOF'
{
  "name": "dryrun-cap",
  "parameters": {"static_param": "resolved"},
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo output-val", "capture_output": "dynamic"},
    {"name": "use", "type": "shell", "command": "echo ${static_param} ${dynamic}", "depends_on": ["gen"]}
  ]
}
EOF
DRYRUN_OUT=$(nexus pipeline run --dry-run /tmp/test_dryrun_capture.json 2>&1)
USE_CMD=$(echo "$DRYRUN_OUT" | jq -r '.steps[] | select(.name=="use") | .resolved_command' 2>/dev/null)
# static_param should be resolved to "resolved"
# dynamic should remain as ${dynamic} since it's a capture var
if echo "$USE_CMD" | grep -q "resolved" && echo "$USE_CMD" | grep -q '${dynamic}'; then
    check "T48 dry-run preserves capture var refs" "1"
else
    check "T48 dry-run preserves capture var refs" "0" "cmd=$USE_CMD"
fi

# T49 -- graph levels for diamond DAG (A -> B,C -> D)
clean_state
cat > /tmp/test_graph_diamond.json << 'EOF'
{
  "name": "diamond",
  "steps": [
    {"name": "A", "type": "shell", "command": "echo a"},
    {"name": "B", "type": "shell", "command": "echo b", "depends_on": ["A"]},
    {"name": "C", "type": "shell", "command": "echo c", "depends_on": ["A"]},
    {"name": "D", "type": "shell", "command": "echo d", "depends_on": ["B", "C"]}
  ]
}
EOF
GRAPH_OUT=$(nexus pipeline graph /tmp/test_graph_diamond.json 2>&1)
LEVELS_LEN=$(echo "$GRAPH_OUT" | jq '.levels | length' 2>/dev/null)
L0=$(echo "$GRAPH_OUT" | jq -r '.levels[0][]' 2>/dev/null | sort | tr '\n' ',')
L1_COUNT=$(echo "$GRAPH_OUT" | jq '.levels[1] | length' 2>/dev/null)
L2=$(echo "$GRAPH_OUT" | jq -r '.levels[2][]' 2>/dev/null | sort | tr '\n' ',')
if [ "$LEVELS_LEN" = "3" ] && echo "$L0" | grep -q "A" && [ "$L1_COUNT" = "2" ] && echo "$L2" | grep -q "D"; then
    check "T49 graph levels for diamond DAG" "1"
else
    check "T49 graph levels for diamond DAG" "0" "levels=$LEVELS_LEN L0=$L0 L1c=$L1_COUNT L2=$L2"
fi

# T50 -- env var substitution from captured variable
clean_state
cat > /tmp/test_env_cap_sub.json << 'EOF'
{
  "name": "env-cap-sub",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo dynamic_value", "capture_output": "dvar"},
    {"name": "reader", "type": "shell", "command": "echo $MY_DYN_VAR", "depends_on": ["gen"], "env": {"MY_DYN_VAR": "${dvar}"}}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_env_cap_sub.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
READER_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="reader") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$READER_OUT" | grep -q "dynamic_value"; then
    check "T50 env var substitution from captured var" "1"
else
    check "T50 env var substitution from captured var" "0" "status=$STATUS out=$READER_OUT"
fi

# T51 -- multiple defaults in one command
clean_state
cat > /tmp/test_multi_defaults.json << 'EOF'
{
  "name": "multi-defaults",
  "parameters": {"set_var": "real"},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${set_var:-d1} ${unset1:-alpha} ${unset2:-beta}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_multi_defaults.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
S1_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$S1_OUT" | grep -q "real" && echo "$S1_OUT" | grep -q "alpha" && echo "$S1_OUT" | grep -q "beta"; then
    check "T51 multiple defaults in one command" "1"
else
    check "T51 multiple defaults in one command" "0" "status=$STATUS out=$S1_OUT"
fi

# T52 -- dry-run resolves defaults in commands
clean_state
cat > /tmp/test_dryrun_defaults.json << 'EOF'
{
  "name": "dryrun-defaults",
  "parameters": {},
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ${missing:-default_val}"}
  ]
}
EOF
DRYRUN_OUT=$(nexus pipeline run --dry-run /tmp/test_dryrun_defaults.json 2>&1)
RESOLVED_CMD=$(echo "$DRYRUN_OUT" | jq -r '.steps[0].resolved_command' 2>/dev/null)
if echo "$RESOLVED_CMD" | grep -q "default_val"; then
    check "T52 dry-run resolves defaults" "1"
else
    check "T52 dry-run resolves defaults" "0" "cmd=$RESOLVED_CMD"
fi

########################################
# ROUND 3 NEW FEATURES
########################################

########################################
# allow_failure -- 7 tests
########################################

# T53 -- allow_failure step fails: succeeded_with_warnings + warnings
clean_state
cat > /tmp/test_af_basic.json << 'EOF'
{
  "name": "af-basic",
  "steps": [
    {"name": "fragile", "type": "shell", "command": "exit 1", "allow_failure": true}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_basic.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
WARN_COUNT=$(echo "$OUTPUT" | jq '.warnings | length' 2>/dev/null)
WARN_FIRST=$(echo "$OUTPUT" | jq -r '.warnings[0]' 2>/dev/null)
if [ "$STATUS" = "succeeded_with_warnings" ] && [ "$WARN_COUNT" = "1" ] && [ "$WARN_FIRST" = "fragile" ]; then
    check "T53 allow_failure fails: succeeded_with_warnings" "1"
else
    check "T53 allow_failure fails: succeeded_with_warnings" "0" "status=$STATUS warn_count=$WARN_COUNT first=$WARN_FIRST"
fi

# T54 -- allow_failure downstream still executes
clean_state
cat > /tmp/test_af_downstream.json << 'EOF'
{
  "name": "af-downstream",
  "steps": [
    {"name": "fragile", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "next", "type": "shell", "command": "echo downstream-ok", "depends_on": ["fragile"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_downstream.json 2>&1)
NEXT_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="next") | .status' 2>/dev/null)
NEXT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="next") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$NEXT_STATUS" = "succeeded" ] && echo "$NEXT_OUT" | grep -q "downstream-ok"; then
    check "T54 allow_failure downstream executes" "1"
else
    check "T54 allow_failure downstream executes" "0" "status=$NEXT_STATUS out=$NEXT_OUT"
fi

# T55 -- allow_failure step succeeds: normal status, empty warnings
clean_state
cat > /tmp/test_af_ok.json << 'EOF'
{
  "name": "af-ok",
  "steps": [
    {"name": "solid", "type": "shell", "command": "echo ok", "allow_failure": true}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_ok.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
WARN_COUNT=$(echo "$OUTPUT" | jq '.warnings | length' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$WARN_COUNT" = "0" ]; then
    check "T55 allow_failure succeeds: normal status" "1"
else
    check "T55 allow_failure succeeds: normal status" "0" "status=$STATUS warn=$WARN_COUNT"
fi

# T56 -- mixed: allow_failure + non-allow_failure fail -> overall failed
clean_state
cat > /tmp/test_af_mixed.json << 'EOF'
{
  "name": "af-mixed",
  "steps": [
    {"name": "af_step", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "normal_fail", "type": "shell", "command": "exit 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_mixed.json 2>&1; true)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
if [ "$STATUS" = "failed" ]; then
    check "T56 mixed failure: overall failed" "1"
else
    check "T56 mixed failure: overall failed" "0" "status=$STATUS"
fi

# T57 -- captured output from failed allow_failure not set: downstream uses default
clean_state
cat > /tmp/test_af_cap_fail.json << 'EOF'
{
  "name": "af-cap-fail",
  "steps": [
    {"name": "fail_cap", "type": "shell", "command": "exit 1", "allow_failure": true, "capture_output": "val"},
    {"name": "use", "type": "shell", "command": "echo ${val:-fallback_used}", "depends_on": ["fail_cap"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_cap_fail.json 2>&1)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$USE_OUT" | grep -q "fallback_used"; then
    check "T57 failed allow_failure capture not set, downstream uses default" "1"
else
    check "T57 failed allow_failure capture not set, downstream uses default" "0" "out=$USE_OUT"
fi

# T58 -- non-allow_failure still cascades (regression)
clean_state
cat > /tmp/test_af_cascade.json << 'EOF'
{
  "name": "af-cascade",
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"},
    {"name": "after", "type": "shell", "command": "echo ok", "depends_on": ["bad"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_cascade.json 2>&1; true)
AFTER_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="after") | .status' 2>/dev/null)
AFTER_ERR=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="after") | .error' 2>/dev/null)
if echo "$AFTER_STATUS" | grep -qi "fail" && echo "$AFTER_ERR" | grep -qi "dependency"; then
    check "T58 non-allow_failure still cascades" "1"
else
    check "T58 non-allow_failure still cascades" "0" "status=$AFTER_STATUS err=$AFTER_ERR"
fi

# T59 -- multiple allow_failure both in warnings
clean_state
cat > /tmp/test_af_multi.json << 'EOF'
{
  "name": "af-multi",
  "steps": [
    {"name": "f1", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "f2", "type": "shell", "command": "exit 1", "allow_failure": true}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_multi.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
WARN=$(echo "$OUTPUT" | jq -r '.warnings[]' 2>/dev/null | sort | tr '\n' ',')
if [ "$STATUS" = "succeeded_with_warnings" ] && echo "$WARN" | grep -q "f1" && echo "$WARN" | grep -q "f2"; then
    check "T59 multiple allow_failure both in warnings" "1"
else
    check "T59 multiple allow_failure both in warnings" "0" "status=$STATUS warn=$WARN"
fi

########################################
# Step status references -- 6 tests
########################################

# T60 -- ${steps.X.status} == failed condition triggers
clean_state
cat > /tmp/test_ss_cond.json << 'EOF'
{
  "name": "ss-cond",
  "steps": [
    {"name": "unstable", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "handler", "type": "shell", "command": "echo handling-failure", "depends_on": ["unstable"], "condition": "${steps.unstable.status} == failed"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_cond.json 2>&1)
HANDLER_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="handler") | .status' 2>/dev/null)
HANDLER_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="handler") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$HANDLER_STATUS" = "succeeded" ] && echo "$HANDLER_OUT" | grep -q "handling-failure"; then
    check "T60 step status condition triggers on failed" "1"
else
    check "T60 step status condition triggers on failed" "0" "status=$HANDLER_STATUS out=$HANDLER_OUT"
fi

# T61 -- ${steps.X.status} condition skips when succeeded
clean_state
cat > /tmp/test_ss_skip.json << 'EOF'
{
  "name": "ss-skip",
  "steps": [
    {"name": "good", "type": "shell", "command": "echo ok"},
    {"name": "handler", "type": "shell", "command": "echo should-not-run", "depends_on": ["good"], "condition": "${steps.good.status} == failed"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_skip.json 2>&1)
HANDLER_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="handler") | .status' 2>/dev/null)
if [ "$HANDLER_STATUS" = "skipped" ]; then
    check "T61 step status condition skips when succeeded" "1"
else
    check "T61 step status condition skips when succeeded" "0" "status=$HANDLER_STATUS"
fi

# T62 -- ${steps.X.status} in command resolves
clean_state
cat > /tmp/test_ss_cmd.json << 'EOF'
{
  "name": "ss-cmd",
  "steps": [
    {"name": "first", "type": "shell", "command": "echo ok"},
    {"name": "report", "type": "shell", "command": "echo status-is-${steps.first.status}", "depends_on": ["first"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_cmd.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$REPORT_OUT" | grep -q "status-is-succeeded"; then
    check "T62 step status in command resolves" "1"
else
    check "T62 step status in command resolves" "0" "out=$REPORT_OUT"
fi

# T63 -- step status for skipped step
clean_state
cat > /tmp/test_ss_skipped.json << 'EOF'
{
  "name": "ss-skipped",
  "parameters": {"mode": "test"},
  "steps": [
    {"name": "cond_step", "type": "shell", "command": "echo prod-only", "condition": "${mode} == production"},
    {"name": "report", "type": "shell", "command": "echo was-${steps.cond_step.status:-unknown}", "depends_on": ["cond_step"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_skipped.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$REPORT_OUT" | grep -q "was-skipped"; then
    check "T63 step status for skipped step" "1"
else
    check "T63 step status for skipped step" "0" "out=$REPORT_OUT"
fi

# T64 -- step status in env var
clean_state
cat > /tmp/test_ss_env.json << 'EOF'
{
  "name": "ss-env",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo done"},
    {"name": "check_step", "type": "shell", "command": "echo $WORK_STATUS", "depends_on": ["work"], "env": {"WORK_STATUS": "${steps.work.status}"}}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_env.json 2>&1)
CHECK_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="check_step") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$CHECK_OUT" | grep -q "succeeded"; then
    check "T64 step status in env var" "1"
else
    check "T64 step status in env var" "0" "out=$CHECK_OUT"
fi

# T65 -- step status with default syntax
clean_state
cat > /tmp/test_ss_default.json << 'EOF'
{
  "name": "ss-default",
  "steps": [
    {"name": "step_a", "type": "shell", "command": "echo ok"},
    {"name": "step_b", "type": "shell", "command": "echo ${steps.step_a.status:-unknown}", "depends_on": ["step_a"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_default.json 2>&1)
B_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="step_b") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$B_OUT" | grep -q "succeeded"; then
    check "T65 step status with default syntax" "1"
else
    check "T65 step status with default syntax" "0" "out=$B_OUT"
fi

########################################
# Combined / complex tests -- 7 tests
########################################

# T66 -- diamond with allow_failure: downstream executes
clean_state
cat > /tmp/test_af_diamond.json << 'EOF'
{
  "name": "af-diamond",
  "max_parallel": 4,
  "steps": [
    {"name": "root", "type": "shell", "command": "echo root"},
    {"name": "left", "type": "shell", "command": "exit 1", "depends_on": ["root"], "allow_failure": true},
    {"name": "right", "type": "shell", "command": "echo right", "depends_on": ["root"]},
    {"name": "join", "type": "shell", "command": "echo joined", "depends_on": ["left", "right"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_diamond.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
JOIN_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="join") | .status' 2>/dev/null)
if [ "$STATUS" = "succeeded_with_warnings" ] && [ "$JOIN_STATUS" = "succeeded" ]; then
    check "T66 diamond with allow_failure" "1"
else
    check "T66 diamond with allow_failure" "0" "status=$STATUS join=$JOIN_STATUS"
fi

# T67 -- allow_failure + step status + capture combined
clean_state
cat > /tmp/test_af_combined.json << 'EOF'
{
  "name": "af-combined",
  "steps": [
    {"name": "risky", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "recover", "type": "shell", "command": "echo recovery-data", "depends_on": ["risky"], "condition": "${steps.risky.status} == failed", "capture_output": "recovery"},
    {"name": "final", "type": "shell", "command": "echo ${recovery}", "depends_on": ["recover"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_combined.json 2>&1)
FINAL_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="final") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$FINAL_OUT" | grep -q "recovery-data"; then
    check "T67 allow_failure + step status + capture combined" "1"
else
    check "T67 allow_failure + step status + capture combined" "0" "out=$FINAL_OUT"
fi

# T68 -- history --status succeeded_with_warnings
clean_state
cat > /tmp/test_af_hist.json << 'EOF'
{
  "name": "af-hist-pipe",
  "steps": [
    {"name": "f", "type": "shell", "command": "exit 1", "allow_failure": true}
  ]
}
EOF
nexus pipeline run /tmp/test_af_hist.json > /dev/null 2>&1
HIST_OUT=$(nexus pipeline history af-hist-pipe --status succeeded_with_warnings 2>&1)
HIST_COUNT=$(echo "$HIST_OUT" | jq '. | length' 2>/dev/null)
if [ "$HIST_COUNT" -ge 1 ] 2>/dev/null; then
    check "T68 history --status succeeded_with_warnings" "1"
else
    check "T68 history --status succeeded_with_warnings" "0" "count=$HIST_COUNT"
fi

# T69 -- allow_failure with retry still retries
clean_state
rm -f /tmp/nexus_af_retry_count
cat > /tmp/test_af_retry.json << 'EOF'
{
  "name": "af-retry",
  "steps": [
    {
      "name": "retried",
      "type": "shell",
      "command": "CF=/tmp/nexus_af_retry_count; if [ ! -f $CF ]; then echo 0 > $CF; fi; C=$(cat $CF); C=$((C+1)); echo $C > $CF; exit 1",
      "allow_failure": true,
      "retry": {"max_retries": 2, "backoff_base_seconds": 1}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_retry.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
RETRY_COUNT=$(cat /tmp/nexus_af_retry_count 2>/dev/null)
if [ "$STATUS" = "succeeded_with_warnings" ] && [ "$RETRY_COUNT" -ge 2 ] 2>/dev/null; then
    check "T69 allow_failure with retry still retries" "1"
else
    check "T69 allow_failure with retry still retries" "0" "status=$STATUS count=$RETRY_COUNT"
fi

# T70 -- warnings present as empty array on normal success
clean_state
cat > /tmp/test_af_empty.json << 'EOF'
{
  "name": "af-empty",
  "steps": [
    {"name": "ok", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_empty.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
WARN_TYPE=$(echo "$OUTPUT" | jq -r '.warnings | type' 2>/dev/null)
WARN_LEN=$(echo "$OUTPUT" | jq '.warnings | length' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$WARN_TYPE" = "array" ] && [ "$WARN_LEN" = "0" ]; then
    check "T70 warnings present as empty array" "1"
else
    check "T70 warnings present as empty array" "0" "status=$STATUS type=$WARN_TYPE len=$WARN_LEN"
fi

# T71 -- allow_failure with successful capture works normally
clean_state
cat > /tmp/test_af_cap_ok.json << 'EOF'
{
  "name": "af-cap-ok",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo af-value", "allow_failure": true, "capture_output": "val"},
    {"name": "use", "type": "shell", "command": "echo got-${val}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_cap_ok.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$STATUS" = "succeeded" ] && echo "$USE_OUT" | grep -q "got-af-value"; then
    check "T71 allow_failure with successful capture" "1"
else
    check "T71 allow_failure with successful capture" "0" "status=$STATUS out=$USE_OUT"
fi

# T72 -- step status from failed allow_failure shows "failed"
clean_state
cat > /tmp/test_ss_af.json << 'EOF'
{
  "name": "ss-af",
  "steps": [
    {"name": "fragile", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "report", "type": "shell", "command": "echo fragile-was-${steps.fragile.status}", "depends_on": ["fragile"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ss_af.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$REPORT_OUT" | grep -q "fragile-was-failed"; then
    check "T72 step status from failed allow_failure" "1"
else
    check "T72 step status from failed allow_failure" "0" "out=$REPORT_OUT"
fi

########################################
# Round 4 tests: automatic step output and duration references
########################################

# T73 -- ${steps.X.output} resolves to trimmed stdout in downstream command
clean_state
cat > /tmp/test_step_output.json << 'EOF'
{
  "name": "step-output",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo hello-world"},
    {"name": "use", "type": "shell", "command": "echo got-${steps.gen.output}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_step_output.json 2>&1)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$USE_OUT" | grep -q "got-hello-world"; then
    check "T73 step output resolves in downstream command" "1"
else
    check "T73 step output resolves in downstream command" "0" "out=$USE_OUT"
fi

# T74 -- ${steps.X.output} in condition == comparison
clean_state
cat > /tmp/test_output_cond.json << 'EOF'
{
  "name": "output-cond",
  "steps": [
    {"name": "check_val", "type": "shell", "command": "echo YES"},
    {"name": "guarded", "type": "shell", "command": "echo ran", "depends_on": ["check_val"], "condition": "${steps.check_val.output} == YES"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_output_cond.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "succeeded" ]; then
    check "T74 step output in condition comparison" "1"
else
    check "T74 step output in condition comparison" "0" "status=$G_STATUS"
fi

# T75 -- ${steps.X.duration} resolves to a non-negative number
clean_state
cat > /tmp/test_step_dur.json << 'EOF'
{
  "name": "step-dur",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo done"},
    {"name": "report", "type": "shell", "command": "echo dur-${steps.work.duration}", "depends_on": ["work"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_step_dur.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
# Duration should be like "dur-0.01" - a "dur-" prefix followed by a decimal number
if echo "$REPORT_OUT" | grep -qE '^dur-[0-9]+\.[0-9]+$'; then
    check "T75 step duration resolves to number" "1"
else
    check "T75 step duration resolves to number" "0" "out=$REPORT_OUT"
fi

# T76 -- failed step output is empty string (not unresolved)
clean_state
cat > /tmp/test_fail_output.json << 'EOF'
{
  "name": "fail-output",
  "steps": [
    {"name": "bad", "type": "shell", "command": "echo before-fail && exit 1", "allow_failure": true},
    {"name": "use", "type": "shell", "command": "echo prefix_${steps.bad.output}_suffix", "depends_on": ["bad"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_fail_output.json 2>&1)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$USE_OUT" = "prefix__suffix" ]; then
    check "T76 failed step output is empty" "1"
else
    check "T76 failed step output is empty" "0" "out=$USE_OUT"
fi

# T77 -- allow_failure failed step duration still computed
clean_state
cat > /tmp/test_af_dur.json << 'EOF'
{
  "name": "af-dur",
  "steps": [
    {"name": "fragile", "type": "shell", "command": "exit 1", "allow_failure": true},
    {"name": "report", "type": "shell", "command": "echo dur-${steps.fragile.duration}", "depends_on": ["fragile"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_af_dur.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$REPORT_OUT" | grep -qE '^dur-[0-9]+\.[0-9]+$'; then
    check "T77 allow_failure failed step duration computed" "1"
else
    check "T77 allow_failure failed step duration computed" "0" "out=$REPORT_OUT"
fi

# T78 -- chained output references (B reads A.output, C reads B.output)
clean_state
cat > /tmp/test_chain_output.json << 'EOF'
{
  "name": "chain-output",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo alpha"},
    {"name": "b", "type": "shell", "command": "echo ${steps.a.output}-beta", "depends_on": ["a"]},
    {"name": "c", "type": "shell", "command": "echo ${steps.b.output}-gamma", "depends_on": ["b"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_chain_output.json 2>&1)
C_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="c") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$C_OUT" | grep -q "alpha-beta-gamma"; then
    check "T78 chained output references" "1"
else
    check "T78 chained output references" "0" "out=$C_OUT"
fi

# T79 -- step output and duration in env var
clean_state
cat > /tmp/test_ref_env.json << 'EOF'
{
  "name": "ref-env",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo env-val"},
    {"name": "use", "type": "shell", "command": "echo $PREV_OUT", "depends_on": ["gen"], "env": {"PREV_OUT": "${steps.gen.output}"}}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_ref_env.json 2>&1)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$USE_OUT" | grep -q "env-val"; then
    check "T79 step output in env var" "1"
else
    check "T79 step output in env var" "0" "out=$USE_OUT"
fi

# T80 -- step output coexists with capture_output
clean_state
cat > /tmp/test_output_capture.json << 'EOF'
{
  "name": "output-capture",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo captured-val", "capture_output": "cap"},
    {"name": "use", "type": "shell", "command": "echo cap-${cap} out-${steps.gen.output}", "depends_on": ["gen"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_output_capture.json 2>&1)
USE_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="use") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$USE_OUT" | grep -q "cap-captured-val" && echo "$USE_OUT" | grep -q "out-captured-val"; then
    check "T80 step output coexists with capture" "1"
else
    check "T80 step output coexists with capture" "0" "out=$USE_OUT"
fi

# T81 -- skipped step output is empty, duration is zero
clean_state
cat > /tmp/test_skip_refs.json << 'EOF'
{
  "name": "skip-refs",
  "parameters": {"mode": "off"},
  "steps": [
    {"name": "maybe", "type": "shell", "command": "echo should-not-run", "condition": "${mode} == on"},
    {"name": "report", "type": "shell", "command": "echo out_${steps.maybe.output}_dur_${steps.maybe.duration}", "depends_on": ["maybe"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_skip_refs.json 2>&1)
REPORT_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="report") | .output' 2>/dev/null | tr -d '[:space:]')
if echo "$REPORT_OUT" | grep -q "out__dur_0.00"; then
    check "T81 skipped step output empty, duration zero" "1"
else
    check "T81 skipped step output empty, duration zero" "0" "out=$REPORT_OUT"
fi

########################################
# Round 5 tests: enhanced condition evaluation
########################################

# T82 -- && condition: both true -> runs
clean_state
cat > /tmp/test_and_true.json << 'EOF'
{
  "name": "and-true",
  "parameters": {"x": "1", "y": "1"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${x} == 1 && ${y} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_and_true.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "succeeded" ]; then
    check "T82 AND condition both true runs" "1"
else
    check "T82 AND condition both true runs" "0" "status=$G_STATUS"
fi

# T83 -- && condition: first false -> skipped
clean_state
cat > /tmp/test_and_false.json << 'EOF'
{
  "name": "and-false",
  "parameters": {"x": "0", "y": "1"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${x} == 1 && ${y} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_and_false.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "skipped" ]; then
    check "T83 AND condition one false skips" "1"
else
    check "T83 AND condition one false skips" "0" "status=$G_STATUS"
fi

# T84 -- || condition: first true -> runs
clean_state
cat > /tmp/test_or_true.json << 'EOF'
{
  "name": "or-true",
  "parameters": {"x": "1", "y": "0"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${x} == 1 || ${y} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_or_true.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "succeeded" ]; then
    check "T84 OR condition one true runs" "1"
else
    check "T84 OR condition one true runs" "0" "status=$G_STATUS"
fi

# T85 -- || condition: both false -> skipped
clean_state
cat > /tmp/test_or_false.json << 'EOF'
{
  "name": "or-false",
  "parameters": {"x": "0", "y": "0"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${x} == 1 || ${y} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_or_false.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "skipped" ]; then
    check "T85 OR condition both false skips" "1"
else
    check "T85 OR condition both false skips" "0" "status=$G_STATUS"
fi

# T86 -- contains keyword: positive match -> runs
clean_state
cat > /tmp/test_contains_yes.json << 'EOF'
{
  "name": "contains-yes",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo RESULT_PASS_OK"},
    {"name": "guarded", "type": "shell", "command": "echo ran", "depends_on": ["gen"], "condition": "${steps.gen.output} contains PASS"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_contains_yes.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "succeeded" ]; then
    check "T86 contains positive match runs" "1"
else
    check "T86 contains positive match runs" "0" "status=$G_STATUS"
fi

# T87 -- contains keyword: no match -> skipped
clean_state
cat > /tmp/test_contains_no.json << 'EOF'
{
  "name": "contains-no",
  "steps": [
    {"name": "gen", "type": "shell", "command": "echo RESULT_FAIL_OK"},
    {"name": "guarded", "type": "shell", "command": "echo ran", "depends_on": ["gen"], "condition": "${steps.gen.output} contains PASS"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_contains_no.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "skipped" ]; then
    check "T87 contains no match skips" "1"
else
    check "T87 contains no match skips" "0" "status=$G_STATUS"
fi

# T88 -- precedence: A || B && C where A=false, B=true, C=true -> runs
clean_state
cat > /tmp/test_prec1.json << 'EOF'
{
  "name": "prec1",
  "parameters": {"a": "0", "b": "1", "c": "1"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${a} == 1 || ${b} == 1 && ${c} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_prec1.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "succeeded" ]; then
    check "T88 precedence A||B&&C correct" "1"
else
    check "T88 precedence A||B&&C correct" "0" "status=$G_STATUS"
fi

# T89 -- precedence: A && B || C where A=true, B=false, C=false -> skipped
clean_state
cat > /tmp/test_prec2.json << 'EOF'
{
  "name": "prec2",
  "parameters": {"a": "1", "b": "0", "c": "0"},
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${a} == 1 && ${b} == 1 || ${c} == 1"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_prec2.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
if [ "$G_STATUS" = "skipped" ]; then
    check "T89 precedence A&&B||C correct" "1"
else
    check "T89 precedence A&&B||C correct" "0" "status=$G_STATUS"
fi

# T90 -- unresolved var in condition -> skipped (not error)
clean_state
cat > /tmp/test_unresolved_cond.json << 'EOF'
{
  "name": "unresolved-cond",
  "steps": [
    {"name": "guarded", "type": "shell", "command": "echo ran", "condition": "${unknown_var} == yes"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_unresolved_cond.json 2>&1)
G_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="guarded") | .status' 2>/dev/null)
RUN_STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
if [ "$G_STATUS" = "skipped" ] && [ "$RUN_STATUS" = "succeeded" ]; then
    check "T90 unresolved var in condition skips" "1"
else
    check "T90 unresolved var in condition skips" "0" "step=$G_STATUS run=$RUN_STATUS"
fi

# T91 -- contains with step output reference
clean_state
cat > /tmp/test_contains_output.json << 'EOF'
{
  "name": "contains-output",
  "steps": [
    {"name": "check", "type": "shell", "command": "echo status:healthy:v2"},
    {"name": "alert", "type": "shell", "command": "echo healthy-system", "depends_on": ["check"], "condition": "${steps.check.output} contains healthy"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_contains_output.json 2>&1)
A_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="alert") | .status' 2>/dev/null)
if [ "$A_STATUS" = "succeeded" ]; then
    check "T91 contains with step output" "1"
else
    check "T91 contains with step output" "0" "status=$A_STATUS"
fi

# T92 -- && with step status references
clean_state
cat > /tmp/test_and_status.json << 'EOF'
{
  "name": "and-status",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo ok"},
    {"name": "b", "type": "shell", "command": "echo ok"},
    {"name": "final", "type": "shell", "command": "echo both-ok", "depends_on": ["a", "b"], "condition": "${steps.a.status} == succeeded && ${steps.b.status} == succeeded"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_and_status.json 2>&1)
F_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="final") | .status' 2>/dev/null)
F_OUT=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="final") | .output' 2>/dev/null | tr -d '[:space:]')
if [ "$F_STATUS" = "succeeded" ] && echo "$F_OUT" | grep -q "both-ok"; then
    check "T92 AND with step status refs" "1"
else
    check "T92 AND with step status refs" "0" "status=$F_STATUS out=$F_OUT"
fi

########################################
# Round 6 tests: pipeline tags and description
########################################

# T93 -- tags present in run output as array
clean_state
cat > /tmp/test_tags.json << 'EOF'
{
  "name": "tagged-pipe",
  "tags": ["ml", "training"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_tags.json 2>&1)
TAG_COUNT=$(echo "$OUTPUT" | jq '.tags | length' 2>/dev/null)
TAG1=$(echo "$OUTPUT" | jq -r '.tags[0]' 2>/dev/null)
TAG2=$(echo "$OUTPUT" | jq -r '.tags[1]' 2>/dev/null)
if [ "$TAG_COUNT" = "2" ] && [ "$TAG1" = "ml" ] && [ "$TAG2" = "training" ]; then
    check "T93 tags in run output" "1"
else
    check "T93 tags in run output" "0" "count=$TAG_COUNT t1=$TAG1 t2=$TAG2"
fi

# T94 -- description present in run output
clean_state
cat > /tmp/test_desc.json << 'EOF'
{
  "name": "desc-pipe",
  "description": "My training pipeline",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_desc.json 2>&1)
DESC=$(echo "$OUTPUT" | jq -r '.description' 2>/dev/null)
if [ "$DESC" = "My training pipeline" ]; then
    check "T94 description in run output" "1"
else
    check "T94 description in run output" "0" "desc=$DESC"
fi

# T95 -- empty tags is empty array, not null
clean_state
cat > /tmp/test_notags.json << 'EOF'
{
  "name": "no-tags",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_notags.json 2>&1)
TAGS_TYPE=$(echo "$OUTPUT" | jq -r '.tags | type' 2>/dev/null)
TAGS_LEN=$(echo "$OUTPUT" | jq '.tags | length' 2>/dev/null)
if [ "$TAGS_TYPE" = "array" ] && [ "$TAGS_LEN" = "0" ]; then
    check "T95 empty tags is empty array" "1"
else
    check "T95 empty tags is empty array" "0" "type=$TAGS_TYPE len=$TAGS_LEN"
fi

# T96 -- history --tag filters correctly
clean_state
cat > /tmp/test_hist_tag1.json << 'EOF'
{
  "name": "hist-tag",
  "tags": ["gpu"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
cat > /tmp/test_hist_tag2.json << 'EOF'
{
  "name": "hist-tag",
  "tags": ["cpu"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
nexus pipeline run /tmp/test_hist_tag1.json > /dev/null 2>&1
nexus pipeline run /tmp/test_hist_tag2.json > /dev/null 2>&1
HIST=$(nexus pipeline history hist-tag --tag gpu 2>&1)
HIST_COUNT=$(echo "$HIST" | jq 'length' 2>/dev/null)
if [ "$HIST_COUNT" = "1" ]; then
    check "T96 history --tag filters" "1"
else
    check "T96 history --tag filters" "0" "count=$HIST_COUNT"
fi

# T97 -- history --tag with no matches returns empty list
clean_state
cat > /tmp/test_hist_notag.json << 'EOF'
{
  "name": "hist-notag",
  "tags": ["cpu"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
nexus pipeline run /tmp/test_hist_notag.json > /dev/null 2>&1
HIST=$(nexus pipeline history hist-notag --tag nonexistent 2>&1)
HIST_COUNT=$(echo "$HIST" | jq 'length' 2>/dev/null)
if [ "$HIST_COUNT" = "0" ]; then
    check "T97 history --tag no matches empty" "1"
else
    check "T97 history --tag no matches empty" "0" "count=$HIST_COUNT"
fi

# T98 -- history entries include tags
clean_state
cat > /tmp/test_hist_show_tags.json << 'EOF'
{
  "name": "hist-show",
  "tags": ["prod", "v2"],
  "description": "production run",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
nexus pipeline run /tmp/test_hist_show_tags.json > /dev/null 2>&1
HIST=$(nexus pipeline history hist-show 2>&1)
ENTRY_TAGS=$(echo "$HIST" | jq -r '.[0].tags | join(",")' 2>/dev/null)
ENTRY_DESC=$(echo "$HIST" | jq -r '.[0].description' 2>/dev/null)
if echo "$ENTRY_TAGS" | grep -q "prod" && echo "$ENTRY_TAGS" | grep -q "v2" && [ "$ENTRY_DESC" = "production run" ]; then
    check "T98 history entries include tags and desc" "1"
else
    check "T98 history entries include tags and desc" "0" "tags=$ENTRY_TAGS desc=$ENTRY_DESC"
fi

# T99 -- multiple tags on pipeline, all preserved
clean_state
cat > /tmp/test_multi_tags.json << 'EOF'
{
  "name": "multi-tags",
  "tags": ["a", "b", "c"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_multi_tags.json 2>&1)
TAG_COUNT=$(echo "$OUTPUT" | jq '.tags | length' 2>/dev/null)
if [ "$TAG_COUNT" = "3" ]; then
    check "T99 multiple tags preserved" "1"
else
    check "T99 multiple tags preserved" "0" "count=$TAG_COUNT"
fi

# T100 -- status command shows tags and description
clean_state
cat > /tmp/test_status_tags.json << 'EOF'
{
  "name": "status-tags",
  "tags": ["test"],
  "description": "test pipeline",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_status_tags.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id' 2>/dev/null)
STATUS_OUT=$(nexus pipeline status "$RUN_ID" 2>&1)
S_TAGS=$(echo "$STATUS_OUT" | jq '.tags | length' 2>/dev/null)
S_DESC=$(echo "$STATUS_OUT" | jq -r '.description' 2>/dev/null)
if [ "$S_TAGS" = "1" ] && [ "$S_DESC" = "test pipeline" ]; then
    check "T100 status shows tags and desc" "1"
else
    check "T100 status shows tags and desc" "0" "tags_len=$S_TAGS desc=$S_DESC"
fi

# T101 -- history --tag combined with --status
clean_state
cat > /tmp/test_tag_status1.json << 'EOF'
{
  "name": "tag-status",
  "tags": ["nightly"],
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
cat > /tmp/test_tag_status2.json << 'EOF'
{
  "name": "tag-status",
  "tags": ["nightly"],
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"}
  ]
}
EOF
nexus pipeline run /tmp/test_tag_status1.json > /dev/null 2>&1
nexus pipeline run /tmp/test_tag_status2.json > /dev/null 2>&1; true
HIST=$(nexus pipeline history tag-status --tag nightly --status succeeded 2>&1)
HIST_COUNT=$(echo "$HIST" | jq 'length' 2>/dev/null)
if [ "$HIST_COUNT" = "1" ]; then
    check "T101 history --tag + --status combined" "1"
else
    check "T101 history --tag + --status combined" "0" "count=$HIST_COUNT"
fi

########################################
# Round 7 tests: retry_history tracking
########################################

# T102 -- retry_history present on normal success (single entry)
clean_state
cat > /tmp/test_rh_basic.json << 'EOF'
{
  "name": "rh-basic",
  "steps": [
    {"name": "ok", "type": "shell", "command": "echo success"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_basic.json 2>&1)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[0].retry_history | length' 2>/dev/null)
RH_ATT=$(echo "$OUTPUT" | jq '.steps[0].retry_history[0].attempt' 2>/dev/null)
RH_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[0].error' 2>/dev/null)
if [ "$RH_LEN" = "1" ] && [ "$RH_ATT" = "0" ] && [ "$RH_ERR" = "" ]; then
    check "T102 retry_history single entry on success" "1"
else
    check "T102 retry_history single entry on success" "0" "len=$RH_LEN att=$RH_ATT err=$RH_ERR"
fi

# T103 -- retry_history records failed attempts before success
clean_state
rm -f /tmp/nexus_rh_count
cat > /tmp/test_rh_retry.json << 'EOF'
{
  "name": "rh-retry",
  "steps": [
    {
      "name": "flaky",
      "type": "shell",
      "command": "CF=/tmp/nexus_rh_count; if [ ! -f $CF ]; then echo 0 > $CF; fi; C=$(cat $CF); C=$((C+1)); echo $C > $CF; if [ $C -lt 3 ]; then exit 1; fi; echo success",
      "retry": {"max_retries": 3, "backoff_base_seconds": 1}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_retry.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[0].retry_history | length' 2>/dev/null)
RH0_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[0].error' 2>/dev/null)
RH1_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[1].error' 2>/dev/null)
RH2_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[2].error' 2>/dev/null)
RH2_ATT=$(echo "$OUTPUT" | jq '.steps[0].retry_history[2].attempt' 2>/dev/null)
if [ "$STATUS" = "succeeded" ] && [ "$RH_LEN" = "3" ] && [ -n "$RH0_ERR" ] && [ "$RH0_ERR" != "" ] && [ -n "$RH1_ERR" ] && [ "$RH1_ERR" != "" ] && [ "$RH2_ERR" = "" ] && [ "$RH2_ATT" = "2" ]; then
    check "T103 retry_history records failed then success" "1"
else
    check "T103 retry_history records failed then success" "0" "status=$STATUS len=$RH_LEN e0=$RH0_ERR e1=$RH1_ERR e2=$RH2_ERR a2=$RH2_ATT"
fi

# T104 -- retry_history on dependency-failed step is empty array
clean_state
cat > /tmp/test_rh_depfail.json << 'EOF'
{
  "name": "rh-depfail",
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"},
    {"name": "after", "type": "shell", "command": "echo ok", "depends_on": ["bad"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_depfail.json 2>&1; true)
RH_TYPE=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="after") | .retry_history | type' 2>/dev/null)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[] | select(.name=="after") | .retry_history | length' 2>/dev/null)
if [ "$RH_TYPE" = "array" ] && [ "$RH_LEN" = "0" ]; then
    check "T104 retry_history empty on dependency-failed" "1"
else
    check "T104 retry_history empty on dependency-failed" "0" "type=$RH_TYPE len=$RH_LEN"
fi

# T105 -- retry_history on skipped step is empty array
clean_state
cat > /tmp/test_rh_skip.json << 'EOF'
{
  "name": "rh-skip",
  "parameters": {"mode": "off"},
  "steps": [
    {"name": "maybe", "type": "shell", "command": "echo hi", "condition": "${mode} == on"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_skip.json 2>&1)
RH_TYPE=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history | type' 2>/dev/null)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[0].retry_history | length' 2>/dev/null)
if [ "$RH_TYPE" = "array" ] && [ "$RH_LEN" = "0" ]; then
    check "T105 retry_history empty on skipped" "1"
else
    check "T105 retry_history empty on skipped" "0" "type=$RH_TYPE len=$RH_LEN"
fi

# T106 -- retry_history all attempts failed shows all errors
clean_state
cat > /tmp/test_rh_allfail.json << 'EOF'
{
  "name": "rh-allfail",
  "steps": [
    {
      "name": "always_fail",
      "type": "shell",
      "command": "exit 1",
      "retry": {"max_retries": 2, "backoff_base_seconds": 1}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_allfail.json 2>&1; true)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[0].retry_history | length' 2>/dev/null)
RH0_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[0].error' 2>/dev/null)
RH2_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[2].error' 2>/dev/null)
RH2_ATT=$(echo "$OUTPUT" | jq '.steps[0].retry_history[2].attempt' 2>/dev/null)
if [ "$STATUS" = "failed" ] && [ "$RH_LEN" = "3" ] && [ -n "$RH0_ERR" ] && [ "$RH0_ERR" != "" ] && [ -n "$RH2_ERR" ] && [ "$RH2_ERR" != "" ] && [ "$RH2_ATT" = "2" ]; then
    check "T106 retry_history all failed records errors" "1"
else
    check "T106 retry_history all failed records errors" "0" "status=$STATUS len=$RH_LEN e0=$RH0_ERR e2=$RH2_ERR a2=$RH2_ATT"
fi

# T107 -- retry_history with allow_failure records attempts
clean_state
cat > /tmp/test_rh_af.json << 'EOF'
{
  "name": "rh-af",
  "steps": [
    {
      "name": "flaky_af",
      "type": "shell",
      "command": "exit 1",
      "allow_failure": true,
      "retry": {"max_retries": 1, "backoff_base_seconds": 1}
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_af.json 2>&1)
STATUS=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
RH_LEN=$(echo "$OUTPUT" | jq '.steps[0].retry_history | length' 2>/dev/null)
RH0_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history[0].error' 2>/dev/null)
if [ "$STATUS" = "succeeded_with_warnings" ] && [ "$RH_LEN" = "2" ] && [ -n "$RH0_ERR" ] && [ "$RH0_ERR" != "" ]; then
    check "T107 retry_history with allow_failure" "1"
else
    check "T107 retry_history with allow_failure" "0" "status=$STATUS len=$RH_LEN e0=$RH0_ERR"
fi

# T108 -- retry_history is always an array (not null)
clean_state
cat > /tmp/test_rh_type.json << 'EOF'
{
  "name": "rh-type",
  "steps": [
    {"name": "s1", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_rh_type.json 2>&1)
RH_TYPE=$(echo "$OUTPUT" | jq -r '.steps[0].retry_history | type' 2>/dev/null)
if [ "$RH_TYPE" = "array" ]; then
    check "T108 retry_history is array type" "1"
else
    check "T108 retry_history is array type" "0" "type=$RH_TYPE"
fi

########################################
# Round 8 tests: pipeline delete command
########################################

# T109 -- basic delete returns JSON with deleted field, exit code 0
clean_state
cat > /tmp/test_del_basic.json << 'EOF'
{
  "name": "del-basic",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_del_basic.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id' 2>/dev/null)
DEL_OUTPUT=$(nexus pipeline delete "$RUN_ID" 2>&1)
DEL_EC=$?
DELETED_ID=$(echo "$DEL_OUTPUT" | jq -r '.deleted' 2>/dev/null)
if [ $DEL_EC -eq 0 ] && [ "$DELETED_ID" = "$RUN_ID" ]; then
    check "T109 basic delete returns deleted ID" "1"
else
    check "T109 basic delete returns deleted ID" "0" "ec=$DEL_EC del_id=$DELETED_ID run_id=$RUN_ID"
fi

# T110 -- deleted run not in status lookup
STATUS_OUT=$(nexus pipeline status "$RUN_ID" 2>&1)
STATUS_EC=$?
if [ $STATUS_EC -ne 0 ]; then
    check "T110 deleted run not in status" "1"
else
    check "T110 deleted run not in status" "0" "ec=$STATUS_EC"
fi

# T111 -- delete non-existent ID returns error
DEL_BAD=$(nexus pipeline delete "nonexistent-id-xyz" 2>&1)
DEL_BAD_EC=$?
if [ $DEL_BAD_EC -ne 0 ]; then
    check "T111 delete non-existent ID fails" "1"
else
    check "T111 delete non-existent ID fails" "0" "ec=$DEL_BAD_EC"
fi

# T112 -- deleted run not in pipeline list
clean_state
cat > /tmp/test_del_list.json << 'EOF'
{
  "name": "del-list",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_del_list.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id' 2>/dev/null)
nexus pipeline delete "$RUN_ID" > /dev/null 2>&1
LIST_OUT=$(nexus pipeline list 2>&1)
if echo "$LIST_OUT" | grep -q "$RUN_ID"; then
    check "T112 deleted run not in list" "0" "found in list"
else
    check "T112 deleted run not in list" "1"
fi

# T113 -- deleted run not in pipeline history
clean_state
cat > /tmp/test_del_hist.json << 'EOF'
{
  "name": "del-hist",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_del_hist.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id' 2>/dev/null)
nexus pipeline delete "$RUN_ID" > /dev/null 2>&1
HIST_OUT=$(nexus pipeline history del-hist 2>&1)
HIST_COUNT=$(echo "$HIST_OUT" | jq 'length' 2>/dev/null)
if [ "$HIST_COUNT" = "0" ]; then
    check "T113 deleted run not in history" "1"
else
    check "T113 deleted run not in history" "0" "count=$HIST_COUNT"
fi

# T114 -- delete one run, others remain
clean_state
cat > /tmp/test_del_sel.json << 'EOF'
{
  "name": "del-sel",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo ok"}
  ]
}
EOF
OUT1=$(nexus pipeline run /tmp/test_del_sel.json 2>&1)
RUN_ID1=$(echo "$OUT1" | jq -r '.id' 2>/dev/null)
OUT2=$(nexus pipeline run /tmp/test_del_sel.json 2>&1)
RUN_ID2=$(echo "$OUT2" | jq -r '.id' 2>/dev/null)
nexus pipeline delete "$RUN_ID1" > /dev/null 2>&1
STATUS_OUT=$(nexus pipeline status "$RUN_ID2" 2>&1)
STATUS_EC=$?
STATUS=$(echo "$STATUS_OUT" | jq -r '.status' 2>/dev/null)
if [ $STATUS_EC -eq 0 ] && [ "$STATUS" = "succeeded" ]; then
    check "T114 delete one run others remain" "1"
else
    check "T114 delete one run others remain" "0" "ec=$STATUS_EC status=$STATUS"
fi

########################################
# Summary and reward
########################################

echo ""
echo "=============================="
echo "Results: $PASS/$TOTAL passed"
echo "=============================="

mkdir -p /logs/verifier
if [ "$PASS" -eq "$TOTAL" ] && [ "$TOTAL" -gt 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
