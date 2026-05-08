package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"time"
)

func (s *AppState) RunInference(modelName string, input any) (*InferenceResponse, error) {
	_, version, err := s.FindDeployedVersion(modelName)
	if err != nil {
		return nil, err
	}

	start := time.Now()
	result, err := s.executeModel(version.BinaryPath, input)
	latency := time.Since(start).Milliseconds()

	s.mu.Lock()
	s.totalInferences++
	s.latencySum += float64(latency)
	s.latencyCount++
	if s.inferencesByModel == nil {
		s.inferencesByModel = make(map[string]int64)
	}
	s.inferencesByModel[modelName]++
	if err != nil {
		s.errorCount++
	}
	s.mu.Unlock()

	if err != nil {
		return nil, fmt.Errorf("inference failed: %v", err)
	}

	return &InferenceResponse{
		Model:     modelName,
		Version:   version.Version,
		LatencyMs: latency,
		Timestamp: time.Now(),
		Result:    result,
	}, nil
}

func (s *AppState) RunBatchInference(modelName string, inputs []any) (*BatchInferenceResponse, error) {
	_, version, err := s.FindDeployedVersion(modelName)
	if err != nil {
		return nil, err
	}

	if len(inputs) > s.Config.MaxBatchSize {
		return nil, fmt.Errorf("batch size %d exceeds maximum %d", len(inputs), s.Config.MaxBatchSize)
	}

	results := make([]any, len(inputs))
	errors := make([]string, len(inputs))

	for i, input := range inputs {
		result, err := s.executeModel(version.BinaryPath, input)
		s.mu.Lock()
		s.totalInferences++
		if s.inferencesByModel == nil {
			s.inferencesByModel = make(map[string]int64)
		}
		s.inferencesByModel[modelName]++
		if err != nil {
			s.errorCount++
		}
		s.mu.Unlock()

		if err != nil {
			errors[i] = err.Error()
		} else {
			results[i] = result
		}
	}

	return &BatchInferenceResponse{
		Model:   modelName,
		Version: version.Version,
		Results: results,
		Errors:  errors,
	}, nil
}

func (s *AppState) executeModel(binaryPath string, input any) (any, error) {
	inputJSON, err := json.Marshal(input)
	if err != nil {
		return nil, fmt.Errorf("failed to marshal input: %v", err)
	}

	timeout := time.Duration(s.Config.InferenceTimeoutSec) * time.Second
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	cmd := exec.CommandContext(ctx, binaryPath)
	cmd.Stdin = bytes.NewReader(inputJSON)

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return nil, fmt.Errorf("inference timeout after %d seconds", s.Config.InferenceTimeoutSec)
		}
		return nil, fmt.Errorf("model execution failed: %v, stderr: %s", err, stderr.String())
	}

	var result any
	if err := json.Unmarshal(stdout.Bytes(), &result); err != nil {
		return nil, fmt.Errorf("failed to parse model output: %v", err)
	}
	return result, nil
}
