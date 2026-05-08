#!/bin/bash
set -e
cd /app

# === Step 1: Create improved stats command that handles non-numeric columns ===
# Remove the old stats.go entirely (it has cmdStats and pearsonCorrelation with incompatible signature)
for f in $(grep -rl "func cmdStats(" *.go 2>/dev/null); do
    if [ "$f" != "stats_cmd.go" ]; then
        rm -f "$f"
    fi
done
# Also remove any file with isHeader function that stats.go might have used
# (isHeader may be defined in stats.go which we just deleted - need to ensure it exists if used elsewhere)
if ! grep -rl "func isHeader(" *.go 2>/dev/null | grep -q .; then
    : # no isHeader function needed
fi

cat > stats_cmd.go << 'EOF'
package main

import (
	"encoding/csv"
	"fmt"
	"math"
	"os"
	"strconv"
	"strings"
)

func cmdStats(args []string) {
	flags := parseFlags(args)
	inputFile := flags["input"]
	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "usage: mlpipe stats --input <file>\n")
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
		fmt.Fprintf(os.Stderr, "error reading CSV: %v\n", err)
		os.Exit(1)
	}

	if len(records) < 2 {
		fmt.Fprintf(os.Stderr, "error: CSV file has no data rows\n")
		os.Exit(1)
	}

	headers := records[0]
	dataRows := records[1:]
	numCols := len(headers)

	numericCols := make([]bool, numCols)
	var nonNumericNames []string

	for c := 0; c < numCols; c++ {
		hasNumeric := false
		hasNonNumeric := false
		for _, row := range dataRows {
			if c < len(row) {
				val := strings.TrimSpace(row[c])
				if val == "" || val == "NA" || val == "NaN" || val == "na" || val == "nan" || val == "N/A" || val == "null" || val == "NULL" {
					continue
				}
				if _, err := strconv.ParseFloat(val, 64); err == nil {
					hasNumeric = true
				} else {
					hasNonNumeric = true
				}
			}
		}
		if hasNumeric && !hasNonNumeric {
			numericCols[c] = true
		} else {
			numericCols[c] = false
			nonNumericNames = append(nonNumericNames, strings.TrimSpace(headers[c]))
		}
	}

	if len(nonNumericNames) == numCols {
		fmt.Fprintf(os.Stderr, "error: no numeric columns found\n")
		os.Exit(1)
	}

	if len(nonNumericNames) > 0 {
		fmt.Printf("Note: skipping non-numeric columns: %s\n", strings.Join(nonNumericNames, ", "))
	}

	var numericIndices []int
	for c := 0; c < numCols; c++ {
		if numericCols[c] {
			numericIndices = append(numericIndices, c)
		}
	}

	type ColData struct {
		Name    string
		Values  []float64
		Missing int
	}

	columns := make([]ColData, len(numericIndices))
	for i, c := range numericIndices {
		columns[i].Name = strings.TrimSpace(headers[c])
		for _, row := range dataRows {
			if c >= len(row) {
				columns[i].Missing++
				continue
			}
			val := strings.TrimSpace(row[c])
			if val == "" || val == "NA" || val == "NaN" || val == "na" || val == "nan" || val == "N/A" || val == "null" || val == "NULL" {
				columns[i].Missing++
				continue
			}
			fv, err := strconv.ParseFloat(val, 64)
			if err != nil {
				columns[i].Missing++
				continue
			}
			columns[i].Values = append(columns[i].Values, fv)
		}
	}

	fmt.Printf("%-18s %5s %7s %12s %12s %12s %12s\n",
		"column", "count", "missing", "min", "max", "mean", "stddev")
	for _, col := range columns {
		count := len(col.Values)
		if count == 0 {
			fmt.Printf("%-18s %5d %7d %12s %12s %12s %12s\n",
				col.Name, 0, col.Missing, "N/A", "N/A", "N/A", "N/A")
			continue
		}
		minV, maxV := col.Values[0], col.Values[0]
		sum := 0.0
		for _, v := range col.Values {
			if v < minV {
				minV = v
			}
			if v > maxV {
				maxV = v
			}
			sum += v
		}
		mean := sum / float64(count)
		varSum := 0.0
		for _, v := range col.Values {
			d := v - mean
			varSum += d * d
		}
		stddev := math.Sqrt(varSum / float64(count))
		fmt.Printf("%-18s %5d %7d %12.4f %12.4f %12.4f %12.4f\n",
			col.Name, count, col.Missing, minV, maxV, mean, stddev)
	}

	if len(columns) > 1 {
		fmt.Println("\nCorrelation matrix:")
		fmt.Printf("%-12s", "")
		for _, col := range columns {
			fmt.Printf(" %12s", col.Name)
		}
		fmt.Println()

		for _, colI := range columns {
			fmt.Printf("%-12s", colI.Name)
			for _, colJ := range columns {
				corr := pearsonCorrelation(colI.Values, colJ.Values)
				fmt.Printf(" %12.4f", corr)
			}
			fmt.Println()
		}
	}
}

func pearsonCorrelation(x, y []float64) float64 {
	n := len(x)
	if n > len(y) {
		n = len(y)
	}
	if n == 0 {
		return 0
	}

	var sumX, sumY, sumXY, sumX2, sumY2 float64
	for i := 0; i < n; i++ {
		sumX += x[i]
		sumY += y[i]
		sumXY += x[i] * y[i]
		sumX2 += x[i] * x[i]
		sumY2 += y[i] * y[i]
	}

	fc := float64(n)
	num := fc*sumXY - sumX*sumY
	den := math.Sqrt((fc*sumX2 - sumX*sumX) * (fc*sumY2 - sumY*sumY))
	if den == 0 {
		return 0
	}
	return num / den
}
EOF

# === Step 2: Profile command ===
cat > profile_cmd.go << 'EOF'
package main

import (
	"fmt"
	"math"
	"os"
)

func cmdProfile(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe profile <model>\n")
		os.Exit(1)
	}

	name := args[0]
	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	entry := findEntry(entries, name)
	if entry == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", name)
		os.Exit(1)
	}

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	meta, err := loadModelMeta(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}

	weightsPath := entry.Path + "/weights.bin"
	fi, _ := os.Stat(weightsPath)
	fileSize := int64(0)
	if fi != nil {
		fileSize = fi.Size()
	}

	modelType := meta["type"]
	if modelType == "" {
		modelType = "unknown"
	}

	fmt.Printf("Name:       %s\n", meta["name"])
	fmt.Printf("Type:       %s\n", modelType)
	fmt.Printf("Format:     v%d\n", weights.Version)

	if weights.Version >= 2 {
		activations := []string{"none", "sigmoid", "relu", "tanh"}
		actName := "none"
		if int(weights.Activation) < len(activations) {
			actName = activations[weights.Activation]
		}
		fmt.Printf("Activation: %s\n", actName)
	}

	totalParams := int(weights.NumFeatures)*int(weights.NumOutputs) + int(weights.NumOutputs)
	fmt.Printf("Dimensions: %d x %d\n", weights.NumFeatures, weights.NumOutputs)
	fmt.Printf("Parameters: %d\n", totalParams)
	fmt.Printf("File size:  %d bytes\n", fileSize)

	if len(weights.Weights) > 0 {
		minW, maxW := weights.Weights[0], weights.Weights[0]
		sumW := 0.0
		zeroCount := 0
		for _, w := range weights.Weights {
			if w < minW {
				minW = w
			}
			if w > maxW {
				maxW = w
			}
			sumW += w
			if w == 0 {
				zeroCount++
			}
		}
		avgW := sumW / float64(len(weights.Weights))
		sparsity := float64(zeroCount) / float64(len(weights.Weights)) * 100.0

		fmt.Printf("Weight min: %.4f\n", minW)
		fmt.Printf("Weight max: %.4f\n", maxW)
		fmt.Printf("Weight avg: %.4f\n", avgW)

		fmt.Printf("Bias:       [")
		for i, b := range weights.Bias {
			if i > 0 {
				fmt.Printf(", ")
			}
			fmt.Printf("%.4f", b)
		}
		fmt.Printf("]\n")

		fmt.Printf("Sparsity:   %.1f%%\n", math.Floor(sparsity*10)/10)
	}
}
EOF

# === Step 3: Register profile command in main.go ===
if ! grep -q '"profile"' main.go; then
    awk '/case "version":/{print "\tcase \"profile\":"; print "\t\tcmdProfile(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go
fi

# Also remove stats_fix.go if it exists (artifact from earlier attempts)
rm -f stats_fix.go

# === Step 4: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
