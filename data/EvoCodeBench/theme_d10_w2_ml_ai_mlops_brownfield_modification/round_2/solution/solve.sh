#!/bin/bash
set -e

########################################
# Round 2: Step output capture, runtime variables,
# pipeline graph, history, step env, NEXUS_PARAM_ vars,
# dry-run mode, variable defaults
########################################

#---------------------------------------
# 1. Patch pipeline_types.go
#    - Add CaptureOutput (json.RawMessage) and Env fields to StepConfig
#    - Add Variables field to PipelineRun
#    - Add "encoding/json" import for json.RawMessage
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_types.go').read()

# Add "encoding/json" import
content = content.replace(
    'import (\n\t"time"\n)',
    'import (\n\t"encoding/json"\n\t"time"\n)'
)

# Add CaptureOutput and Env to StepConfig
# Insert after DatasetRef field
content = content.replace(
    '\tDatasetRef       string              `json:"dataset_ref,omitempty"`\n}',
    '\tDatasetRef       string              `json:"dataset_ref,omitempty"`\n'
    '\tCaptureOutput    json.RawMessage     `json:"capture_output,omitempty"`\n'
    '\tEnv              map[string]string   `json:"env,omitempty"`\n'
    '}'
)

# Add Variables field to PipelineRun
# Insert after ConfigPath field
content = content.replace(
    '\tConfigPath   string            `json:"config_path"`\n}',
    '\tConfigPath   string            `json:"config_path"`\n'
    '\tVariables    map[string]string `json:"variables,omitempty"`\n'
    '}'
)

open('/app/pipeline_types.go', 'w').write(content)
print("pipeline_types.go patched")
PYEOF

#---------------------------------------
# 2. Patch pipeline_executor.go
#    - Enhanced substituteParams with ${var:-default} syntax
#    - parseCaptureOutput helper for string/object forms
#    - Track runtime variables (captured outputs)
#    - Variable substitution: captured vars override params
#    - Detect unresolved ${...} after substitution -> fail
#    - Set NEXUS_PARAM_ env vars and step env vars
#    - Capture stdout when capture_output is set
#    - Populate Variables on PipelineRun
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_executor.go').read()

# Add "regexp" to imports if not present
if '"regexp"' not in content:
    content = content.replace(
        '"os/exec"',
        '"os/exec"\n\t"regexp"'
    )

# ================================================================
# Replace substituteParams to handle ${var:-default} syntax
# ================================================================

old_substitute = '''func substituteParams(s string, params map[string]string) string {
\tresult := s
\tfor k, v := range params {
\t\tresult = strings.ReplaceAll(result, "${"+k+"}", v)
\t}
\treturn result
}'''

new_substitute = '''func substituteParams(s string, params map[string]string) string {
\t// First handle ${var:-default} patterns
\tdefaultRe := regexp.MustCompile(`\\$\\{([^}:]+):-([^}]*)\\}`)
\tresult := defaultRe.ReplaceAllStringFunc(s, func(match string) string {
\t\tparts := defaultRe.FindStringSubmatch(match)
\t\tif len(parts) == 3 {
\t\t\tvarName := parts[1]
\t\t\tdefaultVal := parts[2]
\t\t\tif v, ok := params[varName]; ok {
\t\t\t\treturn v
\t\t\t}
\t\t\treturn defaultVal
\t\t}
\t\treturn match
\t})
\t// Then handle remaining ${var} patterns
\tfor k, v := range params {
\t\tresult = strings.ReplaceAll(result, "${"+k+"}", v)
\t}
\treturn result
}

func hasUnresolvedVars(s string) (bool, string) {
\t// Match ${...} but NOT ${var:-...} which should have been resolved already
\tunresolved := regexp.MustCompile(`\\$\\{([^}:]+)\\}`)
\tif m := unresolved.FindString(s); m != "" {
\t\treturn true, m
\t}
\treturn false, ""
}

func parseCaptureOutput(raw json.RawMessage) (name string, regex string, ok bool) {
\tif len(raw) == 0 {
\t\treturn "", "", false
\t}
\tvar s string
\tif json.Unmarshal(raw, &s) == nil && s != "" {
\t\treturn s, "", true
\t}
\tvar obj struct {
\t\tName  string `json:"name"`
\t\tRegex string `json:"regex"`
\t}
\tif json.Unmarshal(raw, &obj) == nil && obj.Name != "" {
\t\treturn obj.Name, obj.Regex, true
\t}
\treturn "", "", false
}'''

content = content.replace(old_substitute, new_substitute)

# ================================================================
# Replace the Execute method to add runtime variables tracking
# ================================================================

old_execute = '''func (e *Executor) Execute(configPath string, config *PipelineConfig, params map[string]string, maxParallel int) (*PipelineRun, error) {
\tif err := ValidateDAG(config); err != nil {
\t\treturn nil, fmt.Errorf("validation failed: %w", err)
\t}

\tmerged := make(map[string]string)
\tfor k, v := range config.Parameters {
\t\tmerged[k] = v
\t}
\tfor k, v := range params {
\t\tmerged[k] = v
\t}

\tif maxParallel <= 0 {
\t\tmaxParallel = config.MaxParallel
\t}
\tif maxParallel <= 0 {
\t\tmaxParallel = 4
\t}

\trun := &PipelineRun{
\t\tID:           fmt.Sprintf("run-%d", time.Now().UnixNano()),
\t\tPipelineName: config.Name,
\t\tStatus:       RunStatusRunning,
\t\tParameters:   merged,
\t\tMaxParallel:  maxParallel,
\t\tSteps:        make([]*StepRun, len(config.Steps)),
\t\tStartTime:    time.Now(),
\t\tConfigPath:   configPath,
\t}

\tstepMap := make(map[string]*StepRun)
\tstepConfigMap := make(map[string]StepConfig)
\tfor i, step := range config.Steps {
\t\tsr := &StepRun{Name: step.Name, Type: step.Type, Status: StepStatusPending}
\t\trun.Steps[i] = sr
\t\tstepMap[step.Name] = sr
\t\tstepConfigMap[step.Name] = step
\t}

\trunDir := filepath.Join(e.dataDir, run.ID)
\tos.MkdirAll(runDir, 0755)

\te.executeSteps(run, config, stepMap, stepConfigMap, merged, runDir)

\te.saveRun(run, runDir)
\te.saveManifest(run, runDir, stepConfigMap)
\te.pipelineStore.SaveRun(run)

\treturn run, nil
}'''

new_execute = '''func (e *Executor) Execute(configPath string, config *PipelineConfig, params map[string]string, maxParallel int) (*PipelineRun, error) {
\tif err := ValidateDAG(config); err != nil {
\t\treturn nil, fmt.Errorf("validation failed: %w", err)
\t}

\tmerged := make(map[string]string)
\tfor k, v := range config.Parameters {
\t\tmerged[k] = v
\t}
\tfor k, v := range params {
\t\tmerged[k] = v
\t}

\tif maxParallel <= 0 {
\t\tmaxParallel = config.MaxParallel
\t}
\tif maxParallel <= 0 {
\t\tmaxParallel = 4
\t}

\trun := &PipelineRun{
\t\tID:           fmt.Sprintf("run-%d", time.Now().UnixNano()),
\t\tPipelineName: config.Name,
\t\tStatus:       RunStatusRunning,
\t\tParameters:   merged,
\t\tMaxParallel:  maxParallel,
\t\tSteps:        make([]*StepRun, len(config.Steps)),
\t\tStartTime:    time.Now(),
\t\tConfigPath:   configPath,
\t\tVariables:    make(map[string]string),
\t}

\t// Initialize variables with parameters
\tfor k, v := range merged {
\t\trun.Variables[k] = v
\t}

\tstepMap := make(map[string]*StepRun)
\tstepConfigMap := make(map[string]StepConfig)
\tfor i, step := range config.Steps {
\t\tsr := &StepRun{Name: step.Name, Type: step.Type, Status: StepStatusPending}
\t\trun.Steps[i] = sr
\t\tstepMap[step.Name] = sr
\t\tstepConfigMap[step.Name] = step
\t}

\trunDir := filepath.Join(e.dataDir, run.ID)
\tos.MkdirAll(runDir, 0755)

\t// Runtime variables: captured outputs override params
\truntimeVars := make(map[string]string)
\tvar runtimeVarsMu sync.Mutex

\te.executeStepsWithCapture(run, config, stepMap, stepConfigMap, merged, runDir, runtimeVars, &runtimeVarsMu)

\t// Merge runtime captured variables into run.Variables (captures override params)
\tfor k, v := range runtimeVars {
\t\trun.Variables[k] = v
\t}

\te.saveRun(run, runDir)
\te.saveManifest(run, runDir, stepConfigMap)
\te.pipelineStore.SaveRun(run)

\treturn run, nil
}'''

content = content.replace(old_execute, new_execute)

# ================================================================
# Replace executeSteps with a wrapper + executeStepsWithCapture
# ================================================================

old_executeSteps = '''func (e *Executor) executeSteps(run *PipelineRun, config *PipelineConfig, stepMap map[string]*StepRun, stepConfigMap map[string]StepConfig, params map[string]string, runDir string) {
\tdag, _ := BuildDAG(config)
\torder, _ := topoSort(dag)

\tartifacts := make(map[string]*Artifact)
\tvar artMu sync.Mutex

\tvar resourceMu sync.Mutex
\tavailCPU, availMem := 0, 0
\tif config.ResourceLimit != nil {
\t\tavailCPU = config.ResourceLimit.CPU
\t\tavailMem = config.ResourceLimit.MemoryMB
\t}

\tcompleted := make(map[string]bool)
\tvar compMu sync.Mutex
\tvar wg sync.WaitGroup
\tsem := make(chan struct{}, run.MaxParallel)

\tfor _, stepName := range order {
\t\tcfg := stepConfigMap[stepName]
\t\tsr := stepMap[stepName]

\t\twg.Add(1)
\t\tgo func(cfg StepConfig, sr *StepRun) {
\t\t\tdefer wg.Done()

\t\t\t// Wait for dependencies
\t\t\tfor {
\t\t\t\tallDone := true
\t\t\t\tanyFailed := false
\t\t\t\tcompMu.Lock()
\t\t\t\tfor _, dep := range cfg.DependsOn {
\t\t\t\t\tif !completed[dep] {
\t\t\t\t\t\tallDone = false
\t\t\t\t\t}
\t\t\t\t\tif stepMap[dep].Status == StepStatusFailed {
\t\t\t\t\t\tanyFailed = true
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tcompMu.Unlock()
\t\t\t\tif allDone || anyFailed {
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t\ttime.Sleep(50 * time.Millisecond)
\t\t\t}

\t\t\t// Check dependency failures
\t\t\tcompMu.Lock()
\t\t\tdepFailed := false
\t\t\tfor _, dep := range cfg.DependsOn {
\t\t\t\tif stepMap[dep].Status == StepStatusFailed {
\t\t\t\t\tdepFailed = true
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t}
\t\t\tcompMu.Unlock()

\t\t\tif depFailed {
\t\t\t\tsr.Status = StepStatusFailed
\t\t\t\tsr.Error = "dependency failed"
\t\t\t\tcompMu.Lock()
\t\t\t\tcompleted[cfg.Name] = true
\t\t\t\tcompMu.Unlock()
\t\t\t\treturn
\t\t\t}

\t\t\t// Evaluate condition
\t\t\tif cfg.Condition != "" {
\t\t\t\tif !evaluateCondition(cfg.Condition, params) {
\t\t\t\t\tsr.Status = StepStatusSkipped
\t\t\t\t\tcompMu.Lock()
\t\t\t\t\tcompleted[cfg.Name] = true
\t\t\t\t\tcompMu.Unlock()
\t\t\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)
\t\t\t\t\treturn
\t\t\t\t}
\t\t\t}

\t\t\t// Acquire resources
\t\t\tif config.ResourceLimit != nil && cfg.Resources != nil {
\t\t\t\tfor {
\t\t\t\t\tresourceMu.Lock()
\t\t\t\t\tif availCPU >= cfg.Resources.CPU && availMem >= cfg.Resources.MemoryMB {
\t\t\t\t\t\tavailCPU -= cfg.Resources.CPU
\t\t\t\t\t\tavailMem -= cfg.Resources.MemoryMB
\t\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t\t\tbreak
\t\t\t\t\t}
\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t\ttime.Sleep(50 * time.Millisecond)
\t\t\t\t}
\t\t\t\tdefer func() {
\t\t\t\t\tresourceMu.Lock()
\t\t\t\t\tavailCPU += cfg.Resources.CPU
\t\t\t\t\tavailMem += cfg.Resources.MemoryMB
\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t}()
\t\t\t}

\t\t\tsem <- struct{}{}
\t\t\tdefer func() { <-sem }()

\t\t\tsr.Status = StepStatusRunning
\t\t\tsr.StartTime = time.Now()

\t\t\tmaxRetries := 0
\t\t\tbackoffBase := 2
\t\t\tif cfg.Retry != nil {
\t\t\t\tmaxRetries = cfg.Retry.MaxRetries
\t\t\t\tbackoffBase = cfg.Retry.BackoffBaseSeconds
\t\t\t\tif backoffBase <= 0 {
\t\t\t\t\tbackoffBase = 2
\t\t\t\t}
\t\t\t}

\t\t\tvar lastErr error
\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {
\t\t\t\tif attempt > 0 {
\t\t\t\t\tdelay := time.Duration(math.Pow(float64(backoffBase), float64(attempt))) * time.Second
\t\t\t\t\ttime.Sleep(delay)
\t\t\t\t\tsr.Retries = attempt
\t\t\t\t}
\t\t\t\tlastErr = e.runStep(cfg, sr, params, runDir, artifacts, &artMu)
\t\t\t\tif lastErr == nil {
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t}

\t\t\tif lastErr != nil {
\t\t\t\tsr.Status = StepStatusFailed
\t\t\t\tsr.Error = lastErr.Error()
\t\t\t} else {
\t\t\t\tsr.Status = StepStatusSucceeded
\t\t\t}
\t\t\tsr.EndTime = time.Now()

\t\t\tcompMu.Lock()
\t\t\tcompleted[cfg.Name] = true
\t\t\tcompMu.Unlock()

\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)
\t\t}(cfg, sr)
\t}

\twg.Wait()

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

new_executeSteps = '''func (e *Executor) executeSteps(run *PipelineRun, config *PipelineConfig, stepMap map[string]*StepRun, stepConfigMap map[string]StepConfig, params map[string]string, runDir string) {
\truntimeVars := make(map[string]string)
\tvar runtimeVarsMu sync.Mutex
\te.executeStepsWithCapture(run, config, stepMap, stepConfigMap, params, runDir, runtimeVars, &runtimeVarsMu)
}

func (e *Executor) executeStepsWithCapture(run *PipelineRun, config *PipelineConfig, stepMap map[string]*StepRun, stepConfigMap map[string]StepConfig, params map[string]string, runDir string, runtimeVars map[string]string, runtimeVarsMu *sync.Mutex) {
\tdag, _ := BuildDAG(config)
\torder, _ := topoSort(dag)

\tartifacts := make(map[string]*Artifact)
\tvar artMu sync.Mutex

\tvar resourceMu sync.Mutex
\tavailCPU, availMem := 0, 0
\tif config.ResourceLimit != nil {
\t\tavailCPU = config.ResourceLimit.CPU
\t\tavailMem = config.ResourceLimit.MemoryMB
\t}

\tcompleted := make(map[string]bool)
\tvar compMu sync.Mutex
\tvar wg sync.WaitGroup
\tsem := make(chan struct{}, run.MaxParallel)

\tfor _, stepName := range order {
\t\tcfg := stepConfigMap[stepName]
\t\tsr := stepMap[stepName]

\t\twg.Add(1)
\t\tgo func(cfg StepConfig, sr *StepRun) {
\t\t\tdefer wg.Done()

\t\t\t// Wait for dependencies
\t\t\tfor {
\t\t\t\tallDone := true
\t\t\t\tanyFailed := false
\t\t\t\tcompMu.Lock()
\t\t\t\tfor _, dep := range cfg.DependsOn {
\t\t\t\t\tif !completed[dep] {
\t\t\t\t\t\tallDone = false
\t\t\t\t\t}
\t\t\t\t\tif stepMap[dep].Status == StepStatusFailed {
\t\t\t\t\t\tanyFailed = true
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tcompMu.Unlock()
\t\t\t\tif allDone || anyFailed {
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t\ttime.Sleep(50 * time.Millisecond)
\t\t\t}

\t\t\t// Check dependency failures
\t\t\tcompMu.Lock()
\t\t\tdepFailed := false
\t\t\tfor _, dep := range cfg.DependsOn {
\t\t\t\tif stepMap[dep].Status == StepStatusFailed {
\t\t\t\t\tdepFailed = true
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t}
\t\t\tcompMu.Unlock()

\t\t\tif depFailed {
\t\t\t\tsr.Status = StepStatusFailed
\t\t\t\tsr.Error = "dependency failed"
\t\t\t\tcompMu.Lock()
\t\t\t\tcompleted[cfg.Name] = true
\t\t\t\tcompMu.Unlock()
\t\t\t\treturn
\t\t\t}

\t\t\t// Build effective variables: params + captured (captured wins)
\t\t\truntimeVarsMu.Lock()
\t\t\teffective := make(map[string]string)
\t\t\tfor k, v := range params {
\t\t\t\teffective[k] = v
\t\t\t}
\t\t\tfor k, v := range runtimeVars {
\t\t\t\teffective[k] = v
\t\t\t}
\t\t\truntimeVarsMu.Unlock()

\t\t\t// Evaluate condition with effective vars
\t\t\tif cfg.Condition != "" {
\t\t\t\tif !evaluateCondition(cfg.Condition, effective) {
\t\t\t\t\tsr.Status = StepStatusSkipped
\t\t\t\t\tcompMu.Lock()
\t\t\t\t\tcompleted[cfg.Name] = true
\t\t\t\t\tcompMu.Unlock()
\t\t\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)
\t\t\t\t\treturn
\t\t\t\t}
\t\t\t}

\t\t\t// Acquire resources
\t\t\tif config.ResourceLimit != nil && cfg.Resources != nil {
\t\t\t\tfor {
\t\t\t\t\tresourceMu.Lock()
\t\t\t\t\tif availCPU >= cfg.Resources.CPU && availMem >= cfg.Resources.MemoryMB {
\t\t\t\t\t\tavailCPU -= cfg.Resources.CPU
\t\t\t\t\t\tavailMem -= cfg.Resources.MemoryMB
\t\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t\t\tbreak
\t\t\t\t\t}
\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t\ttime.Sleep(50 * time.Millisecond)
\t\t\t\t}
\t\t\t\tdefer func() {
\t\t\t\t\tresourceMu.Lock()
\t\t\t\t\tavailCPU += cfg.Resources.CPU
\t\t\t\t\tavailMem += cfg.Resources.MemoryMB
\t\t\t\t\tresourceMu.Unlock()
\t\t\t\t}()
\t\t\t}

\t\t\tsem <- struct{}{}
\t\t\tdefer func() { <-sem }()

\t\t\tsr.Status = StepStatusRunning
\t\t\tsr.StartTime = time.Now()

\t\t\tmaxRetries := 0
\t\t\tbackoffBase := 2
\t\t\tif cfg.Retry != nil {
\t\t\t\tmaxRetries = cfg.Retry.MaxRetries
\t\t\t\tbackoffBase = cfg.Retry.BackoffBaseSeconds
\t\t\t\tif backoffBase <= 0 {
\t\t\t\t\tbackoffBase = 2
\t\t\t\t}
\t\t\t}

\t\t\tvar lastErr error
\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {
\t\t\t\tif attempt > 0 {
\t\t\t\t\tdelay := time.Duration(math.Pow(float64(backoffBase), float64(attempt))) * time.Second
\t\t\t\t\ttime.Sleep(delay)
\t\t\t\t\tsr.Retries = attempt
\t\t\t\t}
\t\t\t\t// Rebuild effective vars each attempt (in case new captures happened)
\t\t\t\truntimeVarsMu.Lock()
\t\t\t\tefAttempt := make(map[string]string)
\t\t\t\tfor k, v := range params {
\t\t\t\t\tefAttempt[k] = v
\t\t\t\t}
\t\t\t\tfor k, v := range runtimeVars {
\t\t\t\t\tefAttempt[k] = v
\t\t\t\t}
\t\t\t\truntimeVarsMu.Unlock()
\t\t\t\tlastErr = e.runStepWithEnv(cfg, sr, efAttempt, runDir, artifacts, &artMu)
\t\t\t\tif lastErr == nil {
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t}

\t\t\tif lastErr != nil {
\t\t\t\tsr.Status = StepStatusFailed
\t\t\t\tsr.Error = lastErr.Error()
\t\t\t} else {
\t\t\t\tsr.Status = StepStatusSucceeded
\t\t\t\t// Capture output if configured
\t\t\t\tcapName, capRegex, capOk := parseCaptureOutput(cfg.CaptureOutput)
\t\t\t\tif capOk {
\t\t\t\t\tstdout := strings.TrimSpace(sr.Output)
\t\t\t\t\tif capRegex != "" {
\t\t\t\t\t\tre, reErr := regexp.Compile(capRegex)
\t\t\t\t\t\tif reErr == nil {
\t\t\t\t\t\t\tmatches := re.FindStringSubmatch(stdout)
\t\t\t\t\t\t\tif len(matches) > 1 {
\t\t\t\t\t\t\t\truntimeVarsMu.Lock()
\t\t\t\t\t\t\t\truntimeVars[capName] = matches[1]
\t\t\t\t\t\t\t\truntimeVarsMu.Unlock()
\t\t\t\t\t\t\t}
\t\t\t\t\t\t\t// If no match, variable is NOT set
\t\t\t\t\t\t}
\t\t\t\t\t} else {
\t\t\t\t\t\truntimeVarsMu.Lock()
\t\t\t\t\t\truntimeVars[capName] = stdout
\t\t\t\t\t\truntimeVarsMu.Unlock()
\t\t\t\t\t}
\t\t\t\t}
\t\t\t}
\t\t\tsr.EndTime = time.Now()

\t\t\tcompMu.Lock()
\t\t\tcompleted[cfg.Name] = true
\t\t\tcompMu.Unlock()

\t\t\te.saveCheckpoint(run, runDir, artifacts, &artMu)
\t\t}(cfg, sr)
\t}

\twg.Wait()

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

content = content.replace(old_executeSteps, new_executeSteps)

# ================================================================
# Add runStepWithEnv and runShellStepWithEnv before runStep
# ================================================================

runStepWithEnv = '''func (e *Executor) runStepWithEnv(cfg StepConfig, sr *StepRun, effective map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
\tswitch cfg.Type {
\tcase "shell":
\t\treturn e.runShellStepWithEnv(cfg, sr, effective, runDir, artifacts, mu)
\tcase "train":
\t\treturn e.runTrainStep(cfg, sr, effective, runDir, artifacts, mu)
\tcase "evaluate":
\t\treturn e.runEvalStep(cfg, sr, effective, runDir, artifacts, mu)
\tdefault:
\t\treturn fmt.Errorf("unknown step type: %s", cfg.Type)
\t}
}

func (e *Executor) runShellStepWithEnv(cfg StepConfig, sr *StepRun, effective map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
\tcmd := substituteParams(cfg.Command, effective)

\t// Check for unresolved ${...} tokens (but not ${var:-default} which are already handled)
\tif found, match := hasUnresolvedVars(cmd); found {
\t\treturn fmt.Errorf("unresolved variable in command: %s", match)
\t}

\tvar ctx context.Context
\tvar cancel context.CancelFunc
\tif cfg.TimeoutSeconds > 0 {
\t\tctx, cancel = context.WithTimeout(context.Background(), time.Duration(cfg.TimeoutSeconds)*time.Second)
\t} else {
\t\tctx, cancel = context.WithCancel(context.Background())
\t}
\tdefer cancel()

\tcommand := exec.CommandContext(ctx, "sh", "-c", cmd)
\tcommand.Dir = "/app"

\t// Build environment: inherit current env, add NEXUS_PARAM_ vars, add step env
\tcommand.Env = os.Environ()
\tfor k, v := range effective {
\t\tcommand.Env = append(command.Env, fmt.Sprintf("NEXUS_PARAM_%s=%s", k, v))
\t}
\tif cfg.Env != nil {
\t\tfor k, v := range cfg.Env {
\t\t\tresolved := substituteParams(v, effective)
\t\t\tcommand.Env = append(command.Env, fmt.Sprintf("%s=%s", k, resolved))
\t\t}
\t}

\toutput, err := command.CombinedOutput()
\tsr.Output = string(output)

\tif err != nil {
\t\tif ctx.Err() == context.DeadlineExceeded {
\t\t\treturn fmt.Errorf("step timed out after %d seconds", cfg.TimeoutSeconds)
\t\t}
\t\tsr.ExitCode = 1
\t\tif exitErr, ok := err.(*exec.ExitError); ok {
\t\t\tsr.ExitCode = exitErr.ExitCode()
\t\t}
\t\treturn fmt.Errorf("command failed (exit %d): %s", sr.ExitCode, strings.TrimSpace(string(output)))
\t}

\tmu.Lock()
\tfor _, outName := range cfg.Outputs {
\t\tartPath := filepath.Join(runDir, "artifacts", cfg.Name, outName)
\t\tos.MkdirAll(filepath.Dir(artPath), 0755)
\t\tos.WriteFile(artPath, output, 0644)
\t\tart := &Artifact{Name: outName, Type: "data", Producer: cfg.Name, Path: artPath, Size: int64(len(output))}
\t\tartifacts[outName] = art
\t\tsr.Artifacts = append(sr.Artifacts, art)
\t}
\tmu.Unlock()
\treturn nil
}

'''

content = content.replace(
    'func (e *Executor) runStep(',
    runStepWithEnv + 'func (e *Executor) runStep('
)

# ================================================================
# Patch runTrainStep: add unresolved check and env vars
# ================================================================

old_train_cmd_block = '''\tif cfg.Command != "" {
\t\tcmd := substituteParams(cfg.Command, params)
\t\tcommand := exec.Command("sh", "-c", cmd)
\t\tcommand.Dir = "/app"
\t\toutput, err := command.CombinedOutput()
\t\tsr.Output = string(output)

\t\tif err != nil {
\t\t\te.tracker.Complete(exp.ID, ExperimentStatusFailed)
\t\t\treturn fmt.Errorf("training command failed: %w", err)
\t\t}'''

new_train_cmd_block = '''\tif cfg.Command != "" {
\t\tcmd := substituteParams(cfg.Command, params)
\t\tif found, match := hasUnresolvedVars(cmd); found {
\t\t\te.tracker.Complete(exp.ID, ExperimentStatusFailed)
\t\t\treturn fmt.Errorf("unresolved variable in command: %s", match)
\t\t}
\t\tcommand := exec.Command("sh", "-c", cmd)
\t\tcommand.Dir = "/app"
\t\tcommand.Env = os.Environ()
\t\tfor k, v := range params {
\t\t\tcommand.Env = append(command.Env, fmt.Sprintf("NEXUS_PARAM_%s=%s", k, v))
\t\t}
\t\tif cfg.Env != nil {
\t\t\tfor k, v := range cfg.Env {
\t\t\t\tresolved := substituteParams(v, params)
\t\t\t\tcommand.Env = append(command.Env, fmt.Sprintf("%s=%s", k, resolved))
\t\t\t}
\t\t}
\t\toutput, err := command.CombinedOutput()
\t\tsr.Output = string(output)

\t\tif err != nil {
\t\t\te.tracker.Complete(exp.ID, ExperimentStatusFailed)
\t\t\treturn fmt.Errorf("training command failed: %w", err)
\t\t}'''

content = content.replace(old_train_cmd_block, new_train_cmd_block)

# ================================================================
# Patch runEvalStep: add unresolved check and env vars
# ================================================================

old_eval_cmd_block = '''\tif cfg.Command != "" {
\t\tcmd := substituteParams(cfg.Command, params)
\t\tcommand := exec.Command("sh", "-c", cmd)
\t\tcommand.Dir = "/app"
\t\toutput, err := command.CombinedOutput()
\t\tsr.Output = string(output)
\t\tif err != nil {
\t\t\treturn fmt.Errorf("evaluation command failed: %w", err)
\t\t}
\t}'''

new_eval_cmd_block = '''\tif cfg.Command != "" {
\t\tcmd := substituteParams(cfg.Command, params)
\t\tif found, match := hasUnresolvedVars(cmd); found {
\t\t\treturn fmt.Errorf("unresolved variable in command: %s", match)
\t\t}
\t\tcommand := exec.Command("sh", "-c", cmd)
\t\tcommand.Dir = "/app"
\t\tcommand.Env = os.Environ()
\t\tfor k, v := range params {
\t\t\tcommand.Env = append(command.Env, fmt.Sprintf("NEXUS_PARAM_%s=%s", k, v))
\t\t}
\t\tif cfg.Env != nil {
\t\t\tfor k, v := range cfg.Env {
\t\t\t\tresolved := substituteParams(v, params)
\t\t\t\tcommand.Env = append(command.Env, fmt.Sprintf("%s=%s", k, resolved))
\t\t\t}
\t\t}
\t\toutput, err := command.CombinedOutput()
\t\tsr.Output = string(output)
\t\tif err != nil {
\t\t\treturn fmt.Errorf("evaluation command failed: %w", err)
\t\t}
\t}'''

content = content.replace(old_eval_cmd_block, new_eval_cmd_block)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched")
PYEOF

#---------------------------------------
# 3. Patch cli_pipeline.go
#    - Add --dry-run flag handling in "run" subcommand
#    - Add "graph" subcommand with levels
#    - Add "history" subcommand with duration and --status filter
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/cli_pipeline.go').read()

# Add "sort" and "time" to imports
if '"sort"' not in content:
    content = content.replace(
        '"encoding/json"',
        '"encoding/json"\n\t"sort"'
    )
if '"time"' not in content:
    content = content.replace(
        '"encoding/json"',
        '"encoding/json"\n\t"time"'
    )

# ================================================================
# Patch the "run" subcommand to support --dry-run
# ================================================================

old_run_case = '''\tcase "run":
\t\tif len(args) < 2 {
\t\t\tfmt.Fprintln(os.Stderr, "config file path required")
\t\t\tos.Exit(1)
\t\t}
\t\tconfigPath, _ := filepath.Abs(args[1])
\t\tconfig, err := loadPipelineConfig(configPath)
\t\tif err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Error loading config: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}

\t\tparams := make(map[string]string)
\t\tmaxParallel := 0
\t\tfor i := 2; i < len(args); i++ {
\t\t\tif args[i] == "--param" && i+1 < len(args) {
\t\t\t\tkv := strings.SplitN(args[i+1], "=", 2)
\t\t\t\tif len(kv) == 2 {
\t\t\t\t\tparams[kv[0]] = kv[1]
\t\t\t\t}
\t\t\t\ti++
\t\t\t} else if args[i] == "--max-parallel" && i+1 < len(args) {
\t\t\t\tfmt.Sscanf(args[i+1], "%d", &maxParallel)
\t\t\t\ti++
\t\t\t}
\t\t}

\t\trun, err := executor.Execute(configPath, config, params, maxParallel)
\t\tif err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Error: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}
\t\tprintJSON(run)
\t\tif run.Status == RunStatusFailed {
\t\t\tos.Exit(1)
\t\t}'''

new_run_case = '''\tcase "run":
\t\tif len(args) < 2 {
\t\t\tfmt.Fprintln(os.Stderr, "config file path required")
\t\t\tos.Exit(1)
\t\t}

\t\tparams := make(map[string]string)
\t\tmaxParallel := 0
\t\tdryRun := false
\t\tvar configArg string
\t\tfor i := 1; i < len(args); i++ {
\t\t\tif args[i] == "--param" && i+1 < len(args) {
\t\t\t\tkv := strings.SplitN(args[i+1], "=", 2)
\t\t\t\tif len(kv) == 2 {
\t\t\t\t\tparams[kv[0]] = kv[1]
\t\t\t\t}
\t\t\t\ti++
\t\t\t} else if args[i] == "--max-parallel" && i+1 < len(args) {
\t\t\t\tfmt.Sscanf(args[i+1], "%d", &maxParallel)
\t\t\t\ti++
\t\t\t} else if args[i] == "--dry-run" {
\t\t\t\tdryRun = true
\t\t\t} else if configArg == "" {
\t\t\t\tconfigArg = args[i]
\t\t\t}
\t\t}
\t\tif configArg == "" {
\t\t\tfmt.Fprintln(os.Stderr, "config file path required")
\t\t\tos.Exit(1)
\t\t}
\t\tconfigPath, _ := filepath.Abs(configArg)
\t\tconfig, err := loadPipelineConfig(configPath)
\t\tif err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Error loading config: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}

\t\tif dryRun {
\t\t\tif err := ValidateDAG(config); err != nil {
\t\t\t\tfmt.Fprintf(os.Stderr, "Validation failed: %v\\n", err)
\t\t\t\tos.Exit(1)
\t\t\t}
\t\t\t// Merge params
\t\t\tmerged := make(map[string]string)
\t\t\tfor k, v := range config.Parameters {
\t\t\t\tmerged[k] = v
\t\t\t}
\t\t\tfor k, v := range params {
\t\t\t\tmerged[k] = v
\t\t\t}
\t\t\t// Build topo order
\t\t\tdag, _ := BuildDAG(config)
\t\t\torder, _ := topoSort(dag)
\t\t\t// Determine skipped steps
\t\t\tskipped := make(map[string]bool)
\t\t\tfor _, stepName := range order {
\t\t\t\tfor _, step := range config.Steps {
\t\t\t\t\tif step.Name == stepName && step.Condition != "" {
\t\t\t\t\t\tif !evaluateCondition(step.Condition, merged) {
\t\t\t\t\t\t\tskipped[stepName] = true
\t\t\t\t\t\t}
\t\t\t\t\t}
\t\t\t\t}
\t\t\t}
\t\t\ttype DryRunStep struct {
\t\t\t\tName            string   `json:"name"`
\t\t\t\tType            string   `json:"type"`
\t\t\t\tResolvedCommand string   `json:"resolved_command"`
\t\t\t\tStatus          string   `json:"status"`
\t\t\t\tDependsOn       []string `json:"depends_on"`
\t\t\t}
\t\t\ttype DryRunOutput struct {
\t\t\t\tSteps []DryRunStep `json:"steps"`
\t\t\t}
\t\t\tvar steps []DryRunStep
\t\t\tfor _, stepName := range order {
\t\t\t\tvar step StepConfig
\t\t\t\tfor _, s := range config.Steps {
\t\t\t\t\tif s.Name == stepName {
\t\t\t\t\t\tstep = s
\t\t\t\t\t\tbreak
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tstatus := "ready"
\t\t\t\tif skipped[stepName] {
\t\t\t\t\tstatus = "skipped"
\t\t\t\t}
\t\t\t\tresolved := substituteParams(step.Command, merged)
\t\t\t\tdeps := step.DependsOn
\t\t\t\tif deps == nil {
\t\t\t\t\tdeps = []string{}
\t\t\t\t}
\t\t\t\tsteps = append(steps, DryRunStep{
\t\t\t\t\tName:            step.Name,
\t\t\t\t\tType:            step.Type,
\t\t\t\t\tResolvedCommand: resolved,
\t\t\t\t\tStatus:          status,
\t\t\t\t\tDependsOn:       deps,
\t\t\t\t})
\t\t\t}
\t\t\tif steps == nil {
\t\t\t\tsteps = []DryRunStep{}
\t\t\t}
\t\t\tprintJSON(DryRunOutput{Steps: steps})
\t\t\tos.Exit(0)
\t\t}

\t\trun, err := executor.Execute(configPath, config, params, maxParallel)
\t\tif err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Error: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}
\t\tprintJSON(run)
\t\tif run.Status == RunStatusFailed {
\t\t\tos.Exit(1)
\t\t}'''

content = content.replace(old_run_case, new_run_case)

# ================================================================
# Add graph and history cases before the default case
# ================================================================

old_default = '''\tdefault:
\t\tfmt.Fprintf(os.Stderr, "Unknown pipeline subcommand: %s\\n", args[0])
\t\tos.Exit(1)'''

new_cases = '''\tcase "graph":
\t\tif len(args) < 2 {
\t\t\tfmt.Fprintln(os.Stderr, "config file path required")
\t\t\tos.Exit(1)
\t\t}
\t\tconfig, err := loadPipelineConfig(args[1])
\t\tif err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Error loading config: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}
\t\tif err := ValidateDAG(config); err != nil {
\t\t\tfmt.Fprintf(os.Stderr, "Validation failed: %v\\n", err)
\t\t\tos.Exit(1)
\t\t}
\t\ttype GraphNode struct {
\t\t\tName string `json:"name"`
\t\t\tType string `json:"type"`
\t\t}
\t\ttype GraphEdge struct {
\t\t\tFrom string `json:"from"`
\t\t\tTo   string `json:"to"`
\t\t}
\t\ttype GraphOutput struct {
\t\t\tNodes  []GraphNode   `json:"nodes"`
\t\t\tEdges  []GraphEdge   `json:"edges"`
\t\t\tLevels [][]string    `json:"levels"`
\t\t}
\t\tvar nodes []GraphNode
\t\tvar edges []GraphEdge
\t\tfor _, step := range config.Steps {
\t\t\tnodes = append(nodes, GraphNode{Name: step.Name, Type: step.Type})
\t\t\tfor _, dep := range step.DependsOn {
\t\t\t\tedges = append(edges, GraphEdge{From: dep, To: step.Name})
\t\t\t}
\t\t}
\t\tif nodes == nil {
\t\t\tnodes = []GraphNode{}
\t\t}
\t\tif edges == nil {
\t\t\tedges = []GraphEdge{}
\t\t}
\t\t// Compute levels
\t\tdepth := make(map[string]int)
\t\tfor _, step := range config.Steps {
\t\t\tif len(step.DependsOn) == 0 {
\t\t\t\tdepth[step.Name] = 0
\t\t\t}
\t\t}
\t\tchanged := true
\t\tfor changed {
\t\t\tchanged = false
\t\t\tfor _, step := range config.Steps {
\t\t\t\tif _, ok := depth[step.Name]; ok {
\t\t\t\t\tcontinue
\t\t\t\t}
\t\t\t\tallReady := true
\t\t\t\tmaxD := 0
\t\t\t\tfor _, dep := range step.DependsOn {
\t\t\t\t\tif d, ok := depth[dep]; ok {
\t\t\t\t\t\tif d+1 > maxD {
\t\t\t\t\t\t\tmaxD = d + 1
\t\t\t\t\t\t}
\t\t\t\t\t} else {
\t\t\t\t\t\tallReady = false
\t\t\t\t\t\tbreak
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tif allReady {
\t\t\t\t\tdepth[step.Name] = maxD
\t\t\t\t\tchanged = true
\t\t\t\t}
\t\t\t}
\t\t}
\t\tmaxLevel := 0
\t\tfor _, d := range depth {
\t\t\tif d > maxLevel {
\t\t\t\tmaxLevel = d
\t\t\t}
\t\t}
\t\tlevels := make([][]string, maxLevel+1)
\t\tfor i := range levels {
\t\t\tlevels[i] = []string{}
\t\t}
\t\tfor _, step := range config.Steps {
\t\t\td := depth[step.Name]
\t\t\tlevels[d] = append(levels[d], step.Name)
\t\t}
\t\tgraphOut := GraphOutput{Nodes: nodes, Edges: edges, Levels: levels}
\t\tprintJSON(graphOut)

\tcase "history":
\t\tif len(args) < 2 {
\t\t\tfmt.Fprintln(os.Stderr, "pipeline name required")
\t\t\tos.Exit(1)
\t\t}
\t\tpipelineName := args[1]
\t\tstatusFilter := ""
\t\tfor i := 2; i < len(args); i++ {
\t\t\tif args[i] == "--status" && i+1 < len(args) {
\t\t\t\tstatusFilter = args[i+1]
\t\t\t\ti++
\t\t\t}
\t\t}
\t\tallRuns := ps.ListRuns()
\t\ttype HistoryEntry struct {
\t\t\tID              string    `json:"id"`
\t\t\tStatus          string    `json:"status"`
\t\t\tStartTime       time.Time `json:"start_time"`
\t\t\tEndTime         time.Time `json:"end_time,omitempty"`
\t\t\tDurationSeconds float64   `json:"duration_seconds"`
\t\t}
\t\tvar filtered []HistoryEntry
\t\tfor _, r := range allRuns {
\t\t\tif r.PipelineName != pipelineName {
\t\t\t\tcontinue
\t\t\t}
\t\t\tif statusFilter != "" && string(r.Status) != statusFilter {
\t\t\t\tcontinue
\t\t\t}
\t\t\tdur := r.EndTime.Sub(r.StartTime).Seconds()
\t\t\tfiltered = append(filtered, HistoryEntry{
\t\t\t\tID:              r.ID,
\t\t\t\tStatus:          string(r.Status),
\t\t\t\tStartTime:       r.StartTime,
\t\t\t\tEndTime:         r.EndTime,
\t\t\t\tDurationSeconds: dur,
\t\t\t})
\t\t}
\t\t// Sort by start time descending
\t\tsort.Slice(filtered, func(i, j int) bool {
\t\t\treturn filtered[i].StartTime.After(filtered[j].StartTime)
\t\t})
\t\tif filtered == nil {
\t\t\tfiltered = []HistoryEntry{}
\t\t}
\t\tprintJSON(filtered)

\tdefault:
\t\tfmt.Fprintf(os.Stderr, "Unknown pipeline subcommand: %s\\n", args[0])
\t\tos.Exit(1)'''

content = content.replace(old_default, new_cases)

open('/app/cli_pipeline.go', 'w').write(content)
print("cli_pipeline.go patched")
PYEOF

#---------------------------------------
# 4. Rebuild the binary
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 2 solution applied successfully"
