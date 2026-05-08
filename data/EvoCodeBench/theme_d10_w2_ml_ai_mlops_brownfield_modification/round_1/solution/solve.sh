#!/bin/bash
set -e

########################################
# Round 1: Add pipeline orchestration engine to nexus
########################################

# 1. Create pipeline types
cat > /app/pipeline_types.go << 'GOEOF'
package main

import (
	"time"
)

type PipelineConfig struct {
	Name          string              `json:"name"`
	Parameters    map[string]string   `json:"parameters,omitempty"`
	MaxParallel   int                 `json:"max_parallel,omitempty"`
	ResourceLimit *ResourceConstraint `json:"resource_limit,omitempty"`
	Steps         []StepConfig        `json:"steps"`
}

type StepConfig struct {
	Name             string              `json:"name"`
	Type             string              `json:"type"`
	Command          string              `json:"command,omitempty"`
	DependsOn        []string            `json:"depends_on,omitempty"`
	Inputs           []string            `json:"inputs,omitempty"`
	Outputs          []string            `json:"outputs,omitempty"`
	Resources        *ResourceConstraint `json:"resources,omitempty"`
	TimeoutSeconds   int                 `json:"timeout_seconds,omitempty"`
	Retry            *RetryPolicy        `json:"retry,omitempty"`
	Condition        string              `json:"condition,omitempty"`
	ExperimentConfig *ExpStepConfig      `json:"experiment_config,omitempty"`
	DatasetRef       string              `json:"dataset_ref,omitempty"`
}

type ResourceConstraint struct {
	CPU      int `json:"cpu"`
	MemoryMB int `json:"memory_mb"`
}

type RetryPolicy struct {
	MaxRetries         int `json:"max_retries"`
	BackoffBaseSeconds int `json:"backoff_base_seconds"`
}

type ExpStepConfig struct {
	Name    string            `json:"name"`
	Params  map[string]string `json:"params,omitempty"`
	Metrics []string          `json:"metrics,omitempty"`
}

type PipelineRunStatus string

const (
	RunStatusPending   PipelineRunStatus = "pending"
	RunStatusRunning   PipelineRunStatus = "running"
	RunStatusSucceeded PipelineRunStatus = "succeeded"
	RunStatusFailed    PipelineRunStatus = "failed"
)

type StepRunStatus string

const (
	StepStatusPending   StepRunStatus = "pending"
	StepStatusRunning   StepRunStatus = "running"
	StepStatusSucceeded StepRunStatus = "succeeded"
	StepStatusFailed    StepRunStatus = "failed"
	StepStatusSkipped   StepRunStatus = "skipped"
)

type PipelineRun struct {
	ID           string            `json:"id"`
	PipelineName string            `json:"pipeline_name"`
	Status       PipelineRunStatus `json:"status"`
	Parameters   map[string]string `json:"parameters,omitempty"`
	MaxParallel  int               `json:"max_parallel"`
	Steps        []*StepRun        `json:"steps"`
	StartTime    time.Time         `json:"start_time"`
	EndTime      time.Time         `json:"end_time,omitempty"`
	ConfigPath   string            `json:"config_path"`
}

type StepRun struct {
	Name         string        `json:"name"`
	Type         string        `json:"type"`
	Status       StepRunStatus `json:"status"`
	StartTime    time.Time     `json:"start_time,omitempty"`
	EndTime      time.Time     `json:"end_time,omitempty"`
	Output       string        `json:"output,omitempty"`
	Error        string        `json:"error,omitempty"`
	ExitCode     int           `json:"exit_code"`
	Artifacts    []*Artifact   `json:"artifacts,omitempty"`
	ExperimentID string        `json:"experiment_id,omitempty"`
	Retries      int           `json:"retries"`
}

type Artifact struct {
	Name     string `json:"name"`
	Type     string `json:"type"`
	Producer string `json:"producer"`
	Path     string `json:"path,omitempty"`
	Size     int64  `json:"size,omitempty"`
}

type ArtifactManifest struct {
	RunID     string              `json:"run_id"`
	Artifacts []*Artifact         `json:"artifacts"`
	Lineage   map[string][]string `json:"lineage"`
}

type Checkpoint struct {
	RunID          string                   `json:"run_id"`
	CompletedSteps []string                 `json:"completed_steps"`
	StepStatuses   map[string]StepRunStatus `json:"step_statuses"`
	Artifacts      []*Artifact              `json:"artifacts,omitempty"`
	Parameters     map[string]string        `json:"parameters,omitempty"`
	SavedAt        time.Time                `json:"saved_at"`
}
GOEOF

# 2. Create DAG validation
cat > /app/pipeline_dag.go << 'GOEOF'
package main

import (
	"fmt"
	"sort"
	"strings"
)

type DAGNode struct {
	Step     StepConfig
	Children []string
	Parents  []string
}

type DAG struct {
	Nodes map[string]*DAGNode
	Order []string
}

func BuildDAG(config *PipelineConfig) (*DAG, error) {
	dag := &DAG{Nodes: make(map[string]*DAGNode)}

	for _, step := range config.Steps {
		if _, exists := dag.Nodes[step.Name]; exists {
			return nil, fmt.Errorf("duplicate step name: %s", step.Name)
		}
		dag.Nodes[step.Name] = &DAGNode{
			Step:     step,
			Children: []string{},
			Parents:  step.DependsOn,
		}
	}

	for name, node := range dag.Nodes {
		for _, dep := range node.Parents {
			parent, ok := dag.Nodes[dep]
			if !ok {
				return nil, fmt.Errorf("step '%s' depends on non-existent step '%s'", name, dep)
			}
			parent.Children = append(parent.Children, name)
		}
	}

	return dag, nil
}

func ValidateDAG(config *PipelineConfig) error {
	dag, err := BuildDAG(config)
	if err != nil {
		return err
	}

	if cycle := detectCycle(dag); len(cycle) > 0 {
		return fmt.Errorf("cycle detected: %s", strings.Join(cycle, " -> "))
	}

	if err := validateArtifactFlow(config, dag); err != nil {
		return err
	}

	if err := validateResources(config); err != nil {
		return err
	}

	order, err := topoSort(dag)
	if err != nil {
		return err
	}
	dag.Order = order

	return nil
}

func detectCycle(dag *DAG) []string {
	const (
		white = 0
		gray  = 1
		black = 2
	)

	color := make(map[string]int)
	parent := make(map[string]string)
	for name := range dag.Nodes {
		color[name] = white
	}

	// Sort keys for determinism
	var names []string
	for name := range dag.Nodes {
		names = append(names, name)
	}
	sort.Strings(names)

	var dfs func(name string) []string
	dfs = func(name string) []string {
		color[name] = gray
		node := dag.Nodes[name]

		children := make([]string, len(node.Children))
		copy(children, node.Children)
		sort.Strings(children)

		for _, child := range children {
			if color[child] == gray {
				path := []string{child}
				cur := name
				for cur != child {
					path = append(path, cur)
					cur = parent[cur]
				}
				path = append(path, child)
				for i, j := 0, len(path)-1; i < j; i, j = i+1, j-1 {
					path[i], path[j] = path[j], path[i]
				}
				return path
			}
			if color[child] == white {
				parent[child] = name
				if result := dfs(child); result != nil {
					return result
				}
			}
		}
		color[name] = black
		return nil
	}

	for _, name := range names {
		if color[name] == white {
			if result := dfs(name); result != nil {
				return result
			}
		}
	}
	return nil
}

func topoSort(dag *DAG) ([]string, error) {
	inDegree := make(map[string]int)
	for name := range dag.Nodes {
		inDegree[name] = len(dag.Nodes[name].Parents)
	}

	var queue []string
	for name, deg := range inDegree {
		if deg == 0 {
			queue = append(queue, name)
		}
	}

	var order []string
	for len(queue) > 0 {
		sort.Strings(queue)
		current := queue[0]
		queue = queue[1:]
		order = append(order, current)

		for _, child := range dag.Nodes[current].Children {
			inDegree[child]--
			if inDegree[child] == 0 {
				queue = append(queue, child)
			}
		}
	}

	if len(order) != len(dag.Nodes) {
		return nil, fmt.Errorf("topological sort failed (cycle exists)")
	}
	return order, nil
}

func validateArtifactFlow(config *PipelineConfig, dag *DAG) error {
	producers := make(map[string]string)
	for _, step := range config.Steps {
		for _, out := range step.Outputs {
			if existing, ok := producers[out]; ok {
				return fmt.Errorf("duplicate output artifact '%s' produced by both '%s' and '%s'", out, existing, step.Name)
			}
			producers[out] = step.Name
		}
	}

	for _, step := range config.Steps {
		for _, in := range step.Inputs {
			producer, ok := producers[in]
			if !ok {
				return fmt.Errorf("step '%s' requires input artifact '%s' which is not produced by any step", step.Name, in)
			}
			if !isReachable(dag, producer, step.Name) {
				return fmt.Errorf("step '%s' requires artifact '%s' from '%s' but '%s' is not a dependency", step.Name, in, producer, producer)
			}
		}
	}
	return nil
}

func isReachable(dag *DAG, from, to string) bool {
	visited := make(map[string]bool)
	var visit func(name string) bool
	visit = func(name string) bool {
		if name == to {
			return true
		}
		if visited[name] {
			return false
		}
		visited[name] = true
		for _, child := range dag.Nodes[name].Children {
			if visit(child) {
				return true
			}
		}
		return false
	}
	return visit(from)
}

func validateResources(config *PipelineConfig) error {
	if config.ResourceLimit == nil {
		return nil
	}
	for _, step := range config.Steps {
		if step.Resources != nil {
			if step.Resources.CPU > config.ResourceLimit.CPU {
				return fmt.Errorf("step '%s' requires %d CPUs but pipeline limit is %d", step.Name, step.Resources.CPU, config.ResourceLimit.CPU)
			}
			if step.Resources.MemoryMB > config.ResourceLimit.MemoryMB {
				return fmt.Errorf("step '%s' requires %dMB memory but pipeline limit is %dMB", step.Name, step.Resources.MemoryMB, config.ResourceLimit.MemoryMB)
			}
		}
	}
	return nil
}
GOEOF

# 3. Create pipeline executor
cat > /app/pipeline_executor.go << 'GOEOF'
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type Executor struct {
	store         *Store
	tracker       *Tracker
	pipelineStore *PipelineStore
	dataDir       string
}

func NewExecutor(store *Store, tracker *Tracker, ps *PipelineStore) *Executor {
	return &Executor{
		store:         store,
		tracker:       tracker,
		pipelineStore: ps,
		dataDir:       filepath.Join(os.TempDir(), "nexus", "runs"),
	}
}

func (e *Executor) Execute(configPath string, config *PipelineConfig, params map[string]string, maxParallel int) (*PipelineRun, error) {
	if err := ValidateDAG(config); err != nil {
		return nil, fmt.Errorf("validation failed: %w", err)
	}

	merged := make(map[string]string)
	for k, v := range config.Parameters {
		merged[k] = v
	}
	for k, v := range params {
		merged[k] = v
	}

	if maxParallel <= 0 {
		maxParallel = config.MaxParallel
	}
	if maxParallel <= 0 {
		maxParallel = 4
	}

	run := &PipelineRun{
		ID:           fmt.Sprintf("run-%d", time.Now().UnixNano()),
		PipelineName: config.Name,
		Status:       RunStatusRunning,
		Parameters:   merged,
		MaxParallel:  maxParallel,
		Steps:        make([]*StepRun, len(config.Steps)),
		StartTime:    time.Now(),
		ConfigPath:   configPath,
	}

	stepMap := make(map[string]*StepRun)
	stepConfigMap := make(map[string]StepConfig)
	for i, step := range config.Steps {
		sr := &StepRun{Name: step.Name, Type: step.Type, Status: StepStatusPending}
		run.Steps[i] = sr
		stepMap[step.Name] = sr
		stepConfigMap[step.Name] = step
	}

	runDir := filepath.Join(e.dataDir, run.ID)
	os.MkdirAll(runDir, 0755)

	e.executeSteps(run, config, stepMap, stepConfigMap, merged, runDir)

	e.saveRun(run, runDir)
	e.saveManifest(run, runDir, stepConfigMap)
	e.pipelineStore.SaveRun(run)

	return run, nil
}

func (e *Executor) executeSteps(run *PipelineRun, config *PipelineConfig, stepMap map[string]*StepRun, stepConfigMap map[string]StepConfig, params map[string]string, runDir string) {
	dag, _ := BuildDAG(config)
	order, _ := topoSort(dag)

	artifacts := make(map[string]*Artifact)
	var artMu sync.Mutex

	var resourceMu sync.Mutex
	availCPU, availMem := 0, 0
	if config.ResourceLimit != nil {
		availCPU = config.ResourceLimit.CPU
		availMem = config.ResourceLimit.MemoryMB
	}

	completed := make(map[string]bool)
	var compMu sync.Mutex
	var wg sync.WaitGroup
	sem := make(chan struct{}, run.MaxParallel)

	for _, stepName := range order {
		cfg := stepConfigMap[stepName]
		sr := stepMap[stepName]

		wg.Add(1)
		go func(cfg StepConfig, sr *StepRun) {
			defer wg.Done()

			// Wait for dependencies
			for {
				allDone := true
				anyFailed := false
				compMu.Lock()
				for _, dep := range cfg.DependsOn {
					if !completed[dep] {
						allDone = false
					}
					if stepMap[dep].Status == StepStatusFailed {
						anyFailed = true
					}
				}
				compMu.Unlock()
				if allDone || anyFailed {
					break
				}
				time.Sleep(50 * time.Millisecond)
			}

			// Check dependency failures
			compMu.Lock()
			depFailed := false
			for _, dep := range cfg.DependsOn {
				if stepMap[dep].Status == StepStatusFailed {
					depFailed = true
					break
				}
			}
			compMu.Unlock()

			if depFailed {
				sr.Status = StepStatusFailed
				sr.Error = "dependency failed"
				compMu.Lock()
				completed[cfg.Name] = true
				compMu.Unlock()
				return
			}

			// Evaluate condition
			if cfg.Condition != "" {
				if !evaluateCondition(cfg.Condition, params) {
					sr.Status = StepStatusSkipped
					compMu.Lock()
					completed[cfg.Name] = true
					compMu.Unlock()
					e.saveCheckpoint(run, runDir, artifacts, &artMu)
					return
				}
			}

			// Acquire resources
			if config.ResourceLimit != nil && cfg.Resources != nil {
				for {
					resourceMu.Lock()
					if availCPU >= cfg.Resources.CPU && availMem >= cfg.Resources.MemoryMB {
						availCPU -= cfg.Resources.CPU
						availMem -= cfg.Resources.MemoryMB
						resourceMu.Unlock()
						break
					}
					resourceMu.Unlock()
					time.Sleep(50 * time.Millisecond)
				}
				defer func() {
					resourceMu.Lock()
					availCPU += cfg.Resources.CPU
					availMem += cfg.Resources.MemoryMB
					resourceMu.Unlock()
				}()
			}

			sem <- struct{}{}
			defer func() { <-sem }()

			sr.Status = StepStatusRunning
			sr.StartTime = time.Now()

			maxRetries := 0
			backoffBase := 2
			if cfg.Retry != nil {
				maxRetries = cfg.Retry.MaxRetries
				backoffBase = cfg.Retry.BackoffBaseSeconds
				if backoffBase <= 0 {
					backoffBase = 2
				}
			}

			var lastErr error
			for attempt := 0; attempt <= maxRetries; attempt++ {
				if attempt > 0 {
					delay := time.Duration(math.Pow(float64(backoffBase), float64(attempt))) * time.Second
					time.Sleep(delay)
					sr.Retries = attempt
				}
				lastErr = e.runStep(cfg, sr, params, runDir, artifacts, &artMu)
				if lastErr == nil {
					break
				}
			}

			if lastErr != nil {
				sr.Status = StepStatusFailed
				sr.Error = lastErr.Error()
			} else {
				sr.Status = StepStatusSucceeded
			}
			sr.EndTime = time.Now()

			compMu.Lock()
			completed[cfg.Name] = true
			compMu.Unlock()

			e.saveCheckpoint(run, runDir, artifacts, &artMu)
		}(cfg, sr)
	}

	wg.Wait()

	allOK := true
	for _, sr := range run.Steps {
		if sr.Status == StepStatusFailed {
			allOK = false
			break
		}
	}
	if allOK {
		run.Status = RunStatusSucceeded
	} else {
		run.Status = RunStatusFailed
	}
	run.EndTime = time.Now()
}

func (e *Executor) runStep(cfg StepConfig, sr *StepRun, params map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
	switch cfg.Type {
	case "shell":
		return e.runShellStep(cfg, sr, params, runDir, artifacts, mu)
	case "train":
		return e.runTrainStep(cfg, sr, params, runDir, artifacts, mu)
	case "evaluate":
		return e.runEvalStep(cfg, sr, params, runDir, artifacts, mu)
	default:
		return fmt.Errorf("unknown step type: %s", cfg.Type)
	}
}

func (e *Executor) runShellStep(cfg StepConfig, sr *StepRun, params map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
	cmd := substituteParams(cfg.Command, params)

	var ctx context.Context
	var cancel context.CancelFunc
	if cfg.TimeoutSeconds > 0 {
		ctx, cancel = context.WithTimeout(context.Background(), time.Duration(cfg.TimeoutSeconds)*time.Second)
	} else {
		ctx, cancel = context.WithCancel(context.Background())
	}
	defer cancel()

	command := exec.CommandContext(ctx, "sh", "-c", cmd)
	command.Dir = "/app"
	output, err := command.CombinedOutput()
	sr.Output = string(output)

	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return fmt.Errorf("step timed out after %d seconds", cfg.TimeoutSeconds)
		}
		sr.ExitCode = 1
		if exitErr, ok := err.(*exec.ExitError); ok {
			sr.ExitCode = exitErr.ExitCode()
		}
		return fmt.Errorf("command failed (exit %d): %s", sr.ExitCode, strings.TrimSpace(string(output)))
	}

	mu.Lock()
	for _, outName := range cfg.Outputs {
		artPath := filepath.Join(runDir, "artifacts", cfg.Name, outName)
		os.MkdirAll(filepath.Dir(artPath), 0755)
		os.WriteFile(artPath, output, 0644)
		art := &Artifact{Name: outName, Type: "data", Producer: cfg.Name, Path: artPath, Size: int64(len(output))}
		artifacts[outName] = art
		sr.Artifacts = append(sr.Artifacts, art)
	}
	mu.Unlock()
	return nil
}

func (e *Executor) runTrainStep(cfg StepConfig, sr *StepRun, params map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
	if cfg.ExperimentConfig == nil {
		return fmt.Errorf("train step requires experiment_config")
	}

	expParams := make(map[string]string)
	for k, v := range cfg.ExperimentConfig.Params {
		expParams[k] = substituteParams(v, params)
	}
	expName := substituteParams(cfg.ExperimentConfig.Name, params)

	exp, err := e.tracker.Create(expName, expParams, nil)
	if err != nil {
		return fmt.Errorf("create experiment: %w", err)
	}
	sr.ExperimentID = exp.ID

	if cfg.Command != "" {
		cmd := substituteParams(cfg.Command, params)
		command := exec.Command("sh", "-c", cmd)
		command.Dir = "/app"
		output, err := command.CombinedOutput()
		sr.Output = string(output)

		if err != nil {
			e.tracker.Complete(exp.ID, ExperimentStatusFailed)
			return fmt.Errorf("training command failed: %w", err)
		}

		for _, line := range strings.Split(string(output), "\n") {
			line = strings.TrimSpace(line)
			if parts := strings.SplitN(line, "=", 2); len(parts) == 2 {
				var val float64
				if _, scanErr := fmt.Sscanf(parts[1], "%f", &val); scanErr == nil {
					e.tracker.LogMetric(exp.ID, strings.TrimSpace(parts[0]), val)
				}
			}
		}
	}

	e.tracker.Complete(exp.ID, ExperimentStatusCompleted)

	mu.Lock()
	for _, outName := range cfg.Outputs {
		artPath := filepath.Join(runDir, "artifacts", cfg.Name, outName)
		os.MkdirAll(filepath.Dir(artPath), 0755)
		art := &Artifact{Name: outName, Type: "model", Producer: cfg.Name, Path: artPath}
		artifacts[outName] = art
		sr.Artifacts = append(sr.Artifacts, art)
	}
	mu.Unlock()
	return nil
}

func (e *Executor) runEvalStep(cfg StepConfig, sr *StepRun, params map[string]string, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) error {
	if cfg.Command != "" {
		cmd := substituteParams(cfg.Command, params)
		command := exec.Command("sh", "-c", cmd)
		command.Dir = "/app"
		output, err := command.CombinedOutput()
		sr.Output = string(output)
		if err != nil {
			return fmt.Errorf("evaluation command failed: %w", err)
		}
	}

	mu.Lock()
	for _, outName := range cfg.Outputs {
		artPath := filepath.Join(runDir, "artifacts", cfg.Name, outName)
		os.MkdirAll(filepath.Dir(artPath), 0755)
		art := &Artifact{Name: outName, Type: "metrics", Producer: cfg.Name, Path: artPath}
		artifacts[outName] = art
		sr.Artifacts = append(sr.Artifacts, art)
	}
	mu.Unlock()
	return nil
}

func substituteParams(s string, params map[string]string) string {
	result := s
	for k, v := range params {
		result = strings.ReplaceAll(result, "${"+k+"}", v)
	}
	return result
}

func evaluateCondition(condition string, params map[string]string) bool {
	resolved := substituteParams(condition, params)
	if parts := strings.SplitN(resolved, "!=", 2); len(parts) == 2 {
		return strings.TrimSpace(parts[0]) != strings.TrimSpace(parts[1])
	}
	if parts := strings.SplitN(resolved, "==", 2); len(parts) == 2 {
		return strings.TrimSpace(parts[0]) == strings.TrimSpace(parts[1])
	}
	return true
}

func (e *Executor) saveCheckpoint(run *PipelineRun, runDir string, artifacts map[string]*Artifact, mu *sync.Mutex) {
	var completedSteps []string
	stepStatuses := make(map[string]StepRunStatus)
	for _, sr := range run.Steps {
		stepStatuses[sr.Name] = sr.Status
		if sr.Status == StepStatusSucceeded || sr.Status == StepStatusSkipped {
			completedSteps = append(completedSteps, sr.Name)
		}
	}

	mu.Lock()
	var artList []*Artifact
	for _, a := range artifacts {
		artList = append(artList, a)
	}
	mu.Unlock()

	cp := &Checkpoint{
		RunID:          run.ID,
		CompletedSteps: completedSteps,
		StepStatuses:   stepStatuses,
		Artifacts:      artList,
		Parameters:     run.Parameters,
		SavedAt:        time.Now(),
	}
	data, _ := json.MarshalIndent(cp, "", "  ")
	os.WriteFile(filepath.Join(runDir, "checkpoint.json"), data, 0644)
}

func (e *Executor) saveRun(run *PipelineRun, runDir string) {
	data, _ := json.MarshalIndent(run, "", "  ")
	os.WriteFile(filepath.Join(runDir, "run.json"), data, 0644)
}

func (e *Executor) saveManifest(run *PipelineRun, runDir string, stepConfigMap map[string]StepConfig) {
	var artList []*Artifact
	lineage := make(map[string][]string)

	for _, sr := range run.Steps {
		for _, a := range sr.Artifacts {
			artList = append(artList, a)
		}
	}

	// Build lineage: which steps consume each artifact
	for _, step := range stepConfigMap {
		for _, in := range step.Inputs {
			lineage[in] = append(lineage[in], step.Name)
		}
	}

	manifest := &ArtifactManifest{RunID: run.ID, Artifacts: artList, Lineage: lineage}
	data, _ := json.MarshalIndent(manifest, "", "  ")
	os.WriteFile(filepath.Join(runDir, "manifest.json"), data, 0644)
}

func (e *Executor) ResumeRun(runID string) (*PipelineRun, error) {
	runDir := filepath.Join(e.dataDir, runID)

	cpData, err := os.ReadFile(filepath.Join(runDir, "checkpoint.json"))
	if err != nil {
		return nil, fmt.Errorf("no checkpoint found for run %s", runID)
	}
	var cp Checkpoint
	if err := json.Unmarshal(cpData, &cp); err != nil {
		return nil, fmt.Errorf("invalid checkpoint: %w", err)
	}

	runData, err := os.ReadFile(filepath.Join(runDir, "run.json"))
	if err != nil {
		return nil, fmt.Errorf("no run data found for %s", runID)
	}
	var run PipelineRun
	if err := json.Unmarshal(runData, &run); err != nil {
		return nil, fmt.Errorf("invalid run data: %w", err)
	}

	configData, err := os.ReadFile(run.ConfigPath)
	if err != nil {
		return nil, fmt.Errorf("cannot load pipeline config: %w", err)
	}
	var config PipelineConfig
	if err := json.Unmarshal(configData, &config); err != nil {
		return nil, fmt.Errorf("invalid pipeline config: %w", err)
	}

	completedSet := make(map[string]bool)
	for _, name := range cp.CompletedSteps {
		completedSet[name] = true
	}

	// Rebuild step maps
	stepMap := make(map[string]*StepRun)
	stepConfigMap := make(map[string]StepConfig)
	for _, sr := range run.Steps {
		if !completedSet[sr.Name] {
			sr.Status = StepStatusPending
			sr.Error = ""
		}
		stepMap[sr.Name] = sr
	}
	for _, step := range config.Steps {
		stepConfigMap[step.Name] = step
	}

	run.Status = RunStatusRunning

	// Re-execute with skipping completed steps
	dag, _ := BuildDAG(&config)
	order, _ := topoSort(dag)

	artifacts := make(map[string]*Artifact)
	var artMu sync.Mutex
	for _, a := range cp.Artifacts {
		artifacts[a.Name] = a
	}

	completed := make(map[string]bool)
	var compMu sync.Mutex
	for name := range completedSet {
		completed[name] = true
	}

	var wg sync.WaitGroup
	sem := make(chan struct{}, run.MaxParallel)

	for _, stepName := range order {
		if completedSet[stepName] {
			continue
		}
		cfg := stepConfigMap[stepName]
		sr := stepMap[stepName]

		wg.Add(1)
		go func(cfg StepConfig, sr *StepRun) {
			defer wg.Done()

			for {
				allDone := true
				compMu.Lock()
				for _, dep := range cfg.DependsOn {
					if !completed[dep] {
						allDone = false
					}
				}
				compMu.Unlock()
				if allDone {
					break
				}
				time.Sleep(50 * time.Millisecond)
			}

			sem <- struct{}{}
			defer func() { <-sem }()

			sr.Status = StepStatusRunning
			sr.StartTime = time.Now()

			err := e.runStep(cfg, sr, run.Parameters, runDir, artifacts, &artMu)
			if err != nil {
				sr.Status = StepStatusFailed
				sr.Error = err.Error()
			} else {
				sr.Status = StepStatusSucceeded
			}
			sr.EndTime = time.Now()

			compMu.Lock()
			completed[cfg.Name] = true
			compMu.Unlock()

			e.saveCheckpoint(&run, runDir, artifacts, &artMu)
		}(cfg, sr)
	}

	wg.Wait()

	allOK := true
	for _, sr := range run.Steps {
		if sr.Status == StepStatusFailed {
			allOK = false
			break
		}
	}
	if allOK {
		run.Status = RunStatusSucceeded
	} else {
		run.Status = RunStatusFailed
	}
	run.EndTime = time.Now()

	e.saveRun(&run, runDir)
	e.saveManifest(&run, runDir, stepConfigMap)
	e.pipelineStore.SaveRun(&run)
	return &run, nil
}
GOEOF

# 4. Create pipeline store
cat > /app/pipeline_store.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
)

type PipelineStore struct {
	dataFile string
	mu       sync.RWMutex
	runs     map[string]*PipelineRun
}

func NewPipelineStore(dataDir string) (*PipelineStore, error) {
	if dataDir == "" {
		dataDir = filepath.Join(os.TempDir(), "nexus")
	}
	os.MkdirAll(dataDir, 0755)
	ps := &PipelineStore{
		dataFile: filepath.Join(dataDir, "pipeline_runs.json"),
		runs:     make(map[string]*PipelineRun),
	}
	ps.load()
	return ps, nil
}

func (ps *PipelineStore) load() {
	data, err := os.ReadFile(ps.dataFile)
	if err != nil {
		return
	}
	json.Unmarshal(data, &ps.runs)
}

func (ps *PipelineStore) save() error {
	data, _ := json.MarshalIndent(ps.runs, "", "  ")
	tmpFile := ps.dataFile + ".tmp"
	if err := os.WriteFile(tmpFile, data, 0644); err != nil {
		return err
	}
	return os.Rename(tmpFile, ps.dataFile)
}

func (ps *PipelineStore) SaveRun(run *PipelineRun) error {
	ps.mu.Lock()
	defer ps.mu.Unlock()
	ps.runs[run.ID] = run
	return ps.save()
}

func (ps *PipelineStore) GetRun(id string) (*PipelineRun, error) {
	ps.mu.RLock()
	defer ps.mu.RUnlock()
	run, ok := ps.runs[id]
	if !ok {
		return nil, fmt.Errorf("pipeline run not found: %s", id)
	}
	return run, nil
}

func (ps *PipelineStore) ListRuns() []*PipelineRun {
	ps.mu.RLock()
	defer ps.mu.RUnlock()
	var result []*PipelineRun
	for _, run := range ps.runs {
		result = append(result, run)
	}
	return result
}
GOEOF

# 5. Create CLI handler for pipeline commands
cat > /app/cli_pipeline.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func handlePipeline(store *Store, registry *Registry, tracker *Tracker, ps *PipelineStore, args []string) {
	if len(args) < 1 {
		fmt.Fprintln(os.Stderr, "pipeline subcommand required")
		os.Exit(1)
	}

	executor := NewExecutor(store, tracker, ps)

	switch args[0] {
	case "validate":
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "config file path required")
			os.Exit(1)
		}
		config, err := loadPipelineConfig(args[1])
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error loading config: %v\n", err)
			os.Exit(1)
		}
		if err := ValidateDAG(config); err != nil {
			fmt.Fprintf(os.Stderr, "Validation failed: %v\n", err)
			os.Exit(1)
		}
		fmt.Println("Pipeline configuration is valid")

	case "run":
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "config file path required")
			os.Exit(1)
		}
		configPath, _ := filepath.Abs(args[1])
		config, err := loadPipelineConfig(configPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error loading config: %v\n", err)
			os.Exit(1)
		}

		params := make(map[string]string)
		maxParallel := 0
		for i := 2; i < len(args); i++ {
			if args[i] == "--param" && i+1 < len(args) {
				kv := strings.SplitN(args[i+1], "=", 2)
				if len(kv) == 2 {
					params[kv[0]] = kv[1]
				}
				i++
			} else if args[i] == "--max-parallel" && i+1 < len(args) {
				fmt.Sscanf(args[i+1], "%d", &maxParallel)
				i++
			}
		}

		run, err := executor.Execute(configPath, config, params, maxParallel)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %v\n", err)
			os.Exit(1)
		}
		printJSON(run)
		if run.Status == RunStatusFailed {
			os.Exit(1)
		}

	case "status":
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "run ID required")
			os.Exit(1)
		}
		run, err := ps.GetRun(args[1])
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %v\n", err)
			os.Exit(1)
		}
		printJSON(run)

	case "list":
		runs := ps.ListRuns()
		printJSON(runs)

	case "resume":
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "run ID required")
			os.Exit(1)
		}
		run, err := executor.ResumeRun(args[1])
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %v\n", err)
			os.Exit(1)
		}
		printJSON(run)
		if run.Status == RunStatusFailed {
			os.Exit(1)
		}

	case "artifacts":
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "run ID required")
			os.Exit(1)
		}
		run, err := ps.GetRun(args[1])
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %v\n", err)
			os.Exit(1)
		}
		runDir := filepath.Join(os.TempDir(), "nexus", "runs", run.ID)
		manifestPath := filepath.Join(runDir, "manifest.json")
		data, err := os.ReadFile(manifestPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error reading manifest: %v\n", err)
			os.Exit(1)
		}
		fmt.Println(string(data))

	default:
		fmt.Fprintf(os.Stderr, "Unknown pipeline subcommand: %s\n", args[0])
		os.Exit(1)
	}
}

func loadPipelineConfig(path string) (*PipelineConfig, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read config: %w", err)
	}
	var config PipelineConfig
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, fmt.Errorf("parse config: %w", err)
	}
	return &config, nil
}
GOEOF

# 6. Patch main.go to add pipeline command
python3 << 'PYEOF'
content = open('/app/main.go').read()

# Add PipelineStore creation after tracker
content = content.replace(
    'tracker := NewTracker(store)',
    'tracker := NewTracker(store)\n\tpipelineStore, _ := NewPipelineStore(dataDir)'
)

# Add pipeline case before default
content = content.replace(
    '\tdefault:\n\t\tfmt.Fprintf(os.Stderr, "Unknown command: %s\\n", os.Args[1])',
    '\tcase "pipeline":\n\t\thandlePipeline(store, registry, tracker, pipelineStore, os.Args[2:])\n\tdefault:\n\t\tfmt.Fprintf(os.Stderr, "Unknown command: %s\\n", os.Args[1])'
)

# Add pipeline usage text
content = content.replace(
    '\tfmt.Println("  search --tag <tag>")',
    '\tfmt.Println("  search --tag <tag>")\n\tfmt.Println("  pipeline validate <config.json>")\n\tfmt.Println("  pipeline run <config.json> [--param key=value ...] [--max-parallel N]")\n\tfmt.Println("  pipeline status <run-id>")\n\tfmt.Println("  pipeline list")\n\tfmt.Println("  pipeline resume <run-id>")\n\tfmt.Println("  pipeline artifacts <run-id>")'
)

open('/app/main.go', 'w').write(content)
PYEOF

# 7. Rebuild
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 1 solution applied successfully"
