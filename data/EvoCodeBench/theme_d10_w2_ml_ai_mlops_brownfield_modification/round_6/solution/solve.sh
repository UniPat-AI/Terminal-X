#!/bin/bash
set -e

########################################
# Round 6: Pipeline tags, description,
# and history --tag filtering
########################################

#---------------------------------------
# 1. Patch pipeline_types.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_types.go').read()

# P1: Add Description and Tags to PipelineConfig (after Name)
old = '\tName          string              `json:"name"`\n\tParameters    map[string]string   `json:"parameters,omitempty"`'
new = '\tName          string              `json:"name"`\n\tDescription   string              `json:"description,omitempty"`\n\tTags          []string            `json:"tags,omitempty"`\n\tParameters    map[string]string   `json:"parameters,omitempty"`'
assert content.count(old) == 1, f"P1 fail: {content.count(old)}"
content = content.replace(old, new)

# P2: Add Description and Tags to PipelineRun (after PipelineName)
old = '\tPipelineName string            `json:"pipeline_name"`\n\tStatus       PipelineRunStatus `json:"status"`'
new = '\tPipelineName string            `json:"pipeline_name"`\n\tDescription  string            `json:"description,omitempty"`\n\tTags         []string          `json:"tags"`\n\tStatus       PipelineRunStatus `json:"status"`'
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

# EP1: Copy Tags and Description from config to run (after run struct init)
old = '\t\tVariables:    make(map[string]string),\n\t\tWarnings:     []string{},\n\t}'
new = '\t\tVariables:    make(map[string]string),\n\t\tWarnings:     []string{},\n\t}\n\trun.Tags = config.Tags\n\tif run.Tags == nil {\n\t\trun.Tags = []string{}\n\t}\n\trun.Description = config.Description'
assert content.count(old) == 1, f"EP1 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched OK")
PYEOF

#---------------------------------------
# 3. Patch cli_pipeline.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/cli_pipeline.go').read()

# CP1: Add --tag filter parsing alongside --status
old = '\t\tstatusFilter := ""\n\t\tfor i := 2; i < len(args); i++ {\n\t\t\tif args[i] == "--status" && i+1 < len(args) {\n\t\t\t\tstatusFilter = args[i+1]\n\t\t\t\ti++\n\t\t\t}\n\t\t}'
new = '\t\tstatusFilter := ""\n\t\ttagFilter := ""\n\t\tfor i := 2; i < len(args); i++ {\n\t\t\tif args[i] == "--status" && i+1 < len(args) {\n\t\t\t\tstatusFilter = args[i+1]\n\t\t\t\ti++\n\t\t\t} else if args[i] == "--tag" && i+1 < len(args) {\n\t\t\t\ttagFilter = args[i+1]\n\t\t\t\ti++\n\t\t\t}\n\t\t}'
assert content.count(old) == 1, f"CP1 fail: {content.count(old)}"
content = content.replace(old, new)

# CP2: Add Tags and Description to HistoryEntry struct
old = '\t\ttype HistoryEntry struct {\n\t\t\tID              string    `json:"id"`\n\t\t\tStatus          string    `json:"status"`\n\t\t\tStartTime       time.Time `json:"start_time"`\n\t\t\tEndTime         time.Time `json:"end_time,omitempty"`\n\t\t\tDurationSeconds float64   `json:"duration_seconds"`\n\t\t}'
new = '\t\ttype HistoryEntry struct {\n\t\t\tID              string    `json:"id"`\n\t\t\tStatus          string    `json:"status"`\n\t\t\tTags            []string  `json:"tags"`\n\t\t\tDescription     string    `json:"description,omitempty"`\n\t\t\tStartTime       time.Time `json:"start_time"`\n\t\t\tEndTime         time.Time `json:"end_time,omitempty"`\n\t\t\tDurationSeconds float64   `json:"duration_seconds"`\n\t\t}'
assert content.count(old) == 1, f"CP2 fail: {content.count(old)}"
content = content.replace(old, new)

# CP3: Add tag filtering and populate Tags/Description in history entries
old = '\t\t\tif statusFilter != "" && string(r.Status) != statusFilter {\n\t\t\t\tcontinue\n\t\t\t}\n\t\t\tdur := r.EndTime.Sub(r.StartTime).Seconds()\n\t\t\tfiltered = append(filtered, HistoryEntry{\n\t\t\t\tID:              r.ID,\n\t\t\t\tStatus:          string(r.Status),\n\t\t\t\tStartTime:       r.StartTime,\n\t\t\t\tEndTime:         r.EndTime,\n\t\t\t\tDurationSeconds: dur,\n\t\t\t})'
new = '\t\t\tif statusFilter != "" && string(r.Status) != statusFilter {\n\t\t\t\tcontinue\n\t\t\t}\n\t\t\tif tagFilter != "" {\n\t\t\t\thasTag := false\n\t\t\t\tfor _, t := range r.Tags {\n\t\t\t\t\tif t == tagFilter {\n\t\t\t\t\t\thasTag = true\n\t\t\t\t\t\tbreak\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t\tif !hasTag {\n\t\t\t\t\tcontinue\n\t\t\t\t}\n\t\t\t}\n\t\t\ttags := r.Tags\n\t\t\tif tags == nil {\n\t\t\t\ttags = []string{}\n\t\t\t}\n\t\t\tdur := r.EndTime.Sub(r.StartTime).Seconds()\n\t\t\tfiltered = append(filtered, HistoryEntry{\n\t\t\t\tID:              r.ID,\n\t\t\t\tStatus:          string(r.Status),\n\t\t\t\tTags:            tags,\n\t\t\t\tDescription:     r.Description,\n\t\t\t\tStartTime:       r.StartTime,\n\t\t\t\tEndTime:         r.EndTime,\n\t\t\t\tDurationSeconds: dur,\n\t\t\t})'
assert content.count(old) == 1, f"CP3 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/cli_pipeline.go', 'w').write(content)
print("cli_pipeline.go patched OK")
PYEOF

#---------------------------------------
# 4. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 6 solution applied successfully"
