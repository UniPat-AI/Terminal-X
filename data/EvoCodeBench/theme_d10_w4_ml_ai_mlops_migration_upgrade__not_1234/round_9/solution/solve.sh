#!/bin/bash
set -e
cd /app

# === Create validate and schema commands ===
cat > validate_cmd.go << 'EOF'
package main

import (
	"encoding/csv"
	"fmt"
	"os"
	"strconv"
	"strings"
)

func cmdValidateInput(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe validate-input <model> --input <file>\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])
	inputFile := flags["input"]

	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "error: --input is required\n")
		os.Exit(1)
	}

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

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

	if _, err := os.Stat(inputFile); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: file not found: %s\n", inputFile)
		os.Exit(1)
	}

	f, err := os.Open(inputFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	defer f.Close()

	reader := csv.NewReader(f)
	records, err := reader.ReadAll()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	if len(records) < 2 {
		fmt.Fprintf(os.Stderr, "error: no data rows\n")
		os.Exit(1)
	}

	numFeatures := int(weights.NumFeatures)
	totalRows := len(records) - 1
	validRows := 0
	invalidRows := 0
	missingCells := 0
	var issues []string

	for i, row := range records[1:] {
		rowNum := i + 1
		rowValid := true

		if len(row) != numFeatures {
			rowValid = false
			issues = append(issues, fmt.Sprintf("Row %d: column count %d, expected %d", rowNum, len(row), numFeatures))
		} else {
			for _, cell := range row {
				cell = strings.TrimSpace(cell)
				if cell == "" || cell == "NA" || cell == "NaN" || cell == "na" || cell == "nan" || cell == "N/A" {
					missingCells++
					rowValid = false
					issues = append(issues, fmt.Sprintf("Row %d: missing value", rowNum))
					continue
				}
				if _, err := strconv.ParseFloat(cell, 64); err != nil {
					rowValid = false
					issues = append(issues, fmt.Sprintf("Row %d: non-numeric value '%s'", rowNum, cell))
					break
				}
			}
		}

		if rowValid {
			validRows++
		} else {
			invalidRows++
		}
	}

	fmt.Printf("Validating input for model '%s' (%d features expected)\n", modelName, numFeatures)
	fmt.Printf("Total rows:    %d\n", totalRows)
	fmt.Printf("Valid rows:    %d\n", validRows)
	fmt.Printf("Invalid rows:  %d\n", invalidRows)
	fmt.Printf("Missing values: %d cells\n", missingCells)

	if len(issues) > 0 {
		fmt.Println("\nIssues:")
		limit := 5
		if len(issues) < limit {
			limit = len(issues)
		}
		for i := 0; i < limit; i++ {
			fmt.Printf("  %s\n", issues[i])
		}
	}

	if invalidRows > 0 {
		os.Exit(1)
	}
}

func cmdSchema(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe schema <model>\n")
		os.Exit(1)
	}

	modelName := args[0]

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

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

	fmt.Printf("Model: %s\n", modelName)
	fmt.Printf("Input features: %d\n", weights.NumFeatures)
	for i := uint32(0); i < weights.NumFeatures; i++ {
		fmt.Printf("  f%d: float64\n", i+1)
	}
	fmt.Printf("Output: %d values\n", weights.NumOutputs)

	if weights.Version >= 2 {
		activations := []string{"none", "sigmoid", "relu", "tanh"}
		actName := "none"
		if int(weights.Activation) < len(activations) {
			actName = activations[weights.Activation]
		}
		fmt.Printf("Activation: %s\n", actName)
	} else {
		fmt.Printf("Activation: none\n")
	}
}

func validateInputForRun(modelName string, inputFile string) bool {
	entries, _ := loadRegistry()
	entry := findEntry(entries, modelName)
	if entry == nil {
		return false
	}
	weights, err := loadWeights(entry.Path)
	if err != nil {
		return false
	}

	f, err := os.Open(inputFile)
	if err != nil {
		return false
	}
	defer f.Close()

	reader := csv.NewReader(f)
	records, err := reader.ReadAll()
	if err != nil {
		return false
	}

	if len(records) < 2 {
		return false
	}

	numFeatures := int(weights.NumFeatures)
	for _, row := range records[1:] {
		if len(row) != numFeatures {
			return false
		}
		for _, cell := range row {
			cell = strings.TrimSpace(cell)
			if cell == "" || cell == "NA" || cell == "NaN" || cell == "na" || cell == "nan" || cell == "N/A" {
				return false
			}
			if _, err := strconv.ParseFloat(cell, 64); err != nil {
				return false
			}
		}
	}
	return true
}
EOF

# === Patch cmdRun to support --strict flag ===
# Find the run command implementation
RUN_FILE=$(grep -rl "func cmdRun(" *.go 2>/dev/null | head -1)
if [ -n "$RUN_FILE" ]; then
    # Add strict check at the beginning of cmdRun after flag parsing
    sed -i '/func cmdRun/,/^}/{
        /inputFile.*flags\["input"\]/a\
\tstrictMode := flags["strict"] == "true"\
\tif strictMode && inputFile != "" {\
\t\tcmdValidateInput([]string{modelName, "--input", inputFile})\
\t}
    }' "$RUN_FILE" 2>/dev/null || true
fi

# === Register commands ===
awk '/case "version":/{print "\tcase \"validate-input\":"; print "\t\tcmdValidateInput(args)"; print "\tcase \"schema\":"; print "\t\tcmdSchema(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
