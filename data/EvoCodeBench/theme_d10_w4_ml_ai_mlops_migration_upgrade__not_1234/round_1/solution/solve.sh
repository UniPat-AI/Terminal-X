#!/bin/bash
set -e

cd /app

# Fix 1: Endianness bug in format.go - num_outputs read as BigEndian should be LittleEndian
sed -i 's/binary.Read(f, binary.BigEndian, \&no)/binary.Read(f, binary.LittleEndian, \&no)/' format.go

# Fix 2: Normalization formula in inference.go - needs to apply ScaleMin properly
sed -i 's/result\[i\]\[j\] = normalized \* cfg\.ScaleMax/result[i][j] = cfg.ScaleMin + normalized * (cfg.ScaleMax - cfg.ScaleMin)/' inference.go

# Add stats command
cat > stats.go << 'GOEOF'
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

	if len(records) == 0 {
		fmt.Fprintf(os.Stderr, "error: empty input file\n")
		os.Exit(1)
	}

	var headers []string
	startRow := 0
	if isHeader(records[0]) {
		headers = records[0]
		startRow = 1
	} else {
		headers = make([]string, len(records[0]))
		for i := range headers {
			headers[i] = fmt.Sprintf("col_%d", i)
		}
	}

	numCols := len(headers)
	columns := make([][]float64, numCols)
	missing := make([]int, numCols)
	for i := range columns {
		columns[i] = make([]float64, 0)
	}

	for i := startRow; i < len(records); i++ {
		for j := 0; j < numCols && j < len(records[i]); j++ {
			val := strings.TrimSpace(records[i][j])
			if val == "" || val == "NA" || val == "nan" || val == "NaN" {
				missing[j]++
			} else {
				v, err := strconv.ParseFloat(val, 64)
				if err != nil {
					missing[j]++
				} else {
					columns[j] = append(columns[j], v)
				}
			}
		}
	}

	fmt.Println("=== Per-Column Statistics ===")
	fmt.Printf("%-12s %6s %7s %12s %12s %12s %12s\n", "Column", "Count", "Missing", "Min", "Max", "Mean", "StdDev")
	for i, name := range headers {
		col := columns[i]
		count := len(col)
		if count == 0 {
			fmt.Printf("%-12s %6d %7d %12s %12s %12s %12s\n", name, count, missing[i], "N/A", "N/A", "N/A", "N/A")
			continue
		}
		minVal, maxVal := col[0], col[0]
		sum := 0.0
		for _, v := range col {
			if v < minVal {
				minVal = v
			}
			if v > maxVal {
				maxVal = v
			}
			sum += v
		}
		mean := sum / float64(count)
		variance := 0.0
		for _, v := range col {
			diff := v - mean
			variance += diff * diff
		}
		stddev := math.Sqrt(variance / float64(count))
		fmt.Printf("%-12s %6d %7d %12.4f %12.4f %12.4f %12.4f\n", name, count, missing[i], minVal, maxVal, mean, stddev)
	}

	fmt.Println()
	fmt.Println("=== Correlation Matrix ===")
	fmt.Printf("%-12s", "")
	for _, name := range headers {
		fmt.Printf(" %12s", name)
	}
	fmt.Println()

	for i := 0; i < numCols; i++ {
		fmt.Printf("%-12s", headers[i])
		for j := 0; j < numCols; j++ {
			corr := pearsonCorrelation(columns[i], columns[j], records[startRow:], i, j)
			fmt.Printf(" %12.4f", corr)
		}
		fmt.Println()
	}
}

func pearsonCorrelation(colI, colJ []float64, records [][]string, idxI, idxJ int) float64 {
	var xs, ys []float64
	for _, row := range records {
		valI := strings.TrimSpace(row[idxI])
		valJ := strings.TrimSpace(row[idxJ])
		if valI == "" || valI == "NA" || valI == "nan" || valI == "NaN" {
			continue
		}
		if valJ == "" || valJ == "NA" || valJ == "nan" || valJ == "NaN" {
			continue
		}
		vi, errI := strconv.ParseFloat(valI, 64)
		vj, errJ := strconv.ParseFloat(valJ, 64)
		if errI != nil || errJ != nil {
			continue
		}
		xs = append(xs, vi)
		ys = append(ys, vj)
	}

	n := len(xs)
	if n < 2 {
		return 0.0
	}

	sumX, sumY := 0.0, 0.0
	for k := 0; k < n; k++ {
		sumX += xs[k]
		sumY += ys[k]
	}
	meanX := sumX / float64(n)
	meanY := sumY / float64(n)

	var num, denX, denY float64
	for k := 0; k < n; k++ {
		dx := xs[k] - meanX
		dy := ys[k] - meanY
		num += dx * dy
		denX += dx * dx
		denY += dy * dy
	}

	den := math.Sqrt(denX * denY)
	if den == 0 {
		return 0.0
	}
	return num / den
}
GOEOF

# Add diff command
cat > diff_cmd.go << 'GOEOF'
package main

import (
	"fmt"
	"math"
	"os"
)

func cmdDiff(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe diff <model1> <model2> --input <file>\n")
		os.Exit(1)
	}
	model1 := args[0]
	model2 := args[1]
	flags := parseFlags(args[2:])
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

	entry1 := findEntry(entries, model1)
	if entry1 == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", model1)
		os.Exit(1)
	}
	entry2 := findEntry(entries, model2)
	if entry2 == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", model2)
		os.Exit(1)
	}

	if err := checkModelDir(entry1.Path); err != nil {
		fmt.Fprintf(os.Stderr, "error: model '%s': model directory not found\n", model1)
		os.Exit(1)
	}
	if err := checkModelDir(entry2.Path); err != nil {
		fmt.Fprintf(os.Stderr, "error: model '%s': model directory not found\n", model2)
		os.Exit(1)
	}

	meta1, err := loadModelMeta(entry1.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading model1 metadata: %v\n", err)
		os.Exit(1)
	}
	meta2, err := loadModelMeta(entry2.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading model2 metadata: %v\n", err)
		os.Exit(1)
	}

	feat1 := 0
	fmt.Sscanf(meta1["features"], "%d", &feat1)
	feat2 := 0
	fmt.Sscanf(meta2["features"], "%d", &feat2)

	if feat1 != feat2 {
		fmt.Fprintf(os.Stderr, "error: feature count mismatch: %s expects %d features, %s expects %d features\n", model1, feat1, model2, feat2)
		os.Exit(1)
	}

	inputs, err := readInputCSV(inputFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading input: %v\n", err)
		os.Exit(1)
	}

	if len(inputs) > 0 && len(inputs[0]) != feat1 {
		fmt.Fprintf(os.Stderr, "error: input has %d features, model expects %d\n", len(inputs[0]), feat1)
		os.Exit(1)
	}

	w1, err := loadWeights(entry1.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	cfg1, err := loadPipelineConfig(entry1.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	w2, err := loadWeights(entry2.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	cfg2, err := loadPipelineConfig(entry2.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	results1 := runInference(inputs, w1, cfg1)
	results2 := runInference(inputs, w2, cfg2)

	outDim := int(w1.NumOutputs)
	if int(w2.NumOutputs) < outDim {
		outDim = int(w2.NumOutputs)
	}
	if w1.NumOutputs != w2.NumOutputs {
		fmt.Printf("Note: output dimension mismatch (%s: %d, %s: %d). Comparing first %d outputs.\n\n",
			model1, w1.NumOutputs, model2, w2.NumOutputs, outDim)
	}

	fmt.Println("=== Per-Row Differences ===")
	fmt.Printf("%-6s", "Row")
	for o := 0; o < outDim; o++ {
		fmt.Printf(" %12s", fmt.Sprintf("AbsDiff[%d]", o))
	}
	fmt.Println()

	var allDiffs []float64
	for i := range results1 {
		fmt.Printf("%-6d", i+1)
		for o := 0; o < outDim; o++ {
			diff := math.Abs(results1[i][o] - results2[i][o])
			allDiffs = append(allDiffs, diff)
			fmt.Printf(" %12.6f", diff)
		}
		fmt.Println()
	}

	mae := 0.0
	mse := 0.0
	maxErr := 0.0
	for _, d := range allDiffs {
		mae += d
		mse += d * d
		if d > maxErr {
			maxErr = d
		}
	}
	n := float64(len(allDiffs))
	mae /= n
	rmse := math.Sqrt(mse / n)

	fmt.Println()
	fmt.Println("=== Aggregate Metrics ===")
	fmt.Printf("MAE:              %.6f\n", mae)
	fmt.Printf("RMSE:             %.6f\n", rmse)
	fmt.Printf("Max Abs Error:    %.6f\n", maxErr)
}
GOEOF

# Add batch command
cat > batch.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func cmdBatch(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe batch <model> --dir <input_dir> --output-dir <output_dir> [--format csv|json]\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])
	inputDir := flags["dir"]
	outputDir := flags["output-dir"]
	format := flags["format"]
	if format == "" {
		format = "csv"
	}

	if inputDir == "" || outputDir == "" {
		fmt.Fprintf(os.Stderr, "error: --dir and --output-dir are required\n")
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
	if err := checkModelDir(entry.Path); err != nil {
		fmt.Fprintf(os.Stderr, "error: model '%s': model directory not found\n", modelName)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}
	pipelineCfg, err := loadPipelineConfig(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading pipeline config: %v\n", err)
		os.Exit(1)
	}

	if err := os.MkdirAll(outputDir, 0755); err != nil {
		fmt.Fprintf(os.Stderr, "error creating output directory: %v\n", err)
		os.Exit(1)
	}

	files, err := filepath.Glob(filepath.Join(inputDir, "*.csv"))
	if err != nil {
		fmt.Fprintf(os.Stderr, "error listing files: %v\n", err)
		os.Exit(1)
	}

	totalFiles := 0
	totalRows := 0
	var failures []string

	for _, inputFile := range files {
		totalFiles++
		inputs, err := readInputCSV(inputFile)
		if err != nil {
			failures = append(failures, fmt.Sprintf("%s: %v", filepath.Base(inputFile), err))
			continue
		}

		if len(inputs) > 0 && len(inputs[0]) != int(weights.NumFeatures) {
			failures = append(failures, fmt.Sprintf("%s: feature count mismatch (expected %d, got %d)",
				filepath.Base(inputFile), weights.NumFeatures, len(inputs[0])))
			continue
		}

		results := runInference(inputs, weights, pipelineCfg)
		totalRows += len(results)

		baseName := strings.TrimSuffix(filepath.Base(inputFile), ".csv")
		ext := "csv"
		if format == "json" {
			ext = "json"
		}
		outputFile := filepath.Join(outputDir, baseName+"."+ext)

		f, err := os.Create(outputFile)
		if err != nil {
			failures = append(failures, fmt.Sprintf("%s: %v", filepath.Base(inputFile), err))
			continue
		}
		writeOutput(f, results, format)
		f.Close()
	}

	fmt.Println("=== Batch Processing Summary ===")
	fmt.Printf("Total files:     %d\n", totalFiles)
	fmt.Printf("Successful:      %d\n", totalFiles-len(failures))
	fmt.Printf("Failed:          %d\n", len(failures))
	fmt.Printf("Total rows:      %d\n", totalRows)
	if len(failures) > 0 {
		fmt.Println("\nFailed files:")
		for _, fail := range failures {
			fmt.Printf("  - %s\n", fail)
		}
	}
}
GOEOF

# Add model directory check utility
cat > utils.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func checkModelDir(modelDir string) error {
	if _, err := os.Stat(modelDir); os.IsNotExist(err) {
		return fmt.Errorf("model directory not found: %s", modelDir)
	}
	return nil
}

func validateFeatureCount(inputs [][]float64, expectedFeatures uint32) error {
	if len(inputs) == 0 {
		return nil
	}
	actual := len(inputs[0])
	if actual != int(expectedFeatures) {
		return fmt.Errorf("feature count mismatch: input has %d features, model expects %d", actual, expectedFeatures)
	}
	return nil
}

func resolveModelPath(name string) (string, *RegistryEntry, error) {
	entries, err := loadRegistry()
	if err != nil {
		return "", nil, err
	}
	entry := findEntry(entries, name)
	if entry == nil {
		return "", nil, fmt.Errorf("model '%s' not found", name)
	}
	if err := checkModelDir(entry.Path); err != nil {
		return "", nil, fmt.Errorf("model '%s': model directory not found", name)
	}
	return filepath.Clean(entry.Path), entry, nil
}
GOEOF

# Update main.go to add new commands
sed -i 's/case "export":/case "stats":\n\t\tcmdStats(args)\n\tcase "diff":\n\t\tcmdDiff(args)\n\tcase "batch":\n\t\tcmdBatch(args)\n\tcase "export":/' main.go

# Add input validation to the run command - modify inference.go
# We need to add feature count validation in cmdRun
sed -i '/results := runInference(inputs, weights, pipelineCfg)/i\\tif err := validateFeatureCount(inputs, weights.NumFeatures); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: %v\\n", err)\n\t\tos.Exit(1)\n\t}\n' inference.go

# Add model directory validation to cmdRun
sed -i '/weights, err := loadWeights(entry.Path)/i\\tif err := checkModelDir(entry.Path); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: model '\''%s'\'': model directory not found\\n", modelName)\n\t\tos.Exit(1)\n\t}\n' inference.go

# Add model directory validation to cmdInfo, cmdValidate, cmdExport
sed -i '/meta, err := loadModelMeta(entry.Path)/i\\tif err := checkModelDir(entry.Path); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: model '\''%s'\'': model directory not found\\n", name)\n\t\tos.Exit(1)\n\t}\n' registry.go

sed -i '/errors := validateModel(entry.Path)/i\\tif err := checkModelDir(entry.Path); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: model '\''%s'\'': model directory not found\\n", name)\n\t\tos.Exit(1)\n\t}\n' commands.go

perl -0pi -e 's/(func cmdExport\(args \[\]string\).*?entry := findEntry\(entries, name\)\n\tif entry == nil \{\n\t\tfmt\.Fprintf\(os\.Stderr, "error: model '\''%s'\'' not found\\n", name\)\n\t\tos\.Exit\(1\)\n\t\}\n)/$1\n\tif err := checkModelDir(entry.Path); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "error: model '\''%s'\'': model directory not found\\n", name)\n\t\tos.Exit(1)\n\t}\n/s' commands.go

# Update usage in main.go
sed -i 's/  export <model> --output <dir> Export model to directory/  stats --input <file>            Profile input data statistics\n  diff <model1> <model2> [opts]  Compare two models on same input\n  batch <model> [opts]           Batch process directory of inputs\n  export <model> --output <dir>  Export model to directory/' main.go

# Rebuild
go build -o /usr/local/bin/mlpipe .
