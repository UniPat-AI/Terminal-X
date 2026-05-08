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
	// BUG: reads num_outputs as BigEndian instead of LittleEndian
	if err := binary.Read(f, binary.BigEndian, &no); err != nil {
		return nil, fmt.Errorf("failed to read num_outputs: %v", err)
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
