#!/bin/bash
set -e

########################################
# Round 7: Retry history tracking
########################################

#---------------------------------------
# 1. Patch pipeline_types.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_types.go').read()

# P1: Add RetryAttempt struct before StepRun
old = 'type StepRun struct {'
new = 'type RetryAttempt struct {\n\tAttempt int    `json:"attempt"`\n\tError   string `json:"error"`\n}\n\ntype StepRun struct {'
assert content.count(old) == 1, f"P1 fail: {content.count(old)}"
content = content.replace(old, new)

# P2: Add RetryHistory field to StepRun (after Retries)
old = '\tRetries      int           `json:"retries"`\n}'
new = '\tRetries      int           `json:"retries"`\n\tRetryHistory []RetryAttempt `json:"retry_history"`\n}'
assert content.count(old) == 1, f"P2 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_types.go', 'w').write(content)
print("pipeline_types.go patched OK")
PYEOF

#---------------------------------------
# 2. Patch pipeline_executor.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_executor.go').read()

# EP1: depFailed path - add empty RetryHistory
old = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"'
new = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"\n\t\t\t\tsr.RetryHistory = []RetryAttempt{}'
assert content.count(old) == 1, f"EP1 fail: {content.count(old)}"
content = content.replace(old, new)

# EP2: skipped path - add empty RetryHistory
old = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped'
new = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped\n\t\t\t\t\tsr.RetryHistory = []RetryAttempt{}'
assert content.count(old) == 1, f"EP2 fail: {content.count(old)}"
content = content.replace(old, new)

# EP3: Modify retry loop to record attempts
old = '\t\t\tvar lastErr error\n\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {\n\t\t\t\tif attempt > 0 {\n\t\t\t\t\tdelay := time.Duration(math.Pow(float64(backoffBase), float64(attempt))) * time.Second\n\t\t\t\t\ttime.Sleep(delay)\n\t\t\t\t\tsr.Retries = attempt\n\t\t\t\t}\n\t\t\t\t// Rebuild effective vars each attempt (in case new captures happened)\n\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\tefAttempt := make(map[string]string)\n\t\t\t\tfor k, v := range params {\n\t\t\t\t\tefAttempt[k] = v\n\t\t\t\t}\n\t\t\t\tfor k, v := range runtimeVars {\n\t\t\t\t\tefAttempt[k] = v\n\t\t\t\t}\n\t\t\t\truntimeVarsMu.Unlock()\n\t\t\t\tlastErr = e.runStepWithEnv(cfg, sr, efAttempt, runDir, artifacts, &artMu)\n\t\t\t\tif lastErr == nil {\n\t\t\t\t\tbreak\n\t\t\t\t}\n\t\t\t}'
new = '\t\t\tvar lastErr error\n\t\t\tvar retryHistory []RetryAttempt\n\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {\n\t\t\t\tif attempt > 0 {\n\t\t\t\t\tdelay := time.Duration(math.Pow(float64(backoffBase), float64(attempt))) * time.Second\n\t\t\t\t\ttime.Sleep(delay)\n\t\t\t\t\tsr.Retries = attempt\n\t\t\t\t}\n\t\t\t\t// Rebuild effective vars each attempt (in case new captures happened)\n\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\tefAttempt := make(map[string]string)\n\t\t\t\tfor k, v := range params {\n\t\t\t\t\tefAttempt[k] = v\n\t\t\t\t}\n\t\t\t\tfor k, v := range runtimeVars {\n\t\t\t\t\tefAttempt[k] = v\n\t\t\t\t}\n\t\t\t\truntimeVarsMu.Unlock()\n\t\t\t\tlastErr = e.runStepWithEnv(cfg, sr, efAttempt, runDir, artifacts, &artMu)\n\t\t\t\tif lastErr == nil {\n\t\t\t\t\tretryHistory = append(retryHistory, RetryAttempt{Attempt: attempt, Error: ""})\n\t\t\t\t\tbreak\n\t\t\t\t}\n\t\t\t\tretryHistory = append(retryHistory, RetryAttempt{Attempt: attempt, Error: lastErr.Error()})\n\t\t\t}\n\t\t\tsr.RetryHistory = retryHistory'
assert content.count(old) == 1, f"EP3 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched OK")
PYEOF

#---------------------------------------
# 3. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 7 solution applied successfully"
