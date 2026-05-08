package main

import (
	"encoding/csv"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"strconv"
	"strings"
)

func cmdRun(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe run <model> [--input <file>] [--output <file>] [--format csv|json]\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])

	inputFile := flags["input"]
	if inputFile == "" {
		fmt.Fprintf(os.Stderr, "error: --input is required\n")
		os.Exit(1)
	}

	outputFormat := flags["format"]
	if outputFormat == "" {
		outputFormat = "csv"
	}
	if outputFormat != "csv" && outputFormat != "json" {
		fmt.Fprintf(os.Stderr, "error: unsupported format '%s', use 'csv' or 'json'\n", outputFormat)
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
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}

	pipelineCfg, err := loadPipelineConfig(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading pipeline config: %v\n", err)
		os.Exit(1)
	}

	inputs, err := readInputCSV(inputFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading input: %v\n", err)
		os.Exit(1)
	}

	results := runInference(inputs, weights, pipelineCfg)

	outputFile := flags["output"]
	if outputFile != "" {
		f, err := os.Create(outputFile)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error creating output file: %v\n", err)
			os.Exit(1)
		}
		defer f.Close()
		writeOutput(f, results, outputFormat)
	} else {
		writeOutput(os.Stdout, results, outputFormat)
	}
}

func readInputCSV(path string) ([][]float64, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	reader := csv.NewReader(f)
	records, err := reader.ReadAll()
	if err != nil {
		return nil, err
	}

	var data [][]float64
	for i, record := range records {
		if i == 0 && isHeader(record) {
			continue
		}
		row := make([]float64, len(record))
		for j, val := range record {
			val = strings.TrimSpace(val)
			if val == "" || val == "NA" || val == "nan" {
				row[j] = math.NaN()
			} else {
				row[j], err = strconv.ParseFloat(val, 64)
				if err != nil {
					return nil, fmt.Errorf("row %d col %d: %v", i, j, err)
				}
			}
		}
		data = append(data, row)
	}
	return data, nil
}

func isHeader(record []string) bool {
	for _, val := range record {
		_, err := strconv.ParseFloat(strings.TrimSpace(val), 64)
		if err == nil {
			return false
		}
	}
	return true
}

func runInference(inputs [][]float64, weights *WeightsData, cfg *PipelineConfig) [][]float64 {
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
			output[o] = sum
		}
		results[i] = output
	}

	return postprocess(results, cfg)
}

func preprocess(inputs [][]float64, cfg *PipelineConfig) [][]float64 {
	result := make([][]float64, len(inputs))
	for i, row := range inputs {
		result[i] = make([]float64, len(row))
		copy(result[i], row)
	}

	for i, row := range result {
		for j, val := range row {
			if math.IsNaN(val) {
				switch cfg.MissingStrategy {
				case "zero":
					result[i][j] = 0.0
				case "mean":
					result[i][j] = computeColumnMean(inputs, j)
				}
			}
		}
	}

	if cfg.Normalize {
		for j := 0; j < len(result[0]); j++ {
			minVal, maxVal := columnMinMax(result, j)
			rangeVal := maxVal - minVal
			if rangeVal == 0 {
				rangeVal = 1.0
			}
			for i := range result {
				// BUG: normalization formula incorrect - should map to [ScaleMin, ScaleMax]
				// but uses wrong formula that doesn't properly apply the target range
				normalized := (result[i][j] - minVal) / rangeVal
				result[i][j] = normalized * cfg.ScaleMax
			}
		}
	}

	return result
}

func postprocess(results [][]float64, cfg *PipelineConfig) [][]float64 {
	for i, row := range results {
		for j, val := range row {
			val = math.Max(val, cfg.ClipMin)
			val = math.Min(val, cfg.ClipMax)
			results[i][j] = roundToDigits(val, cfg.RoundDigits)
		}
	}
	return results
}

func computeColumnMean(data [][]float64, col int) float64 {
	sum := 0.0
	count := 0
	for _, row := range data {
		if col < len(row) && !math.IsNaN(row[col]) {
			sum += row[col]
			count++
		}
	}
	if count == 0 {
		return 0.0
	}
	return sum / float64(count)
}

func columnMinMax(data [][]float64, col int) (float64, float64) {
	minVal := math.Inf(1)
	maxVal := math.Inf(-1)
	for _, row := range data {
		if col < len(row) {
			if row[col] < minVal {
				minVal = row[col]
			}
			if row[col] > maxVal {
				maxVal = row[col]
			}
		}
	}
	return minVal, maxVal
}

func writeOutput(f *os.File, results [][]float64, format string) {
	switch format {
	case "csv":
		writer := csv.NewWriter(f)
		header := make([]string, len(results[0]))
		for i := range header {
			header[i] = fmt.Sprintf("output_%d", i)
		}
		writer.Write(header)
		for _, row := range results {
			record := make([]string, len(row))
			for j, val := range row {
				record[j] = strconv.FormatFloat(val, 'f', -1, 64)
			}
			writer.Write(record)
		}
		writer.Flush()
	case "json":
		type Prediction struct {
			Outputs []float64 `json:"outputs"`
		}
		type Result struct {
			Predictions []Prediction `json:"predictions"`
		}
		r := Result{}
		for _, row := range results {
			r.Predictions = append(r.Predictions, Prediction{Outputs: row})
		}
		enc := json.NewEncoder(f)
		enc.SetIndent("", "  ")
		enc.Encode(r)
	}
}
