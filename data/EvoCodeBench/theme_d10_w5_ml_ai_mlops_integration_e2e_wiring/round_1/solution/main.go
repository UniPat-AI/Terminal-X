package main

import (
	"encoding/json"
	"fmt"
	"os"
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
	Name   string            `json:"name"`
	Params map[string]string `json:"params"`
}

type StageConfig struct {
	Name      string            `json:"name"`
	Type      string            `json:"type"`
	DependsOn []string          `json:"depends_on"`
	Inputs    map[string]string `json:"inputs"`
	Params    json.RawMessage   `json:"params"`
}

type PipelineResult struct {
	Pipeline  string                   `json:"pipeline"`
	Status    string                   `json:"status"`
	Stages    map[string]*StageResult  `json:"stages"`
	Artifacts map[string]*ArtifactInfo `json:"artifacts"`
}

type StageResult struct {
	Status   string            `json:"status"`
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
	default:
		exitError(fmt.Sprintf("unknown command: %s", cmd))
	}
}

func handleRun(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe run <config.json> [--param key=value ...]")
	}
	configPath := args[0]
	params := make(map[string]string)
	for i := 1; i < len(args); i++ {
		if args[i] == "--param" && i+1 < len(args) {
			i++
			parts := strings.SplitN(args[i], "=", 2)
			if len(parts) == 2 {
				params[parts[0]] = parts[1]
			}
		}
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
	result := ExecutePipeline(config)
	jsonOutput(result)
}

func handleValidate(args []string) {
	if len(args) < 1 {
		exitError("usage: mlpipe validate <config.json>")
	}
	data, err := os.ReadFile(args[0])
	if err != nil {
		exitError(fmt.Sprintf("file not found: %s", args[0]))
	}
	config, err := ParsePipelineConfig(data)
	if err != nil {
		jsonOutput(ValidationResult{Valid: false, Errors: []string{fmt.Sprintf("invalid JSON: %s", err.Error())}})
		return
	}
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
			exitError("usage: mlpipe registry promote <name>:<version> <stage>")
		}
		name, version := parseNameVersion(args[1])
		targetStage := args[2]
		result := RegistryPromote(name, version, targetStage)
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
