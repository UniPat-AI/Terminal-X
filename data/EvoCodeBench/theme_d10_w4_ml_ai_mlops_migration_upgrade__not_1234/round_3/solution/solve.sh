#!/bin/bash
set -e
cd /app

# === Step 1: Replace cmdExport with JSON export, add import and clone ===
cat > export_import.go << 'EOF'
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type ModelExport struct {
	Name          string      `json:"name"`
	Type          string      `json:"type"`
	Version       string      `json:"version"`
	FormatVersion uint32      `json:"format_version"`
	Features      uint32      `json:"features"`
	Outputs       uint32      `json:"outputs"`
	Activation    string      `json:"activation"`
	Weights       [][]float64 `json:"weights"`
	Bias          []float64   `json:"bias"`
	Pipeline      PipelineExport `json:"pipeline"`
}

type PipelineExport struct {
	Normalize       bool      `json:"normalize"`
	ScaleRange      [2]float64 `json:"scale_range"`
	MissingStrategy string    `json:"missing_strategy"`
	RoundDigits     int       `json:"round_digits"`
	ClipRange       [2]float64 `json:"clip_range"`
}

func cmdExportJSON(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe export <model> --output <path>\n")
		os.Exit(1)
	}
	name := args[0]
	flags := parseFlags(args[1:])

	outputPath := flags["output"]
	if outputPath == "" {
		fmt.Fprintf(os.Stderr, "error: --output is required\n")
		os.Exit(1)
	}

	if !strings.HasSuffix(outputPath, ".json") {
		outputPath = outputPath + ".json"
	}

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
		fmt.Fprintf(os.Stderr, "error loading metadata: %v\n", err)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}

	cfg, err := loadPipelineConfig(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading pipeline config: %v\n", err)
		os.Exit(1)
	}

	activationNames := []string{"none", "sigmoid", "relu", "tanh"}
	actName := "none"
	if int(weights.Activation) < len(activationNames) {
		actName = activationNames[weights.Activation]
	}

	// Reshape weights into 2D array [outputs][features]
	weights2D := make([][]float64, weights.NumOutputs)
	for o := uint32(0); o < weights.NumOutputs; o++ {
		weights2D[o] = make([]float64, weights.NumFeatures)
		for f := uint32(0); f < weights.NumFeatures; f++ {
			weights2D[o][f] = weights.Weights[o*weights.NumFeatures+f]
		}
	}

	export := ModelExport{
		Name:          meta["name"],
		Type:          meta["type"],
		Version:       meta["version"],
		FormatVersion: weights.Version,
		Features:      weights.NumFeatures,
		Outputs:       weights.NumOutputs,
		Activation:    actName,
		Weights:       weights2D,
		Bias:          weights.Bias,
		Pipeline: PipelineExport{
			Normalize:       cfg.Normalize,
			ScaleRange:      [2]float64{cfg.ScaleMin, cfg.ScaleMax},
			MissingStrategy: cfg.MissingStrategy,
			RoundDigits:     cfg.RoundDigits,
			ClipRange:       [2]float64{cfg.ClipMin, cfg.ClipMax},
		},
	}

	data, err := json.MarshalIndent(export, "", "  ")
	if err != nil {
		fmt.Fprintf(os.Stderr, "error encoding JSON: %v\n", err)
		os.Exit(1)
	}

	outDir := filepath.Dir(outputPath)
	if outDir != "" && outDir != "." {
		os.MkdirAll(outDir, 0755)
	}

	if err := os.WriteFile(outputPath, data, 0644); err != nil {
		fmt.Fprintf(os.Stderr, "error writing file: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("exported '%s' to %s\n", name, outputPath)
}

func cmdImport(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe import <path> [--name <name>]\n")
		os.Exit(1)
	}

	inputPath := args[0]
	flags := parseFlags(args[1:])

	if _, err := os.Stat(inputPath); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: file not found: %s\n", inputPath)
		os.Exit(1)
	}

	data, err := os.ReadFile(inputPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading file: %v\n", err)
		os.Exit(1)
	}

	var export ModelExport
	if err := json.Unmarshal(data, &export); err != nil {
		fmt.Fprintf(os.Stderr, "error: invalid JSON: %v\n", err)
		os.Exit(1)
	}

	modelName := flags["name"]
	if modelName == "" {
		modelName = export.Name
	}

	if modelName == "" {
		fmt.Fprintf(os.Stderr, "error: no model name specified (use --name or include name in JSON)\n")
		os.Exit(1)
	}

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	if findEntry(entries, modelName) != nil {
		fmt.Fprintf(os.Stderr, "error: model already exists: '%s'\n", modelName)
		os.Exit(1)
	}

	modelDir := filepath.Join("/app/models", modelName)
	if err := os.MkdirAll(modelDir, 0755); err != nil {
		fmt.Fprintf(os.Stderr, "error creating directory: %v\n", err)
		os.Exit(1)
	}

	activationMap := map[string]uint32{
		"none": 0, "sigmoid": 1, "relu": 2, "tanh": 3,
	}
	activation := activationMap[export.Activation]

	// Flatten 2D weights to 1D
	flatWeights := make([]float64, 0, export.Features*export.Outputs)
	for _, row := range export.Weights {
		flatWeights = append(flatWeights, row...)
	}

	wd := &WeightsData{
		Version:     export.FormatVersion,
		NumFeatures: export.Features,
		NumOutputs:  export.Outputs,
		Activation:  activation,
		Weights:     flatWeights,
		Bias:        export.Bias,
	}

	if err := writeWeights(filepath.Join(modelDir, "weights.bin"), wd); err != nil {
		fmt.Fprintf(os.Stderr, "error writing weights: %v\n", err)
		os.Exit(1)
	}

	// Write model.meta
	metaLines := []string{
		"name=" + modelName,
		"type=" + export.Type,
		"version=" + export.Version,
		"created=" + time.Now().Format("2006-01-02"),
		fmt.Sprintf("features=%d", export.Features),
		fmt.Sprintf("outputs=%d", export.Outputs),
	}
	if export.FormatVersion >= 2 {
		metaLines = append(metaLines, "format_version=2")
	}
	os.WriteFile(filepath.Join(modelDir, "model.meta"), []byte(strings.Join(metaLines, "\n")+"\n"), 0644)

	// Write pipeline.cfg
	cfgLines := []string{
		"[preprocess]",
		fmt.Sprintf("normalize=%v", export.Pipeline.Normalize),
		fmt.Sprintf("scale_range=%g,%g", export.Pipeline.ScaleRange[0], export.Pipeline.ScaleRange[1]),
		fmt.Sprintf("missing_strategy=%s", export.Pipeline.MissingStrategy),
		"[postprocess]",
		fmt.Sprintf("round_digits=%d", export.Pipeline.RoundDigits),
		fmt.Sprintf("clip_min=%g", export.Pipeline.ClipRange[0]),
		fmt.Sprintf("clip_max=%g", export.Pipeline.ClipRange[1]),
	}
	os.WriteFile(filepath.Join(modelDir, "pipeline.cfg"), []byte(strings.Join(cfgLines, "\n")+"\n"), 0644)

	// Register
	entries = append(entries, RegistryEntry{
		Name:    modelName,
		Path:    modelDir,
		Type:    export.Type,
		Version: 1,
		Created: time.Now().Format("2006-01-02"),
	})
	saveRegistry(entries)

	fmt.Printf("imported model '%s' from %s\n", modelName, inputPath)
}

func cmdClone(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe clone <model> <new_name>\n")
		os.Exit(1)
	}

	srcName := args[0]
	dstName := args[1]

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	srcEntry := findEntry(entries, srcName)
	if srcEntry == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", srcName)
		os.Exit(1)
	}

	if findEntry(entries, dstName) != nil {
		fmt.Fprintf(os.Stderr, "error: model already exists: '%s'\n", dstName)
		os.Exit(1)
	}

	if _, err := os.Stat(srcEntry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", srcEntry.Path)
		os.Exit(1)
	}

	dstDir := filepath.Join("/app/models", dstName)
	if err := os.MkdirAll(dstDir, 0755); err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	// Copy all files
	dirEntries, err := os.ReadDir(srcEntry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading source directory: %v\n", err)
		os.Exit(1)
	}

	for _, de := range dirEntries {
		if de.IsDir() {
			continue
		}
		srcFile := filepath.Join(srcEntry.Path, de.Name())
		dstFile := filepath.Join(dstDir, de.Name())
		copyFile(srcFile, dstFile)
	}

	// Update model.meta name
	updateModelMeta(dstDir, "name", dstName)

	// Register
	entries = append(entries, RegistryEntry{
		Name:    dstName,
		Path:    dstDir,
		Type:    srcEntry.Type,
		Version: srcEntry.Version,
		Created: time.Now().Format("2006-01-02"),
	})
	saveRegistry(entries)

	fmt.Printf("cloned '%s' as '%s'\n", srcName, dstName)
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer out.Close()

	_, err = io.Copy(out, in)
	return err
}
EOF

# === Step 2: Remove old cmdExport from commands.go ===
# Replace cmdExport with a stub that calls the new function
sed -i 's/func cmdExport(/func cmdExportLegacy(/' commands.go

# === Step 3: Register new commands in main.go ===
# Replace existing export case and add import/clone
sed -i 's/case "export":/case "export":/' main.go
sed -i 's/cmdExport(args)/cmdExportJSON(args)/' main.go

# Add import and clone commands
awk '/case "version":/{print "\tcase \"import\":"; print "\t\tcmdImport(args)"; print "\tcase \"clone\":"; print "\t\tcmdClone(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Step 4: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
