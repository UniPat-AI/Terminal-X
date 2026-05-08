#!/bin/bash
set -e
cd /app

# Remove any existing Go files
rm -f *.go go.mod go.sum

cat > go.mod << 'MODEOF'
module mlpipe

go 1.21
MODEOF

##############################################################################
# main.go - Types, CLI dispatch, helpers
##############################################################################
cat > main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

// ---- Core types ----

type Dataset struct {
	Columns []string
	Types   map[string]string // "numeric" or "categorical"
	Rows    [][]string
}

type PipelineConfig struct {
	Pipeline PipelineMeta  `json:"pipeline"`
	Stages   []StageConfig `json:"stages"`
}

type PipelineMeta struct {
	Name      string            `json:"name"`
	Params    map[string]string `json:"params"`
	OnFailure string            `json:"on_failure,omitempty"`
}

type StageConfig struct {
	Name      string            `json:"name"`
	Type      string            `json:"type"`
	DependsOn []string          `json:"depends_on"`
	Inputs    map[string]string `json:"inputs"`
	Params    json.RawMessage   `json:"params"`
}

type CacheStats struct {
	Hits   int `json:"hits"`
	Misses int `json:"misses"`
}

type PipelineResult struct {
	Pipeline    string                   `json:"pipeline"`
	Status      string                   `json:"status"`
	CVFolds     *int                     `json:"cv_folds,omitempty"`
	Stages      map[string]*StageResult  `json:"stages"`
	FoldResults []FoldResult             `json:"fold_results,omitempty"`
	CVResults   *CVResults               `json:"cv_results,omitempty"`
	Artifacts   map[string]*ArtifactInfo `json:"artifacts"`
	CacheStatsV *CacheStats              `json:"cache_stats,omitempty"`
}

type FoldResult struct {
	Fold   int                     `json:"fold"`
	Status string                  `json:"status"`
	Stages map[string]*StageResult `json:"stages"`
}

type CVResults struct {
	Metrics map[string]CVMetric `json:"metrics"`
}

type CVMetric struct {
	Mean    float64   `json:"mean"`
	Std     float64   `json:"std"`
	PerFold []float64 `json:"per_fold"`
}

type StageResult struct {
	Status   string            `json:"status"`
	CacheHit bool              `json:"cache_hit,omitempty"`
	Duration int64             `json:"duration_ms"`
	Outputs  map[string]string `json:"outputs"`
	Error    string            `json:"error,omitempty"`
}

type ArtifactInfo struct {
	Stage   string                 `json:"stage"`
	Port    string                 `json:"port"`
	Type    string                 `json:"type"`
	Summary map[string]interface{} `json:"summary"`
}

type TrainedModel struct {
	Algorithm        string
	Target           string
	Features         []string
	Hyperparams      map[string]interface{}
	ModelData        interface{}
	IsClassification bool
	PredictScores    func(features [][]float64) []float64
}

type EnsembleModel struct {
	Strategy  string          `json:"strategy"`
	Target    string          `json:"target"`
	SubModels []*TrainedModel `json:"-"`
	NModels   int             `json:"n_models"`
	Algorithm string          `json:"algorithm"`
}

type EvalReport struct {
	Metrics map[string]interface{} `json:"metrics"`
	Pass    bool                   `json:"pass"`
}

type RegistryEntry struct {
	Name           string                        `json:"name"`
	Version        int                           `json:"version"`
	Stage          string                        `json:"stage"`
	Tags           []string                      `json:"tags"`
	Metrics        map[string]interface{}         `json:"metrics"`
	Hyperparams    map[string]interface{}         `json:"hyperparams"`
	ArtifactRefs   map[string]string              `json:"artifact_refs"`
	PromotionRules map[string]map[string]float64  `json:"promotion_rules,omitempty"`
	RegisteredAt   string                         `json:"registered_at"`
}

type ArtifactMeta struct {
	ID        string   `json:"id"`
	Stage     string   `json:"stage"`
	Port      string   `json:"port"`
	Type      string   `json:"type"`
	Inputs    []string `json:"inputs"`
	Outputs   []string `json:"outputs"`
	Timestamp int64    `json:"timestamp"`
}

type ValidationResult struct {
	Valid  bool     `json:"valid"`
	Errors []string `json:"errors"`
}

// ---- CLI ----

func main() {
	if len(os.Args) < 2 {
		exitError("usage: mlpipe <command> [args]")
	}
	cmd := os.Args[1]
	switch cmd {
	case "run":
		handleRun(os.Args[2:])
	case "validate":
		handleValidate(os.Args[2:])
	case "registry":
		handleRegistry(os.Args[2:])
	case "lineage":
		handleLineage(os.Args[2:])
	case "plan":
		handlePlan(os.Args[2:])
	case "history":
		handleHistory(os.Args[2:])
	case "diff":
		handleDiff(os.Args[2:])
	default:
		exitError(fmt.Sprintf("unknown command: %s", cmd))
	}
}

func handleRun(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe run <config.json> [--param key=value ...] [--cv K] [--no-cache] [--skip-stage <name> ...]")
	}

	var configPath string
	params := make(map[string]string)
	cvFolds := 0
	noCache := false
	var skipStages []string

	i := 0
	for i < len(args) {
		switch {
		case args[i] == "--param" && i+1 < len(args):
			i++
			parts := strings.SplitN(args[i], "=", 2)
			if len(parts) == 2 {
				params[parts[0]] = parts[1]
			}
		case args[i] == "--cv" && i+1 < len(args):
			i++
			v, err := strconv.Atoi(args[i])
			if err != nil {
				exitError(fmt.Sprintf("invalid cv folds: %s", args[i]))
			}
			if v < 2 {
				exitError("cv folds must be >= 2")
			}
			cvFolds = v
		case args[i] == "--no-cache":
			noCache = true
		case args[i] == "--skip-stage" && i+1 < len(args):
			i++
			skipStages = append(skipStages, args[i])
		default:
			if configPath == "" {
				configPath = args[i]
			}
		}
		i++
	}

	if configPath == "" {
		exitError("usage: mlpipe run <config.json> [--param key=value ...] [--cv K] [--no-cache] [--skip-stage <name> ...]")
	}

	data, err := os.ReadFile(configPath)
	if err != nil {
		exitError(fmt.Sprintf("file not found: %s", configPath))
	}
	config, err := ParsePipelineConfig(data)
	if err != nil {
		exitError(fmt.Sprintf("invalid config: %s", err.Error()))
	}
	for k, v := range params {
		if config.Pipeline.Params == nil {
			config.Pipeline.Params = make(map[string]string)
		}
		config.Pipeline.Params[k] = v
	}

	// Validate skip-stage names
	if len(skipStages) > 0 {
		stageNames := make(map[string]bool)
		for _, s := range config.Stages {
			stageNames[s.Name] = true
		}
		for _, name := range skipStages {
			if !stageNames[name] {
				exitError(fmt.Sprintf("unknown stage: %s", name))
			}
		}
	}

	if cvFolds > 0 {
		result := ExecutePipelineCV(config, cvFolds, noCache, skipStages)
		jsonOutput(result)
	} else {
		result := ExecutePipeline(config, noCache, skipStages)
		jsonOutput(result)
	}
}

func handleValidate(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe validate <config.json> [--param key=value ...]")
	}

	var configPath string
	params := make(map[string]string)

	i := 0
	for i < len(args) {
		switch {
		case args[i] == "--param" && i+1 < len(args):
			i++
			parts := strings.SplitN(args[i], "=", 2)
			if len(parts) == 2 {
				params[parts[0]] = parts[1]
			}
		default:
			if configPath == "" {
				configPath = args[i]
			}
		}
		i++
	}

	if configPath == "" {
		exitError("usage: mlpipe validate <config.json> [--param key=value ...]")
	}

	data, err := os.ReadFile(configPath)
	if err != nil {
		jsonOutput(ValidationResult{Valid: false, Errors: []string{fmt.Sprintf("file not found: %s", configPath)}})
		return
	}
	config, err := ParsePipelineConfig(data)
	if err != nil {
		jsonOutput(ValidationResult{Valid: false, Errors: []string{fmt.Sprintf("invalid JSON: %s", err.Error())}})
		return
	}
	for k, v := range params {
		if config.Pipeline.Params == nil {
			config.Pipeline.Params = make(map[string]string)
		}
		config.Pipeline.Params[k] = v
	}
	substituteParams(config)
	result := ValidateDAG(config)
	jsonOutput(result)
}

func handleRegistry(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe registry <subcommand> [args]")
	}
	switch args[0] {
	case "list":
		filters := make(map[string]string)
		for i := 1; i < len(args); i++ {
			switch args[i] {
			case "--name":
				if i+1 < len(args) { i++; filters["name"] = args[i] }
			case "--stage":
				if i+1 < len(args) { i++; filters["stage"] = args[i] }
			case "--tag":
				if i+1 < len(args) { i++; filters["tag"] = args[i] }
			}
		}
		result := RegistryList(filters)
		jsonOutput(result)
	case "info":
		if len(args) < 2 {
			exitError("usage: mlpipe registry info <name>:<version>")
		}
		name, version := parseNameVersion(args[1])
		entry, err := RegistryInfo(name, version)
		if err != nil {
			exitError(err.Error())
		}
		jsonOutput(entry)

	case "promote":
		if len(args) < 3 {
			exitError("usage: mlpipe registry promote <name>:<version> <stage> [--force]")
		}
		name, version := parseNameVersion(args[1])
		targetStage := args[2]
		force := false
		for i := 3; i < len(args); i++ {
			if args[i] == "--force" {
				force = true
			}
		}
		result := RegistryPromote(name, version, targetStage, force)
		jsonOutput(result)

	case "compare":
		if len(args) < 3 {
			exitError("usage: mlpipe registry compare <name>:<v1> <name>:<v2>")
		}
		name1, v1 := parseNameVersion(args[1])
		name2, v2 := parseNameVersion(args[2])
		if name1 != name2 {
			exitError("can only compare versions of the same model")
		}
		result, err := RegistryCompare(name1, v1, v2)
		if err != nil {
			exitError(err.Error())
		}
		jsonOutput(result)

	default:
		exitError(fmt.Sprintf("unknown registry subcommand: %s", args[0]))
	}
}

func handleLineage(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe lineage <artifact_id> [--direction up|down|both]")
	}
	artifactID := args[0]
	direction := "both"
	for i := 1; i < len(args); i++ {
		if args[i] == "--direction" && i+1 < len(args) {
			i++
			direction = args[i]
		}
	}
	result, err := QueryLineage(artifactID, direction)
	if err != nil {
		exitError(err.Error())
	}
	jsonOutput(result)
}

func handleHistory(args []string) {
	filterPipeline := ""
	filterStatus := ""
	limit := 0

	i := 0
	for i < len(args) {
		switch {
		case args[i] == "--pipeline" && i+1 < len(args):
			i++
			filterPipeline = args[i]
		case args[i] == "--status" && i+1 < len(args):
			i++
			filterStatus = args[i]
		case args[i] == "--limit" && i+1 < len(args):
			i++
			v, err := strconv.Atoi(args[i])
			if err == nil && v > 0 {
				limit = v
			}
		}
		i++
	}

	runsDir := ".mlpipe/runs"
	entries, err := os.ReadDir(runsDir)
	if err != nil {
		jsonOutput(map[string]interface{}{"runs": []interface{}{}, "count": 0})
		return
	}

	type RunSummary struct {
		RunID      string `json:"run_id"`
		Pipeline   string `json:"pipeline"`
		Status     string `json:"status"`
		StartedAt  string `json:"started_at"`
		DurationMs int64  `json:"duration_ms"`
		Mode       string `json:"mode"`
	}

	var runs []RunSummary

	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(runsDir, e.Name()))
		if err != nil {
			continue
		}
		var rec map[string]interface{}
		if err := json.Unmarshal(data, &rec); err != nil {
			continue
		}
		runID, _ := rec["run_id"].(string)
		pipeline, _ := rec["pipeline"].(string)
		status, _ := rec["status"].(string)
		startedAt, _ := rec["started_at"].(string)
		mode, _ := rec["mode"].(string)
		var durationMs int64
		if dm, ok := rec["duration_ms"]; ok {
			switch v := dm.(type) {
			case float64:
				durationMs = int64(v)
			case json.Number:
				i, _ := v.Int64()
				durationMs = i
			}
		}

		if filterPipeline != "" && pipeline != filterPipeline {
			continue
		}
		if filterStatus != "" && status != filterStatus {
			continue
		}

		runs = append(runs, RunSummary{
			RunID:      runID,
			Pipeline:   pipeline,
			Status:     status,
			StartedAt:  startedAt,
			DurationMs: durationMs,
			Mode:       mode,
		})
	}

	// Sort by run_id descending
	sort.Slice(runs, func(i, j int) bool {
		return runs[i].RunID > runs[j].RunID
	})

	if limit > 0 && len(runs) > limit {
		runs = runs[:limit]
	}
	if runs == nil {
		runs = []RunSummary{}
	}

	jsonOutput(map[string]interface{}{"runs": runs, "count": len(runs)})
}

func handleDiff(args []string) {
	if len(args) < 2 {
		exitError("usage: mlpipe diff <config1.json> <config2.json> [--param key=value ...]")
	}

	var configPath1, configPath2 string
	params := make(map[string]string)
	positional := 0

	i := 0
	for i < len(args) {
		switch {
		case args[i] == "--param" && i+1 < len(args):
			i++
			parts := strings.SplitN(args[i], "=", 2)
			if len(parts) == 2 {
				params[parts[0]] = parts[1]
			}
		default:
			if positional == 0 {
				configPath1 = args[i]
				positional++
			} else if positional == 1 {
				configPath2 = args[i]
				positional++
			}
		}
		i++
	}

	if configPath1 == "" || configPath2 == "" {
		exitError("usage: mlpipe diff <config1.json> <config2.json> [--param key=value ...]")
	}

	data1, err := os.ReadFile(configPath1)
	if err != nil {
		exitError(fmt.Sprintf("file not found: %s", configPath1))
	}
	data2, err := os.ReadFile(configPath2)
	if err != nil {
		exitError(fmt.Sprintf("file not found: %s", configPath2))
	}

	config1, err := ParsePipelineConfig(data1)
	if err != nil {
		exitError(fmt.Sprintf("invalid config %s: %s", configPath1, err.Error()))
	}
	config2, err := ParsePipelineConfig(data2)
	if err != nil {
		exitError(fmt.Sprintf("invalid config %s: %s", configPath2, err.Error()))
	}

	// Apply --param to both configs
	for k, v := range params {
		if config1.Pipeline.Params == nil {
			config1.Pipeline.Params = make(map[string]string)
		}
		config1.Pipeline.Params[k] = v
		if config2.Pipeline.Params == nil {
			config2.Pipeline.Params = make(map[string]string)
		}
		config2.Pipeline.Params[k] = v
	}

	substituteParams(config1)
	substituteParams(config2)

	result := computeDiff(config1, config2)
	jsonOutput(result)
}

func computeDiff(c1, c2 *PipelineConfig) map[string]interface{} {
	result := make(map[string]interface{})

	// Pipeline name
	if c1.Pipeline.Name != c2.Pipeline.Name {
		result["pipeline_name"] = map[string]interface{}{
			"old": c1.Pipeline.Name,
			"new": c2.Pipeline.Name,
		}
	}

	stages1 := make(map[string]StageConfig)
	stages2 := make(map[string]StageConfig)
	for _, s := range c1.Stages {
		stages1[s.Name] = s
	}
	for _, s := range c2.Stages {
		stages2[s.Name] = s
	}

	var added []string
	var removed []string
	var unchanged []string
	modified := make(map[string]interface{})

	for name := range stages2 {
		if _, ok := stages1[name]; !ok {
			added = append(added, name)
		}
	}
	for name := range stages1 {
		if _, ok := stages2[name]; !ok {
			removed = append(removed, name)
		}
	}
	sort.Strings(added)
	sort.Strings(removed)

	for name, s1 := range stages1 {
		s2, ok := stages2[name]
		if !ok {
			continue
		}
		diff := stagesDiff(s1, s2)
		if len(diff) == 0 {
			unchanged = append(unchanged, name)
		} else {
			modified[name] = diff
		}
	}
	sort.Strings(unchanged)

	if added == nil { added = []string{} }
	if removed == nil { removed = []string{} }
	if unchanged == nil { unchanged = []string{} }

	result["stages_added"] = added
	result["stages_removed"] = removed
	result["stages_modified"] = modified
	result["stages_unchanged"] = unchanged

	return result
}

func stagesDiff(s1, s2 StageConfig) map[string]interface{} {
	diff := make(map[string]interface{})

	if s1.Type != s2.Type {
		diff["type_changed"] = map[string]interface{}{
			"old": s1.Type,
			"new": s2.Type,
		}
	}

	// Compare params
	p1 := canonicalJSON(rawToInterface(s1.Params))
	p2 := canonicalJSON(rawToInterface(s2.Params))
	if p1 != p2 {
		var m1, m2 map[string]interface{}
		json.Unmarshal(s1.Params, &m1)
		json.Unmarshal(s2.Params, &m2)
		if m1 == nil { m1 = map[string]interface{}{} }
		if m2 == nil { m2 = map[string]interface{}{} }
		paramsChanged := make(map[string]interface{})
		allKeys := make(map[string]bool)
		for k := range m1 { allKeys[k] = true }
		for k := range m2 { allKeys[k] = true }
		for k := range allKeys {
			v1j, _ := json.Marshal(m1[k])
			v2j, _ := json.Marshal(m2[k])
			if string(v1j) != string(v2j) {
				paramsChanged[k] = map[string]interface{}{
					"old": m1[k],
					"new": m2[k],
				}
			}
		}
		if len(paramsChanged) > 0 {
			diff["params_changed"] = paramsChanged
		}
	}

	// Compare depends_on
	d1 := s1.DependsOn
	d2 := s2.DependsOn
	if d1 == nil { d1 = []string{} }
	if d2 == nil { d2 = []string{} }
	d1j, _ := json.Marshal(d1)
	d2j, _ := json.Marshal(d2)
	if string(d1j) != string(d2j) {
		diff["deps_changed"] = map[string]interface{}{
			"old": d1,
			"new": d2,
		}
	}

	// Compare inputs
	i1 := s1.Inputs
	i2 := s2.Inputs
	if i1 == nil { i1 = map[string]string{} }
	if i2 == nil { i2 = map[string]string{} }
	i1j, _ := json.Marshal(i1)
	i2j, _ := json.Marshal(i2)
	if string(i1j) != string(i2j) {
		diff["inputs_changed"] = map[string]interface{}{
			"old": i1,
			"new": i2,
		}
	}

	return diff
}

func rawToInterface(raw json.RawMessage) interface{} {
	if len(raw) == 0 {
		return map[string]interface{}{}
	}
	var v interface{}
	json.Unmarshal(raw, &v)
	if v == nil {
		return map[string]interface{}{}
	}
	return v
}

// ---- Helpers ----

func exitError(msg string) {
	errObj := map[string]string{"error": msg}
	data, _ := json.Marshal(errObj)
	fmt.Fprintln(os.Stderr, string(data))
	os.Exit(1)
}

func jsonOutput(v interface{}) {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		exitError(fmt.Sprintf("json marshal error: %s", err.Error()))
	}
	fmt.Println(string(data))
}

func parseNameVersion(s string) (string, int) {
	parts := strings.SplitN(s, ":", 2)
	if len(parts) != 2 {
		exitError(fmt.Sprintf("invalid format '%s', expected name:version", s))
	}
	v, err := strconv.Atoi(parts[1])
	if err != nil {
		exitError(fmt.Sprintf("invalid version '%s': %s", parts[1], err.Error()))
	}
	return parts[0], v
}

func toFloat(s string) (float64, bool) {
	v, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	return v, err == nil
}

func getFloatParam(params map[string]interface{}, key string, def float64) float64 {
	v, ok := params[key]
	if !ok {
		return def
	}
	switch val := v.(type) {
	case float64:
		return val
	case int:
		return float64(val)
	case json.Number:
		f, _ := val.Float64()
		return f
	}
	return def
}

func getIntParam(params map[string]interface{}, key string, def int) int {
	v, ok := params[key]
	if !ok {
		return def
	}
	switch val := v.(type) {
	case float64:
		return int(val)
	case int:
		return val
	case json.Number:
		i, _ := val.Int64()
		return int(i)
	}
	return def
}

func getStringParam(params map[string]interface{}, key string, def string) string {
	v, ok := params[key]
	if !ok {
		return def
	}
	if s, ok := v.(string); ok {
		return s
	}
	return def
}
GOEOF

##############################################################################
# pipeline.go - Config parsing, validation, execution (standard + CV)
##############################################################################
cat > pipeline.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

func ParsePipelineConfig(data []byte) (*PipelineConfig, error) {
	var config PipelineConfig
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, err
	}
	return &config, nil
}

func substituteParams(config *PipelineConfig) {
	if config.Pipeline.Params == nil {
		return
	}
	for i := range config.Stages {
		raw := string(config.Stages[i].Params)
		for k, v := range config.Pipeline.Params {
			raw = strings.ReplaceAll(raw, "${"+k+"}", v)
		}
		config.Stages[i].Params = json.RawMessage(raw)
		if config.Stages[i].Inputs != nil {
			for ik, iv := range config.Stages[i].Inputs {
				for k, v := range config.Pipeline.Params {
					iv = strings.ReplaceAll(iv, "${"+k+"}", v)
				}
				config.Stages[i].Inputs[ik] = iv
			}
		}
	}
}

var validStageTypes = map[string]bool{
	"data-source": true, "transform": true, "split": true,
	"train": true, "evaluate": true, "register": true, "ensemble": true,
}

var stageOutputPorts = map[string][]string{
	"data-source": {"data"},
	"transform":   {"data"},
	"split":       {"train", "test"},
	"train":       {"model", "predictions"},
	"evaluate":    {"report"},
	"register":    {"entry"},
	"ensemble":    {"predictions", "model"},
}

func ValidateDAG(config *PipelineConfig) ValidationResult {
	var errs []string
	names := make(map[string]int)

	for _, s := range config.Stages {
		names[s.Name]++
	}
	for n, c := range names {
		if c > 1 {
			errs = append(errs, fmt.Sprintf("duplicate stage name: '%s'", n))
		}
	}

	for _, s := range config.Stages {
		if !validStageTypes[s.Type] {
			errs = append(errs, fmt.Sprintf("stage '%s' has unknown type '%s'", s.Name, s.Type))
		}
		for _, dep := range s.DependsOn {
			if _, ok := names[dep]; !ok {
				errs = append(errs, fmt.Sprintf("stage '%s' references unknown dependency '%s'", s.Name, dep))
			}
		}
		for port, ref := range s.Inputs {
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) != 2 {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' has invalid reference '%s'", s.Name, port, ref))
				continue
			}
			srcStage, srcPort := parts[0], parts[1]
			if _, ok := names[srcStage]; !ok {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' references non-existent stage '%s'", s.Name, port, srcStage))
				continue
			}
			found := false
			for _, sc := range config.Stages {
				if sc.Name == srcStage {
					for _, p := range stageOutputPorts[sc.Type] {
						if p == srcPort {
							found = true
						}
					}
					break
				}
			}
			if !found {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' references non-existent output port '%s.%s'", s.Name, port, srcStage, srcPort))
			}
		}
	}

	cycle := detectCycle(config.Stages)
	if cycle != nil {
		errs = append(errs, fmt.Sprintf("cycle detected involving stages: %s", strings.Join(cycle, ", ")))
	}

	// Validate ensemble stages have >= 2 model inputs
	for _, s := range config.Stages {
		if s.Type == "ensemble" && s.Inputs != nil {
			modelCount := 0
			for port := range s.Inputs {
				if strings.HasPrefix(port, "model_") {
					modelCount++
				}
			}
			if modelCount < 2 {
				errs = append(errs, fmt.Sprintf("stage '%s' ensemble requires at least 2 model inputs", s.Name))
			}
		}
	}

	if len(errs) == 0 {
		return ValidationResult{Valid: true, Errors: []string{}}
	}
	return ValidationResult{Valid: false, Errors: errs}
}

func detectCycle(stages []StageConfig) []string {
	adj := make(map[string][]string)
	for _, s := range stages {
		adj[s.Name] = s.DependsOn
	}
	visited := make(map[string]int)
	var cycle []string

	var dfs func(n string) bool
	dfs = func(n string) bool {
		visited[n] = 1
		for _, dep := range adj[n] {
			if visited[dep] == 1 {
				cycle = append(cycle, dep, n)
				return true
			}
			if visited[dep] == 0 {
				if dfs(dep) {
					if len(cycle) > 0 && cycle[0] != cycle[len(cycle)-1] {
						cycle = append(cycle, n)
					}
					return true
				}
			}
		}
		visited[n] = 2
		return false
	}

	for _, s := range stages {
		if visited[s.Name] == 0 {
			if dfs(s.Name) {
				seen := make(map[string]bool)
				var deduped []string
				for _, c := range cycle {
					if !seen[c] {
						seen[c] = true
						deduped = append(deduped, c)
					}
				}
				return deduped
			}
		}
	}
	return nil
}

func topoSort(stages []StageConfig) ([]StageConfig, error) {
	nameToStage := make(map[string]StageConfig)
	inDegree := make(map[string]int)
	adj := make(map[string][]string)

	for _, s := range stages {
		nameToStage[s.Name] = s
		inDegree[s.Name] = 0
	}
	for _, s := range stages {
		for _, dep := range s.DependsOn {
			adj[dep] = append(adj[dep], s.Name)
			inDegree[s.Name]++
		}
	}

	var queue []string
	for _, s := range stages {
		if inDegree[s.Name] == 0 {
			queue = append(queue, s.Name)
		}
	}

	var sorted []StageConfig
	for len(queue) > 0 {
		n := queue[0]
		queue = queue[1:]
		sorted = append(sorted, nameToStage[n])
		for _, next := range adj[n] {
			inDegree[next]--
			if inDegree[next] == 0 {
				queue = append(queue, next)
			}
		}
	}

	if len(sorted) != len(stages) {
		return nil, fmt.Errorf("cycle detected")
	}
	return sorted, nil
}

// getPostSplitStages returns the set of stage names that are in the post-split subgraph.
// This includes the split stage itself and all stages that transitively depend on it.
func getPostSplitStages(stages []StageConfig, splitName string) map[string]bool {
	postSplit := map[string]bool{splitName: true}

	// Build adjacency: for each stage, which stages depend on it (via depends_on or inputs)
	stageMap := make(map[string]StageConfig)
	for _, s := range stages {
		stageMap[s.Name] = s
	}

	// Build reverse dependency map: stage -> stages that reference it
	dependents := make(map[string][]string)
	for _, s := range stages {
		for _, dep := range s.DependsOn {
			dependents[dep] = append(dependents[dep], s.Name)
		}
		for _, ref := range s.Inputs {
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) == 2 {
				srcStage := parts[0]
				// Add if not already in depends_on
				found := false
				for _, dep := range s.DependsOn {
					if dep == srcStage {
						found = true
						break
					}
				}
				if !found {
					dependents[srcStage] = append(dependents[srcStage], s.Name)
				}
			}
		}
	}

	// BFS from split stage
	queue := []string{splitName}
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		for _, dep := range dependents[cur] {
			if !postSplit[dep] {
				postSplit[dep] = true
				queue = append(queue, dep)
			}
		}
	}

	return postSplit
}

func resolveStageParams(stage StageConfig) map[string]interface{} {
	var params map[string]interface{}
	if len(stage.Params) > 0 {
		d := json.NewDecoder(strings.NewReader(string(stage.Params)))
		d.UseNumber()
		if err := d.Decode(&params); err != nil {
			return make(map[string]interface{})
		}
	}
	if params == nil {
		params = make(map[string]interface{})
	}
	return params
}

func ExecutePipeline(config *PipelineConfig, noCache bool, skipStages []string) *PipelineResult {
	substituteParams(config)
	runStart := time.Now()

	result := &PipelineResult{
		Pipeline:  config.Pipeline.Name,
		Status:    "success",
		Stages:    make(map[string]*StageResult),
		Artifacts: make(map[string]*ArtifactInfo),
	}
	if !noCache {
		result.CacheStatsV = &CacheStats{Hits: 0, Misses: 0}
	}

	sorted, err := topoSort(config.Stages)
	if err != nil {
		result.Status = "failed"
		return result
	}

	// Compute cascading skips from --skip-stage
	skipSet := make(map[string]bool)
	for _, name := range skipStages {
		skipSet[name] = true
	}
	skipChanged := true
	for skipChanged {
		skipChanged = false
		for _, stage := range sorted {
			if skipSet[stage.Name] {
				continue
			}
			for _, dep := range stage.DependsOn {
				if skipSet[dep] {
					skipSet[stage.Name] = true
					skipChanged = true
					break
				}
			}
			if !skipSet[stage.Name] {
				for _, ref := range stage.Inputs {
					parts := strings.SplitN(ref, ".", 2)
					if len(parts) == 2 && skipSet[parts[0]] {
						skipSet[stage.Name] = true
						skipChanged = true
						break
					}
				}
			}
		}
	}

	stageData := make(map[string]map[string]interface{})
	failedStages := make(map[string]bool)
	stageCacheKeys := make(map[string]string) // stage name -> cache key
	ts := time.Now().Unix()
	onFailure := config.Pipeline.OnFailure

	for _, stage := range sorted {
		sr := &StageResult{
			Outputs: make(map[string]string),
		}
		result.Stages[stage.Name] = sr

		// Skip explicitly skipped stages
		if skipSet[stage.Name] {
			sr.Status = "skipped"
			sr.Duration = 0
			continue
		}

		// In stop mode, if any stage already failed, skip remaining stages
		if onFailure != "continue" && result.Status == "failed" {
			sr.Status = "skipped"
			continue
		}

		skipped := false
		for _, dep := range stage.DependsOn {
			if failedStages[dep] {
				skipped = true
				break
			}
		}
		if !skipped {
			// Also check inputs references
			for _, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 && failedStages[parts[0]] {
					skipped = true
					break
				}
			}
		}
		if skipped {
			sr.Status = "skipped"
			failedStages[stage.Name] = true
			continue
		}

		// Compute cache key
		cacheKey := computeStageCacheKey(stage, stageCacheKeys, -1)

		// Check cache (register stages are never cached - they have side effects)
		if !noCache && cacheKey != "" && stage.Type != "register" {
			cached, ok := LoadCacheEntry(cacheKey)
			if ok {
				// Cache hit
				sr.Status = "success"
				sr.CacheHit = true
				sr.Duration = 0
				result.CacheStatsV.Hits++

				stageData[stage.Name] = cached
				stageCacheKeys[stage.Name] = cacheKey

				for port, val := range cached {
					artID := fmt.Sprintf("%s-%s-%s-%d", config.Pipeline.Name, stage.Name, port, ts)
					sr.Outputs[port] = artID
					artInfo := buildArtifactInfo(stage.Name, port, val)
					result.Artifacts[artID] = artInfo

					var inputArtIDs []string
					for _, ref := range stage.Inputs {
						parts := strings.SplitN(ref, ".", 2)
						if len(parts) == 2 {
							if sr2, ok := result.Stages[parts[0]]; ok {
								if aid, ok := sr2.Outputs[parts[1]]; ok {
									inputArtIDs = append(inputArtIDs, aid)
								}
							}
						}
					}
					SaveArtifactMeta(ArtifactMeta{
						ID: artID, Stage: stage.Name, Port: port,
						Type: artInfo.Type, Inputs: inputArtIDs, Outputs: []string{}, Timestamp: ts,
					})
				}
				continue
			}
		}

		// Cache miss - execute
		inputs := resolveInputs(stage, stageData)
		start := time.Now()
		outputs, execErr := executeStage(stage, inputs)
		sr.Duration = time.Since(start).Milliseconds()

		if execErr != nil {
			sr.Status = "failed"
			sr.Error = execErr.Error()
			failedStages[stage.Name] = true
			if onFailure != "continue" {
				result.Status = "failed"
			}
			if !noCache {
				result.CacheStatsV.Misses++
			}
			continue
		}

		sr.Status = "success"
		if !noCache {
			result.CacheStatsV.Misses++
		}
		stageData[stage.Name] = outputs
		stageCacheKeys[stage.Name] = cacheKey

		// Write cache
		if !noCache && cacheKey != "" {
			WriteCacheEntry(cacheKey, stage.Name, stage.Type, outputs)
		}

		for port, val := range outputs {
			artID := fmt.Sprintf("%s-%s-%s-%d", config.Pipeline.Name, stage.Name, port, ts)
			sr.Outputs[port] = artID
			artInfo := buildArtifactInfo(stage.Name, port, val)
			result.Artifacts[artID] = artInfo

			var inputArtIDs []string
			for _, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 {
					if sr2, ok := result.Stages[parts[0]]; ok {
						if aid, ok := sr2.Outputs[parts[1]]; ok {
							inputArtIDs = append(inputArtIDs, aid)
						}
					}
				}
			}
			SaveArtifactMeta(ArtifactMeta{
				ID: artID, Stage: stage.Name, Port: port,
				Type: artInfo.Type, Inputs: inputArtIDs, Outputs: []string{}, Timestamp: ts,
			})
		}
	}

	// In continue mode, check if any stage failed
	if config.Pipeline.OnFailure == "continue" {
		for _, sr := range result.Stages {
			if sr.Status == "failed" {
				result.Status = "failed"
				break
			}
		}
	}

	updateArtifactOutputs(result)

	runEnd := time.Now()
	writeRunHistory(config.Pipeline.Name, runStart, runEnd, result.Status, "standard", nil, noCache, skipStages, result.Stages, result.CacheStatsV, nil)

	return result
}

func ExecutePipelineCV(config *PipelineConfig, K int, noCache bool, skipStages []string) *PipelineResult {
	substituteParams(config)
	runStart := time.Now()

	// Validate CV requirements
	var splitStage *StageConfig
	splitCount := 0
	for i := range config.Stages {
		if config.Stages[i].Type == "split" {
			splitStage = &config.Stages[i]
			splitCount++
		}
	}
	if splitCount != 1 {
		exitError("cv mode requires exactly one split stage")
	}

	// Check for train and evaluate downstream of split
	postSplit := getPostSplitStages(config.Stages, splitStage.Name)
	hasTrainDown := false
	hasEvalDown := false
	for _, s := range config.Stages {
		if postSplit[s.Name] && s.Type == "train" {
			hasTrainDown = true
		}
		if postSplit[s.Name] && s.Type == "evaluate" {
			hasEvalDown = true
		}
	}
	if !hasTrainDown || !hasEvalDown {
		exitError("cv mode requires train and evaluate stages downstream of the split stage")
	}

	sorted, err := topoSort(config.Stages)
	if err != nil {
		exitError("invalid pipeline: cycle detected")
	}

	// Compute cascading skips from --skip-stage
	cvSkipSet := make(map[string]bool)
	for _, name := range skipStages {
		cvSkipSet[name] = true
	}
	cvSkipChanged := true
	for cvSkipChanged {
		cvSkipChanged = false
		for _, stage := range sorted {
			if cvSkipSet[stage.Name] {
				continue
			}
			for _, dep := range stage.DependsOn {
				if cvSkipSet[dep] {
					cvSkipSet[stage.Name] = true
					cvSkipChanged = true
					break
				}
			}
			if !cvSkipSet[stage.Name] {
				for _, ref := range stage.Inputs {
					parts := strings.SplitN(ref, ".", 2)
					if len(parts) == 2 && cvSkipSet[parts[0]] {
						cvSkipSet[stage.Name] = true
						cvSkipChanged = true
						break
					}
				}
			}
		}
	}

	// Separate into pre-split and post-split
	var preSplitStages []StageConfig
	var postSplitStages []StageConfig
	for _, s := range sorted {
		if postSplit[s.Name] {
			postSplitStages = append(postSplitStages, s)
		} else {
			preSplitStages = append(preSplitStages, s)
		}
	}

	cvFolds := K
	result := &PipelineResult{
		Pipeline:    config.Pipeline.Name,
		Status:      "success",
		CVFolds:     &cvFolds,
		Stages:      make(map[string]*StageResult),
		FoldResults: make([]FoldResult, K),
		CVResults:   &CVResults{Metrics: make(map[string]CVMetric)},
		Artifacts:   make(map[string]*ArtifactInfo),
	}
	if !noCache {
		result.CacheStatsV = &CacheStats{Hits: 0, Misses: 0}
	}

	stageData := make(map[string]map[string]interface{})
	failedStages := make(map[string]bool)
	stageCacheKeys := make(map[string]string)
	ts := time.Now().Unix()

	// Execute pre-split stages
	for _, stage := range preSplitStages {
		sr := &StageResult{Outputs: make(map[string]string)}
		result.Stages[stage.Name] = sr

		// Skip explicitly or cascade-skipped stages
		if cvSkipSet[stage.Name] {
			sr.Status = "skipped"
			sr.Duration = 0
			continue
		}

		skipped := false
		for _, dep := range stage.DependsOn {
			if failedStages[dep] {
				skipped = true
				break
			}
		}
		if !skipped {
			for _, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 && failedStages[parts[0]] {
					skipped = true
					break
				}
			}
		}
		if skipped {
			sr.Status = "skipped"
			failedStages[stage.Name] = true
			continue
		}

		cacheKey := computeStageCacheKey(stage, stageCacheKeys, -1)

		if !noCache && cacheKey != "" && stage.Type != "register" {
			cached, ok := LoadCacheEntry(cacheKey)
			if ok {
				sr.Status = "success"
				sr.CacheHit = true
				sr.Duration = 0
				result.CacheStatsV.Hits++
				stageData[stage.Name] = cached
				stageCacheKeys[stage.Name] = cacheKey

				for port, val := range cached {
					artID := fmt.Sprintf("%s-%s-%s-%d", config.Pipeline.Name, stage.Name, port, ts)
					sr.Outputs[port] = artID
					artInfo := buildArtifactInfo(stage.Name, port, val)
					result.Artifacts[artID] = artInfo
					SaveArtifactMeta(ArtifactMeta{
						ID: artID, Stage: stage.Name, Port: port,
						Type: artInfo.Type, Inputs: []string{}, Outputs: []string{}, Timestamp: ts,
					})
				}
				continue
			}
		}

		inputs := resolveInputs(stage, stageData)
		start := time.Now()
		outputs, execErr := executeStage(stage, inputs)
		sr.Duration = time.Since(start).Milliseconds()

		if execErr != nil {
			sr.Status = "failed"
			sr.Error = execErr.Error()
			failedStages[stage.Name] = true
			result.Status = "failed"
			if !noCache {
				result.CacheStatsV.Misses++
			}
			continue
		}

		sr.Status = "success"
		if !noCache {
			result.CacheStatsV.Misses++
		}
		stageData[stage.Name] = outputs
		stageCacheKeys[stage.Name] = cacheKey

		if !noCache && cacheKey != "" {
			WriteCacheEntry(cacheKey, stage.Name, stage.Type, outputs)
		}

		for port, val := range outputs {
			artID := fmt.Sprintf("%s-%s-%s-%d", config.Pipeline.Name, stage.Name, port, ts)
			sr.Outputs[port] = artID
			artInfo := buildArtifactInfo(stage.Name, port, val)
			result.Artifacts[artID] = artInfo
			SaveArtifactMeta(ArtifactMeta{
				ID: artID, Stage: stage.Name, Port: port,
				Type: artInfo.Type, Inputs: []string{}, Outputs: []string{}, Timestamp: ts,
			})
		}
	}

	// Get the dataset arriving at the split stage
	splitInputs := resolveInputs(*splitStage, stageData)
	splitDS, splitDSOK := splitInputs["data"].(*Dataset)

	// Get split params
	splitParams := resolveStageParams(*splitStage)
	seed := getIntParam(splitParams, "seed", 42)
	stratifyCol := getStringParam(splitParams, "stratify", "")

	// Partition into K folds
	var folds [][]int
	if splitDSOK {
		folds = partitionKFold(splitDS, K, seed, stratifyCol)
	}

	// Collect per-fold metrics for CV aggregation
	// map[metricName][]float64  (one value per fold)
	foldMetrics := make(map[string][]float64)

	for foldIdx := 0; foldIdx < K; foldIdx++ {
		fr := FoldResult{
			Fold:   foldIdx,
			Status: "success",
			Stages: make(map[string]*StageResult),
		}

		foldStageData := make(map[string]map[string]interface{})
		foldFailedStages := make(map[string]bool)
		foldCacheKeys := make(map[string]string)

		// Copy pre-split data and cache keys
		for k, v := range stageData {
			foldStageData[k] = v
		}
		for k, v := range stageCacheKeys {
			foldCacheKeys[k] = v
		}
		for k, v := range failedStages {
			foldFailedStages[k] = v
		}

		// Build train/test for this fold
		if splitDSOK && folds != nil {
			var trainRows [][]string
			var testRows [][]string
			for fi := 0; fi < K; fi++ {
				for _, rowIdx := range folds[fi] {
					row := make([]string, len(splitDS.Rows[rowIdx]))
					copy(row, splitDS.Rows[rowIdx])
					if fi == foldIdx {
						testRows = append(testRows, row)
					} else {
						trainRows = append(trainRows, row)
					}
				}
			}
			trainDS := &Dataset{
				Columns: append([]string{}, splitDS.Columns...),
				Types:   copyTypes(splitDS.Types),
				Rows:    trainRows,
			}
			testDS := &Dataset{
				Columns: append([]string{}, splitDS.Columns...),
				Types:   copyTypes(splitDS.Types),
				Rows:    testRows,
			}
			foldStageData[splitStage.Name] = map[string]interface{}{
				"train": trainDS,
				"test":  testDS,
			}
		}

		// Track evaluate metrics for this fold
		foldEvalMetrics := make(map[string][]float64) // metricName -> values from multiple evaluate stages

		for _, stage := range postSplitStages {
			sr := &StageResult{Outputs: make(map[string]string)}
			fr.Stages[stage.Name] = sr

			// Skip explicitly or cascade-skipped stages
			if cvSkipSet[stage.Name] {
				sr.Status = "skipped"
				sr.Duration = 0
				continue
			}

			if stage.Name == splitStage.Name {
				// Split stage itself - just record the outputs we already have
				sr.Status = "success"
				sr.Duration = 0
				if !noCache {
					result.CacheStatsV.Misses++
				}

				if splitDSOK {
					splitOutputs := foldStageData[splitStage.Name]
					for port, val := range splitOutputs {
						artID := fmt.Sprintf("%s-%s-%s-%d-fold%d", config.Pipeline.Name, stage.Name, port, ts, foldIdx)
						sr.Outputs[port] = artID
						artInfo := buildArtifactInfo(stage.Name, port, val)
						result.Artifacts[artID] = artInfo
					}

					// Compute cache key for split in this fold
					ck := computeStageCacheKey(stage, foldCacheKeys, foldIdx)
					foldCacheKeys[stage.Name] = ck
				}
				continue
			}

			skipped := false
			for _, dep := range stage.DependsOn {
				if foldFailedStages[dep] {
					skipped = true
					break
				}
			}
			if !skipped {
				for _, ref := range stage.Inputs {
					parts := strings.SplitN(ref, ".", 2)
					if len(parts) == 2 && foldFailedStages[parts[0]] {
						skipped = true
						break
					}
				}
			}
			if skipped {
				sr.Status = "skipped"
				foldFailedStages[stage.Name] = true
				continue
			}

			cacheKey := computeStageCacheKey(stage, foldCacheKeys, foldIdx)

			if !noCache && cacheKey != "" && stage.Type != "register" {
				cached, ok := LoadCacheEntry(cacheKey)
				if ok {
					sr.Status = "success"
					sr.CacheHit = true
					sr.Duration = 0
					result.CacheStatsV.Hits++
					foldStageData[stage.Name] = cached
					foldCacheKeys[stage.Name] = cacheKey

					for port, val := range cached {
						artID := fmt.Sprintf("%s-%s-%s-%d-fold%d", config.Pipeline.Name, stage.Name, port, ts, foldIdx)
						sr.Outputs[port] = artID
						artInfo := buildArtifactInfo(stage.Name, port, val)
						result.Artifacts[artID] = artInfo
					}

					// Collect evaluate metrics from cache
					if stage.Type == "evaluate" {
						if reportVal, ok := cached["report"]; ok {
							if rep, ok := reportVal.(*EvalReport); ok {
								for mk, mv := range rep.Metrics {
									if fv, ok := toMetricFloat(mv); ok {
										foldEvalMetrics[mk] = append(foldEvalMetrics[mk], fv)
									}
								}
							}
						}
					}

					continue
				}
			}

			// Modify register stage params for CV fold
			stageToExec := stage
			if stage.Type == "register" {
				stageToExec = modifyRegisterForFold(stage, foldIdx)
			}

			inputs := resolveInputs(stageToExec, foldStageData)
			start := time.Now()
			outputs, execErr := executeStage(stageToExec, inputs)
			sr.Duration = time.Since(start).Milliseconds()

			if execErr != nil {
				sr.Status = "failed"
				sr.Error = execErr.Error()
				foldFailedStages[stage.Name] = true
				fr.Status = "failed"
				result.Status = "failed"
				if !noCache {
					result.CacheStatsV.Misses++
				}
				continue
			}

			sr.Status = "success"
			if !noCache {
				result.CacheStatsV.Misses++
			}
			foldStageData[stage.Name] = outputs
			foldCacheKeys[stage.Name] = cacheKey

			if !noCache && cacheKey != "" {
				WriteCacheEntry(cacheKey, stage.Name, stage.Type, outputs)
			}

			for port, val := range outputs {
				artID := fmt.Sprintf("%s-%s-%s-%d-fold%d", config.Pipeline.Name, stage.Name, port, ts, foldIdx)
				sr.Outputs[port] = artID
				artInfo := buildArtifactInfo(stage.Name, port, val)
				result.Artifacts[artID] = artInfo
			}

			// Collect evaluate metrics
			if stage.Type == "evaluate" {
				if reportVal, ok := outputs["report"]; ok {
					if rep, ok := reportVal.(*EvalReport); ok {
						for mk, mv := range rep.Metrics {
							if fv, ok := toMetricFloat(mv); ok {
								foldEvalMetrics[mk] = append(foldEvalMetrics[mk], fv)
							}
						}
					}
				}
			}
		}

		// Average multiple evaluate stage metrics within this fold, then add to foldMetrics
		for mk, vals := range foldEvalMetrics {
			avg := 0.0
			for _, v := range vals {
				avg += v
			}
			avg /= float64(len(vals))
			foldMetrics[mk] = append(foldMetrics[mk], avg)
		}

		result.FoldResults[foldIdx] = fr
	}

	// Compute CV aggregated metrics
	for metricName, perFold := range foldMetrics {
		// Ensure we have K values (fill 0 for missing folds)
		fullPerFold := make([]float64, K)
		copy(fullPerFold, perFold)

		meanVal := 0.0
		for _, v := range fullPerFold {
			meanVal += v
		}
		meanVal /= float64(K)

		variance := 0.0
		for _, v := range fullPerFold {
			d := v - meanVal
			variance += d * d
		}
		variance /= float64(K) // population std
		stdVal := math.Sqrt(variance)

		result.CVResults.Metrics[metricName] = CVMetric{
			Mean:    meanVal,
			Std:     stdVal,
			PerFold: fullPerFold,
		}
	}

	updateArtifactOutputs(result)

	runEnd := time.Now()
	cvFoldsVal := K
	writeRunHistory(config.Pipeline.Name, runStart, runEnd, result.Status, "cv", &cvFoldsVal, noCache, skipStages, result.Stages, result.CacheStatsV, result.FoldResults)

	return result
}

func modifyRegisterForFold(stage StageConfig, foldIdx int) StageConfig {
	// Deep copy params and modify model_name
	params := resolveStageParams(stage)
	if mn, ok := params["model_name"]; ok {
		if mns, ok := mn.(string); ok {
			params["model_name"] = fmt.Sprintf("%s-fold%d", mns, foldIdx)
		}
	}
	newParamsJSON, _ := json.Marshal(params)
	newStage := stage
	newStage.Params = json.RawMessage(newParamsJSON)
	return newStage
}

func toMetricFloat(v interface{}) (float64, bool) {
	switch val := v.(type) {
	case float64:
		return val, true
	case int:
		return float64(val), true
	case json.Number:
		f, err := val.Float64()
		return f, err == nil
	}
	return 0, false
}

func writeRunHistory(pipeline string, startTime, endTime time.Time, status, mode string, cvFolds *int, noCache bool, skipStages []string, stages map[string]*StageResult, cacheStats *CacheStats, foldResults []FoldResult) {
	ensureMLPipeDir()
	os.MkdirAll(".mlpipe/runs", 0755)

	tsMs := startTime.UnixNano() / int64(time.Millisecond)
	runID := fmt.Sprintf("%d", tsMs)
	durationMs := endTime.Sub(startTime).Milliseconds()

	if skipStages == nil {
		skipStages = []string{}
	}

	stageSummary := make(map[string]interface{})
	for name, sr := range stages {
		entry := map[string]interface{}{
			"status":      sr.Status,
			"cache_hit":   sr.CacheHit,
			"duration_ms": sr.Duration,
		}
		stageSummary[name] = entry
	}

	// For CV runs, add fold-level info
	if mode == "cv" && foldResults != nil {
		folds := make(map[string]interface{})
		for _, fr := range foldResults {
			foldStages := make(map[string]interface{})
			for sName, sr := range fr.Stages {
				foldStages[sName] = map[string]interface{}{
					"status":    sr.Status,
					"cache_hit": sr.CacheHit,
				}
			}
			folds[fmt.Sprintf("%d", fr.Fold)] = foldStages
		}
		stageSummary["folds"] = folds
	}

	var cacheStatsOut interface{}
	if noCache {
		cacheStatsOut = nil
	} else if cacheStats != nil {
		cacheStatsOut = map[string]interface{}{
			"hits":   cacheStats.Hits,
			"misses": cacheStats.Misses,
		}
	}

	var cvFoldsOut interface{}
	if cvFolds != nil {
		cvFoldsOut = *cvFolds
	}

	record := map[string]interface{}{
		"run_id":         runID,
		"pipeline":       pipeline,
		"started_at":     startTime.UTC().Format(time.RFC3339),
		"finished_at":    endTime.UTC().Format(time.RFC3339),
		"duration_ms":    durationMs,
		"status":         status,
		"mode":           mode,
		"cv_folds":       cvFoldsOut,
		"no_cache":       noCache,
		"skipped_stages": skipStages,
		"stage_summary":  stageSummary,
		"cache_stats":    cacheStatsOut,
	}

	data, _ := json.MarshalIndent(record, "", "  ")
	runFile := fmt.Sprintf(".mlpipe/runs/%s.json", runID)
	os.WriteFile(runFile, data, 0644)
}

func updateArtifactOutputs(result *PipelineResult) {
	artMetas := LoadArtifactMetas()
	for id, meta := range artMetas {
		for _, otherMeta := range artMetas {
			for _, inp := range otherMeta.Inputs {
				if inp == id {
					found := false
					for _, o := range meta.Outputs {
						if o == otherMeta.ID {
							found = true
						}
					}
					if !found {
						meta.Outputs = append(meta.Outputs, otherMeta.ID)
						artMetas[id] = meta
					}
				}
			}
		}
	}
	SaveAllArtifactMetas(artMetas)
}

func resolveInputs(stage StageConfig, stageData map[string]map[string]interface{}) map[string]interface{} {
	inputs := make(map[string]interface{})

	explicitInputs := stage.Inputs
	if explicitInputs == nil {
		explicitInputs = make(map[string]string)
	}

	if len(explicitInputs) == 0 {
		switch stage.Type {
		case "transform", "split":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if d, ok := sd["data"]; ok {
						inputs["data"] = d
						break
					}
					if d, ok := sd["train"]; ok {
						inputs["data"] = d
						break
					}
				}
			}
		case "train":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if d, ok := sd["data"]; ok {
						inputs["data"] = d
						break
					}
					if d, ok := sd["train"]; ok {
						inputs["data"] = d
						break
					}
				}
			}
		case "evaluate":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if m, ok := sd["model"]; ok {
						inputs["model"] = m
					}
					if d, ok := sd["test"]; ok {
						inputs["data"] = d
					} else if d, ok := sd["data"]; ok {
						if _, set := inputs["data"]; !set {
							inputs["data"] = d
						}
					}
				}
			}
		case "register":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if m, ok := sd["model"]; ok {
						inputs["model"] = m
					}
					if r, ok := sd["report"]; ok {
						inputs["report"] = r
					}
					if e, ok := sd["entry"]; ok {
						inputs["entry"] = e
					}
				}
			}
		case "ensemble":
			modelIdx := 0
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if m, ok := sd["model"]; ok {
						inputs[fmt.Sprintf("model_%d", modelIdx)] = m
						modelIdx++
					}
					if d, ok := sd["test"]; ok {
						inputs["data"] = d
					} else if d, ok := sd["data"]; ok {
						if _, set := inputs["data"]; !set {
							inputs["data"] = d
						}
					}
				}
			}
		}
	} else {
		for port, ref := range explicitInputs {
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) != 2 {
				continue
			}
			srcStage, srcPort := parts[0], parts[1]
			if sd, ok := stageData[srcStage]; ok {
				if val, ok := sd[srcPort]; ok {
					inputs[port] = val
				}
			}
		}
	}

	return inputs
}

func executeStage(stage StageConfig, inputs map[string]interface{}) (map[string]interface{}, error) {
	params := resolveStageParams(stage)

	switch stage.Type {
	case "data-source":
		return executeDataSource(params)
	case "transform":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeTransform(ds, params)
	case "split":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeSplit(ds, params)
	case "train":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeTrain(ds, params)
	case "evaluate":
		model, ok := inputs["model"].(*TrainedModel)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid model input", stage.Name)
		}
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeEvaluate(model, ds, params)
	case "register":
		model, _ := inputs["model"].(*TrainedModel)
		report, _ := inputs["report"].(*EvalReport)
		return executeRegister(model, report, params)
	case "ensemble":
		return executeEnsemble(stage, inputs)
	default:
		return nil, fmt.Errorf("unknown stage type: %s", stage.Type)
	}
}

func executeDataSource(params map[string]interface{}) (map[string]interface{}, error) {
	path := getStringParam(params, "path", "")
	if path == "" {
		return nil, fmt.Errorf("data-source: missing 'path' param")
	}

	var schema map[string]string
	if s, ok := params["schema"]; ok {
		if sm, ok := s.(map[string]interface{}); ok {
			schema = make(map[string]string)
			for k, v := range sm {
				if vs, ok := v.(string); ok {
					schema[k] = vs
				}
			}
		}
	}

	ds, err := LoadCSV(path, schema)
	if err != nil {
		return nil, fmt.Errorf("data-source: %s", err.Error())
	}

	return map[string]interface{}{"data": ds}, nil
}

func executeTransform(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	opsRaw, ok := params["operations"]
	if !ok {
		return map[string]interface{}{"data": ds}, nil
	}
	opsSlice, ok := opsRaw.([]interface{})
	if !ok {
		return nil, fmt.Errorf("transform: 'operations' must be an array")
	}

	current := ds.Copy()
	for _, opRaw := range opsSlice {
		opMap, ok := opRaw.(map[string]interface{})
		if !ok {
			return nil, fmt.Errorf("transform: each operation must be an object")
		}
		opName := getStringParam(opMap, "op", "")
		var err error
		current, err = ApplyTransform(current, opName, opMap)
		if err != nil {
			return nil, fmt.Errorf("transform op '%s': %s", opName, err.Error())
		}
	}

	return map[string]interface{}{"data": current}, nil
}

func executeSplit(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	ratio := getFloatParam(params, "ratio", 0.8)
	seed := getIntParam(params, "seed", 42)
	stratify := getStringParam(params, "stratify", "")

	train, test := SplitDataset(ds, ratio, seed, stratify)
	return map[string]interface{}{"train": train, "test": test}, nil
}

func executeTrain(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	algorithm := getStringParam(params, "algorithm", "")
	target := getStringParam(params, "target", "")
	if algorithm == "" || target == "" {
		return nil, fmt.Errorf("train: 'algorithm' and 'target' are required")
	}

	var features []string
	if f, ok := params["features"]; ok {
		if fs, ok := f.([]interface{}); ok {
			for _, fi := range fs {
				if s, ok := fi.(string); ok {
					features = append(features, s)
				}
			}
		}
	}

	hp := make(map[string]interface{})
	if h, ok := params["hyperparams"]; ok {
		if hm, ok := h.(map[string]interface{}); ok {
			hp = hm
		}
	}

	model, predictions, err := TrainModel(ds, algorithm, target, features, hp)
	if err != nil {
		return nil, fmt.Errorf("train: %s", err.Error())
	}

	return map[string]interface{}{"model": model, "predictions": predictions}, nil
}

func executeEvaluate(model *TrainedModel, ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	var metricNames []string
	if m, ok := params["metrics"]; ok {
		if ms, ok := m.([]interface{}); ok {
			for _, mi := range ms {
				if s, ok := mi.(string); ok {
					metricNames = append(metricNames, s)
				}
			}
		}
	}

	thresholds := make(map[string]float64)
	if t, ok := params["threshold"]; ok {
		if tm, ok := t.(map[string]interface{}); ok {
			for k, v := range tm {
				switch val := v.(type) {
				case float64:
					thresholds[k] = val
				case json.Number:
					f, _ := val.Float64()
					thresholds[k] = f
				}
			}
		}
	}

	predictions, scores := PredictDataset(model, ds)
	actuals := getColumnFloat(ds, model.Target)

	report := ComputeMetrics(predictions, scores, actuals, metricNames, thresholds, model.IsClassification)
	return map[string]interface{}{"report": report}, nil
}

func executeRegister(model *TrainedModel, report *EvalReport, params map[string]interface{}) (map[string]interface{}, error) {
	modelName := getStringParam(params, "model_name", "")
	if modelName == "" {
		return nil, fmt.Errorf("register: 'model_name' is required")
	}
	stage := getStringParam(params, "stage", "staging")

	var tags []string
	if t, ok := params["tags"]; ok {
		if ts, ok := t.([]interface{}); ok {
			for _, ti := range ts {
				if s, ok := ti.(string); ok {
					tags = append(tags, s)
				}
			}
		}
	}

	var promotionRules map[string]map[string]float64
	if pr, ok := params["promotion_rules"]; ok {
		if prm, ok := pr.(map[string]interface{}); ok {
			promotionRules = make(map[string]map[string]float64)
			for stg, v := range prm {
				if vm, ok := v.(map[string]interface{}); ok {
					promotionRules[stg] = make(map[string]float64)
					for mk, mv := range vm {
						switch val := mv.(type) {
						case float64:
							promotionRules[stg][mk] = val
						case json.Number:
							f, _ := val.Float64()
							promotionRules[stg][mk] = f
						}
					}
				}
			}
		}
	}

	metrics := make(map[string]interface{})
	hp := make(map[string]interface{})
	artRefs := make(map[string]string)

	if report != nil {
		metrics = report.Metrics
	}
	if model != nil {
		hp = model.Hyperparams
	}

	entry := RegisterModel(modelName, stage, tags, metrics, hp, artRefs, promotionRules)
	return map[string]interface{}{"entry": entry}, nil
}

func executeEnsemble(stage StageConfig, inputs map[string]interface{}) (map[string]interface{}, error) {
	var paramsMap map[string]interface{}
	if len(stage.Params) > 0 {
		json.Unmarshal(stage.Params, &paramsMap)
	}
	if paramsMap == nil {
		paramsMap = make(map[string]interface{})
	}

	strategy, _ := paramsMap["strategy"].(string)
	target, _ := paramsMap["target"].(string)

	if strategy == "" {
		return nil, fmt.Errorf("ensemble requires 'strategy' param")
	}
	if target == "" {
		return nil, fmt.Errorf("ensemble requires 'target' param")
	}

	// Get models and data from inputs
	var models []*TrainedModel
	var data *Dataset

	for key, val := range inputs {
		switch v := val.(type) {
		case *TrainedModel:
			models = append(models, v)
		case *Dataset:
			data = v
		default:
			_ = key
		}
	}

	if len(models) < 2 {
		return nil, fmt.Errorf("ensemble requires at least 2 models, got %d", len(models))
	}
	if data == nil {
		return nil, fmt.Errorf("ensemble requires a data input")
	}

	// Sort models by algorithm name for deterministic ordering
	sort.Slice(models, func(i, j int) bool {
		return models[i].Algorithm < models[j].Algorithm
	})

	// Generate predictions from each model
	allPreds := make([][]float64, len(models))
	for i, m := range models {
		X := extractFeatures(data, m.Features)
		preds, _ := predictAll(m, X)
		allPreds[i] = preds
	}

	nRows := len(data.Rows)
	ensemblePreds := make([]float64, nRows)

	switch strategy {
	case "vote":
		for r := 0; r < nRows; r++ {
			votes := make(map[float64]int)
			for i := range models {
				votes[allPreds[i][r]]++
			}
			maxVotes := 0
			bestClass := math.MaxFloat64
			for cls, count := range votes {
				if count > maxVotes || (count == maxVotes && cls < bestClass) {
					maxVotes = count
					bestClass = cls
				}
			}
			ensemblePreds[r] = bestClass
		}
	case "average":
		for r := 0; r < nRows; r++ {
			sum := 0.0
			for i := range models {
				sum += allPreds[i][r]
			}
			ensemblePreds[r] = sum / float64(len(models))
		}
	default:
		return nil, fmt.Errorf("unknown ensemble strategy: %s", strategy)
	}

	// Build predictions dataset
	predDS := &Dataset{
		Columns: []string{"prediction"},
		Types:   map[string]string{"prediction": "numeric"},
		Rows:    make([][]string, nRows),
	}
	for i, p := range ensemblePreds {
		predDS.Rows[i] = []string{strconv.FormatFloat(p, 'f', -1, 64)}
	}

	// Build ensemble model
	ensModel := &TrainedModel{
		Algorithm:        "ensemble",
		Target:           target,
		Features:         models[0].Features,
		IsClassification: strategy == "vote",
		Hyperparams:      map[string]interface{}{"strategy": strategy, "n_models": len(models)},
		ModelData:        &EnsembleModel{Strategy: strategy, Target: target, SubModels: models, Algorithm: "ensemble"},
	}

	outputs := map[string]interface{}{
		"predictions": predDS,
		"model":       ensModel,
	}
	return outputs, nil
}

func buildArtifactInfo(stageName, port string, val interface{}) *ArtifactInfo {
	artInfo := &ArtifactInfo{
		Stage: stageName,
		Port:  port,
	}

	switch v := val.(type) {
	case *Dataset:
		artInfo.Type = "dataset"
		colTypes := make([]string, len(v.Columns))
		for i, c := range v.Columns {
			if t, ok := v.Types[c]; ok {
				colTypes[i] = t
			} else {
				colTypes[i] = "numeric"
			}
		}
		artInfo.Summary = map[string]interface{}{
			"rows":         len(v.Rows),
			"columns":      len(v.Columns),
			"column_names": v.Columns,
			"column_types": colTypes,
		}
	case *TrainedModel:
		artInfo.Type = "model"
		artInfo.Summary = map[string]interface{}{
			"algorithm":   v.Algorithm,
			"target":      v.Target,
			"features":    v.Features,
			"hyperparams": v.Hyperparams,
		}
	case *EvalReport:
		artInfo.Type = "report"
		artInfo.Summary = map[string]interface{}{
			"metrics": v.Metrics,
			"pass":    v.Pass,
		}
	case *RegistryEntry:
		artInfo.Type = "entry"
		artInfo.Summary = map[string]interface{}{
			"name":    v.Name,
			"version": v.Version,
			"stage":   v.Stage,
		}
	default:
		artInfo.Type = "dataset"
		artInfo.Summary = map[string]interface{}{}
	}
	return artInfo
}

// resolveEdges builds edges from the config for use in plan command
func resolveEdges(config *PipelineConfig) []PlanEdge {
	var edges []PlanEdge
	stageMap := make(map[string]StageConfig)
	for _, s := range config.Stages {
		stageMap[s.Name] = s
	}

	for _, stage := range config.Stages {
		if stage.Inputs != nil && len(stage.Inputs) > 0 {
			for _, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 {
					edges = append(edges, PlanEdge{From: parts[0], To: stage.Name, Port: parts[1]})
				}
			}
		} else {
			// Implicit wiring based on depends_on
			for _, dep := range stage.DependsOn {
				if depStage, ok := stageMap[dep]; ok {
					ports := stageOutputPorts[depStage.Type]
					if len(ports) > 0 {
						switch stage.Type {
						case "transform", "split", "train":
							// gets data or train
							for _, p := range ports {
								if p == "data" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
									break
								}
								if p == "train" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
									break
								}
							}
						case "evaluate":
							for _, p := range ports {
								if p == "model" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								}
								if p == "test" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								} else if p == "data" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								}
							}
						case "register":
							for _, p := range ports {
								if p == "model" || p == "report" || p == "entry" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								}
							}
						case "ensemble":
							for _, p := range ports {
								if p == "model" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								}
								if p == "test" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								} else if p == "data" {
									edges = append(edges, PlanEdge{From: dep, To: stage.Name, Port: p})
								}
							}
						}
					}
				}
			}
		}
	}

	// Sort edges for deterministic output
	sort.Slice(edges, func(i, j int) bool {
		if edges[i].From != edges[j].From {
			return edges[i].From < edges[j].From
		}
		if edges[i].To != edges[j].To {
			return edges[i].To < edges[j].To
		}
		return edges[i].Port < edges[j].Port
	})

	return edges
}
GOEOF

##############################################################################
# data.go - Dataset ops, transforms, split, K-fold partition
##############################################################################
cat > data.go << 'GOEOF'
package main

import (
	"encoding/csv"
	"fmt"
	"math"
	"math/rand"
	"os"
	"sort"
	"strconv"
	"strings"
)

func (d *Dataset) Copy() *Dataset {
	nd := &Dataset{
		Columns: make([]string, len(d.Columns)),
		Types:   make(map[string]string),
		Rows:    make([][]string, len(d.Rows)),
	}
	copy(nd.Columns, d.Columns)
	for k, v := range d.Types {
		nd.Types[k] = v
	}
	for i, row := range d.Rows {
		nr := make([]string, len(row))
		copy(nr, row)
		nd.Rows[i] = nr
	}
	return nd
}

func colIndex(ds *Dataset, name string) int {
	for i, c := range ds.Columns {
		if c == name {
			return i
		}
	}
	return -1
}

func getColumnFloat(ds *Dataset, col string) []float64 {
	idx := colIndex(ds, col)
	if idx < 0 {
		return nil
	}
	vals := make([]float64, len(ds.Rows))
	for i, row := range ds.Rows {
		if idx < len(row) {
			vals[i], _ = strconv.ParseFloat(strings.TrimSpace(row[idx]), 64)
		}
	}
	return vals
}

func getColumnStrings(ds *Dataset, col string) []string {
	idx := colIndex(ds, col)
	if idx < 0 {
		return nil
	}
	vals := make([]string, len(ds.Rows))
	for i, row := range ds.Rows {
		if idx < len(row) {
			vals[i] = strings.TrimSpace(row[idx])
		}
	}
	return vals
}

func LoadCSV(path string, schema map[string]string) (*Dataset, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("file not found: %s", path)
	}
	defer f.Close()

	reader := csv.NewReader(f)
	reader.LazyQuotes = true
	reader.TrimLeadingSpace = true
	records, err := reader.ReadAll()
	if err != nil {
		return nil, fmt.Errorf("csv parse error: %s", err.Error())
	}
	if len(records) < 1 {
		return nil, fmt.Errorf("csv file is empty")
	}

	columns := make([]string, len(records[0]))
	for i, c := range records[0] {
		columns[i] = strings.TrimSpace(c)
	}

	rows := make([][]string, 0, len(records)-1)
	for _, rec := range records[1:] {
		row := make([]string, len(rec))
		for j, v := range rec {
			row[j] = strings.TrimSpace(v)
		}
		rows = append(rows, row)
	}

	types := make(map[string]string)
	if schema != nil {
		for k, v := range schema {
			types[k] = v
		}
	}
	for i, col := range columns {
		if _, ok := types[col]; ok {
			continue
		}
		allNumeric := true
		for _, row := range rows {
			if i < len(row) && row[i] != "" {
				if _, err := strconv.ParseFloat(row[i], 64); err != nil {
					allNumeric = false
					break
				}
			}
		}
		if allNumeric {
			types[col] = "numeric"
		} else {
			types[col] = "categorical"
		}
	}

	return &Dataset{Columns: columns, Types: types, Rows: rows}, nil
}

func ApplyTransform(ds *Dataset, op string, params map[string]interface{}) (*Dataset, error) {
	switch op {
	case "zscore":
		return applyZScore(ds, params)
	case "minmax":
		return applyMinMax(ds, params)
	case "onehot":
		return applyOneHot(ds, params)
	case "label_encode":
		return applyLabelEncode(ds, params)
	case "log":
		return applyLog(ds, params)
	case "polynomial":
		return applyPolynomial(ds, params)
	case "window_agg":
		return applyWindowAgg(ds, params)
	default:
		return nil, fmt.Errorf("unknown transform op: %s", op)
	}
}

func getColumns(params map[string]interface{}) []string {
	var cols []string
	if c, ok := params["columns"]; ok {
		if cs, ok := c.([]interface{}); ok {
			for _, ci := range cs {
				if s, ok := ci.(string); ok {
					cols = append(cols, s)
				}
			}
		}
	}
	return cols
}

func applyZScore(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		m := meanF(vals)
		std := stddevF(vals, m)
		for i := range result.Rows {
			if std == 0 {
				result.Rows[i][idx] = "0"
			} else {
				v := (vals[i] - m) / std
				result.Rows[i][idx] = formatFloat(v)
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyMinMax(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	minVal := 0.0
	maxVal := 1.0
	if v, ok := params["min"]; ok {
		switch vt := v.(type) {
		case float64:
			minVal = vt
		case int:
			minVal = float64(vt)
		}
	}
	if v, ok := params["max"]; ok {
		switch vt := v.(type) {
		case float64:
			maxVal = vt
		case int:
			maxVal = float64(vt)
		}
	}

	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		dataMin, dataMax := vals[0], vals[0]
		for _, v := range vals {
			if v < dataMin {
				dataMin = v
			}
			if v > dataMax {
				dataMax = v
			}
		}
		for i := range result.Rows {
			if dataMax == dataMin {
				result.Rows[i][idx] = formatFloat(minVal)
			} else {
				scaled := minVal + (vals[i]-dataMin)/(dataMax-dataMin)*(maxVal-minVal)
				result.Rows[i][idx] = formatFloat(scaled)
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyOneHot(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		uniqueVals := make(map[string]bool)
		for _, row := range result.Rows {
			if idx < len(row) {
				uniqueVals[row[idx]] = true
			}
		}
		sorted := make([]string, 0, len(uniqueVals))
		for v := range uniqueVals {
			sorted = append(sorted, v)
		}
		sort.Strings(sorted)

		newCols := make([]string, 0, len(result.Columns)+len(sorted)-1)
		newTypes := make(map[string]string)
		for i, c := range result.Columns {
			if i == idx {
				for _, v := range sorted {
					nc := col + "_" + v
					newCols = append(newCols, nc)
					newTypes[nc] = "numeric"
				}
			} else {
				newCols = append(newCols, c)
				newTypes[c] = result.Types[c]
			}
		}

		newRows := make([][]string, len(result.Rows))
		for i, row := range result.Rows {
			newRow := make([]string, 0, len(newCols))
			for j, c := range result.Columns {
				if j == idx {
					val := ""
					if j < len(row) {
						val = row[j]
					}
					for _, sv := range sorted {
						if val == sv {
							newRow = append(newRow, "1")
						} else {
							newRow = append(newRow, "0")
						}
					}
				} else {
					if j < len(row) {
						newRow = append(newRow, row[j])
					} else {
						newRow = append(newRow, "")
					}
					_ = c
				}
			}
			newRows[i] = newRow
		}

		result.Columns = newCols
		result.Types = newTypes
		result.Rows = newRows
	}
	return result, nil
}

func applyLabelEncode(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		uniqueVals := make(map[string]bool)
		for _, row := range result.Rows {
			if idx < len(row) {
				uniqueVals[row[idx]] = true
			}
		}
		sorted := make([]string, 0, len(uniqueVals))
		for v := range uniqueVals {
			sorted = append(sorted, v)
		}
		sort.Strings(sorted)
		mapping := make(map[string]int)
		for i, v := range sorted {
			mapping[v] = i
		}
		for i, row := range result.Rows {
			if idx < len(row) {
				result.Rows[i][idx] = strconv.Itoa(mapping[row[idx]])
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyLog(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		for i, v := range vals {
			if v <= 0 {
				return nil, fmt.Errorf("log transform: value %.6f in column '%s' is <= 0", v, col)
			}
			result.Rows[i][idx] = formatFloat(math.Log(v))
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyPolynomial(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	degree := getIntParam(params, "degree", 2)
	if degree < 1 {
		return nil, fmt.Errorf("polynomial: degree must be >= 1")
	}

	combos := generateCombinations(cols, degree)

	result := ds.Copy()
	for _, combo := range combos {
		colName := polyColName(combo)
		result.Columns = append(result.Columns, colName)
		result.Types[colName] = "numeric"

		for i, row := range result.Rows {
			val := 1.0
			for _, c := range combo {
				cidx := colIndex(ds, c)
				if cidx >= 0 && cidx < len(row) {
					v, _ := strconv.ParseFloat(row[cidx], 64)
					val *= v
				}
			}
			result.Rows[i] = append(result.Rows[i], formatFloat(val))
		}
	}

	return result, nil
}

func generateCombinations(cols []string, degree int) [][]string {
	sort.Strings(cols)
	var result [][]string
	var gen func(start int, current []string, remaining int)
	gen = func(start int, current []string, remaining int) {
		if remaining == 0 {
			if len(current) >= 2 || (len(current) == 1 && countOccurrences(current, current[0]) >= 2) {
				combo := make([]string, len(current))
				copy(combo, current)
				result = append(result, combo)
			}
			return
		}
		for i := start; i < len(cols); i++ {
			gen(i, append(current, cols[i]), remaining-1)
		}
	}

	for d := 2; d <= degree; d++ {
		gen(0, nil, d)
	}
	sort.Slice(result, func(i, j int) bool {
		si := strings.Join(result[i], ",")
		sj := strings.Join(result[j], ",")
		return si < sj
	})
	return result
}

func countOccurrences(slice []string, val string) int {
	count := 0
	for _, s := range slice {
		if s == val {
			count++
		}
	}
	return count
}

func polyColName(combo []string) string {
	counts := make(map[string]int)
	for _, c := range combo {
		counts[c]++
	}
	var parts []string
	seen := make(map[string]bool)
	for _, c := range combo {
		if seen[c] {
			continue
		}
		seen[c] = true
		if counts[c] > 1 {
			parts = append(parts, fmt.Sprintf("%s^%d", c, counts[c]))
		} else {
			parts = append(parts, c)
		}
	}
	return strings.Join(parts, "*")
}

func applyWindowAgg(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	col := getStringParam(params, "column", "")
	window := getIntParam(params, "window", 3)
	agg := getStringParam(params, "agg", "mean")

	if col == "" {
		return nil, fmt.Errorf("window_agg: 'column' is required")
	}

	result := ds.Copy()
	vals := getColumnFloat(result, col)
	if vals == nil {
		return nil, fmt.Errorf("window_agg: column '%s' not found", col)
	}

	newCol := fmt.Sprintf("%s_%s_w%d", col, agg, window)
	result.Columns = append(result.Columns, newCol)
	result.Types[newCol] = "numeric"

	for i := range result.Rows {
		start := i - window + 1
		if start < 0 {
			start = 0
		}
		windowVals := vals[start : i+1]
		var aggVal float64
		switch agg {
		case "mean":
			aggVal = meanF(windowVals)
		case "sum":
			for _, v := range windowVals {
				aggVal += v
			}
		case "max":
			aggVal = windowVals[0]
			for _, v := range windowVals[1:] {
				if v > aggVal {
					aggVal = v
				}
			}
		case "min":
			aggVal = windowVals[0]
			for _, v := range windowVals[1:] {
				if v < aggVal {
					aggVal = v
				}
			}
		}
		result.Rows[i] = append(result.Rows[i], formatFloat(aggVal))
	}

	return result, nil
}

func SplitDataset(ds *Dataset, ratio float64, seed int, stratifyCol string) (*Dataset, *Dataset) {
	n := len(ds.Rows)
	if n == 0 {
		return ds.Copy(), ds.Copy()
	}

	if stratifyCol != "" {
		return stratifiedSplit(ds, ratio, seed, stratifyCol)
	}

	indices := make([]int, n)
	for i := range indices {
		indices[i] = i
	}
	rng := rand.New(rand.NewSource(int64(seed)))
	for i := n - 1; i > 0; i-- {
		j := rng.Intn(i + 1)
		indices[i], indices[j] = indices[j], indices[i]
	}

	splitIdx := int(math.Floor(float64(n) * ratio))
	trainRows := make([][]string, splitIdx)
	testRows := make([][]string, n-splitIdx)
	for i := 0; i < splitIdx; i++ {
		trainRows[i] = make([]string, len(ds.Rows[indices[i]]))
		copy(trainRows[i], ds.Rows[indices[i]])
	}
	for i := splitIdx; i < n; i++ {
		testRows[i-splitIdx] = make([]string, len(ds.Rows[indices[i]]))
		copy(testRows[i-splitIdx], ds.Rows[indices[i]])
	}

	train := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: trainRows}
	test := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: testRows}
	return train, test
}

func stratifiedSplit(ds *Dataset, ratio float64, seed int, stratifyCol string) (*Dataset, *Dataset) {
	idx := colIndex(ds, stratifyCol)
	if idx < 0 {
		return SplitDataset(ds, ratio, seed, "")
	}

	classes := make(map[string][]int)
	for i, row := range ds.Rows {
		val := ""
		if idx < len(row) {
			val = row[idx]
		}
		classes[val] = append(classes[val], i)
	}

	rng := rand.New(rand.NewSource(int64(seed)))
	var trainIndices, testIndices []int

	sortedClasses := make([]string, 0, len(classes))
	for k := range classes {
		sortedClasses = append(sortedClasses, k)
	}
	sort.Strings(sortedClasses)

	for _, cls := range sortedClasses {
		indices := classes[cls]
		for i := len(indices) - 1; i > 0; i-- {
			j := rng.Intn(i + 1)
			indices[i], indices[j] = indices[j], indices[i]
		}
		splitIdx := int(math.Floor(float64(len(indices)) * ratio))
		trainIndices = append(trainIndices, indices[:splitIdx]...)
		testIndices = append(testIndices, indices[splitIdx:]...)
	}

	trainRows := make([][]string, len(trainIndices))
	for i, idx := range trainIndices {
		trainRows[i] = make([]string, len(ds.Rows[idx]))
		copy(trainRows[i], ds.Rows[idx])
	}
	testRows := make([][]string, len(testIndices))
	for i, idx := range testIndices {
		testRows[i] = make([]string, len(ds.Rows[idx]))
		copy(testRows[i], ds.Rows[idx])
	}

	train := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: trainRows}
	test := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: testRows}
	return train, test
}

// partitionKFold partitions a dataset into K folds using Fisher-Yates shuffle
func partitionKFold(ds *Dataset, K int, seed int, stratifyCol string) [][]int {
	n := len(ds.Rows)
	folds := make([][]int, K)

	if stratifyCol != "" {
		idx := colIndex(ds, stratifyCol)
		if idx >= 0 {
			// Stratified K-fold
			classes := make(map[string][]int)
			for i, row := range ds.Rows {
				val := ""
				if idx < len(row) {
					val = strings.TrimSpace(row[idx])
				}
				classes[val] = append(classes[val], i)
			}

			sortedClasses := make([]string, 0, len(classes))
			for k := range classes {
				sortedClasses = append(sortedClasses, k)
			}
			sort.Strings(sortedClasses)

			rng := rand.New(rand.NewSource(int64(seed)))
			for _, cls := range sortedClasses {
				indices := make([]int, len(classes[cls]))
				copy(indices, classes[cls])
				// Fisher-Yates shuffle
				for i := len(indices) - 1; i > 0; i-- {
					j := rng.Intn(i + 1)
					indices[i], indices[j] = indices[j], indices[i]
				}
				// Cyclic assignment
				for j, rowIdx := range indices {
					foldIdx := j % K
					folds[foldIdx] = append(folds[foldIdx], rowIdx)
				}
			}
			return folds
		}
	}

	// Non-stratified K-fold
	indices := make([]int, n)
	for i := range indices {
		indices[i] = i
	}
	rng := rand.New(rand.NewSource(int64(seed)))
	for i := n - 1; i > 0; i-- {
		j := rng.Intn(i + 1)
		indices[i], indices[j] = indices[j], indices[i]
	}
	for j, rowIdx := range indices {
		foldIdx := j % K
		folds[foldIdx] = append(folds[foldIdx], rowIdx)
	}

	return folds
}

func copyTypes(t map[string]string) map[string]string {
	nt := make(map[string]string)
	for k, v := range t {
		nt[k] = v
	}
	return nt
}

func meanF(vals []float64) float64 {
	if len(vals) == 0 {
		return 0
	}
	sum := 0.0
	for _, v := range vals {
		sum += v
	}
	return sum / float64(len(vals))
}

func stddevF(vals []float64, m float64) float64 {
	if len(vals) == 0 {
		return 0
	}
	sum := 0.0
	for _, v := range vals {
		d := v - m
		sum += d * d
	}
	return math.Sqrt(sum / float64(len(vals)))
}

func formatFloat(v float64) string {
	s := strconv.FormatFloat(v, 'f', -1, 64)
	return s
}
GOEOF

##############################################################################
# models.go - All 6 ML algorithms, prediction
##############################################################################
cat > models.go << 'GOEOF'
package main

import (
	"fmt"
	"math"
	"math/rand"
	"sort"
	"strconv"
	"strings"
)

func TrainModel(ds *Dataset, algorithm, target string, features []string, hp map[string]interface{}) (*TrainedModel, *Dataset, error) {
	targetIdx := colIndex(ds, target)
	if targetIdx < 0 {
		return nil, nil, fmt.Errorf("target column '%s' not found", target)
	}

	if len(features) == 0 {
		for _, c := range ds.Columns {
			if c != target && ds.Types[c] == "numeric" {
				features = append(features, c)
			}
		}
	}

	isClassification := detectClassification(ds, target, algorithm)

	X := extractFeatures(ds, features)
	y := getColumnFloat(ds, target)

	model := &TrainedModel{
		Algorithm:        algorithm,
		Target:           target,
		Features:         features,
		Hyperparams:      hp,
		IsClassification: isClassification,
	}

	var err error
	switch algorithm {
	case "linear-regression":
		err = trainLinearRegression(model, X, y)
	case "logistic-regression":
		err = trainLogisticRegression(model, X, y, hp)
	case "decision-tree":
		err = trainDecisionTree(model, X, y, hp, isClassification)
	case "random-forest":
		err = trainRandomForest(model, X, y, hp, isClassification)
	case "gradient-boost":
		err = trainGradientBoost(model, X, y, hp, isClassification)
	case "knn":
		err = trainKNN(model, X, y, hp)
	default:
		return nil, nil, fmt.Errorf("unknown algorithm: %s", algorithm)
	}

	if err != nil {
		return nil, nil, err
	}

	preds, _ := predictAll(model, X)
	predDS := &Dataset{
		Columns: []string{"prediction"},
		Types:   map[string]string{"prediction": "numeric"},
		Rows:    make([][]string, len(preds)),
	}
	for i, p := range preds {
		predDS.Rows[i] = []string{formatFloat(p)}
	}

	return model, predDS, nil
}

func detectClassification(ds *Dataset, target, algorithm string) bool {
	if algorithm == "linear-regression" {
		return false
	}
	if algorithm == "logistic-regression" {
		return true
	}
	vals := getColumnFloat(ds, target)
	for _, v := range vals {
		if v != 0 && v != 1 {
			return false
		}
	}
	return true
}

func extractFeatures(ds *Dataset, features []string) [][]float64 {
	X := make([][]float64, len(ds.Rows))
	for i, row := range ds.Rows {
		X[i] = make([]float64, len(features))
		for j, f := range features {
			idx := colIndex(ds, f)
			if idx >= 0 && idx < len(row) {
				X[i][j], _ = strconv.ParseFloat(strings.TrimSpace(row[idx]), 64)
			}
		}
	}
	return X
}

func PredictDataset(model *TrainedModel, ds *Dataset) ([]float64, []float64) {
	X := extractFeatures(ds, model.Features)
	return predictAll(model, X)
}

func predictAll(model *TrainedModel, X [][]float64) ([]float64, []float64) {
	preds := make([]float64, len(X))
	scores := make([]float64, len(X))

	switch model.Algorithm {
	case "linear-regression":
		coeffs := model.ModelData.([]float64)
		for i, row := range X {
			val := coeffs[0]
			for j, x := range row {
				if j+1 < len(coeffs) {
					val += coeffs[j+1] * x
				}
			}
			preds[i] = val
			scores[i] = val
		}
	case "logistic-regression":
		weights := model.ModelData.([]float64)
		for i, row := range X {
			z := weights[0]
			for j, x := range row {
				if j+1 < len(weights) {
					z += weights[j+1] * x
				}
			}
			s := sigmoid(z)
			scores[i] = s
			if s >= 0.5 {
				preds[i] = 1
			} else {
				preds[i] = 0
			}
		}
	case "decision-tree":
		tree := model.ModelData.(*DecisionTreeNode)
		for i, row := range X {
			val := predictTree(tree, row, model.Features)
			preds[i] = val
			scores[i] = val
		}
	case "random-forest":
		forest := model.ModelData.([]*DecisionTreeNode)
		for i, row := range X {
			var sum float64
			for _, tree := range forest {
				sum += predictTree(tree, row, model.Features)
			}
			avg := sum / float64(len(forest))
			scores[i] = avg
			if model.IsClassification {
				if avg >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = avg
			}
		}
	case "gradient-boost":
		gb := model.ModelData.(*GradientBoostModel)
		for i, row := range X {
			val := gb.InitPred
			for _, tree := range gb.Trees {
				val += gb.LR * predictTree(tree, row, model.Features)
			}
			scores[i] = val
			if model.IsClassification {
				s := sigmoid(val)
				scores[i] = s
				if s >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = val
			}
		}
	case "knn":
		kd := model.ModelData.(*KNNData)
		k := kd.K
		for i, row := range X {
			dists := make([]indexedDist, len(kd.X))
			for j, xj := range kd.X {
				d := euclidean(row, xj)
				dists[j] = indexedDist{j, d}
			}
			sort.Slice(dists, func(a, b int) bool {
				return dists[a].dist < dists[b].dist
			})
			kk := k
			if kk > len(dists) {
				kk = len(dists)
			}
			var sum float64
			for j := 0; j < kk; j++ {
				sum += kd.Y[dists[j].idx]
			}
			avg := sum / float64(kk)
			scores[i] = avg
			if model.IsClassification {
				if avg >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = avg
			}
		}
	case "ensemble":
		em, ok := model.ModelData.(*EnsembleModel)
		if ok && em.SubModels != nil && len(em.SubModels) > 0 {
			// Generate predictions from each sub-model and combine
			allSubPreds := make([][]float64, len(em.SubModels))
			for mi, sub := range em.SubModels {
				subPreds, _ := predictAll(sub, X)
				allSubPreds[mi] = subPreds
			}
			for i := range X {
				switch em.Strategy {
				case "vote":
					votes := make(map[float64]int)
					for mi := range em.SubModels {
						votes[allSubPreds[mi][i]]++
					}
					maxVotes := 0
					bestClass := 0.0
					for cls, count := range votes {
						if count > maxVotes || (count == maxVotes && cls < bestClass) {
							maxVotes = count
							bestClass = cls
						}
					}
					preds[i] = bestClass
					scores[i] = bestClass
				case "average":
					sum := 0.0
					for mi := range em.SubModels {
						sum += allSubPreds[mi][i]
					}
					avg := sum / float64(len(em.SubModels))
					preds[i] = avg
					scores[i] = avg
				}
			}
		}
	}

	return preds, scores
}

// ---- Linear Regression ----

func trainLinearRegression(model *TrainedModel, X [][]float64, y []float64) error {
	n := len(X)
	if n == 0 {
		return fmt.Errorf("no training data")
	}
	p := len(X[0]) + 1

	Xb := make([][]float64, n)
	for i := range X {
		Xb[i] = make([]float64, p)
		Xb[i][0] = 1
		copy(Xb[i][1:], X[i])
	}

	XtX := matMul(transpose(Xb), Xb)
	Xty := matVecMul(transpose(Xb), y)

	coeffs, err := solveLinearSystem(XtX, Xty)
	if err != nil {
		coeffs = make([]float64, p)
	}

	model.ModelData = coeffs
	return nil
}

// ---- Logistic Regression ----

func trainLogisticRegression(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}) error {
	lr := getFloatParam(hp, "learning_rate", 0.01)
	epochs := getIntParam(hp, "epochs", 1000)
	n := len(X)
	if n == 0 {
		return fmt.Errorf("no training data")
	}
	p := len(X[0]) + 1

	weights := make([]float64, p)

	for epoch := 0; epoch < epochs; epoch++ {
		grad := make([]float64, p)
		for i := range X {
			z := weights[0]
			for j, x := range X[i] {
				z += weights[j+1] * x
			}
			h := sigmoid(z)
			diff := h - y[i]
			grad[0] += diff
			for j, x := range X[i] {
				grad[j+1] += diff * x
			}
		}
		for j := range weights {
			weights[j] -= lr * grad[j] / float64(n)
		}
	}

	model.ModelData = weights
	return nil
}

func sigmoid(z float64) float64 {
	if z > 500 {
		return 1.0
	}
	if z < -500 {
		return 0.0
	}
	return 1.0 / (1.0 + math.Exp(-z))
}

// ---- Decision Tree ----

type DecisionTreeNode struct {
	IsLeaf    bool
	Value     float64
	Feature   int
	Threshold float64
	Left      *DecisionTreeNode
	Right     *DecisionTreeNode
}

func trainDecisionTree(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	maxDepth := getIntParam(hp, "max_depth", 10)
	minSamples := getIntParam(hp, "min_samples_split", 2)

	indices := make([]int, len(X))
	for i := range indices {
		indices[i] = i
	}

	tree := buildTree(X, y, indices, 0, maxDepth, minSamples, isClassification)
	model.ModelData = tree
	return nil
}

func buildTree(X [][]float64, y []float64, indices []int, depth, maxDepth, minSamples int, isClassification bool) *DecisionTreeNode {
	if len(indices) < minSamples || depth >= maxDepth {
		return &DecisionTreeNode{IsLeaf: true, Value: leafValue(y, indices, isClassification)}
	}

	if allSame(y, indices) {
		return &DecisionTreeNode{IsLeaf: true, Value: y[indices[0]]}
	}

	bestFeature, bestThreshold, bestScore := -1, 0.0, math.Inf(1)
	nFeatures := 0
	if len(X) > 0 {
		nFeatures = len(X[0])
	}

	for f := 0; f < nFeatures; f++ {
		vals := make([]float64, len(indices))
		for i, idx := range indices {
			vals[i] = X[idx][f]
		}
		thresholds := uniqueSorted(vals)
		for t := 0; t < len(thresholds)-1; t++ {
			thresh := (thresholds[t] + thresholds[t+1]) / 2
			var leftIdx, rightIdx []int
			for _, idx := range indices {
				if X[idx][f] <= thresh {
					leftIdx = append(leftIdx, idx)
				} else {
					rightIdx = append(rightIdx, idx)
				}
			}
			if len(leftIdx) == 0 || len(rightIdx) == 0 {
				continue
			}

			var score float64
			if isClassification {
				score = (float64(len(leftIdx))*gini(y, leftIdx) + float64(len(rightIdx))*gini(y, rightIdx)) / float64(len(indices))
			} else {
				score = (float64(len(leftIdx))*varianceCalc(y, leftIdx) + float64(len(rightIdx))*varianceCalc(y, rightIdx)) / float64(len(indices))
			}

			if score < bestScore {
				bestScore = score
				bestFeature = f
				bestThreshold = thresh
			}
		}
	}

	if bestFeature < 0 {
		return &DecisionTreeNode{IsLeaf: true, Value: leafValue(y, indices, isClassification)}
	}

	var leftIdx, rightIdx []int
	for _, idx := range indices {
		if X[idx][bestFeature] <= bestThreshold {
			leftIdx = append(leftIdx, idx)
		} else {
			rightIdx = append(rightIdx, idx)
		}
	}

	return &DecisionTreeNode{
		Feature:   bestFeature,
		Threshold: bestThreshold,
		Left:      buildTree(X, y, leftIdx, depth+1, maxDepth, minSamples, isClassification),
		Right:     buildTree(X, y, rightIdx, depth+1, maxDepth, minSamples, isClassification),
	}
}

func predictTree(node *DecisionTreeNode, x []float64, features []string) float64 {
	if node.IsLeaf {
		return node.Value
	}
	if node.Feature < len(x) && x[node.Feature] <= node.Threshold {
		return predictTree(node.Left, x, features)
	}
	return predictTree(node.Right, x, features)
}

func leafValue(y []float64, indices []int, isClassification bool) float64 {
	if len(indices) == 0 {
		return 0
	}
	if isClassification {
		counts := make(map[float64]int)
		for _, idx := range indices {
			counts[y[idx]]++
		}
		bestVal := 0.0
		bestCount := 0
		for v, c := range counts {
			if c > bestCount {
				bestCount = c
				bestVal = v
			}
		}
		return bestVal
	}
	sum := 0.0
	for _, idx := range indices {
		sum += y[idx]
	}
	return sum / float64(len(indices))
}

func allSame(y []float64, indices []int) bool {
	if len(indices) <= 1 {
		return true
	}
	first := y[indices[0]]
	for _, idx := range indices[1:] {
		if y[idx] != first {
			return false
		}
	}
	return true
}

func gini(y []float64, indices []int) float64 {
	counts := make(map[float64]int)
	for _, idx := range indices {
		counts[y[idx]]++
	}
	n := float64(len(indices))
	sum := 0.0
	for _, c := range counts {
		p := float64(c) / n
		sum += p * p
	}
	return 1 - sum
}

func varianceCalc(y []float64, indices []int) float64 {
	if len(indices) == 0 {
		return 0
	}
	m := 0.0
	for _, idx := range indices {
		m += y[idx]
	}
	m /= float64(len(indices))
	v := 0.0
	for _, idx := range indices {
		d := y[idx] - m
		v += d * d
	}
	return v / float64(len(indices))
}

func uniqueSorted(vals []float64) []float64 {
	sort.Float64s(vals)
	var result []float64
	for i, v := range vals {
		if i == 0 || v != vals[i-1] {
			result = append(result, v)
		}
	}
	return result
}

// ---- Random Forest ----

func trainRandomForest(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	nEstimators := getIntParam(hp, "n_estimators", 10)
	maxDepth := getIntParam(hp, "max_depth", 10)
	maxFeaturesStr := getStringParam(hp, "max_features", "sqrt")

	nFeatures := 0
	if len(X) > 0 {
		nFeatures = len(X[0])
	}

	maxFeatCount := nFeatures
	switch maxFeaturesStr {
	case "sqrt":
		maxFeatCount = int(math.Ceil(math.Sqrt(float64(nFeatures))))
	case "log2":
		maxFeatCount = int(math.Ceil(math.Log2(float64(nFeatures))))
	case "all":
		maxFeatCount = nFeatures
	}
	if maxFeatCount < 1 {
		maxFeatCount = 1
	}

	rng := rand.New(rand.NewSource(42))
	trees := make([]*DecisionTreeNode, nEstimators)

	for t := 0; t < nEstimators; t++ {
		bootstrapIdx := make([]int, len(X))
		for i := range bootstrapIdx {
			bootstrapIdx[i] = rng.Intn(len(X))
		}

		featureIdx := rng.Perm(nFeatures)[:maxFeatCount]
		sort.Ints(featureIdx)

		subX := make([][]float64, len(bootstrapIdx))
		for i, idx := range bootstrapIdx {
			subX[i] = make([]float64, maxFeatCount)
			for j, fi := range featureIdx {
				subX[i][j] = X[idx][fi]
			}
		}
		subY := make([]float64, len(bootstrapIdx))
		for i, idx := range bootstrapIdx {
			subY[i] = y[idx]
		}

		indices := make([]int, len(subX))
		for i := range indices {
			indices[i] = i
		}
		tree := buildTree(subX, subY, indices, 0, maxDepth, 2, isClassification)
		tree = remapTreeFeatures(tree, featureIdx)
		trees[t] = tree
	}

	model.ModelData = trees
	return nil
}

func remapTreeFeatures(node *DecisionTreeNode, featureMap []int) *DecisionTreeNode {
	if node == nil || node.IsLeaf {
		return node
	}
	mapped := &DecisionTreeNode{
		Feature:   featureMap[node.Feature],
		Threshold: node.Threshold,
		Left:      remapTreeFeatures(node.Left, featureMap),
		Right:     remapTreeFeatures(node.Right, featureMap),
	}
	return mapped
}

// ---- Gradient Boost ----

type GradientBoostModel struct {
	InitPred float64
	Trees    []*DecisionTreeNode
	LR       float64
}

func trainGradientBoost(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	nEstimators := getIntParam(hp, "n_estimators", 100)
	lr := getFloatParam(hp, "learning_rate", 0.1)
	maxDepth := getIntParam(hp, "max_depth", 3)

	var initPred float64
	if isClassification {
		posCount := 0.0
		for _, v := range y {
			posCount += v
		}
		p := posCount / float64(len(y))
		if p <= 0 {
			p = 1e-15
		}
		if p >= 1 {
			p = 1 - 1e-15
		}
		initPred = math.Log(p / (1 - p))
	} else {
		initPred = meanF(y)
	}

	preds := make([]float64, len(y))
	for i := range preds {
		preds[i] = initPred
	}

	trees := make([]*DecisionTreeNode, 0, nEstimators)

	for t := 0; t < nEstimators; t++ {
		residuals := make([]float64, len(y))
		if isClassification {
			for i := range y {
				p := sigmoid(preds[i])
				residuals[i] = y[i] - p
			}
		} else {
			for i := range y {
				residuals[i] = y[i] - preds[i]
			}
		}

		indices := make([]int, len(X))
		for i := range indices {
			indices[i] = i
		}
		tree := buildTree(X, residuals, indices, 0, maxDepth, 2, false)
		trees = append(trees, tree)

		for i, row := range X {
			preds[i] += lr * predictTree(tree, row, model.Features)
		}
	}

	model.ModelData = &GradientBoostModel{
		InitPred: initPred,
		Trees:    trees,
		LR:       lr,
	}
	return nil
}

// ---- KNN ----

type KNNData struct {
	X [][]float64
	Y []float64
	K int
}

type indexedDist struct {
	idx  int
	dist float64
}

func trainKNN(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}) error {
	k := getIntParam(hp, "k", 5)
	model.ModelData = &KNNData{X: X, Y: y, K: k}
	return nil
}

func euclidean(a, b []float64) float64 {
	sum := 0.0
	for i := range a {
		if i < len(b) {
			d := a[i] - b[i]
			sum += d * d
		}
	}
	return math.Sqrt(sum)
}

// ---- Matrix utilities ----

func transpose(m [][]float64) [][]float64 {
	if len(m) == 0 {
		return nil
	}
	rows, cols := len(m), len(m[0])
	t := make([][]float64, cols)
	for i := range t {
		t[i] = make([]float64, rows)
		for j := range t[i] {
			t[i][j] = m[j][i]
		}
	}
	return t
}

func matMul(a, b [][]float64) [][]float64 {
	if len(a) == 0 || len(b) == 0 {
		return nil
	}
	m, n, p := len(a), len(a[0]), len(b[0])
	result := make([][]float64, m)
	for i := range result {
		result[i] = make([]float64, p)
		for j := 0; j < p; j++ {
			for k := 0; k < n; k++ {
				result[i][j] += a[i][k] * b[k][j]
			}
		}
	}
	return result
}

func matVecMul(m [][]float64, v []float64) []float64 {
	result := make([]float64, len(m))
	for i, row := range m {
		for j, val := range row {
			if j < len(v) {
				result[i] += val * v[j]
			}
		}
	}
	return result
}

func solveLinearSystem(A [][]float64, b []float64) ([]float64, error) {
	n := len(b)
	if n == 0 {
		return nil, fmt.Errorf("empty system")
	}

	aug := make([][]float64, n)
	for i := range aug {
		aug[i] = make([]float64, n+1)
		copy(aug[i], A[i])
		aug[i][n] = b[i]
	}

	for i := 0; i < n; i++ {
		maxRow := i
		maxVal := math.Abs(aug[i][i])
		for k := i + 1; k < n; k++ {
			if math.Abs(aug[k][i]) > maxVal {
				maxVal = math.Abs(aug[k][i])
				maxRow = k
			}
		}
		aug[i], aug[maxRow] = aug[maxRow], aug[i]

		if math.Abs(aug[i][i]) < 1e-12 {
			aug[i][i] = 1e-12
		}

		for k := i + 1; k < n; k++ {
			factor := aug[k][i] / aug[i][i]
			for j := i; j <= n; j++ {
				aug[k][j] -= factor * aug[i][j]
			}
		}
	}

	x := make([]float64, n)
	for i := n - 1; i >= 0; i-- {
		x[i] = aug[i][n]
		for j := i + 1; j < n; j++ {
			x[i] -= aug[i][j] * x[j]
		}
		if math.Abs(aug[i][i]) < 1e-12 {
			x[i] = 0
		} else {
			x[i] /= aug[i][i]
		}
	}

	return x, nil
}
GOEOF

##############################################################################
# eval.go - Metrics computation
##############################################################################
cat > eval.go << 'GOEOF'
package main

import (
	"fmt"
	"math"
	"sort"
)

func ComputeMetrics(predictions, scores, actuals []float64, metricNames []string, thresholds map[string]float64, isClassification bool) *EvalReport {
	report := &EvalReport{
		Metrics: make(map[string]interface{}),
		Pass:    true,
	}

	for _, name := range metricNames {
		var val interface{}
		switch name {
		case "accuracy":
			val = accuracy(predictions, actuals)
		case "precision":
			val = precision(predictions, actuals)
		case "recall":
			val = recall(predictions, actuals)
		case "f1":
			val = f1Score(predictions, actuals)
		case "auc":
			val = aucROC(scores, actuals)
		case "logloss":
			val = logLoss(scores, actuals)
		case "confusion_matrix":
			val = confusionMatrix(predictions, actuals)
		case "mse":
			val = mse(predictions, actuals)
		case "rmse":
			val = rmse(predictions, actuals)
		case "mae":
			val = mae(predictions, actuals)
		case "r2":
			val = r2Score(predictions, actuals)
		case "mape":
			val = mape(predictions, actuals)
		}
		report.Metrics[name] = val

		if thresh, ok := thresholds[name]; ok {
			if fval, ok := val.(float64); ok {
				if fval < thresh {
					report.Pass = false
				}
			}
		}
	}

	return report
}

func accuracy(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	correct := 0
	for i := range preds {
		if preds[i] == actuals[i] {
			correct++
		}
	}
	return float64(correct) / float64(len(preds))
}

func confusionMatrixVals(preds, actuals []float64) (tp, fp, tn, fn int) {
	for i := range preds {
		if actuals[i] == 1 && preds[i] == 1 {
			tp++
		} else if actuals[i] == 0 && preds[i] == 1 {
			fp++
		} else if actuals[i] == 0 && preds[i] == 0 {
			tn++
		} else if actuals[i] == 1 && preds[i] == 0 {
			fn++
		}
	}
	return
}

func precision(preds, actuals []float64) float64 {
	tp, fp, _, _ := confusionMatrixVals(preds, actuals)
	if tp+fp == 0 {
		return 0
	}
	return float64(tp) / float64(tp+fp)
}

func recall(preds, actuals []float64) float64 {
	tp, _, _, fn := confusionMatrixVals(preds, actuals)
	if tp+fn == 0 {
		return 0
	}
	return float64(tp) / float64(tp+fn)
}

func f1Score(preds, actuals []float64) float64 {
	p := precision(preds, actuals)
	r := recall(preds, actuals)
	if p+r == 0 {
		return 0
	}
	return 2 * p * r / (p + r)
}

func aucROC(scores, actuals []float64) float64 {
	if len(scores) == 0 {
		return 0
	}
	type scoredItem struct {
		score  float64
		actual float64
	}
	items := make([]scoredItem, len(scores))
	for i := range scores {
		items[i] = scoredItem{scores[i], actuals[i]}
	}
	sort.Slice(items, func(i, j int) bool {
		return items[i].score > items[j].score
	})

	totalPos := 0.0
	totalNeg := 0.0
	for _, item := range items {
		if item.actual == 1 {
			totalPos++
		} else {
			totalNeg++
		}
	}
	if totalPos == 0 || totalNeg == 0 {
		return 0
	}

	auc := 0.0
	tpCount := 0.0
	fpCount := 0.0
	prevTPR := 0.0
	prevFPR := 0.0

	for i, item := range items {
		if item.actual == 1 {
			tpCount++
		} else {
			fpCount++
		}
		if i == len(items)-1 || items[i].score != items[i+1].score {
			tpr := tpCount / totalPos
			fpr := fpCount / totalNeg
			auc += (fpr - prevFPR) * (tpr + prevTPR) / 2
			prevTPR = tpr
			prevFPR = fpr
		}
	}

	return auc
}

func logLoss(scores, actuals []float64) float64 {
	if len(scores) == 0 {
		return 0
	}
	sum := 0.0
	for i := range scores {
		p := scores[i]
		if p < 1e-15 {
			p = 1e-15
		}
		if p > 1-1e-15 {
			p = 1 - 1e-15
		}
		sum += actuals[i]*math.Log(p) + (1-actuals[i])*math.Log(1-p)
	}
	return -sum / float64(len(scores))
}

func confusionMatrix(preds, actuals []float64) map[string]interface{} {
	// Collect all unique class labels
	labelSet := make(map[string]bool)
	for _, v := range actuals {
		labelSet[fmt.Sprintf("%g", v)] = true
	}
	for _, v := range preds {
		labelSet[fmt.Sprintf("%g", v)] = true
	}
	labels := make([]string, 0, len(labelSet))
	for l := range labelSet {
		labels = append(labels, l)
	}
	sort.Strings(labels)

	labelIdx := make(map[string]int)
	for i, l := range labels {
		labelIdx[l] = i
	}

	n := len(labels)
	matrix := make([][]int, n)
	for i := range matrix {
		matrix[i] = make([]int, n)
	}

	for i := range preds {
		aLabel := fmt.Sprintf("%g", actuals[i])
		pLabel := fmt.Sprintf("%g", preds[i])
		ai, aok := labelIdx[aLabel]
		pi, pok := labelIdx[pLabel]
		if aok && pok {
			matrix[ai][pi]++
		}
	}

	// Convert to []interface{} for JSON
	matrixIface := make([]interface{}, n)
	for i := range matrix {
		row := make([]interface{}, n)
		for j := range matrix[i] {
			row[j] = matrix[i][j]
		}
		matrixIface[i] = row
	}

	return map[string]interface{}{
		"labels": labels,
		"matrix": matrixIface,
	}
}

func mse(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	sum := 0.0
	for i := range preds {
		d := actuals[i] - preds[i]
		sum += d * d
	}
	return sum / float64(len(preds))
}

func rmse(preds, actuals []float64) float64 {
	return math.Sqrt(mse(preds, actuals))
}

func mae(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	sum := 0.0
	for i := range preds {
		sum += math.Abs(actuals[i] - preds[i])
	}
	return sum / float64(len(preds))
}

func r2Score(preds, actuals []float64) interface{} {
	if len(preds) == 0 {
		return nil
	}
	m := meanF(actuals)
	ssTot := 0.0
	ssRes := 0.0
	for i := range preds {
		ssRes += (actuals[i] - preds[i]) * (actuals[i] - preds[i])
		ssTot += (actuals[i] - m) * (actuals[i] - m)
	}
	if ssTot == 0 {
		if ssRes == 0 {
			return 1.0
		}
		return nil
	}
	return 1 - ssRes/ssTot
}

func mape(preds, actuals []float64) interface{} {
	count := 0
	sum := 0.0
	for i := range preds {
		if actuals[i] != 0 {
			sum += math.Abs(actuals[i]-preds[i]) / math.Abs(actuals[i])
			count++
		}
	}
	if count == 0 {
		return nil
	}
	return (sum / float64(count)) * 100
}
GOEOF

##############################################################################
# registry.go - Model registry (paths fixed to relative)
##############################################################################
cat > registry.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"time"
)

const registryPath = ".mlpipe/registry.json"

func ensureMLPipeDir() {
	os.MkdirAll(".mlpipe", 0755)
	os.MkdirAll(".mlpipe/runs", 0755)
}

func LoadRegistry() []RegistryEntry {
	data, err := os.ReadFile(registryPath)
	if err != nil {
		return []RegistryEntry{}
	}
	var entries []RegistryEntry
	if err := json.Unmarshal(data, &entries); err != nil {
		return []RegistryEntry{}
	}
	return entries
}

func SaveRegistry(entries []RegistryEntry) {
	ensureMLPipeDir()
	data, _ := json.MarshalIndent(entries, "", "  ")
	os.WriteFile(registryPath, data, 0644)
}

func RegisterModel(name, stage string, tags []string, metrics, hp map[string]interface{}, artRefs map[string]string, promotionRules map[string]map[string]float64) *RegistryEntry {
	entries := LoadRegistry()

	maxVersion := 0
	for _, e := range entries {
		if e.Name == name && e.Version > maxVersion {
			maxVersion = e.Version
		}
	}

	if tags == nil {
		tags = []string{}
	}
	if metrics == nil {
		metrics = make(map[string]interface{})
	}
	if hp == nil {
		hp = make(map[string]interface{})
	}
	if artRefs == nil {
		artRefs = make(map[string]string)
	}

	entry := RegistryEntry{
		Name:           name,
		Version:        maxVersion + 1,
		Stage:          stage,
		Tags:           tags,
		Metrics:        metrics,
		Hyperparams:    hp,
		ArtifactRefs:   artRefs,
		PromotionRules: promotionRules,
		RegisteredAt:   time.Now().UTC().Format(time.RFC3339),
	}

	entries = append(entries, entry)
	SaveRegistry(entries)
	return &entry
}

type RegistryListResult struct {
	Models []RegistryEntry `json:"models"`
	Count  int             `json:"count"`
}

func RegistryList(filters map[string]string) *RegistryListResult {
	entries := LoadRegistry()
	var result []RegistryEntry

	for _, e := range entries {
		match := true
		if name, ok := filters["name"]; ok && e.Name != name {
			match = false
		}
		if stage, ok := filters["stage"]; ok && e.Stage != stage {
			match = false
		}
		if tag, ok := filters["tag"]; ok {
			found := false
			for _, t := range e.Tags {
				if t == tag {
					found = true
					break
				}
			}
			if !found {
				match = false
			}
		}
		if match {
			result = append(result, e)
		}
	}

	sort.Slice(result, func(i, j int) bool {
		if result[i].Name != result[j].Name {
			return result[i].Name < result[j].Name
		}
		return result[i].Version > result[j].Version
	})

	if result == nil {
		result = []RegistryEntry{}
	}
	return &RegistryListResult{Models: result, Count: len(result)}
}

func RegistryInfo(name string, version int) (*RegistryEntry, error) {
	entries := LoadRegistry()
	for _, e := range entries {
		if e.Name == name && e.Version == version {
			return &e, nil
		}
	}
	return nil, fmt.Errorf("model not found: %s:%d", name, version)
}

type PromoteResult struct {
	Success       bool     `json:"success"`
	Message       string   `json:"message"`
	PreviousStage string   `json:"previous_stage,omitempty"`
	NewStage      string   `json:"new_stage,omitempty"`
	Warnings      []string `json:"warnings"`
}

func RegistryPromote(name string, version int, targetStage string, force bool) *PromoteResult {
	entries := LoadRegistry()
	idx := -1
	for i, e := range entries {
		if e.Name == name && e.Version == version {
			idx = i
			break
		}
	}
	if idx < 0 {
		return &PromoteResult{Success: false, Message: fmt.Sprintf("model not found: %s:%d", name, version), Warnings: []string{}}
	}

	entry := &entries[idx]
	validTransitions := map[string]string{
		"staging":    "production",
		"production": "archived",
	}

	nextStage, ok := validTransitions[entry.Stage]
	if !ok || nextStage != targetStage {
		return &PromoteResult{
			Success:  false,
			Message:  fmt.Sprintf("invalid promotion: cannot promote from '%s' to '%s'", entry.Stage, targetStage),
			Warnings: []string{},
		}
	}

	var warnings []string
	if entry.PromotionRules != nil {
		if rules, ok := entry.PromotionRules[targetStage]; ok {
			for metric, threshold := range rules {
				val := getMetricValue(entry.Metrics, metric)
				if val < threshold {
					if !force {
						return &PromoteResult{
							Success:  false,
							Message:  fmt.Sprintf("metric %s (%.4f) below threshold (%.4f)", metric, val, threshold),
							Warnings: []string{},
						}
					}
					warnings = append(warnings, fmt.Sprintf("metric %s (%.4f) below threshold (%.4f)", metric, val, threshold))
				}
			}
		}
	}

	if warnings == nil {
		warnings = []string{}
	}

	previousStage := entry.Stage

	if targetStage == "production" {
		for i := range entries {
			if entries[i].Name == name && entries[i].Stage == "production" && entries[i].Version != version {
				entries[i].Stage = "archived"
			}
		}
	}

	entries[idx].Stage = targetStage
	SaveRegistry(entries)

	msg := fmt.Sprintf("promoted to %s", targetStage)
	if force && len(warnings) > 0 {
		msg = fmt.Sprintf("promoted to %s (forced)", targetStage)
	}

	return &PromoteResult{
		Success:       true,
		Message:       msg,
		PreviousStage: previousStage,
		NewStage:      targetStage,
		Warnings:      warnings,
	}
}

func getMetricValue(metrics map[string]interface{}, name string) float64 {
	v, ok := metrics[name]
	if !ok {
		return 0
	}
	switch val := v.(type) {
	case float64:
		return val
	case int:
		return float64(val)
	case json.Number:
		f, _ := val.Float64()
		return f
	}
	return 0
}

type CompareResult struct {
	ModelName       string                            `json:"model_name"`
	Versions        []int                             `json:"versions"`
	MetricsDiff     map[string]map[string]interface{} `json:"metrics_diff"`
	HyperparamsDiff map[string]map[string]interface{} `json:"hyperparams_diff"`
}

func RegistryCompare(name string, v1, v2 int) (*CompareResult, error) {
	e1, err := RegistryInfo(name, v1)
	if err != nil {
		return nil, err
	}
	e2, err := RegistryInfo(name, v2)
	if err != nil {
		return nil, err
	}

	metricsDiff := make(map[string]map[string]interface{})
	allMetrics := make(map[string]bool)
	for k := range e1.Metrics {
		allMetrics[k] = true
	}
	for k := range e2.Metrics {
		allMetrics[k] = true
	}

	for m := range allMetrics {
		_, has1 := e1.Metrics[m]
		_, has2 := e2.Metrics[m]
		diff := map[string]interface{}{}
		if !has1 || !has2 {
			if has1 {
				diff["v1"] = getMetricValue(e1.Metrics, m)
			} else {
				diff["v1"] = nil
			}
			if has2 {
				diff["v2"] = getMetricValue(e2.Metrics, m)
			} else {
				diff["v2"] = nil
			}
			diff["delta"] = nil
			diff["pct_change"] = nil
		} else {
			val1 := getMetricValue(e1.Metrics, m)
			val2 := getMetricValue(e2.Metrics, m)
			delta := val2 - val1
			diff["v1"] = val1
			diff["v2"] = val2
			diff["delta"] = delta
			if math.Abs(val1) < 1e-15 {
				diff["pct_change"] = nil
			} else {
				diff["pct_change"] = math.Round((delta/math.Abs(val1)*100)*100) / 100
			}
		}
		metricsDiff[m] = diff
	}

	hpDiff := make(map[string]map[string]interface{})
	allHP := make(map[string]bool)
	for k := range e1.Hyperparams {
		allHP[k] = true
	}
	for k := range e2.Hyperparams {
		allHP[k] = true
	}
	for hp := range allHP {
		hpDiff[hp] = map[string]interface{}{
			"v1": e1.Hyperparams[hp],
			"v2": e2.Hyperparams[hp],
		}
	}

	return &CompareResult{
		ModelName:       name,
		Versions:        []int{v1, v2},
		MetricsDiff:     metricsDiff,
		HyperparamsDiff: hpDiff,
	}, nil
}
GOEOF

##############################################################################
# lineage.go - Artifact lineage (paths fixed to relative)
##############################################################################
cat > lineage.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
)

const artifactsPath = ".mlpipe/artifacts.json"

func LoadArtifactMetas() map[string]ArtifactMeta {
	data, err := os.ReadFile(artifactsPath)
	if err != nil {
		return make(map[string]ArtifactMeta)
	}
	var metas map[string]ArtifactMeta
	if err := json.Unmarshal(data, &metas); err != nil {
		return make(map[string]ArtifactMeta)
	}
	return metas
}

func SaveAllArtifactMetas(metas map[string]ArtifactMeta) {
	ensureMLPipeDir()
	data, _ := json.MarshalIndent(metas, "", "  ")
	os.WriteFile(artifactsPath, data, 0644)
}

func SaveArtifactMeta(meta ArtifactMeta) {
	metas := LoadArtifactMetas()
	metas[meta.ID] = meta
	SaveAllArtifactMetas(metas)
}

type LineageResult struct {
	ArtifactID string        `json:"artifact_id"`
	Lineage    []LineageNode `json:"lineage"`
}

type LineageNode struct {
	ID      string   `json:"id"`
	Stage   string   `json:"stage"`
	Port    string   `json:"port"`
	Type    string   `json:"type"`
	Inputs  []string `json:"inputs"`
	Outputs []string `json:"outputs"`
}

func QueryLineage(artifactID, direction string) (*LineageResult, error) {
	metas := LoadArtifactMetas()
	if _, ok := metas[artifactID]; !ok {
		return nil, fmt.Errorf("artifact not found: %s", artifactID)
	}

	visited := make(map[string]bool)
	var nodes []LineageNode

	switch direction {
	case "up":
		collectUpstream(artifactID, metas, visited, &nodes)
	case "down":
		collectDownstream(artifactID, metas, visited, &nodes)
	case "both", "":
		collectUpstream(artifactID, metas, visited, &nodes)
		collectDownstream(artifactID, metas, visited, &nodes)
	default:
		return nil, fmt.Errorf("invalid direction: %s (expected up, down, or both)", direction)
	}

	if nodes == nil {
		nodes = []LineageNode{}
	}

	return &LineageResult{
		ArtifactID: artifactID,
		Lineage:    nodes,
	}, nil
}

func collectUpstream(id string, metas map[string]ArtifactMeta, visited map[string]bool, nodes *[]LineageNode) {
	if visited[id] {
		return
	}
	visited[id] = true

	meta, ok := metas[id]
	if !ok {
		return
	}

	inputs := meta.Inputs
	if inputs == nil {
		inputs = []string{}
	}
	outputs := meta.Outputs
	if outputs == nil {
		outputs = []string{}
	}

	*nodes = append(*nodes, LineageNode{
		ID:      meta.ID,
		Stage:   meta.Stage,
		Port:    meta.Port,
		Type:    meta.Type,
		Inputs:  inputs,
		Outputs: outputs,
	})

	for _, inp := range meta.Inputs {
		collectUpstream(inp, metas, visited, nodes)
	}
}

func collectDownstream(id string, metas map[string]ArtifactMeta, visited map[string]bool, nodes *[]LineageNode) {
	if visited[id] {
		return
	}
	visited[id] = true

	meta, ok := metas[id]
	if !ok {
		return
	}

	inputs := meta.Inputs
	if inputs == nil {
		inputs = []string{}
	}
	outputs := meta.Outputs
	if outputs == nil {
		outputs = []string{}
	}

	*nodes = append(*nodes, LineageNode{
		ID:      meta.ID,
		Stage:   meta.Stage,
		Port:    meta.Port,
		Type:    meta.Type,
		Inputs:  inputs,
		Outputs: outputs,
	})

	for _, out := range meta.Outputs {
		collectDownstream(out, metas, visited, nodes)
	}
}
GOEOF

##############################################################################
# cache.go - Cache key computation, storage, serialization/deserialization
##############################################################################
cat > cache.go << 'GOEOF'
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// canonicalJSON recursively sorts object keys alphabetically at every nesting level
func canonicalJSON(v interface{}) string {
	switch val := v.(type) {
	case map[string]interface{}:
		keys := make([]string, 0, len(val))
		for k := range val {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		parts := make([]string, 0, len(keys))
		for _, k := range keys {
			kj, _ := json.Marshal(k)
			vj := canonicalJSON(val[k])
			parts = append(parts, string(kj)+":"+vj)
		}
		return "{" + strings.Join(parts, ",") + "}"
	case []interface{}:
		parts := make([]string, len(val))
		for i, item := range val {
			parts[i] = canonicalJSON(item)
		}
		return "[" + strings.Join(parts, ",") + "]"
	case json.Number:
		return val.String()
	case string:
		b, _ := json.Marshal(val)
		return string(b)
	case bool:
		if val {
			return "true"
		}
		return "false"
	case nil:
		return "null"
	case float64:
		return strconv.FormatFloat(val, 'f', -1, 64)
	case int:
		return strconv.Itoa(val)
	default:
		b, _ := json.Marshal(val)
		return string(b)
	}
}

func sha256hex(data []byte) string {
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:])
}

func computeStageCacheKey(stage StageConfig, upstreamKeys map[string]string, foldIdx int) string {
	// Parse params with json.Number preservation
	var params interface{}
	if len(stage.Params) > 0 {
		d := json.NewDecoder(strings.NewReader(string(stage.Params)))
		d.UseNumber()
		if err := d.Decode(&params); err != nil {
			params = map[string]interface{}{}
		}
	}
	if params == nil {
		params = map[string]interface{}{}
	}

	paramsJSON := canonicalJSON(params)

	var keyStr string

	if stage.Type == "data-source" {
		// data-source: type + params + sha256(file content)
		pMap, _ := params.(map[string]interface{})
		path := ""
		if pMap != nil {
			if p, ok := pMap["path"]; ok {
				if ps, ok := p.(string); ok {
					path = ps
				}
			}
		}
		fileContent, err := os.ReadFile(path)
		if err != nil {
			return "" // can't compute key
		}
		fileHash := sha256hex(fileContent)
		keyStr = "data-source\n" + paramsJSON + "\n" + fileHash
	} else {
		// Regular stage
		// Build sorted input port keys
		inputRefs := stage.Inputs
		if inputRefs == nil {
			inputRefs = make(map[string]string)
		}

		// If no explicit inputs, build implicit ones for cache key
		if len(inputRefs) == 0 {
			inputRefs = resolveImplicitInputRefs(stage)
		}

		portNames := make([]string, 0, len(inputRefs))
		for pn := range inputRefs {
			portNames = append(portNames, pn)
		}
		sort.Strings(portNames)

		var inputParts []string
		for _, pn := range portNames {
			ref := inputRefs[pn]
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) == 2 {
				srcStage := parts[0]
				upKey, ok := upstreamKeys[srcStage]
				if !ok || upKey == "" {
					return "" // can't compute
				}
				inputParts = append(inputParts, pn+"="+upKey)
			}
		}

		inputStr := strings.Join(inputParts, "\n")
		keyStr = stage.Type + "\n" + paramsJSON + "\n" + inputStr
	}

	if foldIdx >= 0 {
		keyStr += "\nfold=" + strconv.Itoa(foldIdx)
	}

	return sha256hex([]byte(keyStr))
}

// resolveImplicitInputRefs returns the implicit input references for stages that don't specify explicit inputs
func resolveImplicitInputRefs(stage StageConfig) map[string]string {
	refs := make(map[string]string)
	switch stage.Type {
	case "transform", "split", "train":
		for _, dep := range stage.DependsOn {
			refs["data"] = dep + ".data"
			break
		}
	case "evaluate":
		for _, dep := range stage.DependsOn {
			// We don't know the exact type here, so use common patterns
			refs["model"] = dep + ".model"
			refs["data"] = dep + ".test"
			break
		}
	case "ensemble":
		for i, dep := range stage.DependsOn {
			refs[fmt.Sprintf("model_%d", i)] = dep + ".model"
		}
		if len(stage.DependsOn) > 0 {
			refs["data"] = stage.DependsOn[0] + ".test"
		}
	}
	return refs
}

// LoadCacheEntry loads cached outputs from .mlpipe/cache/<key>/
func LoadCacheEntry(cacheKey string) (map[string]interface{}, bool) {
	dir := filepath.Join(".mlpipe", "cache", cacheKey)
	metaPath := filepath.Join(dir, "meta.json")

	metaData, err := os.ReadFile(metaPath)
	if err != nil {
		return nil, false
	}

	var meta struct {
		CacheKey    string   `json:"cache_key"`
		StageName   string   `json:"stage_name"`
		StageType   string   `json:"stage_type"`
		CreatedAt   string   `json:"created_at"`
		OutputPorts []string `json:"output_ports"`
	}
	if err := json.Unmarshal(metaData, &meta); err != nil {
		return nil, false
	}

	outputs := make(map[string]interface{})
	for _, port := range meta.OutputPorts {
		portPath := filepath.Join(dir, port+".json")
		portData, err := os.ReadFile(portPath)
		if err != nil {
			return nil, false
		}
		obj, err := deserializeCachePort(portData, meta.StageType, port)
		if err != nil {
			return nil, false
		}
		outputs[port] = obj
	}

	return outputs, true
}

// WriteCacheEntry writes stage outputs to .mlpipe/cache/<key>/
func WriteCacheEntry(cacheKey, stageName, stageType string, outputs map[string]interface{}) {
	dir := filepath.Join(".mlpipe", "cache", cacheKey)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return // silently skip
	}

	ports := make([]string, 0, len(outputs))
	for p := range outputs {
		ports = append(ports, p)
	}
	sort.Strings(ports)

	meta := map[string]interface{}{
		"cache_key":    cacheKey,
		"stage_name":   stageName,
		"stage_type":   stageType,
		"created_at":   time.Now().UTC().Format(time.RFC3339),
		"output_ports": ports,
	}
	metaData, _ := json.MarshalIndent(meta, "", "  ")
	if err := os.WriteFile(filepath.Join(dir, "meta.json"), metaData, 0644); err != nil {
		return
	}

	for _, port := range ports {
		serialized, err := serializeCachePort(outputs[port])
		if err != nil {
			// Clean up on failure
			os.RemoveAll(dir)
			return
		}
		if err := os.WriteFile(filepath.Join(dir, port+".json"), serialized, 0644); err != nil {
			os.RemoveAll(dir)
			return
		}
	}
}

func serializeCachePort(val interface{}) ([]byte, error) {
	switch v := val.(type) {
	case *Dataset:
		obj := map[string]interface{}{
			"type":    "dataset",
			"columns": v.Columns,
			"types":   v.Types,
			"rows":    v.Rows,
		}
		return json.MarshalIndent(obj, "", "  ")
	case *TrainedModel:
		return serializeModel(v)
	case *EvalReport:
		obj := map[string]interface{}{
			"type":    "report",
			"metrics": v.Metrics,
			"pass":    v.Pass,
		}
		return json.MarshalIndent(obj, "", "  ")
	case *RegistryEntry:
		obj := map[string]interface{}{
			"type":    "entry",
			"name":    v.Name,
			"version": v.Version,
			"stage":   v.Stage,
		}
		return json.MarshalIndent(obj, "", "  ")
	default:
		return json.MarshalIndent(val, "", "  ")
	}
}

func serializeModel(m *TrainedModel) ([]byte, error) {
	obj := map[string]interface{}{
		"type":              "model",
		"algorithm":         m.Algorithm,
		"target":            m.Target,
		"features":          m.Features,
		"hyperparams":       m.Hyperparams,
		"is_classification": m.IsClassification,
	}

	switch m.Algorithm {
	case "linear-regression":
		coeffs, ok := m.ModelData.([]float64)
		if ok {
			obj["coefficients"] = coeffs
		}
	case "logistic-regression":
		weights, ok := m.ModelData.([]float64)
		if ok {
			obj["weights"] = weights
		}
	case "decision-tree":
		tree, ok := m.ModelData.(*DecisionTreeNode)
		if ok {
			obj["tree"] = serializeTree(tree)
		}
	case "random-forest":
		trees, ok := m.ModelData.([]*DecisionTreeNode)
		if ok {
			serializedTrees := make([]interface{}, len(trees))
			for i, t := range trees {
				serializedTrees[i] = serializeTree(t)
			}
			obj["trees"] = serializedTrees
		}
	case "gradient-boost":
		gb, ok := m.ModelData.(*GradientBoostModel)
		if ok {
			serializedTrees := make([]interface{}, len(gb.Trees))
			for i, t := range gb.Trees {
				serializedTrees[i] = serializeTree(t)
			}
			obj["gb_init_pred"] = gb.InitPred
			obj["gb_trees"] = serializedTrees
			obj["gb_lr"] = gb.LR
		}
	case "knn":
		kd, ok := m.ModelData.(*KNNData)
		if ok {
			obj["knn_x"] = kd.X
			obj["knn_y"] = kd.Y
			obj["knn_k"] = kd.K
		}
	case "ensemble":
		em, ok := m.ModelData.(*EnsembleModel)
		if ok {
			obj["ensemble_strategy"] = em.Strategy
			obj["ensemble_n_models"] = len(em.SubModels)
		}
	}

	return json.MarshalIndent(obj, "", "  ")
}

func serializeTree(node *DecisionTreeNode) interface{} {
	if node == nil {
		return nil
	}
	obj := map[string]interface{}{
		"is_leaf": node.IsLeaf,
	}
	if node.IsLeaf {
		obj["value"] = node.Value
	} else {
		obj["feature"] = node.Feature
		obj["threshold"] = node.Threshold
		obj["left"] = serializeTree(node.Left)
		obj["right"] = serializeTree(node.Right)
	}
	return obj
}

func deserializeCachePort(data []byte, stageType, port string) (interface{}, error) {
	// Use json.Number to preserve numeric types
	var raw interface{}
	d := json.NewDecoder(strings.NewReader(string(data)))
	d.UseNumber()
	if err := d.Decode(&raw); err != nil {
		return nil, err
	}

	rawMap, ok := raw.(map[string]interface{})
	if !ok {
		return nil, fmt.Errorf("expected object")
	}

	typeStr, _ := rawMap["type"].(string)

	switch typeStr {
	case "dataset":
		return deserializeDataset(rawMap)
	case "model":
		return deserializeModel(rawMap)
	case "report":
		return deserializeReport(rawMap)
	case "entry":
		return deserializeEntry(rawMap)
	default:
		return nil, fmt.Errorf("unknown cached type: %s", typeStr)
	}
}

func deserializeDataset(raw map[string]interface{}) (*Dataset, error) {
	ds := &Dataset{
		Types: make(map[string]string),
	}

	// Columns
	if cols, ok := raw["columns"].([]interface{}); ok {
		ds.Columns = make([]string, len(cols))
		for i, c := range cols {
			ds.Columns[i], _ = c.(string)
		}
	}

	// Types
	if types, ok := raw["types"].(map[string]interface{}); ok {
		for k, v := range types {
			if vs, ok := v.(string); ok {
				ds.Types[k] = vs
			}
		}
	}

	// Rows
	if rows, ok := raw["rows"].([]interface{}); ok {
		ds.Rows = make([][]string, len(rows))
		for i, row := range rows {
			if rowArr, ok := row.([]interface{}); ok {
				ds.Rows[i] = make([]string, len(rowArr))
				for j, val := range rowArr {
					switch v := val.(type) {
					case string:
						ds.Rows[i][j] = v
					case json.Number:
						ds.Rows[i][j] = v.String()
					default:
						ds.Rows[i][j] = fmt.Sprintf("%v", v)
					}
				}
			}
		}
	}

	return ds, nil
}

func deserializeModel(raw map[string]interface{}) (*TrainedModel, error) {
	m := &TrainedModel{
		Hyperparams: make(map[string]interface{}),
	}

	m.Algorithm, _ = raw["algorithm"].(string)
	m.Target, _ = raw["target"].(string)

	if feats, ok := raw["features"].([]interface{}); ok {
		m.Features = make([]string, len(feats))
		for i, f := range feats {
			m.Features[i], _ = f.(string)
		}
	}

	if hp, ok := raw["hyperparams"].(map[string]interface{}); ok {
		m.Hyperparams = hp
	}

	if ic, ok := raw["is_classification"]; ok {
		switch v := ic.(type) {
		case bool:
			m.IsClassification = v
		}
	}

	switch m.Algorithm {
	case "linear-regression":
		if coeffs, ok := raw["coefficients"].([]interface{}); ok {
			m.ModelData = interfaceToFloat64Slice(coeffs)
		}
	case "logistic-regression":
		if weights, ok := raw["weights"].([]interface{}); ok {
			m.ModelData = interfaceToFloat64Slice(weights)
		}
	case "decision-tree":
		if tree, ok := raw["tree"].(map[string]interface{}); ok {
			m.ModelData = deserializeTree(tree)
		}
	case "random-forest":
		if trees, ok := raw["trees"].([]interface{}); ok {
			treePtrs := make([]*DecisionTreeNode, len(trees))
			for i, t := range trees {
				if tm, ok := t.(map[string]interface{}); ok {
					treePtrs[i] = deserializeTree(tm)
				}
			}
			m.ModelData = treePtrs
		}
	case "gradient-boost":
		gb := &GradientBoostModel{}
		if v, ok := raw["gb_init_pred"]; ok {
			gb.InitPred = jsonToFloat64(v)
		}
		if v, ok := raw["gb_lr"]; ok {
			gb.LR = jsonToFloat64(v)
		}
		if trees, ok := raw["gb_trees"].([]interface{}); ok {
			gb.Trees = make([]*DecisionTreeNode, len(trees))
			for i, t := range trees {
				if tm, ok := t.(map[string]interface{}); ok {
					gb.Trees[i] = deserializeTree(tm)
				}
			}
		}
		m.ModelData = gb
	case "knn":
		kd := &KNNData{}
		if x, ok := raw["knn_x"].([]interface{}); ok {
			kd.X = make([][]float64, len(x))
			for i, row := range x {
				if rowArr, ok := row.([]interface{}); ok {
					kd.X[i] = interfaceToFloat64Slice(rowArr)
				}
			}
		}
		if y, ok := raw["knn_y"].([]interface{}); ok {
			kd.Y = interfaceToFloat64Slice(y)
		}
		if k, ok := raw["knn_k"]; ok {
			kd.K = int(jsonToFloat64(k))
		}
		m.ModelData = kd
	case "ensemble":
		em := &EnsembleModel{}
		em.Strategy, _ = raw["ensemble_strategy"].(string)
		em.Algorithm = "ensemble"
		if n, ok := raw["ensemble_n_models"]; ok {
			_ = n
		}
		m.ModelData = em
	}

	return m, nil
}

func deserializeReport(raw map[string]interface{}) (*EvalReport, error) {
	r := &EvalReport{
		Metrics: make(map[string]interface{}),
	}
	if metrics, ok := raw["metrics"].(map[string]interface{}); ok {
		r.Metrics = convertMetricsFromJSON(metrics)
	}
	if p, ok := raw["pass"]; ok {
		switch v := p.(type) {
		case bool:
			r.Pass = v
		}
	}
	return r, nil
}

func convertMetricsFromJSON(m map[string]interface{}) map[string]interface{} {
	result := make(map[string]interface{})
	for k, v := range m {
		switch val := v.(type) {
		case json.Number:
			if f, err := val.Float64(); err == nil {
				result[k] = f
			} else {
				result[k] = val.String()
			}
		case map[string]interface{}:
			// confusion_matrix or similar nested structure
			converted := make(map[string]interface{})
			for ck, cv := range val {
				converted[ck] = convertJSONValue(cv)
			}
			result[k] = converted
		default:
			result[k] = convertJSONValue(v)
		}
	}
	return result
}

func convertJSONValue(v interface{}) interface{} {
	switch val := v.(type) {
	case json.Number:
		if i, err := val.Int64(); err == nil {
			return int(i)
		}
		if f, err := val.Float64(); err == nil {
			return f
		}
		return val.String()
	case []interface{}:
		converted := make([]interface{}, len(val))
		for i, item := range val {
			converted[i] = convertJSONValue(item)
		}
		return converted
	case map[string]interface{}:
		converted := make(map[string]interface{})
		for ck, cv := range val {
			converted[ck] = convertJSONValue(cv)
		}
		return converted
	default:
		return v
	}
}

func deserializeEntry(raw map[string]interface{}) (*RegistryEntry, error) {
	e := &RegistryEntry{}
	e.Name, _ = raw["name"].(string)
	if v, ok := raw["version"]; ok {
		e.Version = int(jsonToFloat64(v))
	}
	e.Stage, _ = raw["stage"].(string)
	return e, nil
}

func deserializeTree(raw map[string]interface{}) *DecisionTreeNode {
	if raw == nil {
		return nil
	}
	node := &DecisionTreeNode{}

	if il, ok := raw["is_leaf"]; ok {
		switch v := il.(type) {
		case bool:
			node.IsLeaf = v
		}
	}

	if node.IsLeaf {
		if v, ok := raw["value"]; ok {
			node.Value = jsonToFloat64(v)
		}
	} else {
		if f, ok := raw["feature"]; ok {
			node.Feature = int(jsonToFloat64(f))
		}
		if t, ok := raw["threshold"]; ok {
			node.Threshold = jsonToFloat64(t)
		}
		if l, ok := raw["left"].(map[string]interface{}); ok {
			node.Left = deserializeTree(l)
		}
		if r, ok := raw["right"].(map[string]interface{}); ok {
			node.Right = deserializeTree(r)
		}
	}

	return node
}

func interfaceToFloat64Slice(arr []interface{}) []float64 {
	result := make([]float64, len(arr))
	for i, v := range arr {
		result[i] = jsonToFloat64(v)
	}
	return result
}

func jsonToFloat64(v interface{}) float64 {
	switch val := v.(type) {
	case float64:
		return val
	case int:
		return float64(val)
	case json.Number:
		f, _ := val.Float64()
		return f
	}
	return 0
}
GOEOF

##############################################################################
# plan.go - Plan command
##############################################################################
cat > plan.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"strconv"
	"strings"
)

type PlanOutput struct {
	Pipeline       string                `json:"pipeline"`
	Mode           string                `json:"mode"`
	CVFolds        *int                  `json:"cv_folds,omitempty"`
	ExecutionOrder []string              `json:"execution_order"`
	Stages         map[string]PlanStage  `json:"stages"`
	Edges          []PlanEdge            `json:"edges"`
}

type PlanStage struct {
	Type        string            `json:"type"`
	DependsOn   []string          `json:"depends_on"`
	InputTypes  map[string]string `json:"input_types"`
	OutputTypes map[string]string `json:"output_types"`
	CacheStatus string            `json:"cache_status"`
	CVPhase     interface{}       `json:"cv_phase"` // "pre-split", "per-fold", or null
}

type PlanEdge struct {
	From string `json:"from"`
	To   string `json:"to"`
	Port string `json:"port"`
}

func handlePlan(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe plan <config.json> [--param key=value ...] [--cv K]")
	}

	var configPath string
	params := make(map[string]string)
	cvFolds := 0

	i := 0
	for i < len(args) {
		switch {
		case args[i] == "--param" && i+1 < len(args):
			i++
			parts := strings.SplitN(args[i], "=", 2)
			if len(parts) == 2 {
				params[parts[0]] = parts[1]
			}
		case args[i] == "--cv" && i+1 < len(args):
			i++
			v, err := strconv.Atoi(args[i])
			if err != nil {
				exitError(fmt.Sprintf("invalid cv folds: %s", args[i]))
			}
			cvFolds = v
			if cvFolds < 2 {
				exitError("cv folds must be >= 2")
			}
		default:
			if configPath == "" {
				configPath = args[i]
			}
		}
		i++
	}

	if configPath == "" {
		exitError("usage: mlpipe plan <config.json> [--param key=value ...] [--cv K]")
	}

	data, err := os.ReadFile(configPath)
	if err != nil {
		exitError(fmt.Sprintf("file not found: %s", configPath))
	}
	config, err := ParsePipelineConfig(data)
	if err != nil {
		exitError(fmt.Sprintf("invalid pipeline: %s", err.Error()))
	}

	for k, v := range params {
		if config.Pipeline.Params == nil {
			config.Pipeline.Params = make(map[string]string)
		}
		config.Pipeline.Params[k] = v
	}

	substituteParams(config)

	vr := ValidateDAG(config)
	if !vr.Valid {
		exitError(fmt.Sprintf("invalid pipeline: %s", vr.Errors[0]))
	}

	sorted, err := topoSort(config.Stages)
	if err != nil {
		exitError(fmt.Sprintf("invalid pipeline: %s", err.Error()))
	}

	mode := "standard"
	var cvFoldsPtr *int
	var postSplit map[string]bool

	if cvFolds > 0 {
		mode = "cv"
		cvFoldsPtr = &cvFolds

		// Find split stage
		var splitName string
		splitCount := 0
		for _, s := range config.Stages {
			if s.Type == "split" {
				splitName = s.Name
				splitCount++
			}
		}
		if splitCount != 1 {
			exitError("cv mode requires exactly one split stage")
		}
		postSplit = getPostSplitStages(config.Stages, splitName)

		// Validate train+evaluate downstream
		hasTrainDown := false
		hasEvalDown := false
		for _, s := range config.Stages {
			if postSplit[s.Name] && s.Type == "train" {
				hasTrainDown = true
			}
			if postSplit[s.Name] && s.Type == "evaluate" {
				hasEvalDown = true
			}
		}
		if !hasTrainDown || !hasEvalDown {
			exitError("cv mode requires train and evaluate stages downstream of the split stage")
		}
	}

	// Build execution order
	execOrder := make([]string, len(sorted))
	for i, s := range sorted {
		execOrder[i] = s.Name
	}

	// Build stage map for type lookups
	stageMap := make(map[string]StageConfig)
	for _, s := range config.Stages {
		stageMap[s.Name] = s
	}

	// Compute cache keys for plan
	stageCacheKeys := make(map[string]string)
	for _, stage := range sorted {
		ck := computeStageCacheKey(stage, stageCacheKeys, -1)
		stageCacheKeys[stage.Name] = ck
	}

	// Build stages
	stages := make(map[string]PlanStage)
	for _, stage := range sorted {
		ps := PlanStage{
			Type:        stage.Type,
			DependsOn:   stage.DependsOn,
			InputTypes:  make(map[string]string),
			OutputTypes: make(map[string]string),
		}

		if ps.DependsOn == nil {
			ps.DependsOn = []string{}
		}

		// Output types
		for _, port := range stageOutputPorts[stage.Type] {
			ps.OutputTypes[port] = portToArtifactType(stage.Type, port)
		}

		// Input types
		if stage.Inputs != nil && len(stage.Inputs) > 0 {
			for inputPort, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 {
					srcStage := parts[0]
					srcPort := parts[1]
					if src, ok := stageMap[srcStage]; ok {
						ps.InputTypes[inputPort] = portToArtifactType(src.Type, srcPort)
					}
				}
			}
		} else {
			// Infer from implicit wiring
			for _, dep := range stage.DependsOn {
				if depStage, ok := stageMap[dep]; ok {
					inferImplicitInputTypes(stage.Type, depStage.Type, dep, ps.InputTypes)
				}
			}
		}

		// Cache status
		if stage.Type == "register" {
			ps.CacheStatus = "uncacheable"
		} else if mode == "cv" && postSplit != nil && postSplit[stage.Name] {
			ps.CacheStatus = "unknown"
		} else {
			ck := stageCacheKeys[stage.Name]
			if ck == "" {
				ps.CacheStatus = "unknown"
			} else {
				// Check if cache entry exists
				if cacheEntryExists(ck) {
					ps.CacheStatus = "hit"
				} else {
					ps.CacheStatus = "miss"
				}
			}
		}

		// CV phase
		if mode == "cv" {
			if postSplit != nil && postSplit[stage.Name] {
				ps.CVPhase = "per-fold"
			} else {
				ps.CVPhase = "pre-split"
			}
		} else {
			ps.CVPhase = nil
		}

		stages[stage.Name] = ps
	}

	// Build edges
	edges := resolveEdges(config)

	output := PlanOutput{
		Pipeline:       config.Pipeline.Name,
		Mode:           mode,
		CVFolds:        cvFoldsPtr,
		ExecutionOrder: execOrder,
		Stages:         stages,
		Edges:          edges,
	}

	jsonOutput(output)
}

func portToArtifactType(stageType, port string) string {
	switch stageType {
	case "data-source":
		return "dataset"
	case "transform":
		return "dataset"
	case "split":
		return "dataset"
	case "train":
		if port == "model" {
			return "model"
		}
		return "dataset" // predictions
	case "evaluate":
		return "report"
	case "register":
		return "entry"
	case "ensemble":
		if port == "model" {
			return "model"
		}
		return "dataset" // predictions
	}
	return "dataset"
}

func inferImplicitInputTypes(stageType, depType, depName string, inputTypes map[string]string) {
	switch stageType {
	case "transform", "split", "train":
		for _, port := range stageOutputPorts[depType] {
			if port == "data" || port == "train" {
				inputTypes["data"] = "dataset"
				return
			}
		}
	case "evaluate":
		for _, port := range stageOutputPorts[depType] {
			if port == "model" {
				inputTypes["model"] = "model"
			}
			if port == "test" {
				inputTypes["data"] = "dataset"
			} else if port == "data" {
				if _, exists := inputTypes["data"]; !exists {
					inputTypes["data"] = "dataset"
				}
			}
		}
	case "register":
		for _, port := range stageOutputPorts[depType] {
			if port == "model" {
				inputTypes["model"] = "model"
			}
			if port == "report" {
				inputTypes["report"] = "report"
			}
			if port == "entry" {
				inputTypes["entry"] = "entry"
			}
		}
	case "ensemble":
		for _, port := range stageOutputPorts[depType] {
			if port == "model" {
				inputTypes["model"] = "model"
			}
			if port == "test" {
				inputTypes["data"] = "dataset"
			} else if port == "data" {
				if _, exists := inputTypes["data"]; !exists {
					inputTypes["data"] = "dataset"
				}
			}
		}
	}
}

func cacheEntryExists(cacheKey string) bool {
	metaPath := fmt.Sprintf(".mlpipe/cache/%s/meta.json", cacheKey)
	_, err := os.Stat(metaPath)
	return err == nil
}
GOEOF

echo "Building mlpipe..."
go build -o mlpipe .
echo "Build complete."
