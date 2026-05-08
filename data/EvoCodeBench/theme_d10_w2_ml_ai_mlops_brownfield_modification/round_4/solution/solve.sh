#!/bin/bash
set -e

########################################
# Round 4: Automatic step output and
# duration references
########################################

#---------------------------------------
# 1. Patch pipeline_executor.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_executor.go').read()

# EP1: depFailed path - add output="" and duration="0.00"
old = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"\n\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t\truntimeVarsMu.Unlock()'
new = '\t\t\tif depFailed {\n\t\t\t\tsr.Status = StepStatusFailed\n\t\t\t\tsr.Error = "dependency failed"\n\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t\truntimeVars["steps."+cfg.Name+".output"] = ""\n\t\t\t\truntimeVars["steps."+cfg.Name+".duration"] = "0.00"\n\t\t\t\truntimeVarsMu.Unlock()'
assert content.count(old) == 1, f"EP1 fail: {content.count(old)}"
content = content.replace(old, new)

# EP2: skipped path - add output="" and duration="0.00"
old = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped\n\t\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "skipped"\n\t\t\t\t\truntimeVarsMu.Unlock()'
new = '\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {\n\t\t\t\t\tsr.Status = StepStatusSkipped\n\t\t\t\t\truntimeVarsMu.Lock()\n\t\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "skipped"\n\t\t\t\t\truntimeVars["steps."+cfg.Name+".output"] = ""\n\t\t\t\t\truntimeVars["steps."+cfg.Name+".duration"] = "0.00"\n\t\t\t\t\truntimeVarsMu.Unlock()'
assert content.count(old) == 1, f"EP2 fail: {content.count(old)}"
content = content.replace(old, new)

# EP3: after retry loop - move EndTime before lock, add output/duration
# Include saveCheckpoint context for uniqueness (run vs &run)
old = '\t\t\t// Record step status for ${steps.X.status}\n\t\t\truntimeVarsMu.Lock()\n\t\t\tif sr.Status == StepStatusSucceeded {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "succeeded"\n\t\t\t} else {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t}\n\t\t\truntimeVarsMu.Unlock()\n\t\t\tsr.EndTime = time.Now()\n\n\t\t\tcompMu.Lock()\n\t\t\tcompleted[cfg.Name] = true\n\t\t\tcompMu.Unlock()\n\n\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)\n\t\t}(cfg, sr)\n\t}'
new = '\t\t\tsr.EndTime = time.Now()\n\t\t\t// Record step references\n\t\t\truntimeVarsMu.Lock()\n\t\t\tif sr.Status == StepStatusSucceeded {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "succeeded"\n\t\t\t\truntimeVars["steps."+cfg.Name+".output"] = strings.TrimSpace(sr.Output)\n\t\t\t\truntimeVars["steps."+cfg.Name+".duration"] = fmt.Sprintf("%.2f", sr.EndTime.Sub(sr.StartTime).Seconds())\n\t\t\t} else {\n\t\t\t\truntimeVars["steps."+cfg.Name+".status"] = "failed"\n\t\t\t\truntimeVars["steps."+cfg.Name+".output"] = ""\n\t\t\t\truntimeVars["steps."+cfg.Name+".duration"] = fmt.Sprintf("%.2f", sr.EndTime.Sub(sr.StartTime).Seconds())\n\t\t\t}\n\t\t\truntimeVarsMu.Unlock()\n\n\t\t\tcompMu.Lock()\n\t\t\tcompleted[cfg.Name] = true\n\t\t\tcompMu.Unlock()\n\n\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)\n\t\t}(cfg, sr)\n\t}'
assert content.count(old) == 1, f"EP3 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched OK")
PYEOF

#---------------------------------------
# 2. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 4 solution applied successfully"
