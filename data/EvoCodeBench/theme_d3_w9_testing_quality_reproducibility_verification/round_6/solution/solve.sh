#!/usr/bin/env bash
set -euo pipefail

cd /app

# Create new package directory for export subcommand
mkdir -p internal/export

###############################################################################
# NEW: internal/export/export.go — Export subcommand (CSV output)
###############################################################################
cat > internal/export/export.go << 'GOEOF'
package export

import (
	"encoding/json"
	"fmt"
	"os"
)

type InputReport struct {
	ManifestName    string      `json:"manifest_name"`
	ManifestVersion string      `json:"manifest_version"`
	OverallStatus   string      `json:"overall_status"`
	Steps           []InputStep `json:"steps"`
}

type InputStep struct {
	ID      string        `json:"id"`
	Status  string        `json:"status"`
	Outputs []interface{} `json:"outputs"`
}

// RunExport reads a report and outputs CSV to stdout.
// Returns: 0 (success), 2 (error).
func RunExport(filePath string) int {
	data, err := os.ReadFile(filePath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: export file not found: %s\n", filePath)
		return 2
	}

	var report InputReport
	if err := json.Unmarshal(data, &report); err != nil {
		fmt.Fprintf(os.Stderr, "error: invalid export input: %s: %s\n", filePath, err.Error())
		return 2
	}

	if report.ManifestName == "" {
		fmt.Fprintf(os.Stderr, "error: invalid export input: %s: missing manifest_name\n", filePath)
		return 2
	}
	if report.OverallStatus == "" {
		fmt.Fprintf(os.Stderr, "error: invalid export input: %s: missing overall_status\n", filePath)
		return 2
	}
	if report.Steps == nil {
		fmt.Fprintf(os.Stderr, "error: invalid export input: %s: missing steps\n", filePath)
		return 2
	}

	// Print CSV header
	fmt.Println("step_id,status,output_count")

	// Print data rows
	for _, step := range report.Steps {
		outputCount := len(step.Outputs)
		fmt.Printf("%s,%s,%d\n", step.ID, step.Status, outputCount)
	}

	return 0
}
GOEOF

###############################################################################
# Update cmd/repro-verify/main.go — Add "export" case
###############################################################################
cat > cmd/repro-verify/main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"repro-verify/internal/diff"
	"repro-verify/internal/engine"
	"repro-verify/internal/export"
	"repro-verify/internal/fingerprint"
	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
	"repro-verify/internal/policy"
	"repro-verify/internal/report"
	"repro-verify/internal/slice"
	"repro-verify/internal/summary"
	"repro-verify/internal/trend"
	"repro-verify/internal/verify"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify <verify|fingerprint|graph|diff|summary|trend|slice|export> [args]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "verify":
		runVerify(os.Args[2:])
	case "fingerprint":
		runFingerprint(os.Args[2:])
	case "graph":
		runGraph(os.Args[2:])
	case "diff":
		runDiff(os.Args[2:])
	case "summary":
		runSummary(os.Args[2:])
	case "trend":
		runTrend(os.Args[2:])
	case "slice":
		runSlice(os.Args[2:])
	case "export":
		runExport(os.Args[2:])
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", os.Args[1])
		os.Exit(2)
	}
}

func runVerify(args []string) {
	var manifestPath, steps, cacheDir, pipelineRoot string
	pipelineRoot = "."
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--steps":
			i++; steps = args[i]
		case "--cache-dir":
			i++; cacheDir = args[i]
		case "--pipeline-root":
			i++; pipelineRoot = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			} else {
				fmt.Fprintf(os.Stderr, "unexpected argument: %s\n", args[i])
				os.Exit(2)
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify verify <manifest.json> [flags]")
		os.Exit(2)
	}

	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	var targetSteps []string
	if steps != "" {
		targetSteps = strings.Split(steps, ",")
	}

	results, err := verify.Run(m, dag, pipelineRoot, targetSteps, cacheDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	rep := report.Generate(m, dag, results, targetSteps)

	var policyEval *policy.PolicyEvaluation
	if m.Policy != nil {
		policyEval = policy.Evaluate(m, rep)
		evalData, _ := json.Marshal(policyEval)
		rawMsg := json.RawMessage(evalData)
		rep.PolicyEvaluation = rawMsg
	}

	out, _ := report.Marshal(rep)
	fmt.Println(string(out))

	if policyEval != nil {
		switch policyEval.PolicyOverallStatus {
		case "PASS":
			os.Exit(0)
		case "FAIL":
			os.Exit(1)
		default:
			os.Exit(2)
		}
	}

	switch rep.OverallStatus {
	case "PASS":
		os.Exit(0)
	case "FAIL":
		os.Exit(1)
	default:
		os.Exit(2)
	}
}

func runFingerprint(args []string) {
	algo := "sha256"
	var filePath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--algorithm":
			i++; algo = args[i]
		default:
			if filePath == "" {
				filePath = args[i]
			}
		}
		i++
	}
	if filePath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify fingerprint <file> [--algorithm sha256|blake2b]")
		os.Exit(2)
	}
	fp, err := fingerprint.File(filePath, algo)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(2)
	}
	fmt.Println(fp)
}

func runGraph(args []string) {
	format := "json"
	var manifestPath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++; format = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify graph <manifest.json> [--format json|dot]")
		os.Exit(2)
	}
	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	switch format {
	case "json":
		out := graph.ToJSON(dag, m.Name)
		fmt.Println(string(out))
	case "dot":
		out := graph.ToDOT(dag, m.Name)
		fmt.Println(out)
	default:
		fmt.Fprintf(os.Stderr, "unknown format: %s\n", format)
		os.Exit(2)
	}
}

func runDiff(args []string) {
	format := "json"
	var positional []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			positional = append(positional, args[i])
		}
		i++
	}
	if len(positional) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify diff <baseline.json> <current.json> [--format json|text]")
		os.Exit(2)
	}
	exitCode := diff.RunDiff(positional[0], positional[1], format)
	os.Exit(exitCode)
}

func runSummary(args []string) {
	format := "json"
	var files []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			files = append(files, args[i])
		}
		i++
	}
	exitCode := summary.RunSummary(files, format)
	os.Exit(exitCode)
}

func runTrend(args []string) {
	format := "json"
	var files []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			files = append(files, args[i])
		}
		i++
	}
	exitCode := trend.RunTrend(files, format)
	os.Exit(exitCode)
}

func runSlice(args []string) {
	var filePath string
	var statuses []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--status":
			i++
			if i < len(args) {
				statuses = append(statuses, args[i])
			}
		default:
			if filePath == "" {
				filePath = args[i]
			}
		}
		i++
	}
	if filePath == "" {
		fmt.Fprintln(os.Stderr, "error: slice requires at least one --status flag")
		os.Exit(2)
	}
	exitCode := slice.RunSlice(filePath, statuses)
	os.Exit(exitCode)
}

func runExport(args []string) {
	var filePath string
	i := 0
	for i < len(args) {
		if filePath == "" {
			filePath = args[i]
		}
		i++
	}
	if filePath == "" {
		fmt.Fprintln(os.Stderr, "error: export requires a report file")
		os.Exit(2)
	}
	exitCode := export.RunExport(filePath)
	os.Exit(exitCode)
}

func init() {
	_ = engine.Execute // ensure import
}
GOEOF

###############################################################################
# Build the tool
###############################################################################
cd /app && go build -o /app/repro-verify ./cmd/repro-verify
