#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 5 Solution — Extension + Correction (11 items)
#
# Applies on top of Round 1+2+3+4 state:
#   Extensions:
#     1. Experiment cloning endpoint
#     2. Model version filtering endpoint
#     3. Model lineage tracking (promotions + demotion tracking)
#     4. Experiment run bulk tagging
#     9. Pipeline step timeout + sleep step type
#    10. Model dependency graph (CRUD + circular detection)
#   Corrections:
#     5. Pipeline validate: empty step name check
#     6. Batch inference: strategy echo in response
#     7. Serving stats: zero-division fix + per-model success_rate
#     8. Pipeline step retry mechanism
#    11. Experiment comparison: single-experiment support
# ===============================================================

python3 << 'PYEOF'
import os

# ============================================================
# 1. EXPERIMENT.GO: Add CloneExperiment + BulkTagRuns methods
#    + Fix CompareExperiments for single-experiment support
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Add CloneExperiment method before MetricHistory
content = content.replace(
    'func (t *Tracker) MetricHistory(',
    '''func (t *Tracker) CloneExperiment(sourceName, newName string) (*Experiment, error) {
	t.mu.Lock()
	defer t.mu.Unlock()

	src, exists := t.experiments[sourceName]
	if !exists {
		return nil, fmt.Errorf("experiment %q not found", sourceName)
	}

	if newName == "" {
		return nil, fmt.Errorf("new_name is required")
	}

	if _, exists := t.experiments[newName]; exists {
		return nil, fmt.Errorf("experiment %q already exists", newName)
	}

	newExp := &Experiment{
		Name:      newName,
		Runs:      make([]*Run, 0, len(src.Runs)),
		CreatedAt: time.Now(),
	}

	for _, run := range src.Runs {
		t.runCounter++
		newParams := make(map[string]float64, len(run.Parameters))
		for k, v := range run.Parameters {
			newParams[k] = v
		}
		newMetrics := make(map[string]float64, len(run.Metrics))
		for k, v := range run.Metrics {
			newMetrics[k] = v
		}
		newTags := make(map[string]string, len(run.Tags))
		for k, v := range run.Tags {
			newTags[k] = v
		}
		newRun := &Run{
			ID:         fmt.Sprintf("run_%d", t.runCounter),
			Parameters: newParams,
			Metrics:    newMetrics,
			Tags:       newTags,
			CreatedAt:  time.Now(),
		}
		newExp.Runs = append(newExp.Runs, newRun)
	}

	t.experiments[newName] = newExp
	if err := t.saveExperiment(newExp); err != nil {
		delete(t.experiments, newName)
		return nil, err
	}
	return newExp, nil
}

func (t *Tracker) BulkTagRuns(experimentName string, runIDs []string, tags map[string]string) (int, []string, error) {
	t.mu.Lock()
	defer t.mu.Unlock()

	exp, exists := t.experiments[experimentName]
	if !exists {
		return 0, nil, fmt.Errorf("experiment %q not found", experimentName)
	}

	runMap := make(map[string]*Run)
	for _, run := range exp.Runs {
		runMap[run.ID] = run
	}

	updated := 0
	var notFound []string
	for _, rid := range runIDs {
		run, ok := runMap[rid]
		if !ok {
			notFound = append(notFound, rid)
			continue
		}
		if run.Tags == nil {
			run.Tags = make(map[string]string)
		}
		for k, v := range tags {
			run.Tags[k] = v
		}
		updated++
	}

	if notFound == nil {
		notFound = []string{}
	}

	t.saveExperiment(exp)
	return updated, notFound, nil
}

func (t *Tracker) MetricHistory('''
)

open('internal/experiment/experiment.go', 'w').write(content)
print("experiment.go updated")

# ============================================================
# 2. REGISTRY.GO: Add ListVersions + Lineage tracking
#                + Model Dependency Graph
# ============================================================
content = open('internal/registry/registry.go').read()

# Add PromotionRecord struct after Annotation struct
content = content.replace(
    '// AddAnnotation adds a key-value annotation to a model version.',
    '''// PromotionRecord tracks a single stage promotion event.
type PromotionRecord struct {
	FromStage string `json:"from_stage"`
	ToStage   string `json:"to_stage"`
	Timestamp string `json:"timestamp"`
}

// AddAnnotation adds a key-value annotation to a model version.'''
)

# Add Lineage field and DemotedBy to Version struct
# After R4, Version has Annotations field. We need to add Lineage and DemotedBy after it.
content = content.replace(
    '''\tAnnotations  map[string]string        `json:"annotations"`
\tCreatedAt    time.Time                `json:"created_at"`
}''',
    '''\tAnnotations  map[string]string        `json:"annotations"`
\tLineage      []*PromotionRecord       `json:"lineage,omitempty"`
\tDemotedBy    int                      `json:"demoted_by,omitempty"`
\tCreatedAt    time.Time                `json:"created_at"`
}'''
)

# Initialize Lineage in CreateVersion (after R4, Annotations is initialized)
content = content.replace(
    '''\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tAnnotations: make(map[string]string),
\t\tCreatedAt:   time.Now(),
\t}''',
    '''\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tAnnotations: make(map[string]string),
\t\tLineage:     make([]*PromotionRecord, 0),
\t\tCreatedAt:   time.Now(),
\t}'''
)

# Add lineage recording in PromoteVersion — record the promotion and demotion
# After R3, the demotion line is: v.Stage = StageStaging
# We need to replace the entire promotion logic block to add lineage tracking
content = content.replace(
    '''\t// If promoting to production, demote current production version
\tif targetStage == StageProduction {
\t\tfor _, v := range model.Versions {
\t\t\tif v.Stage == StageProduction && v.Number != versionNum {
\t\t\t\tv.Stage = StageStaging
\t\t\t}
\t\t}
\t}

\tversion.Stage = targetStage
\tmodel.UpdatedAt = time.Now()

\treturn r.saveModel(model)''',
    '''\t// Record the promotion in lineage
\tnow := time.Now()
\tpromotionRecord := &PromotionRecord{
\t\tFromStage: string(version.Stage),
\t\tToStage:   string(targetStage),
\t\tTimestamp: now.UTC().Format(time.RFC3339),
\t}
\tif version.Lineage == nil {
\t\tversion.Lineage = make([]*PromotionRecord, 0)
\t}
\tversion.Lineage = append(version.Lineage, promotionRecord)

\t// If promoting to production, demote current production version
\tif targetStage == StageProduction {
\t\tfor _, v := range model.Versions {
\t\t\tif v.Stage == StageProduction && v.Number != versionNum {
\t\t\t\t// Record demotion in the demoted version lineage
\t\t\t\tdemotionRecord := &PromotionRecord{
\t\t\t\t\tFromStage: string(v.Stage),
\t\t\t\t\tToStage:   string(StageStaging),
\t\t\t\t\tTimestamp: now.UTC().Format(time.RFC3339),
\t\t\t\t}
\t\t\t\tif v.Lineage == nil {
\t\t\t\t\tv.Lineage = make([]*PromotionRecord, 0)
\t\t\t\t}
\t\t\t\tv.Lineage = append(v.Lineage, demotionRecord)
\t\t\t\tv.DemotedBy = versionNum
\t\t\t\tv.Stage = StageStaging
\t\t\t}
\t\t}
\t}

\tversion.Stage = targetStage
\tmodel.UpdatedAt = now

\treturn r.saveModel(model)'''
)

# Add ListVersions, GetLineage, and Model Dependency methods before the annotationKeyRe
content = content.replace(
    'var annotationKeyRe = regexp.MustCompile',
    '''// ListVersions returns filtered versions of a model, sorted by number descending.
func (r *Registry) ListVersions(modelName string, stage string, metricName string, metricMin float64, hasMetricFilter bool) ([]*Version, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	model, exists := r.models[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	var result []*Version
	for _, v := range model.Versions {
		if stage != "" && string(v.Stage) != stage {
			continue
		}
		if hasMetricFilter {
			val, ok := v.Metrics[metricName]
			if !ok || val < metricMin {
				continue
			}
		}
		result = append(result, v)
	}

	sort.Slice(result, func(i, j int) bool {
		return result[i].Number > result[j].Number
	})

	if result == nil {
		result = []*Version{}
	}
	return result, nil
}

// GetLineage returns the promotion lineage for all versions of a model.
func (r *Registry) GetLineage(modelName string) ([]map[string]interface{}, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	model, exists := r.models[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	// Sort versions by number ascending
	sorted := make([]*Version, len(model.Versions))
	copy(sorted, model.Versions)
	sort.Slice(sorted, func(i, j int) bool {
		return sorted[i].Number < sorted[j].Number
	})

	var result []map[string]interface{}
	for _, v := range sorted {
		entry := map[string]interface{}{
			"version":       v.Number,
			"current_stage": string(v.Stage),
		}
		promotions := v.Lineage
		if promotions == nil {
			promotions = []*PromotionRecord{}
		}
		entry["promotions"] = promotions
		if v.DemotedBy > 0 {
			entry["demoted_by"] = v.DemotedBy
		}
		result = append(result, entry)
	}
	if result == nil {
		result = []map[string]interface{}{}
	}
	return result, nil
}

// AddModelDependency adds dependencies from one model to others.
func (r *Registry) AddModelDependency(modelName string, dependsOn []string) ([]string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()

	if _, exists := r.models[modelName]; !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	for _, dep := range dependsOn {
		if dep == modelName {
			return nil, fmt.Errorf("model cannot depend on itself")
		}
		if _, exists := r.models[dep]; !exists {
			return nil, fmt.Errorf("dependency model %q not found", dep)
		}
	}

	if r.modelDeps == nil {
		r.modelDeps = make(map[string][]string)
	}

	// Build proposed dependency set
	existing := make(map[string]bool)
	for _, d := range r.modelDeps[modelName] {
		existing[d] = true
	}
	for _, dep := range dependsOn {
		existing[dep] = true
	}
	proposed := make([]string, 0, len(existing))
	for d := range existing {
		proposed = append(proposed, d)
	}

	// Check for circular dependency
	oldDeps := r.modelDeps[modelName]
	r.modelDeps[modelName] = proposed
	if r.hasCycle(modelName, make(map[string]bool), make(map[string]bool)) {
		r.modelDeps[modelName] = oldDeps
		return nil, fmt.Errorf("circular dependency detected")
	}

	sort.Strings(r.modelDeps[modelName])
	return r.modelDeps[modelName], nil
}

// GetModelDependencies returns direct and transitive dependencies.
func (r *Registry) GetModelDependencies(modelName string) ([]string, []string, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	if _, exists := r.models[modelName]; !exists {
		return nil, nil, fmt.Errorf("model %q not found", modelName)
	}

	direct := r.modelDeps[modelName]
	if direct == nil {
		direct = []string{}
	}
	sortedDirect := make([]string, len(direct))
	copy(sortedDirect, direct)
	sort.Strings(sortedDirect)

	// BFS for transitive
	visited := make(map[string]bool)
	queue := make([]string, len(direct))
	copy(queue, direct)
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		if visited[cur] {
			continue
		}
		visited[cur] = true
		for _, dep := range r.modelDeps[cur] {
			if !visited[dep] {
				queue = append(queue, dep)
			}
		}
	}

	transitive := make([]string, 0, len(visited))
	for d := range visited {
		transitive = append(transitive, d)
	}
	sort.Strings(transitive)

	return sortedDirect, transitive, nil
}

// RemoveModelDependency removes a specific dependency.
func (r *Registry) RemoveModelDependency(modelName, depName string) error {
	r.mu.Lock()
	defer r.mu.Unlock()

	if _, exists := r.models[modelName]; !exists {
		return fmt.Errorf("model %q not found", modelName)
	}

	deps := r.modelDeps[modelName]
	found := false
	for i, d := range deps {
		if d == depName {
			r.modelDeps[modelName] = append(deps[:i], deps[i+1:]...)
			found = true
			break
		}
	}
	if !found {
		return fmt.Errorf("dependency %q not found for model %q", depName, modelName)
	}
	return nil
}

// hasCycle checks for cycles using DFS.
func (r *Registry) hasCycle(node string, visited, recStack map[string]bool) bool {
	visited[node] = true
	recStack[node] = true
	for _, dep := range r.modelDeps[node] {
		if !visited[dep] {
			if r.hasCycle(dep, visited, recStack) {
				return true
			}
		} else if recStack[dep] {
			return true
		}
	}
	recStack[node] = false
	return false
}

var annotationKeyRe = regexp.MustCompile'''
)

# Add modelDeps field to Registry struct
content = content.replace(
    '''type Registry struct {
\tmu      sync.RWMutex
\tmodels  map[string]*Model
\tdataDir string
}''',
    '''type Registry struct {
\tmu        sync.RWMutex
\tmodels    map[string]*Model
\tmodelDeps map[string][]string
\tdataDir   string
}'''
)

# Initialize modelDeps in NewRegistry
content = content.replace(
    '''\tr := &Registry{
\t\tmodels:  make(map[string]*Model),
\t\tdataDir: dataDir,
\t}''',
    '''\tr := &Registry{
\t\tmodels:    make(map[string]*Model),
\t\tmodelDeps: make(map[string][]string),
\t\tdataDir:   dataDir,
\t}'''
)

open('internal/registry/registry.go', 'w').write(content)
print("registry.go updated")

# ============================================================
# 3. ENGINE.GO: Fix pipeline validate — empty step name check
#              + Add retry mechanism to step execution
#              + Add timeout mechanism + sleep step type
# ============================================================
content = open('internal/pipeline/engine.go').read()

# Add Retry and TimeoutMs fields to Step struct (after R2 it has SetVars/OutputTransform)
content = content.replace(
    '''\tSetVars         map[string]string      `json:"set_vars,omitempty"`
\tOutputTransform string                 `json:"output_transform,omitempty"`
}''',
    '''\tSetVars         map[string]string      `json:"set_vars,omitempty"`
\tOutputTransform string                 `json:"output_transform,omitempty"`
\tRetry           int                    `json:"retry,omitempty"`
\tTimeoutMs       int                    `json:"timeout_ms,omitempty"`
}'''
)

# Add Retries field to StepResult
content = content.replace(
    '''\tError      string                 `json:"error,omitempty"`
\tDurationMs float64                `json:"duration_ms"`
}''',
    '''\tError      string                 `json:"error,omitempty"`
\tRetries    int                    `json:"retries"`
\tDurationMs float64                `json:"duration_ms"`
}'''
)

# Add StepSleep constant
content = content.replace(
    'StepFilter    StepType = "filter"',
    'StepFilter    StepType = "filter"\n\tStepSleep     StepType = "sleep"'
)

# Register sleep step in NewEngine
content = content.replace(
    '\te.stepExecutors[StepFilter] = ExecuteFilter\n\treturn e',
    '\te.stepExecutors[StepFilter] = ExecuteFilter\n\te.stepExecutors[StepSleep] = ExecuteSleep\n\treturn e'
)

# Replace the executor call section to add retry + timeout logic
# After R3 skip condition, the code does:
#   output, err := executor(resolvedConfig, input)
# We wrap this in a retry+timeout loop
content = content.replace(
    '''\t\toutput, err := executor(resolvedConfig, input)
\t\tduration := float64(time.Since(stepStart).Microseconds()) / 1000.0''',
    '''\t\tvar output map[string]interface{}
\t\tvar err error
\t\tretryCount := 0
\t\tmaxRetries := step.Retry

\t\tif step.TimeoutMs > 0 {
\t\t\t// Execute with timeout wrapping all retries
\t\t\ttimeoutDur := time.Duration(step.TimeoutMs) * time.Millisecond
\t\t\tdone := make(chan bool, 1)
\t\t\tvar finalOutput map[string]interface{}
\t\t\tvar finalErr error
\t\t\tfinalRetries := 0

\t\t\tgo func() {
\t\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {
\t\t\t\t\tfinalOutput, finalErr = executor(resolvedConfig, input)
\t\t\t\t\tif finalErr == nil {
\t\t\t\t\t\tbreak
\t\t\t\t\t}
\t\t\t\t\tif attempt < maxRetries {
\t\t\t\t\t\tfinalRetries++
\t\t\t\t\t} else {
\t\t\t\t\t\tfinalRetries = attempt
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tdone <- true
\t\t\t}()

\t\t\tselect {
\t\t\tcase <-done:
\t\t\t\toutput = finalOutput
\t\t\t\terr = finalErr
\t\t\t\tretryCount = finalRetries
\t\t\tcase <-time.After(timeoutDur):
\t\t\t\tsr := &StepResult{
\t\t\t\t\tStepName:   step.Name,
\t\t\t\t\tStepType:   step.Type,
\t\t\t\t\tStatus:     "timed_out",
\t\t\t\t\tError:      fmt.Sprintf("step timed out after %dms", step.TimeoutMs),
\t\t\t\t\tDurationMs: float64(time.Since(stepStart).Microseconds()) / 1000.0,
\t\t\t\t}
\t\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\t\tresult.Status = "failed"
\t\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\t\treturn result, nil
\t\t\t}
\t\t} else {
\t\t\t// No timeout — regular retry loop
\t\t\tfor attempt := 0; attempt <= maxRetries; attempt++ {
\t\t\t\toutput, err = executor(resolvedConfig, input)
\t\t\t\tif err == nil {
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t\tif attempt < maxRetries {
\t\t\t\t\tretryCount++
\t\t\t\t} else {
\t\t\t\t\tretryCount = attempt
\t\t\t\t}
\t\t\t}
\t\t}
\t\tduration := float64(time.Since(stepStart).Microseconds()) / 1000.0'''
)

# Add retries to the failure StepResult (where err != nil)
content = content.replace(
    '''\t\tif err != nil {
\t\t\tsr.Status = "failed"
\t\t\tsr.Error = err.Error()
\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\tresult.Status = "failed"
\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\treturn result, nil
\t\t}''',
    '''\t\tif err != nil {
\t\t\tsr.Status = "failed"
\t\t\tsr.Error = err.Error()
\t\t\tif retryCount > 0 {
\t\t\t\tsr.Retries = retryCount
\t\t\t}
\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\tresult.Status = "failed"
\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\treturn result, nil
\t\t}'''
)

# Add retries to success path — before the output transform
content = content.replace(
    '''\t\t// Apply output transform
\t\toutput = applyOutputTransform(output, step.OutputTransform, resolvedConfig)''',
    '''\t\t// Record retries if any
\t\tif retryCount > 0 {
\t\t\tsr.Retries = retryCount
\t\t}

\t\t// Apply output transform
\t\toutput = applyOutputTransform(output, step.OutputTransform, resolvedConfig)'''
)

# Add empty name check at the beginning of Validate method, before duplicate check
content = content.replace(
    '''\t// Check for duplicate step names
\tnameCount := make(map[string]int)
\tfor _, s := range p.Steps {
\t\tnameCount[s.Name]++
\t}''',
    '''\t// Check for empty step names
\tfor i, s := range p.Steps {
\t\tif s.Name == "" {
\t\t\terrors = append(errors, fmt.Sprintf("step at index %d has empty name", i))
\t\t}
\t}

\t// Check for duplicate step names
\tnameCount := make(map[string]int)
\tfor _, s := range p.Steps {
\t\tnameCount[s.Name]++
\t}'''
)

open('internal/pipeline/engine.go', 'w').write(content)
print("engine.go updated")

# ============================================================
# 3b. STEPS.GO: Add ExecuteSleep function
# ============================================================
content = open('internal/pipeline/steps.go').read()

# Add ExecuteSleep at the end
content += '''

// ExecuteSleep pauses execution for the configured duration.
func ExecuteSleep(config, input map[string]interface{}) (map[string]interface{}, error) {
	durationRaw, ok := config["duration_ms"]
	if !ok {
		return nil, fmt.Errorf("sleep step requires duration_ms config")
	}
	durationMs, ok := durationRaw.(float64)
	if !ok {
		return nil, fmt.Errorf("sleep step duration_ms must be a number")
	}

	time.Sleep(time.Duration(durationMs) * time.Millisecond)

	data := input["data"]
	if data == nil {
		data = []interface{}{}
	}
	return map[string]interface{}{
		"data": data,
	}, nil
}
'''

# Add time import if not present
if '"time"' not in content:
    content = content.replace(
        'import (\n\t"fmt"',
        'import (\n\t"fmt"\n\t"time"'
    )

open('internal/pipeline/steps.go', 'w').write(content)
print("steps.go updated")

# ============================================================
# 4. SERVING.GO: Fix zero-division + add success_rate
# ============================================================
content = open('internal/serving/serving.go').read()

# Fix RecordSuccess: guard against division by zero (already safe since it checks ss.Successful > 0)
# Fix RecordFailure: nothing to change there (no avg_latency update on failure)

# Fix GetStats to include success_rate and guard avg_latency_ms
content = content.replace(
    '''// GetStats returns a snapshot of current statistics.
func (ss *ServingStats) GetStats() map[string]interface{} {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tmodels := make(map[string]interface{})
\tfor name, ms := range ss.Models {
\t\tmodels[name] = map[string]interface{}{
\t\t\t"requests":       ms.Requests,
\t\t\t"successful":     ms.Successful,
\t\t\t"failed":         ms.Failed,
\t\t\t"avg_latency_ms": ms.AvgLatencyMs,
\t\t}
\t}
\treturn map[string]interface{}{
\t\t"total_requests": ss.TotalRequests,
\t\t"successful":     ss.Successful,
\t\t"failed":         ss.Failed,
\t\t"avg_latency_ms": ss.AvgLatencyMs,
\t\t"models":         models,
\t}
}''',
    '''// GetStats returns a snapshot of current statistics.
func (ss *ServingStats) GetStats() map[string]interface{} {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tmodels := make(map[string]interface{})
\tfor name, ms := range ss.Models {
\t\tavgLat := 0.0
\t\tif ms.Successful > 0 {
\t\t\tavgLat = ms.TotalLatency / float64(ms.Successful)
\t\t}
\t\tsuccessRate := 0.0
\t\tif ms.Requests > 0 {
\t\t\tsuccessRate = float64(ms.Successful) / float64(ms.Requests)
\t\t}
\t\tmodels[name] = map[string]interface{}{
\t\t\t"requests":       ms.Requests,
\t\t\t"successful":     ms.Successful,
\t\t\t"failed":         ms.Failed,
\t\t\t"avg_latency_ms": avgLat,
\t\t\t"success_rate":   successRate,
\t\t}
\t}
\tglobalAvgLat := 0.0
\tif ss.Successful > 0 {
\t\tglobalAvgLat = ss.TotalLatency / float64(ss.Successful)
\t}
\treturn map[string]interface{}{
\t\t"total_requests": ss.TotalRequests,
\t\t"successful":     ss.Successful,
\t\t"failed":         ss.Failed,
\t\t"avg_latency_ms": globalAvgLat,
\t\t"models":         models,
\t}
}'''
)

open('internal/serving/serving.go', 'w').write(content)
print("serving.go updated")

# ============================================================
# 5. HANDLERS.GO: Add clone handler, version filter handler,
#    lineage handler, bulk-tag handler,
#    fix batch strategy echo,
#    + dependency graph handlers
#    + fix single experiment comparison
# ============================================================
content = open('internal/api/handlers.go').read()

# Fix batch inference: add strategy to response
content = content.replace(
    '''\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"results":          results,
\t\t"total_latency_ms": totalLatency,
\t\t"summary":          summary,
\t})
}

// --- Experiment Run Deletion Handler ---''',
    '''\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"results":          results,
\t\t"total_latency_ms": totalLatency,
\t\t"summary":          summary,
\t\t"strategy":         req.Strategy,
\t})
}

// --- Experiment Run Deletion Handler ---'''
)

# Fix CompareExperiments to handle single experiment
# Replace the check for at least 2 experiments
content = content.replace(
    '''\tnames := strings.Split(experimentsStr, ",")
\tfor i := range names {
\t\tnames[i] = strings.TrimSpace(names[i])
\t}
\tif len(names) < 2 {
\t\twriteError(w, http.StatusBadRequest, "at least 2 experiment names are required")
\t\treturn
\t}''',
    '''\tnames := strings.Split(experimentsStr, ",")
\tfor i := range names {
\t\tnames[i] = strings.TrimSpace(names[i])
\t}
\tif len(names) < 1 || (len(names) == 1 && names[0] == "") {
\t\twriteError(w, http.StatusBadRequest, "experiments query parameter is required")
\t\treturn
\t}'''
)

# Add new handlers before the Helpers section
new_handlers = """
// --- Experiment Clone Handler ---

func (h *Handlers) CloneExperiment(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tvar req struct {
\t\tNewName string `json:"new_name"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif req.NewName == "" {
\t\twriteError(w, http.StatusBadRequest, "new_name is required")
\t\treturn
\t}

\tcloned, err := h.Experiment.CloneExperiment(name, req.NewName)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\tif strings.Contains(errMsg, "already exists") {
\t\t\twriteError(w, http.StatusConflict, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusCreated, cloned)
}

// --- Model Version Filter Handler ---

func (h *Handlers) ListVersions(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tstage := r.URL.Query().Get("stage")
\tminMetricStr := r.URL.Query().Get("min_metric")

\tvar metricName string
\tvar metricMin float64
\thasMetricFilter := false

\tif minMetricStr != "" {
\t\tparts := strings.SplitN(minMetricStr, ":", 2)
\t\tif len(parts) != 2 {
\t\t\twriteError(w, http.StatusBadRequest, "min_metric must be in format name:value")
\t\t\treturn
\t\t}
\t\tmetricName = parts[0]
\t\tval, err := strconv.ParseFloat(parts[1], 64)
\t\tif err != nil {
\t\t\twriteError(w, http.StatusBadRequest, "min_metric value must be a number")
\t\t\treturn
\t\t}
\t\tmetricMin = val
\t\thasMetricFilter = true
\t}

\tversions, err := h.Registry.ListVersions(modelName, stage, metricName, metricMin, hasMetricFilter)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":    modelName,
\t\t"versions": versions,
\t\t"count":    len(versions),
\t})
}

// --- Model Lineage Handler ---

func (h *Handlers) GetLineage(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tlineage, err := h.Registry.GetLineage(modelName)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":    modelName,
\t\t"versions": lineage,
\t})
}

// --- Experiment Run Bulk Tag Handler ---

func (h *Handlers) BulkTagRuns(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\tvar req struct {
\t\tRunIDs []string          `json:"run_ids"`
\t\tTags   map[string]string `json:"tags"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif len(req.RunIDs) == 0 {
\t\twriteError(w, http.StatusBadRequest, "run_ids is required and must not be empty")
\t\treturn
\t}
\tif len(req.Tags) == 0 {
\t\twriteError(w, http.StatusBadRequest, "tags is required and must not be empty")
\t\treturn
\t}

\tupdated, notFound, err := h.Experiment.BulkTagRuns(expName, req.RunIDs, req.Tags)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"updated":      updated,
\t\t"not_found":    notFound,
\t\t"tags_applied": req.Tags,
\t})
}

// --- Model Dependency Graph Handlers ---

func (h *Handlers) AddModelDependencies(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tvar req struct {
\t\tDependsOn []string `json:"depends_on"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}

\tdeps, err := h.Registry.AddModelDependency(modelName, req.DependsOn)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") && !strings.Contains(errMsg, "dependency") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":        modelName,
\t\t"dependencies": deps,
\t})
}

func (h *Handlers) GetModelDependencies(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tdirect, transitive, err := h.Registry.GetModelDependencies(modelName)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":      modelName,
\t\t"direct":     direct,
\t\t"transitive": transitive,
\t})
}

func (h *Handlers) RemoveModelDependency(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tdepName := r.PathValue("dep")
\tif err := h.Registry.RemoveModelDependency(modelName, depName); err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)
print("handlers.go updated")

# ============================================================
# 6. ROUTER.GO: Add new routes
# ============================================================
content = open('internal/api/router.go').read()

# Add experiment clone route after run search
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/experiments/{name}/runs/search", h.SearchRuns)',
    '\tmux.HandleFunc("POST /api/v1/experiments/{name}/runs/search", h.SearchRuns)\n\tmux.HandleFunc("POST /api/v1/experiments/{name}/clone", h.CloneExperiment)\n\tmux.HandleFunc("POST /api/v1/experiments/{name}/runs/bulk-tag", h.BulkTagRuns)'
)

# Add version filter route and lineage route and dependency routes
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)',
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions", h.ListVersions)\n\tmux.HandleFunc("GET /api/v1/models/{name}/lineage", h.GetLineage)\n\tmux.HandleFunc("POST /api/v1/models/{name}/dependencies", h.AddModelDependencies)\n\tmux.HandleFunc("GET /api/v1/models/{name}/dependencies", h.GetModelDependencies)\n\tmux.HandleFunc("DELETE /api/v1/models/{name}/dependencies/{dep}", h.RemoveModelDependency)\n\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)'
)

open('internal/api/router.go', 'w').write(content)
print("router.go updated")

print("All Round 5 modifications applied successfully.")
PYEOF

# -------------------------------------------------------
# Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All Round 5 changes applied successfully."
