#!/bin/bash
set -e

########################################
# Round 3: allow_failure, step status references,
# succeeded_with_warnings
########################################

#---------------------------------------
# 1. Patch pipeline_types.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_types.go').read()

# Add AllowFailure to StepConfig (after Env field)
old = '\tEnv              map[string]string   `json:"env,omitempty"`\n}'
new = '\tEnv              map[string]string   `json:"env,omitempty"`\n\tAllowFailure     bool                `json:"allow_failure,omitempty"`\n}'
assert content.count(old) == 1, f"P1 StepConfig match fail: {content.count(old)}"
content = content.replace(old, new)

# Add Warnings to PipelineRun (after Variables field)
old = '\tVariables    map[string]string `json:"variables,omitempty"`\n}'
new = '\tVariables    map[string]string `json:"variables,omitempty"`\n\tWarnings     []string          `json:"warnings"`\n}'
assert content.count(old) == 1, f"P2 PipelineRun match fail: {content.count(old)}"
content = content.replace(old, new)

# Add RunStatusSucceededWithWarnings constant
old = '\tRunStatusFailed    PipelineRunStatus = "failed"\n)'
new = '\tRunStatusFailed    PipelineRunStatus = "failed"\n\tRunStatusSucceededWithWarnings PipelineRunStatus = "succeeded_with_warnings"\n)'
assert content.count(old) == 1, f"P3 RunStatus match fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_types.go', 'w').write(content)
print("pipeline_types.go patched OK")
PYEOF

#---------------------------------------
# 2. Patch pipeline_executor.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_executor.go').read()

# EP1: Init Warnings in Execute()
old = '\t\tVariables:    make(map[string]string),\n\t}'
new = '\t\tVariables:    make(map[string]string),\n\t\tWarnings:     []string{},\n\t}'
assert content.count(old) == 1, f"EP1 fail: {content.count(old)}"
content = content.replace(old, new)

# EP2: Filter steps. prefix from Variables merge
old = '\tfor k, v := range runtimeVars {\n\t\trun.Variables[k] = v\n\t}'
new = '\tfor k, v := range runtimeVars {\n\t\tif !strings.HasPrefix(k, "steps.") {\n\t\t\trun.Variables[k] = v\n\t\t}\n\t}'
assert content.count(old) == 1, f"EP2 fail: {content.count(old)}"
content = content.replace(old, new)

# EP3: anyFailed skip allow_failure deps
old = '\t\t\t\t\tif stepMap[dep].Status == StepStatusFailed {\n\t\t\t\t\t\tanyFailed = true\n\t\t\t\t\t}'
new = '\t\t\t\t\tif stepMap[dep].Status == StepStatusFailed && !stepConfigMap[dep].AllowFailure {\n\t\t\t\t\t\tanyFailed = true\n\t\t\t\t\t}'
assert content.count(old) == 1, f"EP3 fail: {content.count(old)}"
content = content.replace(old, new)

# EP4: depFailed skip allow_failure deps
old = '\t\t\t\tif stepMap[dep].Status == StepStatusFailed {\n\t\t\t\t\tdepFailed = true\n\t\t\t\t\tbreak'
new = '\t\t\t\tif stepMap[dep].Status == StepStatusFailed && !stepConfigMap[dep].AllowFailure {\n\t\t\t\t\tdepFailed = true\n\t\t\t\t\tbreak'
assert content.count(old) == 1, f"EP4 fail: {content.count(old)}"
content = content.replace(old, new)

# EP5: Record step status after depFailed
old = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"\n\t\t\t\tcompMu.Lock()\n\t\t\t\tcompleted[cfg.Name] = true\n\t\t\t\tcompMu.Unlock()\n\t\t\t\treturn\n\t\t\t}'
new = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"\n\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t\truntimeVarsMu.Unlock()\n\t\t\t\tcompMu.Lock()\n\t\t\t\tcompleted[cfg.Name] = true\n\t\t\t\tcompMu.Unlock()\n\t\t\t\treturn\n\t\t\t}'
assert content.count(old) == 1, f"EP5 fail: {content.count(old)}"
content = content.replace(old, new)

# EP6: Record step status after skip
old = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped\n\t\t\t\t\tcompMu.Lock()\n\t\t\t\t\tcompleted[cfg.Name] = true\n\t\t\t\t\tcompMu.Unlock()'
new = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped\n\t\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "skipped"\n\t\t\t\t\truntimeVarsMu.Unlock()\n\t\t\t\t\tcompMu.Lock()\n\t\t\t\t\tcompleted[cfg.Name] = true\n\t\t\t\t\tcompMu.Unlock()'
assert content.count(old) == 1, f"EP6 fail: {content.count(old)}"
content = content.replace(old, new)

# EP7: Record step status after retry loop (before sr.EndTime)
# Include saveCheckpoint(run, ...) to uniquely match executeStepsWithCapture (not ResumeRun which uses &run)
old = '\t\t\tsr.EndTime = time.Now()\n\n\t\t\tcompMu.Lock()\n\t\t\tcompleted[cfg.Name] = true\n\t\t\tcompMu.Unlock()\n\n\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)\n\t\t}(cfg, sr)\n\t}'
new = '\t\t\t// Record step status for ${steps.X.status}\n\t\t\truntimeVarsMu.Lock()\n\t\t\tif sr.Status == StepStatusSucceeded {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "succeeded"\n\t\t\t} else {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t}\n\t\t\truntimeVarsMu.Unlock()\n\t\t\tsr.EndTime = time.Now()\n\n\t\t\tcompMu.Lock()\n\t\t\tcompleted[cfg.Name] = true\n\t\t\tcompMu.Unlock()\n\n\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)\n\t\t}(cfg, sr)\n\t}'
assert content.count(old) == 1, f"EP7 fail: {content.count(old)}"
content = content.replace(old, new)

# EP8: Final status with allow_failure / warnings
old = '''\twg.Wait()

\tallOK := true
\tfor _, sr := range run.Steps {
\t\tif sr.Status == StepStatusFailed {
\t\t\tallOK = false
\t\t\tbreak
\t\t}
\t}
\tif allOK {
\t\trun.Status = RunStatusSucceeded
\t} else {
\t\trun.Status = RunStatusFailed
\t}
\trun.EndTime = time.Now()
}'''

new = '''\twg.Wait()

\tallOK := true
\thasWarnings := false
\tvar warnSteps []string
\tfor _, sr := range run.Steps {
\t\tif sr.Status == StepStatusFailed {
\t\t\tif stepConfigMap[sr.Name].AllowFailure {
\t\t\t\thasWarnings = true
\t\t\t\twarnSteps = append(warnSteps, sr.Name)
\t\t\t} else {
\t\t\t\tallOK = false
\t\t\t}
\t\t}
\t}
\tif warnSteps == nil {
\t\twarnSteps = []string{}
\t}
\trun.Warnings = warnSteps
\tif allOK && hasWarnings {
\t\trun.Status = RunStatusSucceededWithWarnings
\t} else if allOK {
\t\trun.Status = RunStatusSucceeded
\t} else {
\t\trun.Status = RunStatusFailed
\t}
\trun.EndTime = time.Now()
}'''

assert content.count(old) == 1, f"EP8 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched OK")
PYEOF

#---------------------------------------
# 3. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 3 solution applied successfully"
