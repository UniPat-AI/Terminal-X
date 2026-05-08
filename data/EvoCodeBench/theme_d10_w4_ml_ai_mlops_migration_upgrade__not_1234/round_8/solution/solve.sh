#!/bin/bash
set -e
cd /app

# Round 8: Add weighted ensembles + ensemble info
# Replaces ensemble.go entirely (builds on Round 7's foundation)

cat > ensemble.go << 'EOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const ensembleDir = "/app/models/ensembles"

type EnsembleConfig struct {
	Name     string    `json:"name"`
	Models   []string  `json:"models"`
	Strategy string    `json:"strategy"`
	Weights  []float64 `json:"weights"`
	Created  string    `json:"created"`
}

func cmdEnsemble(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe ensemble <create|list|run|remove|info> ...\n")
		os.Exit(1)
	}
	subCmd := args[0]
	subArgs := args[1:]
	switch subCmd {
	case "create":
		cmdEnsembleCreate(subArgs)
	case "list":
		cmdEnsembleList(subArgs)
	case "run":
		cmdEnsembleRun(subArgs)
	case "remove":
		cmdEnsembleRemove(subArgs)
	case "info":
		cmdEnsembleInfo(subArgs)
	default:
		fmt.Fprintf(os.Stderr, "unknown ensemble command: %s\n", subCmd)
		os.Exit(1)
	}
}

func cmdEnsembleCreate(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe ensemble create <name> --models <m1,m2,...> [--strategy <s>] [--weights <w1,w2,...>]\n")
		os.Exit(1)
	}
	name := args[0]
	flags := parseFlags(args[1:])

	modelsStr := flags["models"]
	if modelsStr == "" {
		fmt.Fprintf(os.Stderr, "error: --models is required\n")
		os.Exit(1)
	}

	strategy := flags["strategy"]
	if strategy == "" {
		strategy = "average"
	}

	modelNames := strings.Split(modelsStr, ",")
	for i := range modelNames {
		modelNames[i] = strings.TrimSpace(modelNames[i])
	}

	// Parse weights
	var weights []float64
	weightsStr := flags["weights"]
	if weightsStr != "" {
		parts := strings.Split(weightsStr, ",")
		if len(parts) != len(modelNames) {
			fmt.Fprintf(os.Stderr, "error: weight count mismatch\n")
			os.Exit(1)
		}
		for _, p := range parts {
			w, err := strconv.ParseFloat(strings.TrimSpace(p), 64)
			if err != nil || w <= 0 {
				fmt.Fprintf(os.Stderr, "error: weights must be positive\n")
				os.Exit(1)
			}
			weights = append(weights, w)
		}
	} else {
		for range modelNames {
			weights = append(weights, 1.0)
		}
	}

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	var numOutputs uint32
	for i, mName := range modelNames {
		entry := findEntry(entries, mName)
		if entry == nil {
			fmt.Fprintf(os.Stderr, "error: model not found: %s\n", mName)
			os.Exit(1)
		}
		w, err := loadWeights(entry.Path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
		if i == 0 {
			numOutputs = w.NumOutputs
		} else if w.NumOutputs != numOutputs {
			fmt.Fprintf(os.Stderr, "error: output dimension mismatch\n")
			os.Exit(1)
		}
	}

	os.MkdirAll(ensembleDir, 0755)
	cfgPath := filepath.Join(ensembleDir, name+".json")
	if _, err := os.Stat(cfgPath); err == nil {
		fmt.Fprintf(os.Stderr, "error: ensemble already exists: %s\n", name)
		os.Exit(1)
	}

	cfg := EnsembleConfig{
		Name:     name,
		Models:   modelNames,
		Strategy: strategy,
		Weights:  weights,
		Created:  time.Now().Format("2006-01-02"),
	}

	data, _ := json.MarshalIndent(cfg, "", "  ")
	os.WriteFile(cfgPath, data, 0644)
	fmt.Printf("ensemble '%s' created with %d models (strategy=%s)\n", name, len(modelNames), strategy)
}

func cmdEnsembleList(args []string) {
	entries, err := os.ReadDir(ensembleDir)
	if err != nil || len(entries) == 0 {
		fmt.Println("no ensembles")
		return
	}
	found := false
	for _, de := range entries {
		if !strings.HasSuffix(de.Name(), ".json") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(ensembleDir, de.Name()))
		if err != nil {
			continue
		}
		var cfg EnsembleConfig
		if err := json.Unmarshal(data, &cfg); err != nil {
			continue
		}
		fmt.Printf("%s  %s  %d models\n", cfg.Name, cfg.Strategy, len(cfg.Models))
		found = true
	}
	if !found {
		fmt.Println("no ensembles")
	}
}

func cmdEnsembleRun(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe ensemble run <name> --input <file> [--format csv|json]\n")
		os.Exit(1)
	}
	name := args[0]
	flags := parseFlags(args[1:])
	inputFile := flags["input"]
	format := flags["format"]
	if format == "" {
		format = "csv"
	}

	cfgPath := filepath.Join(ensembleDir, name+".json")
	data, err := os.ReadFile(cfgPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: ensemble not found: %s\n", name)
		os.Exit(1)
	}
	var cfg EnsembleConfig
	json.Unmarshal(data, &cfg)

	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "error: --input is required\n")
		os.Exit(1)
	}

	entries, _ := loadRegistry()

	// Read input once
	inputs, err := readInputCSV(inputFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	// Run inference for each model using the existing full inference pipeline
	var allResults [][][]float64
	for _, mName := range cfg.Models {
		entry := findEntry(entries, mName)
		if entry == nil {
			fmt.Fprintf(os.Stderr, "error: model not found: %s\n", mName)
			os.Exit(1)
		}
		w, err := loadWeights(entry.Path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
		if len(inputs) > 0 && len(inputs[0]) != int(w.NumFeatures) {
			fmt.Fprintf(os.Stderr, "error: feature mismatch\n")
			os.Exit(1)
		}
		p, err := loadPipelineConfig(entry.Path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}

		// Copy inputs since runInference/preprocess may modify them
		inputsCopy := make([][]float64, len(inputs))
		for i, row := range inputs {
			inputsCopy[i] = make([]float64, len(row))
			copy(inputsCopy[i], row)
		}

		results := runInference(inputsCopy, w, p)
		allResults = append(allResults, results)
	}

	numRows := len(allResults[0])
	numOutputs := len(allResults[0][0])

	// Ensure weights exist
	if len(cfg.Weights) == 0 {
		for range cfg.Models {
			cfg.Weights = append(cfg.Weights, 1.0)
		}
	}

	combined := make([][]float64, numRows)
	for r := 0; r < numRows; r++ {
		combined[r] = make([]float64, numOutputs)
		for o := 0; o < numOutputs; o++ {
			switch cfg.Strategy {
			case "average":
				weightSum := 0.0
				valSum := 0.0
				for m := range allResults {
					valSum += cfg.Weights[m] * allResults[m][r][o]
					weightSum += cfg.Weights[m]
				}
				combined[r][o] = valSum / weightSum
			case "max":
				maxVal := allResults[0][r][o]
				for m := 1; m < len(allResults); m++ {
					if allResults[m][r][o] > maxVal {
						maxVal = allResults[m][r][o]
					}
				}
				combined[r][o] = maxVal
			case "min":
				minVal := allResults[0][r][o]
				for m := 1; m < len(allResults); m++ {
					if allResults[m][r][o] < minVal {
						minVal = allResults[m][r][o]
					}
				}
				combined[r][o] = minVal
			}
		}
	}

	writeOutput(os.Stdout, combined, format)
}

func cmdEnsembleRemove(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe ensemble remove <name>\n")
		os.Exit(1)
	}
	name := args[0]
	cfgPath := filepath.Join(ensembleDir, name+".json")
	if _, err := os.Stat(cfgPath); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: ensemble not found: %s\n", name)
		os.Exit(1)
	}
	os.Remove(cfgPath)
	fmt.Printf("ensemble '%s' removed\n", name)
}

func cmdEnsembleInfo(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe ensemble info <name>\n")
		os.Exit(1)
	}
	name := args[0]
	cfgPath := filepath.Join(ensembleDir, name+".json")
	data, err := os.ReadFile(cfgPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: ensemble not found: %s\n", name)
		os.Exit(1)
	}
	var cfg EnsembleConfig
	json.Unmarshal(data, &cfg)

	fmt.Printf("Name:     %s\n", cfg.Name)
	fmt.Printf("Strategy: %s\n", cfg.Strategy)
	fmt.Printf("Created:  %s\n", cfg.Created)
	fmt.Printf("Models:\n")
	for i, m := range cfg.Models {
		w := 1.0
		if i < len(cfg.Weights) {
			w = cfg.Weights[i]
		}
		fmt.Printf("  %s (weight: %.2f)\n", m, w)
	}
}
EOF

# Remove old ensemble_helpers.go if it exists from round 7
rm -f ensemble_helpers.go

# Build
go build -o /usr/local/bin/mlpipe . 2>&1
