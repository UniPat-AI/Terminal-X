#!/bin/bash
set -e
cd /app

# Round 11: Add explain command (step-by-step inference)

cat > explain_cmd.go << 'EOF'
package main

import (
	"fmt"
	"os"
	"strconv"
)

func cmdExplain(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe explain <model> --input <file> [--row <N>]\n")
		os.Exit(1)
	}
	modelName := args[0]
	flags := parseFlags(args[1:])
	inputFile := flags["input"]
	rowNum := 1
	if r := flags["row"]; r != "" {
		rowNum, _ = strconv.Atoi(r)
	}

	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "error: --input is required\n")
		os.Exit(1)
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

	if rowNum < 1 || rowNum > len(inputData) {
		fmt.Fprintf(os.Stderr, "error: row out of range (valid: 1-%d)\n", len(inputData))
		os.Exit(1)
	}

	fmt.Printf("Explaining prediction for row %d:\n", rowNum)
	fmt.Printf("Input:  %v\n", inputData[rowNum-1])

	// Run preprocess on the whole batch to get correct normalization
	processed := preprocess(inputData, cfg)
	row := processed[rowNum-1]

	fmt.Printf("Preprocessed: %v\n", row)

	fmt.Println("\nComputation:")
	for o := uint32(0); o < weights.NumOutputs; o++ {
		if weights.NumOutputs > 1 {
			fmt.Printf("  Output %d:\n", o)
		}
		sum := 0.0
		for fi := uint32(0); fi < weights.NumFeatures; fi++ {
			w := weights.Weights[o*weights.NumFeatures+fi]
			x := 0.0
			if int(fi) < len(row) {
				x = row[fi]
			}
			product := w * x
			sum += product
			fmt.Printf("    w[%d] * x[%d] = %.4f * %.4f = %.4f\n", fi, fi, w, x, product)
		}
		fmt.Printf("    bias = %.4f\n", weights.Bias[o])
		sum += weights.Bias[o]
		fmt.Printf("    raw output = %.4f\n", sum)

		activated := applyActivation(sum, weights.Activation)
		if weights.Activation > 0 {
			activations := []string{"none", "sigmoid", "relu", "tanh"}
			actName := "none"
			if int(weights.Activation) < len(activations) {
				actName = activations[weights.Activation]
			}
			fmt.Printf("    activation(%s) = %.4f\n", actName, activated)
		}

		// Postprocess
		final := roundToDigits(activated, cfg.RoundDigits)
		if final < cfg.ClipMin {
			final = cfg.ClipMin
		}
		if final > cfg.ClipMax {
			final = cfg.ClipMax
		}
		fmt.Printf("\n  Final output: [%.4f]\n", final)
	}
}
EOF

# Fix Round 11 ensemble semantics: each member applies its own preprocessing
# and activation, but ensemble postprocessing happens once after combination.
cat > ensemble_round11_fix.go << 'EOF'
package main

func runInferenceForEnsemble(inputs [][]float64, weights *WeightsData, cfg *PipelineConfig) [][]float64 {
	processed := preprocess(inputs, cfg)
	results := make([][]float64, len(processed))
	for i, row := range processed {
		output := make([]float64, weights.NumOutputs)
		for o := uint32(0); o < weights.NumOutputs; o++ {
			sum := weights.Bias[o]
			for f := uint32(0); f < weights.NumFeatures; f++ {
				if int(f) < len(row) {
					sum += row[f] * weights.Weights[o*weights.NumFeatures+f]
				}
			}
			output[o] = applyActivation(sum, weights.Activation)
		}
		results[i] = output
	}
	return results
}
EOF

perl -0pi -e 's/results := runInference\(inputsCopy, w, p\)/results := runInferenceForEnsemble(inputsCopy, w, p)/g' ensemble.go
perl -0pi -e 's/\n\twriteOutput\(os\.Stdout, combined, format\)/\n\tfirstEntry := findEntry(entries, cfg.Models[0])\n\tif firstEntry == nil {\n\t\tfmt.Fprintf(os.Stderr, "error: model not found: %s\\n", cfg.Models[0])\n\t\tos.Exit(1)\n\t}\n\tfirstPipeline, err := loadPipelineConfig(firstEntry.Path)\n\tif err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: %v\\n", err)\n\t\tos.Exit(1)\n\t}\n\tcombined = postprocess(combined, firstPipeline)\n\n\twriteOutput(os.Stdout, combined, format)/' ensemble.go

# Register command
awk '/case "version":/{print "\tcase \"explain\":"; print "\t\tcmdExplain(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

go build -o /usr/local/bin/mlpipe . 2>&1
