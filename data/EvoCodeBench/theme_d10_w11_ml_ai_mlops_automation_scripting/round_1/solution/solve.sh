#!/bin/bash
set -e
cd /app

# Overwrite the skeleton main.go with the full CLI
cat > main.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: mlpipe <command> [args...]")
		fmt.Fprintln(os.Stderr, "Commands: validate, plan, run, report, artifacts")
		os.Exit(1)
	}
	cmd := os.Args[1]
	args := os.Args[2:]

	var err error
	switch cmd {
	case "validate":
		err = cmdValidate(args)
	case "plan":
		err = cmdPlan(args)
	case "run":
		err = cmdRun(args)
	case "report":
		err = cmdReport(args)
	case "artifacts":
		err = cmdArtifacts(args)
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", cmd)
		os.Exit(1)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
GOEOF

cat > pipeline.go << 'GOEOF'
package main

import (
	"fmt"
	"os"

	"gopkg.in/yaml.v3"
)

type Pipeline struct {
	Name       string               `yaml:"name"`
	Version    string               `yaml:"version"`
	Parameters map[string]Parameter `yaml:"parameters"`
	Stages     []Stage              `yaml:"stages"`
}

type Parameter struct {
	Type   string        `yaml:"type"`
	Values []interface{} `yaml:"values"`
}

type Stage struct {
	Name      string            `yaml:"name"`
	Command   string            `yaml:"command"`
	DependsOn []string          `yaml:"depends_on"`
	Inputs    []ArtifactDef     `yaml:"inputs"`
	Outputs   []ArtifactDef     `yaml:"outputs"`
	Env       map[string]string `yaml:"env"`
	Metrics   []MetricDef       `yaml:"metrics"`
	Retry     *RetryConfig      `yaml:"retry"`
	Condition *Condition        `yaml:"condition"`
}

type ArtifactDef struct {
	Path string `yaml:"path"`
	Type string `yaml:"type"`
}

type MetricDef struct {
	Name      string `yaml:"name"`
	Objective string `yaml:"objective"`
}

type RetryConfig struct {
	MaxAttempts    int `yaml:"max_attempts"`
	BackoffSeconds int `yaml:"backoff_seconds"`
}

type Condition struct {
	Metric    string  `yaml:"metric"`
	Operator  string  `yaml:"operator"`
	Threshold float64 `yaml:"threshold"`
}

func loadPipeline(path string) (*Pipeline, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("cannot read pipeline file: %w", err)
	}
	var p Pipeline
	if err := yaml.Unmarshal(data, &p); err != nil {
		return nil, fmt.Errorf("cannot parse pipeline YAML: %w", err)
	}
	return &p, nil
}
GOEOF

cat > validate.go << 'GOEOF'
package main

import (
	"fmt"
	"strings"
)

func cmdValidate(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe validate <pipeline.yaml>")
	}
	p, err := loadPipeline(args[0])
	if err != nil {
		return err
	}
	errs := validatePipeline(p)
	if len(errs) > 0 {
		var sb strings.Builder
		sb.WriteString("Validation errors:\n")
		for _, e := range errs {
			sb.WriteString(fmt.Sprintf("  - %s\n", e))
		}
		return fmt.Errorf("%s", sb.String())
	}
	fmt.Println("Pipeline is valid")
	return nil
}

func validatePipeline(p *Pipeline) []string {
	var errs []string
	if p.Name == "" {
		errs = append(errs, "pipeline name is required")
	}
	stageNames := make(map[string]bool)
	for i, s := range p.Stages {
		if s.Name == "" {
			errs = append(errs, fmt.Sprintf("stage %d: name is required", i))
		}
		if s.Command == "" {
			errs = append(errs, fmt.Sprintf("stage %q: command is required", s.Name))
		}
		if s.Name != "" && stageNames[s.Name] {
			errs = append(errs, fmt.Sprintf("duplicate stage name: %q", s.Name))
		}
		if s.Name != "" {
			stageNames[s.Name] = true
		}
	}
	for _, s := range p.Stages {
		for _, dep := range s.DependsOn {
			if !stageNames[dep] {
				errs = append(errs, fmt.Sprintf("stage %q depends on undefined stage %q", s.Name, dep))
			}
		}
	}
	if cycle := detectCycle(p.Stages, stageNames); cycle != "" {
		errs = append(errs, fmt.Sprintf("circular dependency detected: %s", cycle))
	}
	return errs
}

func detectCycle(stages []Stage, validNames map[string]bool) string {
	const (
		white = 0
		gray  = 1
		black = 2
	)
	color := make(map[string]int)
	adj := make(map[string][]string)
	for _, s := range stages {
		if s.Name == "" {
			continue
		}
		color[s.Name] = white
		for _, dep := range s.DependsOn {
			if validNames[dep] {
				adj[s.Name] = append(adj[s.Name], dep)
			}
		}
	}
	var path []string
	var dfs func(node string) string
	dfs = func(node string) string {
		color[node] = gray
		path = append(path, node)
		for _, dep := range adj[node] {
			if color[dep] == gray {
				idx := 0
				for i, n := range path {
					if n == dep {
						idx = i
						break
					}
				}
				cycle := append(path[idx:], dep)
				parts := make([]string, len(cycle))
				for i, c := range cycle {
					parts[i] = c
				}
				return strings.Join(parts, " -> ")
			}
			if color[dep] == white {
				if c := dfs(dep); c != "" {
					return c
				}
			}
		}
		path = path[:len(path)-1]
		color[node] = black
		return ""
	}
	for _, s := range stages {
		if s.Name != "" && color[s.Name] == white {
			if c := dfs(s.Name); c != "" {
				return c
			}
		}
	}
	return ""
}
GOEOF

cat > dag.go << 'GOEOF'
package main

import (
	"fmt"
	"sort"
)

func topologicalSort(stages []Stage) ([][]string, error) {
	inDegree := make(map[string]int)
	dependents := make(map[string][]string)
	for _, s := range stages {
		if _, ok := inDegree[s.Name]; !ok {
			inDegree[s.Name] = 0
		}
		for _, dep := range s.DependsOn {
			inDegree[s.Name]++
			dependents[dep] = append(dependents[dep], s.Name)
		}
	}
	var groups [][]string
	var queue []string
	for _, s := range stages {
		if inDegree[s.Name] == 0 {
			queue = append(queue, s.Name)
		}
	}
	sort.Strings(queue)
	processed := 0
	for len(queue) > 0 {
		groups = append(groups, queue)
		processed += len(queue)
		var nextQueue []string
		seen := make(map[string]bool)
		for _, name := range queue {
			for _, dep := range dependents[name] {
				inDegree[dep]--
				if inDegree[dep] == 0 && !seen[dep] {
					nextQueue = append(nextQueue, dep)
					seen[dep] = true
				}
			}
		}
		sort.Strings(nextQueue)
		queue = nextQueue
	}
	if processed != len(stages) {
		return nil, fmt.Errorf("cycle detected in stage dependencies")
	}
	return groups, nil
}

func flattenGroups(groups [][]string) []string {
	var result []string
	for _, g := range groups {
		result = append(result, g...)
	}
	return result
}
GOEOF

cat > plan.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
)

type PlanOutput struct {
	StagesOrder           [][]string               `json:"stages_order"`
	TotalExperiments      int                      `json:"total_experiments"`
	ParameterCombinations []map[string]interface{} `json:"parameter_combinations"`
}

func cmdPlan(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe plan <pipeline.yaml>")
	}
	p, err := loadPipeline(args[0])
	if err != nil {
		return err
	}
	if errs := validatePipeline(p); len(errs) > 0 {
		return fmt.Errorf("pipeline has validation errors")
	}
	groups, err := topologicalSort(p.Stages)
	if err != nil {
		return err
	}
	combos := expandParameters(p.Parameters)
	plan := PlanOutput{
		StagesOrder:           groups,
		TotalExperiments:      len(combos),
		ParameterCombinations: combos,
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(plan)
}

func expandParameters(params map[string]Parameter) []map[string]interface{} {
	if len(params) == 0 {
		return []map[string]interface{}{{}}
	}
	var names []string
	for k := range params {
		names = append(names, k)
	}
	sort.Strings(names)
	result := []map[string]interface{}{{}}
	for _, name := range names {
		param := params[name]
		var newResult []map[string]interface{}
		for _, combo := range result {
			for _, val := range param.Values {
				newCombo := make(map[string]interface{})
				for k, v := range combo {
					newCombo[k] = v
				}
				newCombo[name] = val
				newResult = append(newResult, newCombo)
			}
		}
		result = newResult
	}
	return result
}
GOEOF

cat > run.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

type StageStatus struct {
	Name      string            `json:"name"`
	Status    string            `json:"status"`
	ExitCode  int               `json:"exit_code"`
	Metrics   []CollectedMetric `json:"metrics"`
	StartTime string            `json:"start_time,omitempty"`
	EndTime   string            `json:"end_time,omitempty"`
	Retries   int               `json:"retries"`
}

type CollectedMetric struct {
	Name  string  `json:"metric"`
	Value float64 `json:"value"`
}

func cmdRun(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe run <pipeline.yaml> [--experiment <index>] [--resume]")
	}
	pipelinePath := args[0]
	experimentIdx := -1
	resume := false
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--experiment":
			if i+1 >= len(args) {
				return fmt.Errorf("--experiment requires a value")
			}
			idx, err := strconv.Atoi(args[i+1])
			if err != nil {
				return fmt.Errorf("invalid experiment index: %s", args[i+1])
			}
			experimentIdx = idx
			i++
		case "--resume":
			resume = true
		}
	}
	p, err := loadPipeline(pipelinePath)
	if err != nil {
		return err
	}
	if errs := validatePipeline(p); len(errs) > 0 {
		return fmt.Errorf("pipeline has validation errors")
	}
	groups, err := topologicalSort(p.Stages)
	if err != nil {
		return err
	}
	stageOrder := flattenGroups(groups)
	stageMap := make(map[string]*Stage)
	for i := range p.Stages {
		stageMap[p.Stages[i].Name] = &p.Stages[i]
	}
	combos := expandParameters(p.Parameters)
	if experimentIdx >= 0 {
		if experimentIdx >= len(combos) {
			return fmt.Errorf("experiment index %d out of range (total: %d)", experimentIdx, len(combos))
		}
		return runExperiment(p, stageOrder, stageMap, combos[experimentIdx], resume)
	}
	for i, combo := range combos {
		fmt.Printf("Running experiment %d/%d\n", i+1, len(combos))
		if err := runExperiment(p, stageOrder, stageMap, combo, resume); err != nil {
			fmt.Fprintf(os.Stderr, "experiment %d failed: %v\n", i, err)
		}
	}
	return nil
}

func experimentID(params map[string]interface{}) string {
	if len(params) == 0 {
		return "exp_default"
	}
	var keys []string
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var parts []string
	for _, k := range keys {
		v := fmt.Sprintf("%v", params[k])
		parts = append(parts, k+"="+v)
	}
	return "exp_" + strings.Join(parts, "_")
}

func runExperiment(p *Pipeline, stageOrder []string, stageMap map[string]*Stage, params map[string]interface{}, resume bool) error {
	expID := experimentID(params)
	stateDir := filepath.Join(".mlpipe", "state", expID)
	os.MkdirAll(stateDir, 0755)
	allMetrics := make(map[string]float64)
	skipped := make(map[string]bool)

	for _, stageName := range stageOrder {
		stage := stageMap[stageName]
		statusFile := filepath.Join(stateDir, stageName+".json")

		if resume {
			if existing, err := loadStageStatus(statusFile); err == nil && existing.Status == "completed" {
				for _, m := range existing.Metrics {
					allMetrics[m.Name] = m.Value
				}
				fmt.Printf("  [%s] skipped (already completed)\n", stageName)
				continue
			}
		}

		depSkipped := false
		for _, dep := range stage.DependsOn {
			if skipped[dep] {
				depSkipped = true
				break
			}
		}
		if depSkipped {
			skipped[stageName] = true
			status := StageStatus{Name: stageName, Status: "skipped"}
			saveStageStatus(statusFile, status)
			fmt.Printf("  [%s] skipped (dependency skipped)\n", stageName)
			continue
		}

		if stage.Condition != nil {
			if !evaluateCondition(stage.Condition, allMetrics) {
				skipped[stageName] = true
				status := StageStatus{Name: stageName, Status: "skipped"}
				saveStageStatus(statusFile, status)
				fmt.Printf("  [%s] skipped (condition not met)\n", stageName)
				continue
			}
		}

		status := executeStage(stage, params)
		for _, m := range status.Metrics {
			allMetrics[m.Name] = m.Value
		}
		saveStageStatus(statusFile, status)

		if status.Status == "completed" {
			storeStageArtifacts(stage, expID)
		}

		if status.Status == "failed" {
			return fmt.Errorf("stage %q failed with exit code %d", stageName, status.ExitCode)
		}
		fmt.Printf("  [%s] %s\n", stageName, status.Status)
	}
	return nil
}

func executeStage(stage *Stage, params map[string]interface{}) StageStatus {
	status := StageStatus{
		Name:      stage.Name,
		Status:    "running",
		StartTime: time.Now().UTC().Format(time.RFC3339),
	}
	maxAttempts := 1
	backoffSec := 0
	if stage.Retry != nil {
		maxAttempts = stage.Retry.MaxAttempts
		if maxAttempts < 1 {
			maxAttempts = 1
		}
		backoffSec = stage.Retry.BackoffSeconds
	}
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if attempt > 0 && backoffSec > 0 {
			sleepDur := time.Duration(float64(backoffSec)*math.Pow(2, float64(attempt-1))) * time.Second
			time.Sleep(sleepDur)
		}
		status.Retries = attempt

		cmd := exec.Command("bash", "-c", stage.Command)
		cmd.Dir = "/app"
		cmd.Env = os.Environ()
		for k, v := range stage.Env {
			resolved := substituteParams(v, params)
			cmd.Env = append(cmd.Env, fmt.Sprintf("%s=%s", k, resolved))
		}

		output, err := cmd.Output()
		if err != nil {
			if exitErr, ok := err.(*exec.ExitError); ok {
				status.ExitCode = exitErr.ExitCode()
			} else {
				status.ExitCode = 1
			}
			if attempt < maxAttempts-1 {
				continue
			}
			status.Status = "failed"
			status.EndTime = time.Now().UTC().Format(time.RFC3339)
			return status
		}

		status.Metrics = parseMetrics(string(output))
		status.Status = "completed"
		status.ExitCode = 0
		status.EndTime = time.Now().UTC().Format(time.RFC3339)
		return status
	}
	status.Status = "failed"
	status.EndTime = time.Now().UTC().Format(time.RFC3339)
	return status
}

func substituteParams(template string, params map[string]interface{}) string {
	result := template
	for k, v := range params {
		placeholder := "${" + k + "}"
		result = strings.ReplaceAll(result, placeholder, fmt.Sprintf("%v", v))
	}
	return result
}

func parseMetrics(output string) []CollectedMetric {
	var metrics []CollectedMetric
	scanner := bufio.NewScanner(strings.NewReader(output))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(line, "{") {
			continue
		}
		var m CollectedMetric
		if err := json.Unmarshal([]byte(line), &m); err == nil && m.Name != "" {
			metrics = append(metrics, m)
		}
	}
	return metrics
}

func evaluateCondition(cond *Condition, metrics map[string]float64) bool {
	val, ok := metrics[cond.Metric]
	if !ok {
		return false
	}
	switch cond.Operator {
	case ">=":
		return val >= cond.Threshold
	case ">":
		return val > cond.Threshold
	case "<=":
		return val <= cond.Threshold
	case "<":
		return val < cond.Threshold
	case "==":
		return val == cond.Threshold
	case "!=":
		return val != cond.Threshold
	}
	return false
}

func loadStageStatus(path string) (*StageStatus, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var s StageStatus
	if err := json.Unmarshal(data, &s); err != nil {
		return nil, err
	}
	return &s, nil
}

func saveStageStatus(path string, status StageStatus) error {
	data, err := json.MarshalIndent(status, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0644)
}
GOEOF

cat > report.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
)

type Report struct {
	Experiments    []ExperimentResult            `json:"experiments"`
	MetricSummary  map[string]MetricStats        `json:"metric_summary"`
	MetricRankings map[string][]RankedExperiment `json:"metric_rankings"`
	BestExperiment string                        `json:"best_experiment"`
}

type ExperimentResult struct {
	ID      string             `json:"id"`
	Metrics map[string]float64 `json:"metrics"`
}

type MetricStats struct {
	Mean float64 `json:"mean"`
	Std  float64 `json:"std"`
	Min  float64 `json:"min"`
	Max  float64 `json:"max"`
}

type RankedExperiment struct {
	ID    string  `json:"id"`
	Value float64 `json:"value"`
	Rank  int     `json:"rank"`
}

func cmdReport(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe report <pipeline.yaml>")
	}
	p, err := loadPipeline(args[0])
	if err != nil {
		return err
	}
	stateDir := filepath.Join(".mlpipe", "state")
	entries, err := os.ReadDir(stateDir)
	if err != nil {
		return fmt.Errorf("no experiments found: %w", err)
	}

	objectives := make(map[string]string)
	for _, stage := range p.Stages {
		for _, m := range stage.Metrics {
			if m.Objective != "" && m.Objective != "report" {
				objectives[m.Name] = m.Objective
			}
		}
	}

	var experiments []ExperimentResult
	allMetricValues := make(map[string][]float64)

	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		expDir := filepath.Join(stateDir, entry.Name())
		metrics := make(map[string]float64)
		stageFiles, _ := os.ReadDir(expDir)
		for _, sf := range stageFiles {
			if filepath.Ext(sf.Name()) != ".json" {
				continue
			}
			data, err := os.ReadFile(filepath.Join(expDir, sf.Name()))
			if err != nil {
				continue
			}
			var status StageStatus
			if err := json.Unmarshal(data, &status); err != nil {
				continue
			}
			for _, m := range status.Metrics {
				metrics[m.Name] = m.Value
				allMetricValues[m.Name] = append(allMetricValues[m.Name], m.Value)
			}
		}
		experiments = append(experiments, ExperimentResult{
			ID:      entry.Name(),
			Metrics: metrics,
		})
	}

	sort.Slice(experiments, func(i, j int) bool {
		return experiments[i].ID < experiments[j].ID
	})

	metricSummary := make(map[string]MetricStats)
	for name, values := range allMetricValues {
		metricSummary[name] = computeStats(values)
	}

	metricRankings := make(map[string][]RankedExperiment)
	for metric, objective := range objectives {
		var ranked []RankedExperiment
		for _, exp := range experiments {
			if val, ok := exp.Metrics[metric]; ok {
				ranked = append(ranked, RankedExperiment{ID: exp.ID, Value: val})
			}
		}
		sort.Slice(ranked, func(i, j int) bool {
			if objective == "maximize" {
				return ranked[i].Value > ranked[j].Value
			}
			return ranked[i].Value < ranked[j].Value
		})
		for i := range ranked {
			ranked[i].Rank = i + 1
		}
		metricRankings[metric] = ranked
	}

	bestExp := findBestExperiment(experiments, metricRankings)

	report := Report{
		Experiments:    experiments,
		MetricSummary:  metricSummary,
		MetricRankings: metricRankings,
		BestExperiment: bestExp,
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(report)
}

func computeStats(values []float64) MetricStats {
	if len(values) == 0 {
		return MetricStats{}
	}
	sum := 0.0
	minV := values[0]
	maxV := values[0]
	for _, v := range values {
		sum += v
		if v < minV {
			minV = v
		}
		if v > maxV {
			maxV = v
		}
	}
	mean := sum / float64(len(values))
	varSum := 0.0
	for _, v := range values {
		diff := v - mean
		varSum += diff * diff
	}
	std := math.Sqrt(varSum / float64(len(values)))
	return MetricStats{Mean: mean, Std: std, Min: minV, Max: maxV}
}

func findBestExperiment(experiments []ExperimentResult, rankings map[string][]RankedExperiment) string {
	if len(experiments) == 0 {
		return ""
	}
	rankSums := make(map[string]float64)
	rankCount := make(map[string]int)
	for _, ranked := range rankings {
		for _, r := range ranked {
			rankSums[r.ID] += float64(r.Rank)
			rankCount[r.ID]++
		}
	}
	bestID := ""
	bestAvg := math.MaxFloat64
	for _, exp := range experiments {
		if count, ok := rankCount[exp.ID]; ok && count > 0 {
			avg := rankSums[exp.ID] / float64(count)
			if avg < bestAvg || (avg == bestAvg && exp.ID < bestID) {
				bestAvg = avg
				bestID = exp.ID
			}
		}
	}
	return bestID
}
GOEOF

cat > artifacts.go << 'GOEOF'
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

type ArtifactIndex struct {
	Entries []ArtifactEntry `json:"entries"`
}

type ArtifactEntry struct {
	ExperimentID string `json:"experiment_id"`
	StageName    string `json:"stage_name"`
	Path         string `json:"path"`
	Hash         string `json:"hash"`
	Size         int64  `json:"size"`
}

func cmdArtifacts(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe artifacts <pipeline.yaml> [--list] [--gc]")
	}
	pipelinePath := args[0]
	doList := false
	doGC := false
	for _, a := range args[1:] {
		switch a {
		case "--list":
			doList = true
		case "--gc":
			doGC = true
		}
	}
	if doGC {
		p, err := loadPipeline(pipelinePath)
		if err != nil {
			return err
		}
		return gcArtifacts(p)
	}
	if doList {
		return listArtifacts()
	}
	return listArtifacts()
}

func storeStageArtifacts(stage *Stage, expID string) {
	blobDir := filepath.Join(".mlpipe", "artifacts", "blobs")
	indexFile := filepath.Join(".mlpipe", "artifacts", "index.json")
	os.MkdirAll(blobDir, 0755)

	var index ArtifactIndex
	if data, err := os.ReadFile(indexFile); err == nil {
		json.Unmarshal(data, &index)
	}

	for _, output := range stage.Outputs {
		absPath := output.Path
		if !filepath.IsAbs(absPath) {
			absPath = filepath.Join("/app", output.Path)
		}

		info, statErr := os.Stat(absPath)
		if statErr != nil {
			continue
		}

		if info.IsDir() {
			filepath.Walk(absPath, func(path string, fi os.FileInfo, err error) error {
				if err != nil || fi.IsDir() {
					return nil
				}
				hash, size, herr := hashFile(path)
				if herr != nil {
					return nil
				}
				blobPath := filepath.Join(blobDir, hash)
				if _, serr := os.Stat(blobPath); os.IsNotExist(serr) {
					copyFile(path, blobPath)
				}
				relPath, _ := filepath.Rel("/app", path)
				index.Entries = append(index.Entries, ArtifactEntry{
					ExperimentID: expID,
					StageName:    stage.Name,
					Path:         relPath,
					Hash:         hash,
					Size:         size,
				})
				return nil
			})
		} else {
			hash, size, herr := hashFile(absPath)
			if herr != nil {
				continue
			}
			blobPath := filepath.Join(blobDir, hash)
			if _, serr := os.Stat(blobPath); os.IsNotExist(serr) {
				copyFile(absPath, blobPath)
			}
			index.Entries = append(index.Entries, ArtifactEntry{
				ExperimentID: expID,
				StageName:    stage.Name,
				Path:         output.Path,
				Hash:         hash,
				Size:         size,
			})
		}
	}

	data, _ := json.MarshalIndent(index, "", "  ")
	os.WriteFile(indexFile, data, 0644)
}

func hashFile(path string) (string, int64, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	size, err := io.Copy(h, f)
	if err != nil {
		return "", 0, err
	}
	return hex.EncodeToString(h.Sum(nil)), size, nil
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer out.Close()
	_, err = io.Copy(out, in)
	return err
}

func listArtifacts() error {
	indexFile := filepath.Join(".mlpipe", "artifacts", "index.json")
	data, err := os.ReadFile(indexFile)
	if err != nil {
		fmt.Println("{\"entries\": []}")
		return nil
	}
	var index ArtifactIndex
	if err := json.Unmarshal(data, &index); err != nil {
		return err
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(index)
}

func gcArtifacts(p *Pipeline) error {
	blobDir := filepath.Join(".mlpipe", "artifacts", "blobs")
	indexFile := filepath.Join(".mlpipe", "artifacts", "index.json")

	data, err := os.ReadFile(indexFile)
	if err != nil {
		fmt.Println("{\"reclaimed_bytes\": 0, \"remaining_blobs\": 0}")
		return nil
	}
	var index ArtifactIndex
	if err := json.Unmarshal(data, &index); err != nil {
		return err
	}

	stateDir := filepath.Join(".mlpipe", "state")
	completedExps := make(map[string]bool)
	if entries, err := os.ReadDir(stateDir); err == nil {
		for _, entry := range entries {
			if !entry.IsDir() {
				continue
			}
			expDir := filepath.Join(stateDir, entry.Name())
			stageFiles, _ := os.ReadDir(expDir)
			allDone := true
			hasStages := false
			for _, sf := range stageFiles {
				if filepath.Ext(sf.Name()) != ".json" {
					continue
				}
				hasStages = true
				sfData, _ := os.ReadFile(filepath.Join(expDir, sf.Name()))
				var status StageStatus
				json.Unmarshal(sfData, &status)
				if status.Status != "completed" && status.Status != "skipped" {
					allDone = false
					break
				}
			}
			if allDone && hasStages {
				completedExps[entry.Name()] = true
			}
		}
	}

	referencedHashes := make(map[string]bool)
	var keptEntries []ArtifactEntry
	for _, entry := range index.Entries {
		if completedExps[entry.ExperimentID] {
			referencedHashes[entry.Hash] = true
			keptEntries = append(keptEntries, entry)
		}
	}

	var reclaimedBytes int64
	blobs, _ := os.ReadDir(blobDir)
	for _, blob := range blobs {
		if !referencedHashes[blob.Name()] {
			blobPath := filepath.Join(blobDir, blob.Name())
			info, _ := blob.Info()
			if info != nil {
				reclaimedBytes += info.Size()
			}
			os.Remove(blobPath)
		}
	}

	index.Entries = keptEntries
	newData, _ := json.MarshalIndent(index, "", "  ")
	os.WriteFile(indexFile, newData, 0644)

	remaining := len(referencedHashes)
	fmt.Printf("{\"reclaimed_bytes\": %d, \"remaining_blobs\": %d}\n", reclaimedBytes, remaining)
	return nil
}
GOEOF

# Build the binary
go build -o mlpipe .
echo "mlpipe built successfully"
