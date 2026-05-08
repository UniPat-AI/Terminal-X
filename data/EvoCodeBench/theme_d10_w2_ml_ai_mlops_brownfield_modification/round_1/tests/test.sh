#!/bin/bash

########################################
# Round 1 Tests: Pipeline orchestration engine
########################################

PASS=0
FAIL=0
TOTAL=0

run_test() {
    local name="$1"
    local result="$2"
    TOTAL=$((TOTAL + 1))
    if [ "$result" = "PASS" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $name - $3"
    fi
}

# Build
cd /app
go build -o /usr/local/bin/nexus . 2>&1
if [ $? -ne 0 ]; then
    echo "BUILD FAILED"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi
run_test "project builds" "PASS"

# Clean state before each group
clean_state() {
    rm -rf /tmp/nexus
    rm -rf /tmp/test_*.json
}

########################################
# Test group: Existing functionality still works
########################################
clean_state

OUTPUT=$(nexus model register testmodel --version 1.0.0 --framework pytorch 2>&1)
if echo "$OUTPUT" | jq -e '.name == "testmodel" and .version == "1.0.0"' > /dev/null 2>&1; then
    run_test "existing: model register" "PASS"
else
    run_test "existing: model register" "FAIL" "got: $OUTPUT"
fi

OUTPUT=$(nexus experiment create train-run --params lr=0.01 2>&1)
if echo "$OUTPUT" | jq -e '.name == "train-run" and .status == "running"' > /dev/null 2>&1; then
    run_test "existing: experiment create" "PASS"
else
    run_test "existing: experiment create" "FAIL" "got: $OUTPUT"
fi

########################################
# Test group: DAG validation
########################################
clean_state

# Valid pipeline
cat > /tmp/test_valid.json << 'EOF'
{
  "name": "valid-pipeline",
  "steps": [
    {"name": "step1", "type": "shell", "command": "echo hello", "outputs": ["out1"]},
    {"name": "step2", "type": "shell", "command": "echo world", "depends_on": ["step1"], "inputs": ["out1"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_valid.json 2>&1)
if [ $? -eq 0 ]; then
    run_test "validate: valid pipeline passes" "PASS"
else
    run_test "validate: valid pipeline passes" "FAIL" "got: $OUTPUT"
fi

# Cycle detection
cat > /tmp/test_cycle.json << 'EOF'
{
  "name": "cycle-pipeline",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "depends_on": ["c"]},
    {"name": "b", "type": "shell", "command": "echo b", "depends_on": ["a"]},
    {"name": "c", "type": "shell", "command": "echo c", "depends_on": ["b"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_cycle.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "cycle"; then
    run_test "validate: cycle detection" "PASS"
else
    run_test "validate: cycle detection" "FAIL" "expected cycle error, got: $OUTPUT"
fi

# Missing dependency
cat > /tmp/test_missing_dep.json << 'EOF'
{
  "name": "missing-dep",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "depends_on": ["nonexistent"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_missing_dep.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "non-existent\|nonexistent\|not.*exist"; then
    run_test "validate: missing dependency" "PASS"
else
    run_test "validate: missing dependency" "FAIL" "expected missing dep error, got: $OUTPUT"
fi

# Duplicate output artifacts
cat > /tmp/test_dup_output.json << 'EOF'
{
  "name": "dup-output",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "outputs": ["shared"]},
    {"name": "b", "type": "shell", "command": "echo b", "outputs": ["shared"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_dup_output.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qiE "duplicate|both|same.*output|multiple.*produce|already.*produce"; then
    run_test "validate: duplicate output artifact" "PASS"
else
    run_test "validate: duplicate output artifact" "FAIL" "expected duplicate output error, got: $OUTPUT"
fi

# Unresolvable input artifact
cat > /tmp/test_bad_input.json << 'EOF'
{
  "name": "bad-input",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "inputs": ["nonexistent"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_bad_input.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "input\|artifact\|produce"; then
    run_test "validate: unresolvable input artifact" "PASS"
else
    run_test "validate: unresolvable input artifact" "FAIL" "expected input/artifact error, got: $OUTPUT"
fi

# Resource limit exceeded
cat > /tmp/test_resource.json << 'EOF'
{
  "name": "resource-test",
  "resource_limit": {"cpu": 2, "memory_mb": 1024},
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "resources": {"cpu": 4, "memory_mb": 512}}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_resource.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "cpu\|resource"; then
    run_test "validate: resource limit exceeded" "PASS"
else
    run_test "validate: resource limit exceeded" "FAIL" "expected resource error, got: $OUTPUT"
fi

# Duplicate step names
cat > /tmp/test_dup_step.json << 'EOF'
{
  "name": "dup-step",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo 1"},
    {"name": "a", "type": "shell", "command": "echo 2"}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_dup_step.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "duplicate"; then
    run_test "validate: duplicate step name" "PASS"
else
    run_test "validate: duplicate step name" "FAIL" "expected duplicate step error, got: $OUTPUT"
fi

########################################
# Test group: Pipeline execution
########################################
clean_state

# Simple single-step pipeline
cat > /tmp/test_simple.json << 'EOF'
{
  "name": "simple-pipeline",
  "steps": [
    {"name": "greet", "type": "shell", "command": "echo hello-pipeline"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_simple.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    run_test "exec: simple pipeline succeeds" "PASS"
else
    run_test "exec: simple pipeline succeeds" "FAIL" "got: $OUTPUT"
fi

# Check run has an ID
RUN_ID=$(echo "$OUTPUT" | jq -r '.id')
if [ -n "$RUN_ID" ] && [ "$RUN_ID" != "null" ]; then
    run_test "exec: run has valid ID" "PASS"
else
    run_test "exec: run has valid ID" "FAIL" "no ID found"
fi

clean_state

# Linear pipeline with dependency ordering
cat > /tmp/test_linear.json << 'EOF'
{
  "name": "linear-pipeline",
  "steps": [
    {"name": "step1", "type": "shell", "command": "echo step1 >> /tmp/nexus_order.txt", "outputs": ["d1"]},
    {"name": "step2", "type": "shell", "command": "echo step2 >> /tmp/nexus_order.txt", "depends_on": ["step1"], "inputs": ["d1"], "outputs": ["d2"]},
    {"name": "step3", "type": "shell", "command": "echo step3 >> /tmp/nexus_order.txt", "depends_on": ["step2"], "inputs": ["d2"]}
  ]
}
EOF
rm -f /tmp/nexus_order.txt
OUTPUT=$(nexus pipeline run /tmp/test_linear.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    ORDER=$(cat /tmp/nexus_order.txt 2>/dev/null | tr '\n' ',')
    if [ "$ORDER" = "step1,step2,step3," ]; then
        run_test "exec: linear pipeline correct order" "PASS"
    else
        run_test "exec: linear pipeline correct order" "FAIL" "order was: $ORDER"
    fi
else
    run_test "exec: linear pipeline correct order" "FAIL" "pipeline failed: $OUTPUT"
fi

clean_state

# Diamond DAG
cat > /tmp/test_diamond.json << 'EOF'
{
  "name": "diamond-pipeline",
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
OUTPUT=$(nexus pipeline run /tmp/test_diamond.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    FIRST=$(head -1 /tmp/nexus_diamond.txt 2>/dev/null)
    LAST=$(tail -1 /tmp/nexus_diamond.txt 2>/dev/null)
    if [ "$FIRST" = "root" ] && [ "$LAST" = "join" ]; then
        run_test "exec: diamond DAG ordering" "PASS"
    else
        run_test "exec: diamond DAG ordering" "FAIL" "first=$FIRST last=$LAST"
    fi
else
    run_test "exec: diamond DAG ordering" "FAIL" "pipeline failed"
fi

clean_state

# Parameter substitution
cat > /tmp/test_params.json << 'EOF'
{
  "name": "param-pipeline",
  "parameters": {"greeting": "default-hello"},
  "steps": [
    {"name": "greet", "type": "shell", "command": "echo ${greeting}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_params.json --param greeting=custom-hello 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    STEP_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' | tr -d '\n')
    if echo "$STEP_OUT" | grep -q "custom-hello"; then
        run_test "exec: parameter substitution with override" "PASS"
    else
        run_test "exec: parameter substitution with override" "FAIL" "step output: $STEP_OUT"
    fi
else
    run_test "exec: parameter substitution with override" "FAIL" "pipeline failed"
fi

clean_state

# Condition: step skipped when false
cat > /tmp/test_cond.json << 'EOF'
{
  "name": "cond-pipeline",
  "parameters": {"mode": "test"},
  "steps": [
    {"name": "always", "type": "shell", "command": "echo always"},
    {"name": "prod-only", "type": "shell", "command": "echo prod", "condition": "${mode} == production"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_cond.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    PROD_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="prod-only") | .status')
    if [ "$PROD_STATUS" = "skipped" ]; then
        run_test "exec: conditional step skipped" "PASS"
    else
        run_test "exec: conditional step skipped" "FAIL" "status was: $PROD_STATUS"
    fi
else
    run_test "exec: conditional step skipped" "FAIL" "pipeline failed"
fi

clean_state

# Condition: step runs when true
cat > /tmp/test_cond_true.json << 'EOF'
{
  "name": "cond-true-pipeline",
  "parameters": {"mode": "production"},
  "steps": [
    {"name": "prod-only", "type": "shell", "command": "echo prod-ran", "condition": "${mode} == production"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_cond_true.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    STEP_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status')
    if [ "$STEP_STATUS" = "succeeded" ]; then
        run_test "exec: conditional step runs when true" "PASS"
    else
        run_test "exec: conditional step runs when true" "FAIL" "status: $STEP_STATUS"
    fi
else
    run_test "exec: conditional step runs when true" "FAIL" "pipeline failed"
fi

clean_state

# Step failure propagation
cat > /tmp/test_fail.json << 'EOF'
{
  "name": "fail-pipeline",
  "steps": [
    {"name": "bad", "type": "shell", "command": "exit 1"},
    {"name": "after", "type": "shell", "command": "echo ok", "depends_on": ["bad"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_fail.json 2>&1; true)
AFTER_STATUS=$(echo "$OUTPUT" | jq -r '.steps[] | select(.name=="after") | .status' 2>/dev/null)
OVERALL=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)
if [ "$OVERALL" = "failed" ] && ([ "$AFTER_STATUS" = "failed" ] || [ "$AFTER_STATUS" = "dependency_failed" ] || [ "$AFTER_STATUS" = "skipped" ]); then
    run_test "exec: failure propagation" "PASS"
else
    run_test "exec: failure propagation" "FAIL" "overall=$OVERALL after=$AFTER_STATUS"
fi

clean_state

# Step timeout
cat > /tmp/test_timeout.json << 'EOF'
{
  "name": "timeout-pipeline",
  "steps": [
    {"name": "slow", "type": "shell", "command": "sleep 30", "timeout_seconds": 2}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_timeout.json 2>&1; true)
SLOW_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status' 2>/dev/null)
SLOW_ERR=$(echo "$OUTPUT" | jq -r '.steps[0].error' 2>/dev/null)
if [ "$SLOW_STATUS" = "failed" ] && echo "$SLOW_ERR" | grep -qiE "timed|timeout|killed|signal|exceeded.*time|exit.code.-1"; then
    run_test "exec: step timeout" "PASS"
else
    run_test "exec: step timeout" "FAIL" "status=$SLOW_STATUS error=$SLOW_ERR"
fi

########################################
# Test group: Train step integration
########################################
clean_state

cat > /tmp/test_train.json << 'EOF'
{
  "name": "train-pipeline",
  "steps": [
    {
      "name": "train-model",
      "type": "train",
      "command": "echo 'accuracy=0.95' && echo 'loss=0.05'",
      "experiment_config": {
        "name": "pipeline-training",
        "params": {"lr": "0.001"}
      },
      "outputs": ["trained-model"]
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_train.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    EXP_ID=$(echo "$OUTPUT" | jq -r '.steps[0].experiment_id')
    if [ -n "$EXP_ID" ] && [ "$EXP_ID" != "null" ] && [ "$EXP_ID" != "" ]; then
        # Check experiment exists in nexus experiment list
        EXP_OUTPUT=$(nexus experiment list 2>&1)
        if echo "$EXP_OUTPUT" | jq -e --arg eid "$EXP_ID" '.[] | select(.id == $eid)' > /dev/null 2>&1; then
            # Check metrics were logged
            EXP_DETAIL=$(nexus experiment get "$EXP_ID" 2>&1)
            ACC=$(echo "$EXP_DETAIL" | jq -r '.metrics.accuracy' 2>/dev/null)
            if [ "$ACC" = "0.95" ]; then
                run_test "train: experiment created with metrics" "PASS"
            else
                run_test "train: experiment created with metrics" "FAIL" "accuracy=$ACC"
            fi
        else
            run_test "train: experiment created with metrics" "FAIL" "experiment $EXP_ID not in list"
        fi
    else
        run_test "train: experiment created with metrics" "FAIL" "no experiment_id"
    fi
else
    run_test "train: experiment created with metrics" "FAIL" "pipeline failed: $OUTPUT"
fi

########################################
# Test group: Pipeline status and list
########################################
clean_state

cat > /tmp/test_status.json << 'EOF'
{
  "name": "status-pipeline",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo done"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_status.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id')

# Test status command
STATUS_OUTPUT=$(nexus pipeline status "$RUN_ID" 2>&1)
if echo "$STATUS_OUTPUT" | jq -e '.id and .status == "succeeded"' > /dev/null 2>&1; then
    run_test "status: query by run ID" "PASS"
else
    run_test "status: query by run ID" "FAIL" "got: $STATUS_OUTPUT"
fi

# Test list command
LIST_OUTPUT=$(nexus pipeline list 2>&1)
if echo "$LIST_OUTPUT" | jq -e 'length > 0' > /dev/null 2>&1; then
    run_test "list: shows pipeline runs" "PASS"
else
    run_test "list: shows pipeline runs" "FAIL" "got: $LIST_OUTPUT"
fi

########################################
# Test group: Artifacts
########################################
clean_state

cat > /tmp/test_artifacts.json << 'EOF'
{
  "name": "artifact-pipeline",
  "steps": [
    {"name": "produce", "type": "shell", "command": "echo data-content", "outputs": ["dataset"]},
    {"name": "consume", "type": "shell", "command": "echo processed", "depends_on": ["produce"], "inputs": ["dataset"], "outputs": ["result"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_artifacts.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id')

MANIFEST=$(nexus pipeline artifacts "$RUN_ID" 2>&1)
if echo "$MANIFEST" | jq -e '.artifacts | length >= 2' > /dev/null 2>&1; then
    # Check lineage
    CONSUMERS=$(echo "$MANIFEST" | jq -r '.lineage.dataset // [] | length' 2>/dev/null)
    if [ "$CONSUMERS" -ge 1 ] 2>/dev/null; then
        run_test "artifacts: manifest with lineage" "PASS"
    else
        run_test "artifacts: manifest with lineage" "FAIL" "no lineage for dataset artifact"
    fi
else
    run_test "artifacts: manifest with lineage" "FAIL" "expected >= 2 artifacts, got: $MANIFEST"
fi

########################################
# Test group: Checkpoint and resume
########################################
clean_state

# Create a pipeline that will fail at step2 first time
cat > /tmp/test_resume.json << 'EOF'
{
  "name": "resume-pipeline",
  "steps": [
    {"name": "step1", "type": "shell", "command": "echo step1-done >> /tmp/nexus_resume_log.txt"},
    {"name": "step2", "type": "shell", "command": "if [ ! -f /tmp/nexus_resume_flag ]; then exit 1; fi; echo step2-done >> /tmp/nexus_resume_log.txt", "depends_on": ["step1"]}
  ]
}
EOF
rm -f /tmp/nexus_resume_log.txt /tmp/nexus_resume_flag
OUTPUT=$(nexus pipeline run /tmp/test_resume.json 2>&1; true)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id')
OVERALL=$(echo "$OUTPUT" | jq -r '.status' 2>/dev/null)

if [ "$OVERALL" = "failed" ] && [ -n "$RUN_ID" ] && [ "$RUN_ID" != "null" ]; then
    # Check checkpoint exists
    CP_FILE="/tmp/nexus/runs/$RUN_ID/checkpoint.json"
    if [ -f "$CP_FILE" ]; then
        # Now fix the condition and resume
        touch /tmp/nexus_resume_flag
        RESUME_OUTPUT=$(nexus pipeline resume "$RUN_ID" 2>&1)
        RESUME_STATUS=$(echo "$RESUME_OUTPUT" | jq -r '.status' 2>/dev/null)
        if [ "$RESUME_STATUS" = "succeeded" ]; then
            # Verify step1 wasn't re-run (only ran once total)
            STEP1_COUNT=$(grep -c "step1-done" /tmp/nexus_resume_log.txt 2>/dev/null)
            if [ "$STEP1_COUNT" = "1" ]; then
                run_test "resume: skips completed steps" "PASS"
            else
                run_test "resume: skips completed steps" "FAIL" "step1 ran $STEP1_COUNT times"
            fi
        else
            run_test "resume: skips completed steps" "FAIL" "resume status: $RESUME_STATUS"
        fi
    else
        run_test "resume: skips completed steps" "FAIL" "no checkpoint file"
    fi
else
    run_test "resume: skips completed steps" "FAIL" "initial run didn't fail properly: $OVERALL"
fi

########################################
# Test group: Retry
########################################
clean_state

cat > /tmp/test_retry.json << 'EOF'
{
  "name": "retry-pipeline",
  "steps": [
    {
      "name": "flaky",
      "type": "shell",
      "command": "COUNTER_FILE=/tmp/nexus_retry_count; if [ ! -f $COUNTER_FILE ]; then echo 0 > $COUNTER_FILE; fi; COUNT=$(cat $COUNTER_FILE); COUNT=$((COUNT+1)); echo $COUNT > $COUNTER_FILE; if [ $COUNT -lt 3 ]; then exit 1; fi; echo success",
      "retry": {"max_retries": 3, "backoff_base_seconds": 1}
    }
  ]
}
EOF
rm -f /tmp/nexus_retry_count
OUTPUT=$(nexus pipeline run /tmp/test_retry.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    RETRIES=$(echo "$OUTPUT" | jq -r '.steps[0].retries // .steps[0].retry_count // .steps[0].retry // empty' 2>/dev/null)
    if [ "$RETRIES" -ge 1 ] 2>/dev/null; then
        run_test "retry: step succeeds after retries" "PASS"
    else
        run_test "retry: step succeeds after retries" "FAIL" "retries=$RETRIES"
    fi
else
    run_test "retry: step succeeds after retries" "FAIL" "pipeline failed"
fi

########################################
# Test group: Evaluate step
########################################
clean_state

cat > /tmp/test_eval.json << 'EOF'
{
  "name": "eval-pipeline",
  "steps": [
    {"name": "eval", "type": "evaluate", "command": "echo 'f1=0.88'", "outputs": ["eval-metrics"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_eval.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    ART_TYPE=$(echo "$OUTPUT" | jq -r '.steps[0].artifacts[0].type' 2>/dev/null)
    if [ "$ART_TYPE" = "metrics" ]; then
        run_test "eval: evaluate step with metrics artifact" "PASS"
    else
        run_test "eval: evaluate step with metrics artifact" "FAIL" "type=$ART_TYPE"
    fi
else
    run_test "eval: evaluate step with metrics artifact" "FAIL" "pipeline failed"
fi

########################################
# Test group: Pipeline persistence across invocations
########################################
clean_state

cat > /tmp/test_persist.json << 'EOF'
{
  "name": "persist-pipeline",
  "steps": [
    {"name": "work", "type": "shell", "command": "echo persisted"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_persist.json 2>&1)
RUN_ID=$(echo "$OUTPUT" | jq -r '.id')

# Re-query the run by ID to verify persistence
STATUS_OUT=$(nexus pipeline status "$RUN_ID" 2>&1)
if echo "$STATUS_OUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    run_test "persistence: run data persists across invocations" "PASS"
else
    run_test "persistence: run data persists across invocations" "FAIL" "got: $STATUS_OUT"
fi

########################################
# Test group: Input artifact not from dependency
########################################
clean_state

cat > /tmp/test_art_nodep.json << 'EOF'
{
  "name": "art-nodep",
  "steps": [
    {"name": "a", "type": "shell", "command": "echo a", "outputs": ["x"]},
    {"name": "b", "type": "shell", "command": "echo b", "inputs": ["x"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline validate /tmp/test_art_nodep.json 2>&1)
if [ $? -ne 0 ] && echo "$OUTPUT" | grep -qi "depend\|input\|artifact\|transitive"; then
    run_test "validate: input from non-dependency rejected" "PASS"
else
    run_test "validate: input from non-dependency rejected" "FAIL" "expected dependency/artifact error, got: $OUTPUT"
fi

########################################
# Test group: Default parameter values
########################################
clean_state

cat > /tmp/test_default_params.json << 'EOF'
{
  "name": "default-param-pipeline",
  "parameters": {"msg": "default-greeting"},
  "steps": [
    {"name": "greet", "type": "shell", "command": "echo ${msg}"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_default_params.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    STEP_OUT=$(echo "$OUTPUT" | jq -r '.steps[0].output' | tr -d '\n')
    if echo "$STEP_OUT" | grep -q "default-greeting"; then
        run_test "exec: default parameter values used" "PASS"
    else
        run_test "exec: default parameter values used" "FAIL" "output: $STEP_OUT"
    fi
else
    run_test "exec: default parameter values used" "FAIL" "pipeline failed"
fi

########################################
# Test group: != condition operator
########################################
clean_state

cat > /tmp/test_neq_cond.json << 'EOF'
{
  "name": "neq-cond-pipeline",
  "parameters": {"env": "staging"},
  "steps": [
    {"name": "non-prod", "type": "shell", "command": "echo non-prod-ran", "condition": "${env} != production"}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_neq_cond.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    STEP_STATUS=$(echo "$OUTPUT" | jq -r '.steps[0].status')
    if [ "$STEP_STATUS" = "succeeded" ]; then
        run_test "exec: != condition evaluates correctly" "PASS"
    else
        run_test "exec: != condition evaluates correctly" "FAIL" "status: $STEP_STATUS"
    fi
else
    run_test "exec: != condition evaluates correctly" "FAIL" "pipeline failed"
fi

########################################
# Test group: Train step failure marks experiment failed
########################################
clean_state

cat > /tmp/test_train_fail.json << 'EOF'
{
  "name": "train-fail-pipeline",
  "steps": [
    {
      "name": "bad-train",
      "type": "train",
      "command": "exit 1",
      "experiment_config": {
        "name": "failing-experiment",
        "params": {"lr": "0.01"}
      }
    }
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_train_fail.json 2>&1; true)
EXP_ID=$(echo "$OUTPUT" | jq -r '.steps[0].experiment_id' 2>/dev/null)
if [ -n "$EXP_ID" ] && [ "$EXP_ID" != "null" ]; then
    EXP_DETAIL=$(nexus experiment get "$EXP_ID" 2>&1)
    EXP_STATUS=$(echo "$EXP_DETAIL" | jq -r '.status' 2>/dev/null)
    if [ "$EXP_STATUS" = "failed" ]; then
        run_test "train: failed command marks experiment failed" "PASS"
    else
        run_test "train: failed command marks experiment failed" "FAIL" "experiment status: $EXP_STATUS"
    fi
else
    run_test "train: failed command marks experiment failed" "FAIL" "no experiment_id in output"
fi

########################################
# Test group: Artifact path and size fields
########################################
clean_state

cat > /tmp/test_art_fields.json << 'EOF'
{
  "name": "art-fields-pipeline",
  "steps": [
    {"name": "produce", "type": "shell", "command": "echo artifact-data-content", "outputs": ["mydata"]}
  ]
}
EOF
OUTPUT=$(nexus pipeline run /tmp/test_art_fields.json 2>&1)
if echo "$OUTPUT" | jq -e '.status == "succeeded"' > /dev/null 2>&1; then
    ART_PATH=$(echo "$OUTPUT" | jq -r '.steps[0].artifacts[0].path' 2>/dev/null)
    ART_SIZE=$(echo "$OUTPUT" | jq -r '.steps[0].artifacts[0].size' 2>/dev/null)
    ART_PRODUCER=$(echo "$OUTPUT" | jq -r '.steps[0].artifacts[0].producer' 2>/dev/null)
    if [ -n "$ART_PATH" ] && [ "$ART_PATH" != "null" ] && \
       [ "$ART_SIZE" -gt 0 ] 2>/dev/null && \
       [ "$ART_PRODUCER" = "produce" ]; then
        run_test "artifacts: path, size, and producer fields" "PASS"
    else
        run_test "artifacts: path, size, and producer fields" "FAIL" "path=$ART_PATH size=$ART_SIZE producer=$ART_PRODUCER"
    fi
else
    run_test "artifacts: path, size, and producer fields" "FAIL" "pipeline failed"
fi

########################################
# Summary
########################################
echo ""
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="

mkdir -p /logs/verifier
if [ $FAIL -eq 0 ] && [ $TOTAL -gt 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
