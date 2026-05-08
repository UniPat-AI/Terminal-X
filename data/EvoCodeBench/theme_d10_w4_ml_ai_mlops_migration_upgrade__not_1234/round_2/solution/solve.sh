#!/bin/bash
set -e
cd /app

# === Step 1: Replace format.go with v2-aware version ===
cat > format.go << 'EOF'
package main

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

var modelMagic = []byte("MLPW")

func loadModelMeta(modelDir string) (map[string]string, error) {
	f, err := os.Open(filepath.Join(modelDir, "model.meta"))
	if err != nil {
		return nil, err
	}
	defer f.Close()

	meta := make(map[string]string)
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.SplitN(line, "=", 2)
		if len(parts) == 2 {
			meta[strings.TrimSpace(parts[0])] = strings.TrimSpace(parts[1])
		}
	}
	return meta, scanner.Err()
}

type WeightsData struct {
	Version     uint32
	NumFeatures uint32
	NumOutputs  uint32
	Activation  uint32
	Weights     []float64
	Bias        []float64
}

func loadWeights(modelDir string) (*WeightsData, error) {
	f, err := os.Open(filepath.Join(modelDir, "weights.bin"))
	if err != nil {
		return nil, err
	}
	defer f.Close()

	magic := make([]byte, 4)
	if _, err := f.Read(magic); err != nil {
		return nil, fmt.Errorf("failed to read magic: %v", err)
	}
	if string(magic) != string(modelMagic) {
		return nil, fmt.Errorf("invalid model file: bad magic")
	}

	var ver, nf, no uint32
	if err := binary.Read(f, binary.LittleEndian, &ver); err != nil {
		return nil, fmt.Errorf("failed to read version: %v", err)
	}
	if err := binary.Read(f, binary.LittleEndian, &nf); err != nil {
		return nil, fmt.Errorf("failed to read num_features: %v", err)
	}
	if err := binary.Read(f, binary.LittleEndian, &no); err != nil {
		return nil, fmt.Errorf("failed to read num_outputs: %v", err)
	}

	var activation uint32 = 0
	if ver >= 2 {
		if err := binary.Read(f, binary.LittleEndian, &activation); err != nil {
			return nil, fmt.Errorf("failed to read activation: %v", err)
		}
	}

	weights := make([]float64, nf*no)
	for i := range weights {
		if err := binary.Read(f, binary.LittleEndian, &weights[i]); err != nil {
			return nil, fmt.Errorf("failed to read weight[%d]: %v", i, err)
		}
	}

	bias := make([]float64, no)
	for i := range bias {
		if err := binary.Read(f, binary.LittleEndian, &bias[i]); err != nil {
			return nil, fmt.Errorf("failed to read bias[%d]: %v", i, err)
		}
	}

	return &WeightsData{
		Version:     ver,
		NumFeatures: nf,
		NumOutputs:  no,
		Activation:  activation,
		Weights:     weights,
		Bias:        bias,
	}, nil
}

func writeWeights(path string, w *WeightsData) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer f.Close()

	if _, err := f.Write(modelMagic); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, w.Version); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, w.NumFeatures); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, w.NumOutputs); err != nil {
		return err
	}
	if w.Version >= 2 {
		if err := binary.Write(f, binary.LittleEndian, w.Activation); err != nil {
			return err
		}
	}
	for _, v := range w.Weights {
		if err := binary.Write(f, binary.LittleEndian, v); err != nil {
			return err
		}
	}
	for _, v := range w.Bias {
		if err := binary.Write(f, binary.LittleEndian, v); err != nil {
			return err
		}
	}
	return nil
}

type PipelineConfig struct {
	Normalize       bool
	ScaleMin        float64
	ScaleMax        float64
	MissingStrategy string
	RoundDigits     int
	ClipMin         float64
	ClipMax         float64
}

func loadPipelineConfig(modelDir string) (*PipelineConfig, error) {
	f, err := os.Open(filepath.Join(modelDir, "pipeline.cfg"))
	if err != nil {
		return nil, err
	}
	defer f.Close()

	cfg := &PipelineConfig{
		ScaleMin:        0.0,
		ScaleMax:        1.0,
		MissingStrategy: "zero",
		RoundDigits:     4,
		ClipMin:         -1000.0,
		ClipMax:         1000.0,
	}

	scanner := bufio.NewScanner(f)
	section := ""
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section = line[1 : len(line)-1]
			continue
		}
		parts := strings.SplitN(line, "=", 2)
		if len(parts) != 2 {
			continue
		}
		key := strings.TrimSpace(parts[0])
		val := strings.TrimSpace(parts[1])

		switch section {
		case "preprocess":
			switch key {
			case "normalize":
				cfg.Normalize = val == "true"
			case "scale_range":
				rangeParts := strings.Split(val, ",")
				if len(rangeParts) == 2 {
					cfg.ScaleMin, _ = strconv.ParseFloat(rangeParts[0], 64)
					cfg.ScaleMax, _ = strconv.ParseFloat(rangeParts[1], 64)
				}
			case "missing_strategy":
				cfg.MissingStrategy = val
			}
		case "postprocess":
			switch key {
			case "round_digits":
				cfg.RoundDigits, _ = strconv.Atoi(val)
			case "clip_min":
				cfg.ClipMin, _ = strconv.ParseFloat(val, 64)
			case "clip_max":
				cfg.ClipMax, _ = strconv.ParseFloat(val, 64)
			}
		}
	}
	return cfg, scanner.Err()
}

func roundToDigits(val float64, digits int) float64 {
	pow := math.Pow(10, float64(digits))
	return math.Round(val*pow) / pow
}
EOF

# === Step 2: Create activation.go ===
cat > activation.go << 'EOF'
package main

import "math"

func applyActivation(value float64, activation uint32) float64 {
	switch activation {
	case 1:
		return 1.0 / (1.0 + math.Exp(-value))
	case 2:
		if value < 0 {
			return 0
		}
		return value
	case 3:
		return math.Tanh(value)
	default:
		return value
	}
}
EOF

# === Step 3: Patch inference.go to apply activation ===
sed -i 's/output\[o\] = sum/output[o] = applyActivation(sum, weights.Activation)/' inference.go

# === Step 4: Create migrate.go ===
cat > migrate.go << 'EOF'
package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func cmdMigrate(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe migrate <model> [--activation <type>]\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])

	activationStr := flags["activation"]
	if activationStr == "" {
		activationStr = "none"
	}

	activationMap := map[string]uint32{
		"none":    0,
		"sigmoid": 1,
		"relu":    2,
		"tanh":    3,
	}

	activation, ok := activationMap[activationStr]
	if !ok {
		fmt.Fprintf(os.Stderr, "error: invalid activation '%s' (valid: none, sigmoid, relu, tanh)\n", activationStr)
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

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}

	if weights.Version >= 2 {
		fmt.Printf("model '%s' is already at format version %d, no migration needed\n", modelName, weights.Version)
		os.Exit(0)
	}

	origPath := filepath.Join(entry.Path, "weights.bin")
	backupPath := filepath.Join(entry.Path, "weights.bin.v1bak")
	data, err := os.ReadFile(origPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading weights file: %v\n", err)
		os.Exit(1)
	}
	if err := os.WriteFile(backupPath, data, 0644); err != nil {
		fmt.Fprintf(os.Stderr, "error creating backup: %v\n", err)
		os.Exit(1)
	}

	weights.Version = 2
	weights.Activation = activation
	if err := writeWeights(origPath, weights); err != nil {
		fmt.Fprintf(os.Stderr, "error writing migrated weights: %v\n", err)
		os.Exit(1)
	}

	updateModelMeta(entry.Path, "format_version", "2")

	fmt.Printf("migrated '%s' from v1 to v2 (activation=%s)\n", modelName, activationStr)
	fmt.Printf("backup saved: %s\n", backupPath)
}

func updateModelMeta(modelDir string, key string, value string) {
	metaPath := filepath.Join(modelDir, "model.meta")
	f, err := os.Open(metaPath)
	if err != nil {
		return
	}

	var lines []string
	found := false
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, key+"=") {
			lines = append(lines, key+"="+value)
			found = true
		} else {
			lines = append(lines, line)
		}
	}
	f.Close()

	if !found {
		lines = append(lines, key+"="+value)
	}

	os.WriteFile(metaPath, []byte(strings.Join(lines, "\n")+"\n"), 0644)
}
EOF

# === Step 5: Create compat.go ===
cat > compat.go << 'EOF'
package main

import (
	"fmt"
	"os"
)

func cmdCompat(args []string) {
	flags := parseFlags(args)
	showAll := flags["all"] == "true"

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	for _, entry := range entries {
		if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
			continue
		}
		weights, err := loadWeights(entry.Path)
		if err != nil {
			if showAll {
				fmt.Printf("%s v? error\n", entry.Name)
			}
			continue
		}

		status := "current"
		if weights.Version < 2 {
			status = "needs_migration"
		}

		if showAll || status == "needs_migration" {
			fmt.Printf("%s v%d %s\n", entry.Name, weights.Version, status)
		}
	}
}
EOF

# === Step 6: Override cmdInfo to show format_version ===
# Rename existing cmdInfo to avoid conflict
sed -i 's/func cmdInfo(/func cmdInfoLegacy(/' registry.go

# Create new cmdInfo with format_version display
cat > info_cmd.go << 'EOF'
package main

import (
	"fmt"
	"os"
)

func cmdInfo(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe info <model>\n")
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
		fmt.Fprintf(os.Stderr, "error loading metadata: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("Name:        %s\n", meta["name"])
	fmt.Printf("Type:        %s\n", meta["type"])
	fmt.Printf("Version:     %s\n", meta["version"])
	fmt.Printf("Created:     %s\n", meta["created"])
	fmt.Printf("Description: %s\n", meta["description"])
	fmt.Printf("Features:    %s\n", meta["features"])
	fmt.Printf("Outputs:     %s\n", meta["outputs"])
	fmt.Printf("Path:        %s\n", entry.Path)

	weights, werr := loadWeights(entry.Path)
	if werr == nil {
		fmt.Printf("Format:      v%d\n", weights.Version)
		if weights.Version >= 2 {
			activations := []string{"none", "sigmoid", "relu", "tanh"}
			if int(weights.Activation) < len(activations) {
				fmt.Printf("Activation:  %s\n", activations[weights.Activation])
			}
		}
	}
}
EOF

# === Step 7: Register new commands in main.go ===
awk '/case "version":/{print "\tcase \"migrate\":"; print "\t\tcmdMigrate(args)"; print "\tcase \"compat\":"; print "\t\tcmdCompat(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Step 8: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
