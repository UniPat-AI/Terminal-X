package main

import (
	"fmt"
	"time"
)

// ModelStatus represents the lifecycle stage of a model
type ModelStatus string

const (
	ModelStatusRegistered ModelStatus = "registered"
	ModelStatusStaging    ModelStatus = "staging"
	ModelStatusProduction ModelStatus = "production"
	ModelStatusArchived   ModelStatus = "archived"
)

// Model represents an ML model in the registry
type Model struct {
	Name        string             `json:"name"`
	Version     string             `json:"version"`
	Framework   string             `json:"framework"`
	Description string             `json:"description,omitempty"`
	Tags        []string           `json:"tags,omitempty"`
	Status      ModelStatus        `json:"status"`
	Metrics     map[string]float64 `json:"metrics,omitempty"`
	CreatedAt   time.Time          `json:"created_at"`
	UpdatedAt   time.Time          `json:"updated_at"`
	ParentRef   string             `json:"parent_ref,omitempty"`
}

func (m *Model) Key() string {
	return fmt.Sprintf("%s:%s", m.Name, m.Version)
}

// ValidTransitions defines valid model lifecycle transitions
var ValidTransitions = map[ModelStatus][]ModelStatus{
	ModelStatusRegistered: {ModelStatusStaging, ModelStatusArchived},
	ModelStatusStaging:    {ModelStatusProduction, ModelStatusRegistered, ModelStatusArchived},
	ModelStatusProduction: {ModelStatusStaging, ModelStatusArchived},
	ModelStatusArchived:   {ModelStatusRegistered},
}

func (m *Model) CanTransitionTo(target ModelStatus) bool {
	allowed, ok := ValidTransitions[m.Status]
	if !ok {
		return false
	}
	for _, s := range allowed {
		if s == target {
			return true
		}
	}
	return false
}

// ExperimentStatus represents the state of an experiment run
type ExperimentStatus string

const (
	ExperimentStatusRunning   ExperimentStatus = "running"
	ExperimentStatusCompleted ExperimentStatus = "completed"
	ExperimentStatusFailed    ExperimentStatus = "failed"
)

// Experiment represents an ML experiment run
type Experiment struct {
	ID         string             `json:"id"`
	Name       string             `json:"name"`
	Status     ExperimentStatus   `json:"status"`
	Parameters map[string]string  `json:"parameters,omitempty"`
	Metrics    map[string]float64 `json:"metrics,omitempty"`
	Tags       []string           `json:"tags,omitempty"`
	ModelRef   string             `json:"model_ref,omitempty"`
	DatasetRef string             `json:"dataset_ref,omitempty"`
	StartTime  time.Time          `json:"start_time"`
	EndTime    time.Time          `json:"end_time,omitempty"`
	Notes      string             `json:"notes,omitempty"`
}

// Dataset represents a dataset version
type Dataset struct {
	Name      string    `json:"name"`
	Version   string    `json:"version"`
	Format    string    `json:"format"`
	Path      string    `json:"path"`
	RowCount  int64     `json:"row_count"`
	Schema    []Column  `json:"schema,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	Checksum  string    `json:"checksum,omitempty"`
}

func (d *Dataset) Key() string {
	return fmt.Sprintf("%s:%s", d.Name, d.Version)
}

// Column represents a dataset column
type Column struct {
	Name     string `json:"name"`
	Type     string `json:"type"`
	Nullable bool   `json:"nullable"`
}

// StoreData holds all persisted data
type StoreData struct {
	Models      map[string]*Model      `json:"models"`
	Experiments map[string]*Experiment `json:"experiments"`
	Datasets    map[string]*Dataset    `json:"datasets"`
	TagIndex    map[string][]string    `json:"tag_index"`
}
