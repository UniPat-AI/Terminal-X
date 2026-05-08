package main

import (
	"encoding/binary"
	"fmt"
	"math"
	"os"
	"path/filepath"
)

func main() {
	modelsDir := "/app/models"

	if err := createLinearModel(modelsDir); err != nil {
		fmt.Fprintf(os.Stderr, "error creating linear model: %v\n", err)
		os.Exit(1)
	}
	if err := createLogisticModel(modelsDir); err != nil {
		fmt.Fprintf(os.Stderr, "error creating logistic model: %v\n", err)
		os.Exit(1)
	}
	if err := createRegistry(modelsDir); err != nil {
		fmt.Fprintf(os.Stderr, "error creating registry: %v\n", err)
		os.Exit(1)
	}
	fmt.Println("Models initialized successfully.")
}

func createLinearModel(baseDir string) error {
	dir := filepath.Join(baseDir, "linear_v1")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}

	meta := `name=linear_v1
type=linear
version=1
created=2023-01-15
description=Basic linear regression with 4 features
features=4
outputs=1
`
	if err := os.WriteFile(filepath.Join(dir, "model.meta"), []byte(meta), 0644); err != nil {
		return err
	}

	weights := []float64{0.5, -0.3, 0.8, 0.2}
	bias := []float64{0.1}
	if err := writeWeightsFile(filepath.Join(dir, "weights.bin"), 4, 1, weights, bias); err != nil {
		return err
	}

	cfg := `[preprocess]
normalize=true
scale_range=0.0,1.0
missing_strategy=mean

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
`
	return os.WriteFile(filepath.Join(dir, "pipeline.cfg"), []byte(cfg), 0644)
}

func createLogisticModel(baseDir string) error {
	dir := filepath.Join(baseDir, "logistic_v1")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}

	meta := `name=logistic_v1
type=logistic
version=1
created=2023-02-20
description=Binary logistic classifier with 6 features
features=6
outputs=1
`
	if err := os.WriteFile(filepath.Join(dir, "model.meta"), []byte(meta), 0644); err != nil {
		return err
	}

	weights := []float64{1.2, -0.8, 0.5, -1.1, 0.9, 0.3}
	bias := []float64{-0.5}
	if err := writeWeightsFile(filepath.Join(dir, "weights.bin"), 6, 1, weights, bias); err != nil {
		return err
	}

	cfg := `[preprocess]
normalize=true
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=0.0
clip_max=1.0
`
	return os.WriteFile(filepath.Join(dir, "pipeline.cfg"), []byte(cfg), 0644)
}

func createRegistry(baseDir string) error {
	registry := `# mlpipe registry v1
linear_v1|/app/models/linear_v1|linear|1|2023-01-15
logistic_v1|/app/models/logistic_v1|logistic|1|2023-02-20
`
	return os.WriteFile(filepath.Join(baseDir, "registry.idx"), []byte(registry), 0644)
}

func writeWeightsFile(path string, numFeatures, numOutputs uint32, weights, bias []float64) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer f.Close()

	if _, err := f.Write([]byte("MLPW")); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, uint32(1)); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, numFeatures); err != nil {
		return err
	}
	if err := binary.Write(f, binary.LittleEndian, numOutputs); err != nil {
		return err
	}
	for _, w := range weights {
		if err := binary.Write(f, binary.LittleEndian, w); err != nil {
			return err
		}
	}
	for _, b := range bias {
		if err := binary.Write(f, binary.LittleEndian, b); err != nil {
			return err
		}
	}
	return nil
}

// sigmoid for logistic model verification
func sigmoid(x float64) float64 {
	return 1.0 / (1.0 + math.Exp(-x))
}

var _ = sigmoid
