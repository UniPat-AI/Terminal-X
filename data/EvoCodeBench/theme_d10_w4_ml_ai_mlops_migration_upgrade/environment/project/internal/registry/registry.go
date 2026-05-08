package registry

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"
)

// Stage represents the lifecycle stage of a model version.
type Stage string

const (
	StageDevelopment Stage = "development"
	StageStaging     Stage = "staging"
	StageProduction  Stage = "production"
	StageArchived    Stage = "archived"
)

var validTransitions = map[Stage][]Stage{
	StageDevelopment: {StageStaging, StageArchived},
	StageStaging:     {StageProduction, StageArchived},
	StageProduction:  {StageArchived},
	StageArchived:    {},
}

// Version represents a specific version of a model.
type Version struct {
	Number      int                    `json:"number"`
	Stage       Stage                  `json:"stage"`
	Metrics     map[string]float64     `json:"metrics"`
	Tags        []string               `json:"tags"`
	ModelConfig map[string]interface{} `json:"model_config,omitempty"`
	CreatedAt   time.Time              `json:"created_at"`
}

// Model represents a registered ML model.
type Model struct {
	Name        string     `json:"name"`
	Framework   string     `json:"framework"`
	Description string     `json:"description"`
	Tags        []string   `json:"tags"`
	Versions    []*Version `json:"versions"`
	CreatedAt   time.Time  `json:"created_at"`
	UpdatedAt   time.Time  `json:"updated_at"`
}

// ModelFilter defines filtering criteria for listing models.
type ModelFilter struct {
	Framework string
	Tag       string
}

// Registry manages model registration, versioning, and lifecycle.
type Registry struct {
	mu      sync.RWMutex
	models  map[string]*Model
	dataDir string
}

// NewRegistry creates a new Registry backed by the given data directory.
func NewRegistry(dataDir string) (*Registry, error) {
	if err := os.MkdirAll(dataDir, 0755); err != nil {
		return nil, fmt.Errorf("create data dir: %w", err)
	}
	r := &Registry{
		models:  make(map[string]*Model),
		dataDir: dataDir,
	}
	if err := r.loadAll(); err != nil {
		return nil, fmt.Errorf("load registry: %w", err)
	}
	return r, nil
}

// RegisterModel creates a new model entry in the registry.
func (r *Registry) RegisterModel(name, framework, description string, tags []string) (*Model, error) {
	r.mu.Lock()
	defer r.mu.Unlock()

	if _, exists := r.models[name]; exists {
		return nil, fmt.Errorf("model %q already exists", name)
	}

	now := time.Now()
	model := &Model{
		Name:        name,
		Framework:   framework,
		Description: description,
		Tags:        tags,
		Versions:    make([]*Version, 0),
		CreatedAt:   now,
		UpdatedAt:   now,
	}
	r.models[name] = model
	if err := r.saveModel(model); err != nil {
		delete(r.models, name)
		return nil, err
	}
	return model, nil
}

// CreateVersion adds a new version to the specified model.
func (r *Registry) CreateVersion(modelName string, metrics map[string]float64, tags []string, modelConfig map[string]interface{}) (*Version, error) {
	r.mu.Lock()
	defer r.mu.Unlock()

	model, exists := r.models[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	nextNum := 1
	for _, v := range model.Versions {
		if v.Number >= nextNum {
			nextNum = v.Number + 1
		}
	}

	version := &Version{
		Number:      nextNum,
		Stage:       StageDevelopment,
		Metrics:     metrics,
		Tags:        tags,
		ModelConfig: modelConfig,
		CreatedAt:   time.Now(),
	}
	model.Versions = append(model.Versions, version)
	model.UpdatedAt = time.Now()

	if err := r.saveModel(model); err != nil {
		model.Versions = model.Versions[:len(model.Versions)-1]
		return nil, err
	}
	return version, nil
}

// PromoteVersion transitions a model version to the specified stage.
func (r *Registry) PromoteVersion(modelName string, versionNum int, targetStage Stage) error {
	r.mu.Lock()
	defer r.mu.Unlock()

	model, exists := r.models[modelName]
	if !exists {
		return fmt.Errorf("model %q not found", modelName)
	}

	var version *Version
	for _, v := range model.Versions {
		if v.Number == versionNum {
			version = v
			break
		}
	}
	if version == nil {
		return fmt.Errorf("version %d not found for model %q", versionNum, modelName)
	}

	// Validate stage transition
	allowed := validTransitions[version.Stage]
	valid := false
	for _, s := range allowed {
		if s == targetStage {
			valid = true
			break
		}
	}
	if !valid {
		return fmt.Errorf("invalid stage transition from %s to %s", version.Stage, targetStage)
	}

	// If promoting to production, demote current production version
	if targetStage == StageProduction {
		for _, v := range model.Versions {
			if v.Stage == StageProduction && v.Number != versionNum {
				v.Stage = StageArchived
			}
		}
	}

	version.Stage = targetStage
	model.UpdatedAt = time.Now()

	return r.saveModel(model)
}

// GetModel returns a model with its versions sorted by version number descending.
func (r *Registry) GetModel(name string) (*Model, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	model, exists := r.models[name]
	if !exists {
		return nil, fmt.Errorf("model %q not found", name)
	}

	// Return a copy with versions sorted
	result := *model
	result.Versions = make([]*Version, len(model.Versions))
	copy(result.Versions, model.Versions)
	sort.Slice(result.Versions, func(i, j int) bool {
		return result.Versions[i].Number < result.Versions[j].Number
	})
	return &result, nil
}

// ListModels returns all models matching the optional filter.
func (r *Registry) ListModels(filter *ModelFilter) ([]*Model, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	var result []*Model
	for _, model := range r.models {
		if filter != nil {
			if filter.Framework != "" && model.Framework != filter.Framework {
				continue
			}
			if filter.Tag != "" {
				hasTag := false
				for _, t := range model.Tags {
					if t == filter.Tag {
						hasTag = true
						break
					}
				}
				if !hasTag {
					continue
				}
			}
		}
		result = append(result, model)
	}
	sort.Slice(result, func(i, j int) bool {
		return result[i].Name < result[j].Name
	})
	return result, nil
}

// DeleteModel removes a model from the registry.
func (r *Registry) DeleteModel(name string) error {
	r.mu.Lock()
	defer r.mu.Unlock()

	if _, exists := r.models[name]; !exists {
		return fmt.Errorf("model %q not found", name)
	}

	delete(r.models, name)
	filename := filepath.Join(r.dataDir, name+".json")
	os.Remove(filename)
	return nil
}

// GetVersion returns a specific version of a model.
func (r *Registry) GetVersion(modelName string, versionNum int) (*Version, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	model, exists := r.models[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	for _, v := range model.Versions {
		if v.Number == versionNum {
			return v, nil
		}
	}
	return nil, fmt.Errorf("version %d not found for model %q", versionNum, modelName)
}

// GetVersionByStage returns the version of a model currently in the specified stage.
func (r *Registry) GetVersionByStage(modelName string, stage Stage) (*Version, error) {
	r.mu.RLock()
	defer r.mu.RUnlock()

	model, exists := r.models[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q not found", modelName)
	}

	for _, v := range model.Versions {
		if v.Stage == stage {
			return v, nil
		}
	}
	return nil, fmt.Errorf("no version in stage %s for model %q", stage, modelName)
}

// loadAll reads all model files from the data directory.
func (r *Registry) loadAll() error {
	entries, err := os.ReadDir(r.dataDir)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	for _, entry := range entries {
		if !entry.IsDir() && filepath.Ext(entry.Name()) == ".json" {
			data, err := os.ReadFile(filepath.Join(r.dataDir, entry.Name()))
			if err != nil {
				return err
			}
			var model Model
			if err := json.Unmarshal(data, &model); err != nil {
				return err
			}
			r.models[model.Name] = &model
		}
	}
	return nil
}

// saveModel writes a model's data to its JSON file.
func (r *Registry) saveModel(model *Model) error {
	data, err := json.MarshalIndent(model, "", "  ")
	if err != nil {
		return err
	}
	filename := filepath.Join(r.dataDir, model.Name+".json")
	return os.WriteFile(filename, data, 0644)
}
