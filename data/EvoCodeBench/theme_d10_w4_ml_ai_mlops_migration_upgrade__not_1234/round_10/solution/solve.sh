#!/bin/bash
set -e
cd /app

cat > benchmark_cmd.go << 'EOF'
package main

import (
	"fmt"
	"math"
	"os"
	"strconv"
	"time"
)

func cmdBenchmark(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe benchmark <model> --input <file> [--runs <N>]\n")
		os.Exit(1)
	}
	modelName := args[0]
	flags := parseFlags(args[1:])
	inputFile := flags["input"]
	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "error: --input is required\n")
		os.Exit(1)
	}

	if _, err := os.Stat(inputFile); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: file not found: %s\n", inputFile)
		os.Exit(1)
	}

	runs := 10
	if r := flags["runs"]; r != "" {
		runs, _ = strconv.Atoi(r)
		if runs <= 0 {
			runs = 10
		}
	}

	entries, _ := loadRegistry()
	entry := findEntry(entries, modelName)
	if entry == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", modelName)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	cfg, err := loadPipelineConfig(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	inputData, err := readInputCSV(inputFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	numRows := len(inputData)

	start := time.Now()
	for r := 0; r < runs; r++ {
		// Copy inputs since runInference may modify them via preprocess
		inputsCopy := make([][]float64, len(inputData))
		for i, row := range inputData {
			inputsCopy[i] = make([]float64, len(row))
			copy(inputsCopy[i], row)
		}
		runInference(inputsCopy, weights, cfg)
	}
	elapsed := time.Since(start)

	totalMs := float64(elapsed.Microseconds()) / 1000.0
	avgPerRun := totalMs / float64(runs)
	avgPerRow := (float64(elapsed.Microseconds()) / float64(runs*numRows))
	throughput := float64(runs*numRows) / elapsed.Seconds()

	fmt.Printf("Benchmark: %s (%d runs, %d rows per run)\n", modelName, runs, numRows)
	fmt.Printf("Total time:    %.1fms\n", totalMs)
	fmt.Printf("Avg per run:   %.1fms\n", avgPerRun)
	fmt.Printf("Avg per row:   %.1fus\n", avgPerRow)
	fmt.Printf("Throughput:    %.0f rows/sec\n", throughput)
}

func cmdPrune(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe prune <model> --threshold <value> [--dry-run]\n")
		os.Exit(1)
	}
	modelName := args[0]
	flags := parseFlags(args[1:])

	threshStr := flags["threshold"]
	if threshStr == "" {
		fmt.Fprintf(os.Stderr, "error: --threshold is required\n")
		os.Exit(1)
	}
	threshold, err := strconv.ParseFloat(threshStr, 64)
	if err != nil || threshold <= 0 {
		fmt.Fprintf(os.Stderr, "error: threshold must be positive\n")
		os.Exit(1)
	}

	dryRun := flags["dry-run"] == "true"

	entries, _ := loadRegistry()
	entry := findEntry(entries, modelName)
	if entry == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", modelName)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	totalWeights := len(weights.Weights)
	prunedCount := 0
	for i, w := range weights.Weights {
		if math.Abs(w) < threshold {
			prunedCount++
			if !dryRun {
				weights.Weights[i] = 0.0
			}
		}
	}

	sparsity := float64(prunedCount) / float64(totalWeights) * 100.0

	newZeros := 0
	for _, w := range weights.Weights {
		if w == 0 {
			newZeros++
		}
	}
	newSparsity := float64(newZeros) / float64(totalWeights) * 100.0
	if dryRun {
		newSparsity = sparsity
	}

	if !dryRun {
		// Create checkpoint before pruning
		cpArgs := []string{modelName, "--name", "pre-prune"}
		cmdCheckpoint(cpArgs)

		// Write pruned weights
		weightsPath := entry.Path + "/weights.bin"
		writeWeights(weightsPath, weights)
	}

	fmt.Printf("Pruning '%s' (threshold=%g)\n", modelName, threshold)
	fmt.Printf("Total weights:  %d\n", totalWeights)
	fmt.Printf("Pruned:         %d (%.1f%%)\n", prunedCount, sparsity)
	fmt.Printf("New sparsity:   %.1f%%\n", newSparsity)
	if dryRun {
		fmt.Println("(dry run - no changes made)")
	}
}
EOF

# Register commands
awk '/case "version":/{print "\tcase \"benchmark\":"; print "\t\tcmdBenchmark(args)"; print "\tcase \"prune\":"; print "\t\tcmdPrune(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

go build -o /usr/local/bin/mlpipe . 2>&1
