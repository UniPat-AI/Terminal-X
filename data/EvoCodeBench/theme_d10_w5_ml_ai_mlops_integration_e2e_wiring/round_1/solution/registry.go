package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"time"
)

const registryPath = "/app/.mlpipe/registry.json"

func ensureMLPipeDir() {
	os.MkdirAll("/app/.mlpipe", 0755)
	os.MkdirAll("/app/.mlpipe/runs", 0755)
}

func LoadRegistry() []RegistryEntry {
	data, err := os.ReadFile(registryPath)
	if err != nil {
		return []RegistryEntry{}
	}
	var entries []RegistryEntry
	if err := json.Unmarshal(data, &entries); err != nil {
		return []RegistryEntry{}
	}
	return entries
}

func SaveRegistry(entries []RegistryEntry) {
	ensureMLPipeDir()
	data, _ := json.MarshalIndent(entries, "", "  ")
	os.WriteFile(registryPath, data, 0644)
}

func RegisterModel(name, stage string, tags []string, metrics, hp map[string]interface{}, artRefs map[string]string, promotionRules map[string]map[string]float64) *RegistryEntry {
	entries := LoadRegistry()

	maxVersion := 0
	for _, e := range entries {
		if e.Name == name && e.Version > maxVersion {
			maxVersion = e.Version
		}
	}

	if tags == nil {
		tags = []string{}
	}
	if metrics == nil {
		metrics = make(map[string]interface{})
	}
	if hp == nil {
		hp = make(map[string]interface{})
	}
	if artRefs == nil {
		artRefs = make(map[string]string)
	}

	entry := RegistryEntry{
		Name:           name,
		Version:        maxVersion + 1,
		Stage:          stage,
		Tags:           tags,
		Metrics:        metrics,
		Hyperparams:    hp,
		ArtifactRefs:   artRefs,
		PromotionRules: promotionRules,
		RegisteredAt:   time.Now().UTC().Format(time.RFC3339),
	}

	entries = append(entries, entry)
	SaveRegistry(entries)
	return &entry
}

func RegistryList(filters map[string]string) []RegistryEntry {
	entries := LoadRegistry()
	var result []RegistryEntry

	for _, e := range entries {
		match := true
		if name, ok := filters["name"]; ok && e.Name != name {
			match = false
		}
		if stage, ok := filters["stage"]; ok && e.Stage != stage {
			match = false
		}
		if tag, ok := filters["tag"]; ok {
			found := false
			for _, t := range e.Tags {
				if t == tag {
					found = true
					break
				}
			}
			if !found {
				match = false
			}
		}
		if match {
			result = append(result, e)
		}
	}

	sort.Slice(result, func(i, j int) bool {
		if result[i].Name != result[j].Name {
			return result[i].Name < result[j].Name
		}
		return result[i].Version > result[j].Version
	})

	if result == nil {
		result = []RegistryEntry{}
	}
	return result
}

func RegistryInfo(name string, version int) (*RegistryEntry, error) {
	entries := LoadRegistry()
	for _, e := range entries {
		if e.Name == name && e.Version == version {
			return &e, nil
		}
	}
	return nil, fmt.Errorf("model not found: %s:%d", name, version)
}

type PromoteResult struct {
	Success       bool   `json:"success"`
	Message       string `json:"message"`
	PreviousStage string `json:"previous_stage,omitempty"`
	NewStage      string `json:"new_stage,omitempty"`
}

func RegistryPromote(name string, version int, targetStage string) *PromoteResult {
	entries := LoadRegistry()
	idx := -1
	for i, e := range entries {
		if e.Name == name && e.Version == version {
			idx = i
			break
		}
	}
	if idx < 0 {
		return &PromoteResult{Success: false, Message: fmt.Sprintf("model not found: %s:%d", name, version)}
	}

	entry := &entries[idx]
	validTransitions := map[string]string{
		"staging":    "production",
		"production": "archived",
	}

	nextStage, ok := validTransitions[entry.Stage]
	if !ok || nextStage != targetStage {
		return &PromoteResult{
			Success: false,
			Message: fmt.Sprintf("invalid promotion: cannot promote from '%s' to '%s'", entry.Stage, targetStage),
		}
	}

	if entry.PromotionRules != nil {
		if rules, ok := entry.PromotionRules[targetStage]; ok {
			for metric, threshold := range rules {
				val := getMetricValue(entry.Metrics, metric)
				if val < threshold {
					return &PromoteResult{
						Success: false,
						Message: fmt.Sprintf("metric %s (%.4f) below threshold (%.4f)", metric, val, threshold),
					}
				}
			}
		}
	}

	previousStage := entry.Stage

	if targetStage == "production" {
		for i := range entries {
			if entries[i].Name == name && entries[i].Stage == "production" && entries[i].Version != version {
				entries[i].Stage = "archived"
			}
		}
	}

	entries[idx].Stage = targetStage
	SaveRegistry(entries)

	return &PromoteResult{
		Success:       true,
		Message:       fmt.Sprintf("promoted to %s", targetStage),
		PreviousStage: previousStage,
		NewStage:      targetStage,
	}
}

func getMetricValue(metrics map[string]interface{}, name string) float64 {
	v, ok := metrics[name]
	if !ok {
		return 0
	}
	switch val := v.(type) {
	case float64:
		return val
	case int:
		return float64(val)
	case json.Number:
		f, _ := val.Float64()
		return f
	}
	return 0
}

type CompareResult struct {
	ModelName      string                            `json:"model_name"`
	Versions       []int                             `json:"versions"`
	MetricsDiff    map[string]map[string]interface{} `json:"metrics_diff"`
	HyperparamsDiff map[string]map[string]interface{} `json:"hyperparams_diff"`
}

func RegistryCompare(name string, v1, v2 int) (*CompareResult, error) {
	e1, err := RegistryInfo(name, v1)
	if err != nil {
		return nil, err
	}
	e2, err := RegistryInfo(name, v2)
	if err != nil {
		return nil, err
	}

	metricsDiff := make(map[string]map[string]interface{})
	allMetrics := make(map[string]bool)
	for k := range e1.Metrics {
		allMetrics[k] = true
	}
	for k := range e2.Metrics {
		allMetrics[k] = true
	}

	for m := range allMetrics {
		val1 := getMetricValue(e1.Metrics, m)
		val2 := getMetricValue(e2.Metrics, m)
		delta := val2 - val1
		diff := map[string]interface{}{
			"v1":    val1,
			"v2":    val2,
			"delta": delta,
		}
		if math.Abs(val1) < 1e-15 {
			diff["pct_change"] = nil
		} else {
			diff["pct_change"] = math.Round((delta/math.Abs(val1)*100)*100) / 100
		}
		metricsDiff[m] = diff
	}

	hpDiff := make(map[string]map[string]interface{})
	allHP := make(map[string]bool)
	for k := range e1.Hyperparams {
		allHP[k] = true
	}
	for k := range e2.Hyperparams {
		allHP[k] = true
	}
	for hp := range allHP {
		hpDiff[hp] = map[string]interface{}{
			"v1": e1.Hyperparams[hp],
			"v2": e2.Hyperparams[hp],
		}
	}

	return &CompareResult{
		ModelName:       name,
		Versions:        []int{v1, v2},
		MetricsDiff:     metricsDiff,
		HyperparamsDiff: hpDiff,
	}, nil
}
