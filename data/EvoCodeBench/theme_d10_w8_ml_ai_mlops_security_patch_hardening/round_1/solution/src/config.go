package main

import (
	"encoding/json"
	"os"
	"path/filepath"
)

type AppConfig struct {
	Port                int    `json:"port"`
	DataDir             string `json:"data_dir"`
	ModelStorageDir     string `json:"model_storage_dir"`
	InferenceTimeoutSec int    `json:"inference_timeout_sec"`
	MaxBatchSize        int    `json:"max_batch_size"`
	LogLevel            string `json:"log_level"`
	WebhookTimeoutSec   int    `json:"webhook_timeout_sec"`
	MetricsRetentionH   int    `json:"metrics_retention_hours"`
	MaxModelSizeMB      int    `json:"max_model_size_mb"`
}

func DefaultConfig() *AppConfig {
	return &AppConfig{
		Port:                9090,
		DataDir:             "/app/data",
		ModelStorageDir:     "/app/data/models",
		InferenceTimeoutSec: 30,
		MaxBatchSize:        100,
		LogLevel:            "info",
		WebhookTimeoutSec:   5,
		MetricsRetentionH:   24,
		MaxModelSizeMB:      500,
	}
}

func LoadConfig(path string) (*AppConfig, error) {
	cfg := DefaultConfig()
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return cfg, nil
		}
		return nil, err
	}
	if err := json.Unmarshal(data, cfg); err != nil {
		return nil, err
	}
	return cfg, nil
}

func SaveConfig(cfg *AppConfig, path string) error {
	dir := filepath.Dir(path)
	os.MkdirAll(dir, 0755)
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0644)
}
