#!/bin/bash
set -e
cd /app

# === Step 1: Update format.go to handle v3 (CRC32 checksum) ===
cat > format.go << 'EOF'
package main

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"hash/crc32"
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
	path := filepath.Join(modelDir, "weights.bin")
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}

	if len(data) < 16 {
		return nil, fmt.Errorf("file too short")
	}

	if string(data[:4]) != string(modelMagic) {
		return nil, fmt.Errorf("invalid model file: bad magic")
	}

	ver := binary.LittleEndian.Uint32(data[4:8])
	nf := binary.LittleEndian.Uint32(data[8:12])
	no := binary.LittleEndian.Uint32(data[12:16])

	offset := 16
	var activation uint32 = 0
	if ver >= 2 {
		if len(data) < offset+4 {
			return nil, fmt.Errorf("file too short for v2 activation")
		}
		activation = binary.LittleEndian.Uint32(data[offset : offset+4])
		offset += 4
	}

	numWeights := int(nf * no)
	numBias := int(no)
	expectedDataSize := (numWeights + numBias) * 8
	if ver >= 3 {
		expectedDataSize += 4
	}

	if len(data) < offset+expectedDataSize {
		return nil, fmt.Errorf("file too short for weights/bias data")
	}

	if ver >= 3 {
		expectedTotal := offset + (numWeights+numBias)*8 + 4
		if len(data) != expectedTotal {
			return nil, fmt.Errorf("integrity check failed: unexpected file size")
		}
		payloadEnd := offset + (numWeights+numBias)*8
		storedCRC := binary.LittleEndian.Uint32(data[payloadEnd : payloadEnd+4])
		computedCRC := crc32.ChecksumIEEE(data[:payloadEnd])
		if storedCRC != computedCRC {
			return nil, fmt.Errorf("checksum mismatch")
		}
	}

	weights := make([]float64, numWeights)
	for i := range weights {
		weights[i] = math.Float64frombits(binary.LittleEndian.Uint64(data[offset : offset+8]))
		offset += 8
	}

	bias := make([]float64, numBias)
	for i := range bias {
		bias[i] = math.Float64frombits(binary.LittleEndian.Uint64(data[offset : offset+8]))
		offset += 8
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

	var buf []byte

	b4 := make([]byte, 4)
	b8 := make([]byte, 8)

	buf = append(buf, modelMagic...)

	binary.LittleEndian.PutUint32(b4, w.Version)
	buf = append(buf, b4...)

	binary.LittleEndian.PutUint32(b4, w.NumFeatures)
	buf = append(buf, b4...)

	binary.LittleEndian.PutUint32(b4, w.NumOutputs)
	buf = append(buf, b4...)

	if w.Version >= 2 {
		binary.LittleEndian.PutUint32(b4, w.Activation)
		buf = append(buf, b4...)
	}

	for _, v := range w.Weights {
		binary.LittleEndian.PutUint64(b8, math.Float64bits(v))
		buf = append(buf, b8...)
	}
	for _, v := range w.Bias {
		binary.LittleEndian.PutUint64(b8, math.Float64bits(v))
		buf = append(buf, b8...)
	}

	if w.Version >= 3 {
		crc := crc32.ChecksumIEEE(buf)
		binary.LittleEndian.PutUint32(b4, crc)
		buf = append(buf, b4...)
	}

	_, err = f.Write(buf)
	return err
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

# === Step 2: Create upgrade.go ===
cat > upgrade.go << 'EOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func cmdUpgrade(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe upgrade <model>\n")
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

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	weights, err := loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading weights: %v\n", err)
		os.Exit(1)
	}

	if weights.Version >= 3 {
		fmt.Printf("model '%s' is already at latest version (v3)\n", modelName)
		os.Exit(0)
	}

	origPath := filepath.Join(entry.Path, "weights.bin")
	data, err := os.ReadFile(origPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error reading weights file: %v\n", err)
		os.Exit(1)
	}

	backupSuffix := fmt.Sprintf("v%dbak", weights.Version)
	backupPath := filepath.Join(entry.Path, "weights.bin."+backupSuffix)
	if err := os.WriteFile(backupPath, data, 0644); err != nil {
		fmt.Fprintf(os.Stderr, "error creating backup: %v\n", err)
		os.Exit(1)
	}

	weights.Version = 3
	if err := writeWeights(origPath, weights); err != nil {
		fmt.Fprintf(os.Stderr, "error writing upgraded weights: %v\n", err)
		os.Exit(1)
	}

	updateModelMeta(entry.Path, "format_version", "3")

	fmt.Printf("upgraded '%s' to v3 (with CRC32 checksum)\n", modelName)
}
EOF

# === Step 3: Create verify.go ===
cat > verify.go << 'EOF'
package main

import (
	"fmt"
	"os"
)

func cmdVerify(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe verify <model>\n")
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

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	_, err = loadWeights(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "model '%s' integrity: FAILED (%v)\n", modelName, err)
		os.Exit(1)
	}

	fmt.Printf("model '%s' integrity: OK\n", modelName)
}
EOF

# === Step 4: Register new commands in main.go ===
awk '/case "version":/{print "\tcase \"upgrade\":"; print "\t\tcmdUpgrade(args)"; print "\tcase \"verify\":"; print "\t\tcmdVerify(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Step 5: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
