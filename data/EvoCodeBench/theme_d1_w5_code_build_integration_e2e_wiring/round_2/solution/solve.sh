#!/bin/bash
set -e
cd /app

########################################
# config.go - Updated with imports and variables
########################################
cat > config.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/BurntSushi/toml"
)

type PipelineConfig struct {
	Pipeline  PipelineMeta      `toml:"pipeline"`
	Targets   []Target          `toml:"targets"`
	Variables map[string]string `toml:"variables"`
}

type PipelineMeta struct {
	Name    string   `toml:"name"`
	Imports []string `toml:"imports"`
}

type Target struct {
	Name         string            `toml:"name"`
	Command      string            `toml:"command"`
	Dependencies []string          `toml:"dependencies"`
	Inputs       []string          `toml:"inputs"`
	Outputs      []string          `toml:"outputs"`
	Env          map[string]string `toml:"env"`
	Timeout      int               `toml:"timeout"`
}

var varRegex = regexp.MustCompile(`\$\{([A-Za-z_][A-Za-z0-9_]*)\}`)

func expandVars(s string, vars map[string]string) (string, error) {
	var missingVars []string
	result := varRegex.ReplaceAllStringFunc(s, func(match string) string {
		sub := varRegex.FindStringSubmatch(match)
		if len(sub) < 2 {
			return match
		}
		name := sub[1]
		if val, ok := vars[name]; ok {
			return val
		}
		missingVars = append(missingVars, name)
		return match
	})
	if len(missingVars) > 0 {
		return "", fmt.Errorf("unresolved variable(s): %s", strings.Join(missingVars, ", "))
	}
	return result, nil
}

func expandTargetVars(t *Target, vars map[string]string) error {
	var err error
	t.Command, err = expandVars(t.Command, vars)
	if err != nil {
		return fmt.Errorf("target %q command: %w", t.Name, err)
	}
	for i, inp := range t.Inputs {
		t.Inputs[i], err = expandVars(inp, vars)
		if err != nil {
			return fmt.Errorf("target %q input: %w", t.Name, err)
		}
	}
	for i, out := range t.Outputs {
		t.Outputs[i], err = expandVars(out, vars)
		if err != nil {
			return fmt.Errorf("target %q output: %w", t.Name, err)
		}
	}
	return nil
}

type MergedConfig struct {
	PipelineName string
	Targets      []Target
	Variables    map[string]string
	ConfigDir    string
}

func LoadConfig(path string) (*PipelineConfig, string, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, "", fmt.Errorf("resolving config path: %w", err)
	}

	data, err := os.ReadFile(absPath)
	if err != nil {
		return nil, "", fmt.Errorf("reading config: %w", err)
	}

	var cfg PipelineConfig
	if err := toml.Unmarshal(data, &cfg); err != nil {
		return nil, "", fmt.Errorf("parsing config: %w", err)
	}

	configDir := filepath.Dir(absPath)

	for i := range cfg.Targets {
		if cfg.Targets[i].Timeout <= 0 {
			cfg.Targets[i].Timeout = 300
		}
		if cfg.Targets[i].Dependencies == nil {
			cfg.Targets[i].Dependencies = []string{}
		}
		if cfg.Targets[i].Inputs == nil {
			cfg.Targets[i].Inputs = []string{}
		}
		if cfg.Targets[i].Outputs == nil {
			cfg.Targets[i].Outputs = []string{}
		}
		if cfg.Targets[i].Env == nil {
			cfg.Targets[i].Env = map[string]string{}
		}
	}

	if cfg.Variables == nil {
		cfg.Variables = map[string]string{}
	}

	return &cfg, configDir, nil
}

func LoadMergedConfig(path string, cliVars map[string]string) (*MergedConfig, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, fmt.Errorf("resolving config path: %w", err)
	}

	inStack := make(map[string]bool)   // for circular import detection
	processed := make(map[string]bool) // for skipping already-imported files (diamond)
	allTargets := []Target{}
	allVars := map[string]string{}
	seenTargetNames := map[string]string{} // target name -> source file
	var pipelineName string

	var loadRecursive func(filePath string, isRoot bool) error
	loadRecursive = func(filePath string, isRoot bool) error {
		absFile, err := filepath.Abs(filePath)
		if err != nil {
			return fmt.Errorf("resolving path %q: %w", filePath, err)
		}

		if inStack[absFile] {
			return fmt.Errorf("circular import detected: %s", absFile)
		}
		if processed[absFile] {
			return nil // already imported via another path (diamond)
		}
		inStack[absFile] = true

		cfg, configDir, err := LoadConfig(absFile)
		if err != nil {
			return err
		}

		if isRoot {
			pipelineName = cfg.Pipeline.Name
		}

		// Collect variables (imported ones don't override existing)
		for k, v := range cfg.Variables {
			if _, exists := allVars[k]; !exists {
				allVars[k] = v
			}
		}

		// Process imports - expand variables in import paths
		for _, imp := range cfg.Pipeline.Imports {
			expandedImp, err := expandVars(imp, mergeVarMaps(cliVars, allVars))
			if err != nil {
				return fmt.Errorf("expanding import path %q: %w", imp, err)
			}
			impPath := expandedImp
			if !filepath.IsAbs(impPath) {
				impPath = filepath.Join(configDir, impPath)
			}
			if err := loadRecursive(impPath, false); err != nil {
				return err
			}
		}

		// Add targets, checking for name collisions
		for _, t := range cfg.Targets {
			if existingFile, exists := seenTargetNames[t.Name]; exists {
				return fmt.Errorf("duplicate target %q: defined in both %s and %s", t.Name, existingFile, absFile)
			}
			seenTargetNames[t.Name] = absFile
			allTargets = append(allTargets, t)
		}

		inStack[absFile] = false
		processed[absFile] = true
		return nil
	}

	if err := loadRecursive(absPath, true); err != nil {
		return nil, err
	}

	// CLI vars override everything
	finalVars := mergeVarMaps(cliVars, allVars)

	// Expand variables in all targets
	for i := range allTargets {
		if err := expandTargetVars(&allTargets[i], finalVars); err != nil {
			return nil, err
		}
	}

	configDir := filepath.Dir(absPath)
	return &MergedConfig{
		PipelineName: pipelineName,
		Targets:      allTargets,
		Variables:    finalVars,
		ConfigDir:    configDir,
	}, nil
}

func mergeVarMaps(high, low map[string]string) map[string]string {
	result := make(map[string]string)
	for k, v := range low {
		result[k] = v
	}
	for k, v := range high {
		result[k] = v
	}
	return result
}
GOEOF

########################################
# main.go - Updated with --var flag and merged config
########################################
cat > main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"strings"
)

type varFlag map[string]string

func (v *varFlag) String() string { return "" }
func (v *varFlag) Set(val string) error {
	parts := strings.SplitN(val, "=", 2)
	if len(parts) != 2 {
		return fmt.Errorf("invalid --var format, expected key=value, got %q", val)
	}
	(*v)[parts[0]] = parts[1]
	return nil
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: buildctl <command> [flags]\nCommands: build, graph, clean, status\n")
		os.Exit(1)
	}

	cmd := os.Args[1]
	args := os.Args[2:]

	switch cmd {
	case "build":
		cmdBuild(args)
	case "graph":
		cmdGraph(args)
	case "clean":
		cmdClean(args)
	case "status":
		cmdStatus(args)
	default:
		fmt.Fprintf(os.Stderr, "Unknown command: %s\n", cmd)
		os.Exit(1)
	}
}

type Report struct {
	Pipeline string         `json:"pipeline"`
	Targets  []TargetResult `json:"targets"`
	Summary  ReportSummary  `json:"summary"`
}

type ReportSummary struct {
	Total      int   `json:"total"`
	Built      int   `json:"built"`
	Cached     int   `json:"cached"`
	Failed     int   `json:"failed"`
	Skipped    int   `json:"skipped"`
	DurationMs int64 `json:"duration_ms"`
}

func makeReport(pipelineName string, results []TargetResult) Report {
	summary := ReportSummary{Total: len(results)}
	var totalDur int64
	for _, r := range results {
		totalDur += r.DurationMs
		switch r.Status {
		case "built":
			summary.Built++
		case "cached":
			summary.Cached++
		case "failed":
			summary.Failed++
		case "skipped":
			summary.Skipped++
		}
	}
	summary.DurationMs = totalDur
	return Report{
		Pipeline: pipelineName,
		Targets:  results,
		Summary:  summary,
	}
}

func cmdBuild(args []string) {
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	targetsStr := fs.String("targets", "", "comma-separated list of targets")
	parallel := fs.Int("parallel", 0, "max parallel executions (default: num CPUs)")
	noCache := fs.Bool("no-cache", false, "skip cache lookups")
	reportPath := fs.String("report", "", "write JSON report to file")
	vars := make(varFlag)
	fs.Var(&vars, "var", "set variable key=value (repeatable)")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	merged, err := LoadMergedConfig(*configPath, map[string]string(vars))
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	dag, err := NewDAG(merged.Targets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	var targetNames []string
	if *targetsStr != "" {
		parts := strings.Split(*targetsStr, ",")
		for _, p := range parts {
			p = strings.TrimSpace(p)
			if p != "" {
				targetNames = append(targetNames, p)
			}
		}
		targetNames, err = dag.FilterToTargets(targetNames)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %s\n", err)
			os.Exit(1)
		}
	} else {
		targetNames, err = dag.TopologicalSort()
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %s\n", err)
			os.Exit(1)
		}
	}

	cache := NewCache(merged.ConfigDir)
	executor := NewExecutor(dag, cache, merged.ConfigDir, *parallel, *noCache)
	results := executor.Execute(targetNames)

	report := makeReport(merged.PipelineName, results)

	data, _ := json.MarshalIndent(report, "", "  ")
	fmt.Println(string(data))

	if *reportPath != "" {
		os.WriteFile(*reportPath, data, 0644)
	}

	for _, r := range results {
		if r.Status == "failed" {
			os.Exit(1)
		}
	}
}

func cmdGraph(args []string) {
	fs := flag.NewFlagSet("graph", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	vars := make(varFlag)
	fs.Var(&vars, "var", "set variable key=value (repeatable)")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	merged, err := LoadMergedConfig(*configPath, map[string]string(vars))
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	dag, err := NewDAG(merged.Targets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	fmt.Print(dag.ToDOT(merged.PipelineName))
}

func cmdClean(args []string) {
	fs := flag.NewFlagSet("clean", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	vars := make(varFlag)
	fs.Var(&vars, "var", "set variable key=value (repeatable)")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	merged, err := LoadMergedConfig(*configPath, map[string]string(vars))
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	cache := NewCache(merged.ConfigDir)
	if err := cache.Clean(); err != nil {
		fmt.Fprintf(os.Stderr, "Error cleaning cache: %s\n", err)
		os.Exit(1)
	}

	fmt.Fprintln(os.Stderr, "Cache cleaned.")
}

func cmdStatus(args []string) {
	fs := flag.NewFlagSet("status", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	vars := make(varFlag)
	fs.Var(&vars, "var", "set variable key=value (repeatable)")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	merged, err := LoadMergedConfig(*configPath, map[string]string(vars))
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	cache := NewCache(merged.ConfigDir)
	statuses := cache.StatusForTargets(merged.Targets, merged.ConfigDir)

	output := struct {
		Targets []CacheStatusEntry `json:"targets"`
	}{Targets: statuses}

	data, _ := json.MarshalIndent(output, "", "  ")
	fmt.Println(string(data))
}
GOEOF

########################################
# Build the binary
########################################
go build -o buildctl .
