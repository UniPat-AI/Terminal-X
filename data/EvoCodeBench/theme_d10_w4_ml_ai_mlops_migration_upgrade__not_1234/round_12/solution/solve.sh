#!/bin/bash
set -e
cd /app

cat > compare_cmd.go << 'EOF'
package main

import (
	"fmt"
	"math"
	"os"
)

func cmdCompare(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe compare <model1> <model2> [--input <file>]\n")
		os.Exit(1)
	}
	name1 := args[0]
	name2 := args[1]
	flags := parseFlags(args[2:])
	inputFile := flags["input"]

	entries, _ := loadRegistry()

	entry1 := findEntry(entries, name1)
	if entry1 == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", name1)
		os.Exit(1)
	}
	entry2 := findEntry(entries, name2)
	if entry2 == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", name2)
		os.Exit(1)
	}

	w1, err := loadWeights(entry1.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	w2, err := loadWeights(entry2.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	activations := []string{"none", "sigmoid", "relu", "tanh"}
	act1, act2 := "none", "none"
	if int(w1.Activation) < len(activations) {
		act1 = activations[w1.Activation]
	}
	if int(w2.Activation) < len(activations) {
		act2 = activations[w2.Activation]
	}

	fmt.Printf("Comparing '%s' vs '%s'\n\n", name1, name2)
	fmt.Println("Structure:")
	fmt.Printf("  Features:   %d vs %d %s\n", w1.NumFeatures, w2.NumFeatures, matchStr(w1.NumFeatures == w2.NumFeatures))
	fmt.Printf("  Outputs:    %d vs %d %s\n", w1.NumOutputs, w2.NumOutputs, matchStr(w1.NumOutputs == w2.NumOutputs))
	fmt.Printf("  Format:     v%d vs v%d %s\n", w1.Version, w2.Version, matchStr(w1.Version == w2.Version))
	fmt.Printf("  Activation: %s vs %s %s\n", act1, act2, matchStr(act1 == act2))

	if w1.NumFeatures != w2.NumFeatures || w1.NumOutputs != w2.NumOutputs {
		fmt.Println("\nskipping weight comparison: dimension mismatch")
		return
	}

	// Weight comparison
	maxDiff := 0.0
	sumDiff := 0.0
	changed := 0
	total := len(w1.Weights)
	for i := range w1.Weights {
		d := math.Abs(w1.Weights[i] - w2.Weights[i])
		if d > maxDiff {
			maxDiff = d
		}
		sumDiff += d
		if d > 1e-10 {
			changed++
		}
	}
	meanDiff := sumDiff / float64(total)
	pct := float64(changed) / float64(total) * 100.0

	fmt.Println("\nWeight differences:")
	fmt.Printf("  Max absolute diff:  %.6f\n", maxDiff)
	fmt.Printf("  Mean absolute diff: %.6f\n", meanDiff)
	fmt.Printf("  Weights changed:    %d/%d (%.1f%%)\n", changed, total, pct)

	// Bias comparison
	biasMaxDiff := 0.0
	for i := range w1.Bias {
		d := math.Abs(w1.Bias[i] - w2.Bias[i])
		if d > biasMaxDiff {
			biasMaxDiff = d
		}
	}
	fmt.Println("\nBias differences:")
	fmt.Printf("  Max absolute diff:  %.6f\n", biasMaxDiff)

	// Inference comparison if input provided
	if inputFile != "" {
		if _, err := os.Stat(inputFile); os.IsNotExist(err) {
			fmt.Fprintf(os.Stderr, "error: file not found: %s\n", inputFile)
			os.Exit(1)
		}

		cfg1, _ := loadPipelineConfig(entry1.Path)
		cfg2, _ := loadPipelineConfig(entry2.Path)

		inputData, err := readInputCSV(inputFile)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}

		// Run full inference for each model
		inputCopy1 := make([][]float64, len(inputData))
		inputCopy2 := make([][]float64, len(inputData))
		for i, row := range inputData {
			inputCopy1[i] = make([]float64, len(row))
			copy(inputCopy1[i], row)
			inputCopy2[i] = make([]float64, len(row))
			copy(inputCopy2[i], row)
		}

		results1 := runInference(inputCopy1, w1, cfg1)
		results2 := runInference(inputCopy2, w2, cfg2)

		numRows := len(inputData)
		var diffs []float64
		agree := 0

		for r := 0; r < numRows; r++ {
			rowMaxDiff := 0.0
			for i := range results1[r] {
				d := math.Abs(results1[r][i] - results2[r][i])
				diffs = append(diffs, d)
				if d > rowMaxDiff {
					rowMaxDiff = d
				}
			}
			if rowMaxDiff < 0.001 {
				agree++
			}
		}

		mae := 0.0
		mse := 0.0
		infMaxDiff := 0.0
		for _, d := range diffs {
			mae += d
			mse += d * d
			if d > infMaxDiff {
				infMaxDiff = d
			}
		}
		mae /= float64(len(diffs))
		rmse := math.Sqrt(mse / float64(len(diffs)))
		agreePct := float64(agree) / float64(numRows) * 100.0

		fmt.Printf("\nInference comparison (%d rows):\n", numRows)
		fmt.Printf("  MAE:  %.6f\n", mae)
		fmt.Printf("  RMSE: %.6f\n", rmse)
		fmt.Printf("  Max diff: %.6f\n", infMaxDiff)
		fmt.Printf("  Agreement: %.1f%% (rows where outputs differ by < 0.001)\n", agreePct)
	}
}

func matchStr(match bool) string {
	if match {
		return "[MATCH]"
	}
	return "[MISMATCH]"
}
EOF

# Register
awk '/case "version":/{print "\tcase \"compare\":"; print "\t\tcmdCompare(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

go build -o /usr/local/bin/mlpipe . 2>&1
